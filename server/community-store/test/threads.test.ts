import assert from "node:assert/strict";
import { test } from "node:test";
import { callerOf, routeBoard } from "../src/board.ts";
import { THREADS_LIMITS, isThreadsPath, routeThreads } from "../src/boardThreads.ts";
import type { Env } from "../src/common.ts";
import { HttpError, errorResponse } from "../src/http.ts";
import { SqliteD1 } from "./d1.ts";

const MIGRATIONS = ["0003_board.sql", "0004_creator.sql", "0005_share.sql", "0007_board_threads.sql", "0008_board_status.sql"];
const ADMIN = "threads-test-admin-token-0123456789";
const BASE = "https://board.test";
const NOW = Date.now();

interface World {
  env: Env;
  db: SqliteD1;
}

function world(): World {
  const db = new SqliteD1(MIGRATIONS);
  const env = { STORE: {} as KVNamespace, DB: db as unknown as D1Database, ADMIN_TOKEN: ADMIN } as Env;
  return { env, db };
}

function keyOf(n: number): string {
  return `t${String(n).padStart(42, "0")}`;
}

async function authorOf(key: string): Promise<string> {
  return (await callerOf(new Request(BASE, { headers: { "X-Board-Key": key } }))) ?? "";
}

async function call(w: World, request: Request): Promise<{ status: number; body: any; response: Response }> {
  const path = new URL(request.url).pathname;
  let response: Response;
  try {
    response = isThreadsPath(path) ? await routeThreads(request, w.env, path) : await routeBoard(request, w.env, path);
  } catch (e) {
    if (!(e instanceof HttpError)) throw e;
    response = errorResponse(e);
  }
  const text = await response.text();
  return { status: response.status, body: text ? JSON.parse(text) : null, response };
}

function get(path: string, key?: string): Request {
  const headers: Record<string, string> = { "CF-Connecting-IP": "198.51.100.7" };
  if (key) headers["X-Board-Key"] = key;
  return new Request(BASE + path, { headers });
}

function post(path: string, body: unknown, key?: string, extra: Record<string, string> = {}): Request {
  const text = JSON.stringify(body);
  const headers: Record<string, string> = {
    "Content-Type": "application/json",
    "Content-Length": String(new TextEncoder().encode(text).length),
    "CF-Connecting-IP": "198.51.100.7",
    ...extra,
  };
  if (key) headers["X-Board-Key"] = key;
  return new Request(BASE + path, { method: "POST", headers, body: text });
}

function iso(msAgo: number): string {
  return new Date(NOW - msAgo).toISOString().replace(/\.\d{3}Z$/, "Z");
}

let seq = 0;

/** 글을 직접 넣는다. id는 `msAgo` 전 시각 기준이다. */
async function addPost(w: World, key: string, tags: string[], msAgo = 60_000, body = "본문", state = "visible"): Promise<number> {
  seq += 1;
  const id = (NOW - msAgo) * 1000 + seq;
  w.db.db
    .prepare("INSERT INTO board_posts (id, author_id, author_name, ip_hash, body, created_at, state) VALUES (?, ?, ?, 'ip', ?, ?, ?)")
    .run(id, await authorOf(key), "작성자", body, iso(msAgo), state);
  tags.forEach((tag, i) => w.db.db.prepare("INSERT INTO board_post_tags (tag, post_id, position) VALUES (?, ?, ?)").run(tag, id, i));
  return id;
}

async function addReply(w: World, postId: number, key: string, name: string, body: string, msAgo: number): Promise<void> {
  seq += 1;
  w.db.db
    .prepare("INSERT INTO board_replies (id, post_id, author_id, author_name, ip_hash, body, created_at) VALUES (?, ?, ?, ?, 'ip', ?, ?)")
    .run((NOW - msAgo) * 1000 + seq, postId, await authorOf(key), name, body, iso(msAgo));
  w.db.db.prepare("UPDATE board_posts SET reply_count = reply_count + 1 WHERE id = ?").run(postId);
}

const ME = keyOf(1);
const OTHER = keyOf(2);
const THIRD = keyOf(3);

test("글 응답에 saved·mine·community가 붙고 첫 태그가 지정 커뮤니티일 때만 community가 있다", async () => {
  const w = world();
  const official = await addPost(w, ME, ["기능제안", "스킨"]);
  const plain = await addPost(w, OTHER, ["잡담", "기능제안"]);
  assert.equal((await call(w, post("/me/saves", { kind: "post", id: String(plain), saved: true }, ME))).status, 200);
  const list = await call(w, get("/board/posts", ME));
  const byId = new Map(list.body.posts.map((p: any) => [p.id, p]));
  const mine: any = byId.get(official);
  const other: any = byId.get(plain);
  assert.deepEqual(mine.community, { name: "기능제안", emoji: "💡" });
  assert.equal(mine.mine, true);
  assert.equal(mine.saved, false);
  assert.equal(other.community, undefined);
  assert.equal(other.mine, false);
  assert.equal(other.saved, true);
  const detail = await call(w, get(`/board/posts/${plain}`, ME));
  assert.equal(detail.body.post.saved, true);
  const anonymous = await call(w, get("/board/posts"));
  assert.ok(anonymous.body.posts.every((p: any) => p.saved === false && p.mine === false));
});

test("저장·해제·목록은 설치별로 갈리고 숨긴 글은 목록에서 빠진다", async () => {
  const w = world();
  const a = await addPost(w, OTHER, ["버그"], 300_000);
  const b = await addPost(w, OTHER, ["버그"], 200_000);
  const hidden = await addPost(w, OTHER, ["버그"], 100_000);
  for (const id of [a, b, hidden]) {
    assert.equal((await call(w, post("/me/saves", { kind: "post", id: String(id), saved: true }, ME))).status, 200);
  }
  w.db.db.prepare("UPDATE board_posts SET state = 'hidden' WHERE id = ?").run(hidden);
  const mine = await call(w, get("/me/saves?kind=post", ME));
  assert.deepEqual(mine.body.posts.map((p: any) => p.id).sort(), [a, b].sort());
  assert.equal(mine.body.next, null);
  const theirs = await call(w, get("/me/saves?kind=post", THIRD));
  assert.deepEqual(theirs.body.posts, []);
  const off = await call(w, post("/me/saves", { kind: "post", id: String(a), saved: false }, ME));
  assert.deepEqual(off.body, { kind: "post", id: String(a), saved: false });
  assert.deepEqual((await call(w, get("/me/saves?kind=post", ME))).body.posts.map((p: any) => p.id), [b]);
  const gone = await call(w, post("/me/saves", { kind: "post", id: "123", saved: true }, ME));
  assert.equal(gone.status, 404);
  assert.equal((await call(w, get("/me/saves?kind=post"))).status, 401);
});

test("저장 쪽 넘김과 스킨 저장, 종류별 상한", async () => {
  const w = world();
  const ids: number[] = [];
  for (let i = 0; i < 3; i += 1) ids.push(await addPost(w, OTHER, ["버그"], 500_000 - i * 1000));
  for (const id of ids) await call(w, post("/me/saves", { kind: "post", id: String(id), saved: true }, ME));
  const first = await call(w, get("/me/saves?kind=post&limit=2", ME));
  assert.equal(first.body.posts.length, 2);
  assert.ok(first.body.next);
  const second = await call(w, get(`/me/saves?kind=post&limit=2&before=${encodeURIComponent(first.body.next)}`, ME));
  assert.equal(second.body.posts.length, 1);
  const all = [...first.body.posts, ...second.body.posts].map((p: any) => p.id).sort();
  assert.deepEqual(all, [...ids].sort());

  assert.equal((await call(w, post("/me/saves", { kind: "skin", id: "kurimanju-01", saved: true }, ME))).status, 200);
  const skins = await call(w, get("/me/saves?kind=skin", ME));
  assert.deepEqual(skins.body.skins.map((s: any) => s.id), ["kurimanju-01"]);
  assert.equal((await call(w, post("/me/saves", { kind: "skin", id: "../x", saved: true }, ME))).status, 400);
  assert.equal((await call(w, post("/me/saves", { kind: "folder", id: "a", saved: true }, ME))).status, 400);

  const saved = THREADS_LIMITS.savesPerKind;
  THREADS_LIMITS.savesPerKind = 1;
  try {
    const over = await call(w, post("/me/saves", { kind: "skin", id: "another-skin", saved: true }, ME));
    assert.equal(over.status, 409);
    assert.equal(over.body.error, "save_limit");
    assert.equal((await call(w, post("/me/saves", { kind: "skin", id: "kurimanju-01", saved: true }, ME))).status, 200);
  } finally {
    THREADS_LIMITS.savesPerKind = saved;
  }
});

test("저장 시도는 IP당 하루 한도가 있다", async () => {
  const w = world();
  const id = await addPost(w, OTHER, ["버그"]);
  const saved = THREADS_LIMITS.savesPerIpDay;
  THREADS_LIMITS.savesPerIpDay = 2;
  try {
    for (let i = 0; i < 2; i += 1) assert.equal((await call(w, post("/me/saves", { kind: "post", id: String(id), saved: i === 0 }, ME))).status, 200);
    const third = await call(w, post("/me/saves", { kind: "post", id: String(id), saved: true }, ME));
    assert.equal(third.status, 429);
    assert.equal(third.body.error, "ip_daily_limit");
  } finally {
    THREADS_LIMITS.savesPerIpDay = saved;
  }
});

test("관리자가 글을 지우면 저장 행도 지운다", async () => {
  const w = world();
  const id = await addPost(w, OTHER, ["버그"]);
  await call(w, post("/me/saves", { kind: "post", id: String(id), saved: true }, ME));
  const removed = await call(w, post(`/admin/board/posts/${id}/delete`, {}, undefined, { Authorization: `Bearer ${ADMIN}` }));
  assert.equal(removed.status, 200);
  assert.equal(w.db.rows("SELECT COUNT(*) AS n FROM saves")[0].n, 0);
});

test("좋아요한 글과 내 글 목록", async () => {
  const w = world();
  const theirs = await addPost(w, OTHER, ["버그"], 400_000);
  const mineOld = await addPost(w, ME, ["질문"], 300_000);
  const mineNew = await addPost(w, ME, ["기능제안"], 200_000);
  await addPost(w, ME, ["기능제안"], 100_000, "숨김", "hidden");
  assert.equal((await call(w, post(`/board/posts/${theirs}/like`, { liked: true }, ME))).status, 200);
  assert.equal((await call(w, post(`/board/posts/${mineOld}/like`, { liked: true }, ME))).status, 200);
  const liked = await call(w, get("/board/me/likes", ME));
  assert.deepEqual(liked.body.posts.map((p: any) => p.id).sort(), [theirs, mineOld].sort());
  assert.ok(liked.body.posts.every((p: any) => p.liked === true));
  assert.deepEqual((await call(w, get("/board/me/likes", OTHER))).body.posts, []);
  const mine = await call(w, get("/board/me/posts", ME));
  assert.deepEqual(mine.body.posts.map((p: any) => p.id), [mineNew, mineOld]);
  assert.ok(mine.body.posts.every((p: any) => p.mine === true));
  const paged = await call(w, get("/board/me/posts?limit=1", ME));
  assert.equal(paged.body.nextCursor, String(mineNew));
  assert.deepEqual((await call(w, get(`/board/me/posts?cursor=${paged.body.nextCursor}`, ME))).body.posts.map((p: any) => p.id), [mineOld]);
  assert.deepEqual((await call(w, get("/board/me/posts", OTHER))).body.posts.map((p: any) => p.id), [theirs]);
  assert.equal((await call(w, get("/board/me/posts"))).status, 401);
});

test("활동은 내 글의 다른 설치 답글·좋아요와 내 스킨 하트·받기를 최신순으로 모은다", async () => {
  const w = world();
  const mine = await addPost(w, ME, ["기능제안"], 3 * 3600_000, "펫이 화면 아래에 붙으면 좋겠어요");
  const theirs = await addPost(w, OTHER, ["버그"], 3 * 3600_000);
  await addReply(w, mine, OTHER, "루키", "저도 원해요", 2 * 3600_000);
  await addReply(w, mine, ME, "작성자", "제 답글", 3600_000);
  await addReply(w, theirs, THIRD, "하늘", "남의 글 답글", 1800_000);
  await call(w, post(`/board/posts/${mine}/like`, { liked: true }, OTHER));
  await call(w, post(`/board/posts/${mine}/like`, { liked: true }, THIRD));
  await call(w, post(`/board/posts/${mine}/like`, { liked: true }, ME));
  const me = await authorOf(ME);
  w.db.db.prepare("INSERT INTO skins (id, author_id, created_at) VALUES ('kurimanju01', ?, ?)").run(me, iso(86_400_000));
  w.db.db.prepare("INSERT INTO skin_likes (skin_id, author_id, created_at, own) VALUES ('kurimanju01', 'x', ?, 0)").run(iso(600_000));
  w.db.db.prepare("INSERT INTO skin_likes (skin_id, author_id, created_at, own) VALUES ('kurimanju01', ?, ?, 1)").run(me, iso(500_000));
  const today = new Date(NOW).toISOString().slice(0, 10);
  w.db.db.prepare("INSERT INTO skin_installs (skin_id, installer, day) VALUES ('kurimanju01', 'a', ?), ('kurimanju01', 'b', ?)").run(today, today);

  const activity = await call(w, get("/me/activity", ME));
  assert.equal(activity.status, 200);
  const kinds = activity.body.items.map((i: any) => i.kind);
  assert.deepEqual([...kinds].sort(), ["post_like", "reply", "skin_install", "skin_like"]);
  const ats = activity.body.items.map((i: any) => i.at);
  assert.deepEqual(ats, [...ats].sort().reverse());
  const reply = activity.body.items.find((i: any) => i.kind === "reply");
  assert.equal(reply.actor.name, "루키");
  assert.equal(reply.preview, "저도 원해요");
  assert.deepEqual(reply.target, { type: "post", id: String(mine) });
  assert.equal(activity.body.items.find((i: any) => i.kind === "post_like").count, 2);
  assert.equal(activity.body.items.find((i: any) => i.kind === "skin_like").count, 1);
  assert.equal(activity.body.items.find((i: any) => i.kind === "skin_install").count, 2);
  assert.deepEqual((await call(w, get("/me/activity", THIRD))).body.items, []);
  assert.equal((await call(w, get("/me/activity"))).status, 401);

  const page = await call(w, get("/me/activity?limit=2", ME));
  assert.equal(page.body.items.length, 2);
  const rest = await call(w, get(`/me/activity?limit=2&before=${encodeURIComponent(page.body.next)}`, ME));
  assert.ok(rest.body.items.every((i: any) => i.at < page.body.next));
  assert.equal((await call(w, get("/me/activity?before=어제", ME))).status, 400);

  const skinOnly = await call(w, get("/me/activity?kind=skin", ME));
  assert.deepEqual(skinOnly.body.items.map((i: any) => i.kind).sort(), ["skin_install", "skin_like"]);
  const since = iso(550_000);
  const recent = await call(w, get(`/me/activity?kind=skin&since=${encodeURIComponent(since)}`, ME));
  assert.equal(recent.status, 200);
  assert.ok(recent.body.items.every((i: any) => i.at > since && i.kind !== "skin_like"));
  assert.equal((await call(w, get("/me/activity?since=어제", ME))).status, 400);
  assert.equal((await call(w, get("/me/activity?kind=post", ME))).status, 400);
});

test("pulse는 태그별 기준 id 이후 새 글 수와 활동 수를 한 번에 준다", async () => {
  const w = world();
  const old = await addPost(w, OTHER, ["기능제안"], 600_000);
  const newer = await addPost(w, OTHER, ["기능제안", "버그"], 300_000);
  const bug = await addPost(w, OTHER, ["버그"], 100_000);
  await addPost(w, OTHER, ["버그"], 50_000, "숨김", "hidden");
  const mine = await addPost(w, ME, ["질문"], 900_000);
  await addReply(w, mine, OTHER, "루키", "답", 200_000);

  const pulse = await call(w, get(`/me/pulse?tags=기능제안,버그&after=${old},${newer}`, ME));
  assert.equal(pulse.status, 200);
  assert.deepEqual(pulse.body.newPosts.byTag, { "기능제안": 1, "버그": 1 });
  assert.equal(pulse.body.newPosts.count, 2);
  assert.equal(pulse.body.newPosts.latestId, bug);
  assert.equal(pulse.body.activity, 1);
  const single = await call(w, get(`/me/pulse?tags=버그&after=${old}`, ME));
  assert.deepEqual(single.body.newPosts.byTag, { "버그": 2 });
  const seen = await call(w, get(`/me/pulse?tags=버그&after=${bug}&activitySince=${iso(100_000)}`, ME));
  assert.equal(seen.body.newPosts.count, 0);
  assert.equal(seen.body.newPosts.latestId, null);
  assert.equal(seen.body.activity, 0);
  const none = await call(w, get("/me/pulse", ME));
  assert.deepEqual(none.body.newPosts, { count: 0, latestId: null, byTag: {} });
  assert.equal((await call(w, get("/me/pulse?tags=a,b&after=1,2,3", ME))).status, 400);
  assert.equal((await call(w, get("/me/pulse?tags=a"))).status, 401);
});

test("커뮤니티 목록과 페이지, 구독자 수는 3명부터 보인다", async () => {
  const w = world();
  await addPost(w, OTHER, ["기능제안"], 60_000);
  await addPost(w, OTHER, ["기능제안"], 40 * 86_400_000);
  await addPost(w, OTHER, ["잡담"], 60_000);
  const list = await call(w, get("/board/communities"));
  assert.deepEqual(list.body.communities.map((c: any) => c.tag), ["기능제안", "버그", "스킨", "질문"]);
  assert.equal(list.body.communities[0].emoji, "💡");
  assert.equal(list.body.communities[0].posts30, 1);
  assert.equal(list.body.communities[0].subscribers, undefined);
  assert.equal(list.response.headers.get("Cache-Control"), THREADS_LIMITS.communitiesCache);

  for (const key of [ME, OTHER]) {
    assert.equal((await call(w, post("/me/subscriptions", { kind: "tag", target: "#기능제안", subscribed: true }, key))).status, 200);
  }
  let page = await call(w, get(`/board/communities/${encodeURIComponent("기능제안")}`, ME));
  assert.equal(page.body.official, true);
  assert.equal(page.body.description, "펫에 바라는 기능을 적어 주세요");
  assert.equal(page.body.posts, 2);
  assert.equal(page.body.posts30, 1);
  assert.equal(page.body.subscribers, undefined);
  assert.equal(page.body.subscribed, true);
  await call(w, post("/me/subscriptions", { kind: "tag", target: "기능제안", subscribed: true }, THIRD));
  page = await call(w, get(`/board/communities/${encodeURIComponent("기능제안")}`, keyOf(9)));
  assert.equal(page.body.subscribers, 3);
  assert.equal(page.body.subscribed, false);
  const plain = await call(w, get(`/board/communities/${encodeURIComponent("잡담")}`));
  assert.equal(plain.body.official, false);
  assert.equal(plain.body.emoji, undefined);
  assert.equal(plain.body.name, "잡담");
  assert.equal(plain.body.posts, 1);
  assert.equal((await call(w, get("/board/communities/a%20b"))).status, 400);
});

test("구독 목록·해지·상한과 다른 설치 분리", async () => {
  const w = world();
  await call(w, post("/me/subscriptions", { kind: "tag", target: "버그", subscribed: true }, ME));
  await call(w, post("/me/subscriptions", { kind: "tag", target: "Skin", subscribed: true }, ME));
  const mine = await call(w, get("/me/subscriptions", ME));
  assert.deepEqual(mine.body.subscriptions.map((s: any) => s.target).sort(), ["skin", "버그"]);
  assert.deepEqual((await call(w, get("/me/subscriptions", OTHER))).body.subscriptions, []);
  await call(w, post("/me/subscriptions", { kind: "tag", target: "버그", subscribed: false }, ME));
  assert.deepEqual((await call(w, get("/me/subscriptions", ME))).body.subscriptions.map((s: any) => s.target), ["skin"]);
  assert.equal((await call(w, post("/me/subscriptions", { kind: "tag", target: "a b", subscribed: true }, ME))).status, 400);
  assert.equal((await call(w, post("/me/subscriptions", { kind: "user", target: "a", subscribed: true }, ME))).status, 400);
  const limit = THREADS_LIMITS.subscriptions;
  THREADS_LIMITS.subscriptions = 1;
  try {
    const over = await call(w, post("/me/subscriptions", { kind: "tag", target: "질문", subscribed: true }, ME));
    assert.equal(over.status, 409);
    assert.equal(over.body.error, "subscription_limit");
  } finally {
    THREADS_LIMITS.subscriptions = limit;
  }
  assert.equal((await call(w, get("/me/subscriptions"))).status, 401);
});

test("운영자 커뮤니티 지정은 관리자 토큰이 있어야 하고 숨기면 목록과 글 표시에서 빠진다", async () => {
  const w = world();
  const id = await addPost(w, OTHER, ["유재석"]);
  const path = `/admin/board/communities/${encodeURIComponent("유재석")}`;
  const body = { name: "유재석", emoji: "🎤", description: "무한도전 스킨 이야기", sort: 5 };
  assert.equal((await call(w, post(path, body))).status, 403);
  assert.equal((await call(w, post(path, body, undefined, { Authorization: "Bearer wrong-token-0123456789" }))).status, 403);
  assert.equal((await call(w, post(path, body, undefined, { Authorization: `Bearer ${ADMIN}` }))).status, 200);
  assert.ok((await call(w, get("/board/communities"))).body.communities.some((c: any) => c.tag === "유재석"));
  assert.deepEqual((await call(w, get(`/board/posts/${id}`))).body.post.community, { name: "유재석", emoji: "🎤" });
  await call(w, post(path, { ...body, state: "hidden" }, undefined, { Authorization: `Bearer ${ADMIN}` }));
  assert.ok(!(await call(w, get("/board/communities"))).body.communities.some((c: any) => c.tag === "유재석"));
  assert.equal((await call(w, get(`/board/posts/${id}`))).body.post.community, undefined);
  assert.equal((await call(w, post(path, { ...body, emoji: "" }, undefined, { Authorization: `Bearer ${ADMIN}` }))).status, 400);
});

test("인기순은 최근 30일 글을 좋아요 + 2 × 다른 설치 답글 수로 정렬하고 같으면 최신 글이 앞이다", async () => {
  const w = world();
  const liked = await addPost(w, OTHER, ["기능제안"], 500_000);
  const replied = await addPost(w, OTHER, ["기능제안"], 400_000);
  const selfReplied = await addPost(w, OTHER, ["기능제안"], 300_000);
  const plain = await addPost(w, OTHER, ["기능제안"], 200_000);
  await addPost(w, OTHER, ["기능제안"], 40 * 86_400_000);
  for (const key of [ME, THIRD, keyOf(4)]) await call(w, post(`/board/posts/${liked}/like`, { liked: true }, key));
  await addReply(w, replied, ME, "a", "답", 100_000);
  await addReply(w, replied, THIRD, "b", "답", 90_000);
  await addReply(w, selfReplied, OTHER, "작성자", "본인 답", 80_000);
  await addReply(w, selfReplied, OTHER, "작성자", "본인 답", 70_000);
  const tags = encodeURIComponent("기능제안");
  const popular = await call(w, get(`/board/posts?tags=${tags}&sort=popular&limit=2`));
  assert.deepEqual(popular.body.posts.map((p: any) => p.id), [replied, liked]);
  assert.equal(popular.body.nextCursor, "2");
  const next = await call(w, get(`/board/posts?tags=${tags}&sort=popular&limit=2&cursor=2`));
  assert.deepEqual(next.body.posts.map((p: any) => p.id), [plain, selfReplied]);
  assert.equal(next.body.nextCursor, null);
  const latest = await call(w, get(`/board/posts?tags=${tags}&sort=latest`));
  assert.equal(latest.body.posts.length, 5);
  assert.equal((await call(w, get("/board/posts?sort=hot"))).status, 400);
  assert.equal((await call(w, get("/board/posts?sort=popular&cursor=201"))).status, 400);
});
