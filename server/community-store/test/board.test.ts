import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { mock, test } from "node:test";
import { BOARD_LIMITS, POST_QUOTA, REPLY_QUOTA, ipNetwork, newId, purgeBoardAttempts, routeBoard } from "../src/board.ts";
import type { Env } from "../src/common.ts";
import { HttpError, errorResponse } from "../src/http.ts";
import { contains, gif, jpeg, png } from "./fixtures.ts";

const SCHEMA = ["0003_board.sql", "0004_creator.sql", "0005_share.sql", "0007_board_threads.sql", "0008_board_status.sql"]
  .map((name) => readFileSync(new URL(`../migrations/${name}`, import.meta.url), "utf8"))
  .join("\n");
const ADMIN = "board-test-admin-token-0123456789";
const BASE = "https://board.test";

type Row = Record<string, unknown>;

/** node:sqlite 위에 D1 API 중 게시판이 쓰는 부분(prepare·bind·first·all·run·batch)을 얹은 시험용 DB. */
class SqliteD1 {
  readonly db = new DatabaseSync(":memory:");

  constructor() {
    this.db.exec("PRAGMA foreign_keys = ON");
    this.db.exec(SCHEMA);
  }

  prepare(sql: string): SqliteStatement {
    return new SqliteStatement(this.db, sql, []);
  }

  async batch(statements: SqliteStatement[]): Promise<unknown[]> {
    this.db.exec("BEGIN");
    try {
      const out = statements.map((s) => s.execute());
      this.db.exec("COMMIT");
      return out;
    } catch (e) {
      this.db.exec("ROLLBACK");
      throw e;
    }
  }

  count(sql: string, ...args: (string | number)[]): number {
    return Number((this.db.prepare(sql).get(...args) as Row).n);
  }
}

class SqliteStatement {
  constructor(
    private readonly db: DatabaseSync,
    private readonly sql: string,
    private readonly args: unknown[],
  ) {}

  bind(...args: unknown[]): SqliteStatement {
    return new SqliteStatement(this.db, this.sql, args);
  }

  private params(): (string | number | null)[] {
    return this.args.map((a) => (typeof a === "boolean" ? (a ? 1 : 0) : (a as string | number | null)));
  }

  execute(): { results: Row[]; success: true; meta: { changes: number } } {
    const stmt = this.db.prepare(this.sql);
    if (/^\s*SELECT/i.test(this.sql)) return { results: stmt.all(...this.params()) as Row[], success: true, meta: { changes: 0 } };
    const r = stmt.run(...this.params());
    return { results: [], success: true, meta: { changes: Number(r.changes) } };
  }

  async first<T>(): Promise<T | null> {
    return ((this.db.prepare(this.sql).get(...this.params()) as T | undefined) ?? null);
  }

  async all<T>(): Promise<{ results: T[] }> {
    return { results: this.db.prepare(this.sql).all(...this.params()) as T[] };
  }

  async run(): Promise<{ meta: { changes: number } }> {
    return { meta: this.execute().meta };
  }
}

class FakeKV {
  readonly objects = new Map<string, { bytes: Uint8Array; metadata: { contentType?: string; size?: number } }>();

  async put(key: string, value: Uint8Array, options?: { metadata?: { contentType?: string; size?: number } }): Promise<void> {
    this.objects.set(key, { bytes: new Uint8Array(value), metadata: options?.metadata ?? {} });
  }

  async get(key: string, type?: string): Promise<ReadableStream | null> {
    assert.equal(type, "stream");
    const hit = this.objects.get(key);
    return hit ? new Blob([hit.bytes]).stream() : null;
  }

  async delete(key: string): Promise<void> {
    this.objects.delete(key);
  }
}

interface Board {
  env: Env;
  db: SqliteD1;
  media: FakeKV;
}

function board(): Board {
  const db = new SqliteD1();
  const media = new FakeKV();
  const env = {
    STORE: media as unknown as KVNamespace,
    DB: db as unknown as D1Database,
    ADMIN_TOKEN: ADMIN,
  } as Env;
  return { env, db, media };
}

function keyOf(n: number): string {
  return `k${String(n).padStart(42, "0")}`;
}

function ipOf(n: number): string {
  return `203.0.113.${n}`;
}

async function call(b: Board, request: Request): Promise<{ status: number; body: any; response: Response }> {
  let response: Response;
  try {
    response = await routeBoard(request, b.env, new URL(request.url).pathname);
  } catch (e) {
    if (!(e instanceof HttpError)) throw e;
    response = errorResponse(e);
  }
  const text = response.headers.get("Content-Type")?.startsWith("application/json") ? await response.text() : "";
  return { status: response.status, body: text ? JSON.parse(text) : null, response };
}

function get(path: string, key?: string, ip = "198.51.100.1"): Request {
  const headers: Record<string, string> = { "CF-Connecting-IP": ip };
  if (key) headers["X-Board-Key"] = key;
  return new Request(BASE + path, { headers });
}

function postJson(path: string, body: unknown, key?: string, extra: Record<string, string> = {}): Request {
  const text = JSON.stringify(body);
  const headers: Record<string, string> = {
    "Content-Type": "application/json",
    "Content-Length": String(new TextEncoder().encode(text).length),
    "CF-Connecting-IP": "198.51.100.1",
    ...extra,
  };
  if (key) headers["X-Board-Key"] = key;
  return new Request(BASE + path, { method: "POST", headers, body: text });
}

interface Draft {
  authorName?: string;
  body?: string;
  tags?: string;
  images?: { bytes: Uint8Array; name: string }[];
}

async function postForm(draft: Draft, key?: string, ip = "198.51.100.1"): Promise<Request> {
  const form = new FormData();
  form.set("authorName", draft.authorName ?? "일주");
  form.set("body", draft.body ?? "펫이 춤추게 해 주세요");
  form.set("tags", draft.tags ?? "기능제안");
  for (const img of draft.images ?? []) form.append("image", new File([img.bytes], img.name));
  const encoded = new Request(BASE, { method: "POST", body: form });
  const bytes = new Uint8Array(await encoded.arrayBuffer());
  const headers: Record<string, string> = {
    "Content-Type": encoded.headers.get("Content-Type") ?? "",
    "Content-Length": String(bytes.length),
    "CF-Connecting-IP": ip,
  };
  if (key) headers["X-Board-Key"] = key;
  return new Request(`${BASE}/board/posts`, { method: "POST", headers, body: bytes });
}

/** 속도 제한을 거치지 않고 글을 넣는다. id는 시각 순서를 흉내 낸다. */
function seedPost(b: Board, id: number, tags: string[], state = "visible"): void {
  b.db.db
    .prepare("INSERT INTO board_posts (id, author_id, author_name, ip_hash, body, created_at, state) VALUES (?, ?, ?, ?, ?, ?, ?)")
    .run(id, "f".repeat(64), "씨앗", "seed", `글 ${id}`, "2026-11-20T00:00:00Z", state);
  tags.forEach((t, i) => b.db.db.prepare("INSERT INTO board_post_tags (tag, post_id, position) VALUES (?, ?, ?)").run(t, id, i));
}

test("글을 쓰면 태그 순서와 이미지 경로를 담아 201을 주고 목록 맨 위에 나온다", async () => {
  const b = board();
  const created = await call(
    b,
    await postForm(
      {
        tags: "#기능제안, 버그 Skin",
        images: [
          { bytes: png(64, 64), name: "a.png" },
          { bytes: gif(32, 32), name: "b.gif" },
        ],
      },
      keyOf(1),
    ),
  );
  assert.equal(created.status, 201);
  const post = created.body.post;
  assert.deepEqual(post.tags, ["기능제안", "버그", "skin"]);
  assert.equal(post.images.length, 2);
  assert.match(post.images[0].path, /^board\/images\/[a-z0-9]{16}\.png$/);
  assert.equal(post.images[1].type, "image/gif");
  assert.equal(post.author.name, "일주");
  assert.match(post.author.tag, /^[0-9a-f]{6}$/);
  assert.equal(post.replyCount, 0);
  assert.equal(post.liked, false);
  assert.equal(b.media.objects.size, 2);
  const imageKeys = post.images.map((i: { path: string }) => `board-media/${i.path.slice("board/images/".length)}`);
  assert.deepEqual([...b.media.objects.keys()].sort(), [...imageKeys].sort());

  const list = await call(b, get("/board/posts"));
  assert.equal(list.status, 200);
  assert.equal(list.body.posts[0].id, post.id);
  assert.equal(list.body.nextCursor, null);

  const image = await call(b, get(`/${post.images[1].path}`));
  assert.equal(image.status, 200);
  assert.equal(image.response.headers.get("Content-Type"), "image/gif");
  assert.deepEqual(new Uint8Array(await image.response.arrayBuffer()), gif(32, 32));
});

test("태그 필터는 태그가 하나라도 붙은 글만 고른다", async () => {
  const b = board();
  seedPost(b, 1000, ["기능제안"]);
  seedPost(b, 2000, ["버그"]);
  seedPost(b, 3000, ["스킨", "기능제안"]);
  const ids = async (q: string) => (await call(b, get(`/board/posts${q}`))).body.posts.map((p: { id: number }) => p.id);
  assert.deepEqual(await ids("?tags=" + encodeURIComponent("기능제안")), [3000, 1000]);
  assert.deepEqual(await ids("?tags=" + encodeURIComponent("버그,스킨")), [3000, 2000]);
  assert.deepEqual(await ids("?tags=" + encodeURIComponent("질문")), []);
  assert.deepEqual(await ids(""), [3000, 2000, 1000]);
  const bad = await call(b, get("/board/posts?tags=" + encodeURIComponent("' OR 1=1--")));
  assert.equal(bad.status, 400);
});

test("커서 페이지는 겹치지 않고 마지막 페이지의 nextCursor는 null이다", async () => {
  const b = board();
  for (let i = 1; i <= 5; i++) seedPost(b, i * 1000, ["기능제안"]);
  const first = await call(b, get("/board/posts?limit=2"));
  assert.deepEqual(first.body.posts.map((p: { id: number }) => p.id), [5000, 4000]);
  assert.equal(first.body.nextCursor, "4000");
  const second = await call(b, get(`/board/posts?limit=2&cursor=${first.body.nextCursor}`));
  assert.deepEqual(second.body.posts.map((p: { id: number }) => p.id), [3000, 2000]);
  const last = await call(b, get(`/board/posts?limit=2&cursor=${second.body.nextCursor}`));
  assert.deepEqual(last.body.posts.map((p: { id: number }) => p.id), [1000]);
  assert.equal(last.body.nextCursor, null);
  assert.equal((await call(b, get("/board/posts?cursor=abc"))).status, 400);
  assert.equal((await call(b, get("/board/posts?limit=51"))).status, 400);
});

test("새 글 수는 after보다 새 글만 세고 구독 태그로 거른다", async () => {
  const b = board();
  seedPost(b, 1000, ["기능제안"]);
  seedPost(b, 2000, ["버그"]);
  seedPost(b, 3000, ["기능제안"]);
  seedPost(b, 4000, ["기능제안"], "hidden");
  const tag = encodeURIComponent("기능제안");
  const fresh = await call(b, get(`/board/posts/count?tags=${tag}&after=1000`));
  assert.deepEqual(fresh.body, { count: 1, latestId: 3000 });
  const all = await call(b, get("/board/posts/count"));
  assert.deepEqual(all.body, { count: 3, latestId: 3000 });
});

test("작성 키가 없거나 형식이 틀리면 거절한다", async () => {
  const b = board();
  assert.equal((await call(b, await postForm({}))).status, 401);
  assert.equal((await call(b, await postForm({}, "short"))).body.error, "invalid_board_key");
  assert.equal((await call(b, postJson("/board/posts/1/like", { liked: true }))).status, 401);
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_posts"), 0);
});

test("운영 이름과 헷갈리는 별칭은 글과 답글 모두 400 reserved_name으로 거절한다", async () => {
  const b = board();
  const names = ["운영자", " 운영자 ", "운영자\u00a0", "운 영 자", "관리자", "운영진", "Admin", "ADMIN", "ａｄｍｉｎ", "a.d.m.i.n", "SessionPet 운영", "sessionpet운영자", "SESSIONPET", "Session-Pet 공식", "운영\u200b자"];
  let n = 0;
  for (const authorName of names) {
    const post = await call(b, await postForm({ authorName }, keyOf(40 + n)));
    assert.equal(post.status, 400, authorName);
    assert.equal(post.body.error, "reserved_name", authorName);
    n += 1;
  }
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_posts"), 0);

  const created = await call(b, await postForm({}, keyOf(60)));
  assert.equal(created.status, 201);
  const id = created.body.post.id;
  for (const authorName of names) {
    const reply = await call(b, postJson(`/board/posts/${id}/replies`, { authorName, body: "답" }, keyOf(61)));
    assert.equal(reply.status, 400, authorName);
    assert.equal(reply.body.error, "reserved_name", authorName);
  }
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_replies"), 0);

  for (const authorName of ["운영", "운영자님", "펫 관리", "sessionpet팬", "별이", "adminton"]) {
    const ok = await call(b, postJson(`/board/posts/${id}/replies`, { authorName, body: "답" }, keyOf(62)));
    assert.equal(ok.status, 201, authorName);
  }
});

test("본문·별칭·태그 길이와 개수를 확인한다", async () => {
  const b = board();
  const status = async (d: Draft) => (await call(b, await postForm(d, keyOf(2)))).status;
  assert.equal(await status({ body: "가".repeat(BOARD_LIMITS.bodyChars + 1) }), 400);
  assert.equal(await status({ body: "   " }), 400);
  assert.equal(await status({ authorName: "가".repeat(21) }), 400);
  assert.equal(await status({ tags: "" }), 400);
  assert.equal(await status({ tags: "a,b,c,d,e,f" }), 400);
  assert.equal(await status({ tags: "a!b" }), 400);
  assert.equal(await status({ tags: "가".repeat(21) }), 400);
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_posts"), 0);
  const ok = await call(b, await postForm({ body: "'); DROP TABLE board_posts; --", tags: "a,b,c,d,e,a" }, keyOf(2)));
  assert.equal(ok.status, 201);
  assert.equal(ok.body.post.body, "'); DROP TABLE board_posts; --");
  assert.deepEqual(ok.body.post.tags, ["a", "b", "c", "d", "e"]);
});

test("이미지는 형식·개수·크기를 확인한다", async () => {
  const b = board();
  const key = keyOf(3);
  const notImage = await call(b, await postForm({ images: [{ bytes: new TextEncoder().encode("<svg/>"), name: "x.png" }] }, key));
  assert.equal(notImage.status, 400);
  assert.equal(notImage.body.error, "invalid_image");
  const five = Array.from({ length: 5 }, (_, i) => ({ bytes: png(8, 8), name: `${i}.png` }));
  assert.equal((await call(b, await postForm({ images: five }, key))).status, 400);
  const big = new Uint8Array(BOARD_LIMITS.imageBytes + 1);
  big.set(png(8, 8));
  assert.equal((await call(b, await postForm({ images: [{ bytes: big, name: "big.png" }] }, key))).status, 413);
  assert.equal(b.media.objects.size, 0);
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_posts"), 0);
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_attempts WHERE action = 'image_upload'"), 0);
  assert.equal((await call(b, await postForm({}, key))).status, 201);
});

test("하루 이미지 업로드 총량이 한도에 닿으면 429이고 글과 KV 쓰기는 없다", async () => {
  const b = board();
  const limit = BOARD_LIMITS.imageUploadsDaily;
  b.db.db
    .prepare("INSERT INTO board_attempts (ip_hash, action, day, n) VALUES (?, 'image_upload', ?, ?)")
    .run(`board-image:${new Date().toISOString().slice(0, 10)}`, new Date().toISOString().slice(0, 10), limit - 1);
  const over = await call(b, await postForm({ images: [{ bytes: png(8, 8), name: "a.png" }, { bytes: png(8, 8), name: "b.png" }] }, keyOf(6)));
  assert.equal(over.status, 429);
  assert.equal(over.body.error, "image_upload_daily_limit");
  assert.match(over.body.message, /오늘 이미지 업로드 한도/);
  assert.equal(b.media.objects.size, 0);
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_posts"), 0);
  assert.equal(Number(setting(b, "SELECT n FROM board_attempts WHERE action = 'image_upload'").n), limit - 1);

  const last = await call(b, await postForm({ images: [{ bytes: png(8, 8), name: "a.png" }] }, keyOf(6)));
  assert.equal(last.status, 201);
  assert.equal(Number(setting(b, "SELECT n FROM board_attempts WHERE action = 'image_upload'").n), limit);
  const full = await call(b, await postForm({ images: [{ bytes: png(8, 8), name: "a.png" }] }, keyOf(6)));
  assert.equal(full.status, 429);
  assert.equal((await call(b, await postForm({}, keyOf(6)))).status, 201);
});

test("올린 JPEG에서 위치 정보를 지우고 회전 값은 남긴다", async () => {
  const b = board();
  const created = await call(b, await postForm({ images: [{ bytes: jpeg(120, 80, 6, true), name: "photo.jpg" }] }, keyOf(4)));
  assert.equal(created.status, 201);
  const [stored] = [...b.media.objects.values()];
  assert.equal(stored.metadata.contentType, "image/jpeg");
  assert.equal(stored.metadata.size, stored.bytes.length);
  assert.equal(contains(stored.bytes, "GPS"), false);
  assert.equal(contains(stored.bytes, "IPTC"), false);
  assert.ok(contains(stored.bytes, "Exif"));
  assert.equal(created.body.post.images[0].size, stored.bytes.length);
});

test("설치마다 1분에 3개까지 쓰고 넘으면 429와 한도 이름을 준다", async () => {
  const b = board();
  const key = keyOf(5);
  for (let i = 0; i < POST_QUOTA.perMinute; i++) assert.equal((await call(b, await postForm({}, key))).status, 201);
  const over = await call(b, await postForm({}, key));
  assert.equal(over.status, 429);
  assert.equal(over.body.error, "minute_limit");
  assert.equal((await call(b, await postForm({}, keyOf(6), "198.51.100.2"))).status, 201);
});

test("동시에 보낸 글도 설치 한도를 넘겨 저장되지 않는다", async () => {
  const b = board();
  const key = keyOf(7);
  const requests = await Promise.all(Array.from({ length: 6 }, () => postForm({}, key)));
  const results = await Promise.all(requests.map((r) => call(b, r)));
  assert.equal(results.filter((r) => r.status === 201).length, POST_QUOTA.perMinute);
  assert.equal(results.filter((r) => r.status === 429).length, 6 - POST_QUOTA.perMinute);
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_posts"), POST_QUOTA.perMinute);
});

test("IP 하루 한도와 전체 하루 한도를 지킨다", async () => {
  const b = board();
  const now = Date.now() * 1000;
  const insert = b.db.db.prepare(
    "INSERT INTO board_posts (id, author_id, author_name, ip_hash, body, created_at) VALUES (?, ?, '씨앗', ?, '글', '2026-11-20T00:00:00Z')",
  );
  const first = await call(b, await postForm({}, keyOf(8), "203.0.113.9"));
  const ipHash = String((b.db.db.prepare("SELECT ip_hash FROM board_posts").get() as Row).ip_hash);
  for (let i = 1; i < POST_QUOTA.perIpDay; i++) insert.run(now - i, `seed-${i}`, ipHash);
  assert.equal(first.status, 201);
  const ipOver = await call(b, await postForm({}, keyOf(9), "203.0.113.9"));
  assert.equal(ipOver.body.error, "ip_daily_limit");
  for (let i = POST_QUOTA.perIpDay; i < POST_QUOTA.daily; i++) insert.run(now - i, `seed-${i}`, `other-${i}`);
  const dayOver = await call(b, await postForm({}, keyOf(10), "203.0.113.10"));
  assert.equal(dayOver.body.error, "daily_limit");
});

test("답글을 달면 상세에 오래된 순으로 나오고 목록의 답글 수가 는다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({}, keyOf(11)));
  const id = body.post.id;
  const first = await call(b, postJson(`/board/posts/${id}/replies`, { authorName: "가", body: "좋아요" }, keyOf(12)));
  assert.equal(first.status, 201);
  const second = await call(b, postJson(`/board/posts/${id}/replies`, { authorName: "나", body: "저도요" }, keyOf(13)));
  assert.equal(second.status, 201);
  const detail = await call(b, get(`/board/posts/${id}`));
  assert.deepEqual(detail.body.replies.map((r: { body: string }) => r.body), ["좋아요", "저도요"]);
  assert.equal(detail.body.post.replyCount, 2);
  assert.equal((await call(b, postJson(`/board/posts/${id}/replies`, { authorName: "가", body: "" }, keyOf(12)))).status, 400);
  assert.equal((await call(b, postJson("/board/posts/999/replies", { authorName: "가", body: "?" }, keyOf(12)))).status, 404);
  const notJson = new Request(`${BASE}/board/posts/${id}/replies`, {
    method: "POST",
    headers: { "Content-Type": "text/plain", "Content-Length": "2", "X-Board-Key": keyOf(12) },
    body: "hi",
  });
  assert.equal((await call(b, notJson)).status, 415);
});

test("좋아요는 설치마다 한 번만 세고 취소할 수 있다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({}, keyOf(14)));
  const id = body.post.id;
  const like = (key: string, liked: boolean) => call(b, postJson(`/board/posts/${id}/like`, { liked }, key));
  assert.deepEqual((await like(keyOf(15), true)).body, { liked: true, likeCount: 1 });
  assert.deepEqual((await like(keyOf(15), true)).body, { liked: true, likeCount: 1 });
  assert.deepEqual((await like(keyOf(16), true)).body, { liked: true, likeCount: 2 });
  const mine = await call(b, get("/board/posts", keyOf(15)));
  assert.equal(mine.body.posts[0].liked, true);
  assert.equal(mine.body.posts[0].likeCount, 2);
  assert.deepEqual((await like(keyOf(15), false)).body, { liked: false, likeCount: 1 });
  assert.equal((await call(b, postJson(`/board/posts/${id}/like`, { liked: "yes" }, keyOf(15)))).status, 400);
  assert.equal((await call(b, postJson("/board/posts/12345/like", { liked: true }, keyOf(15)))).status, 404);
});

test("서로 다른 IP 3곳이 신고하면 글과 이미지를 숨기고 같은 설치의 거듭 신고는 세지 않는다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({ images: [{ bytes: png(8, 8), name: "a.png" }] }, keyOf(17)));
  const { id, images } = body.post;
  const report = (n: number) => call(b, postJson(`/board/posts/${id}/report`, {}, keyOf(n), { "CF-Connecting-IP": ipOf(n) }));
  assert.deepEqual((await report(18)).body, { counted: true, hidden: false });
  assert.deepEqual((await report(18)).body, { counted: false, hidden: false });
  assert.deepEqual((await report(19)).body, { counted: true, hidden: false });
  assert.deepEqual((await report(20)).body, { counted: true, hidden: true });
  assert.equal((await call(b, get(`/board/posts/${id}`))).status, 404);
  assert.deepEqual((await call(b, get("/board/posts"))).body.posts, []);
  assert.equal((await call(b, get(`/${images[0].path}`))).status, 404);
  assert.equal((await report(21)).status, 404);
  assert.equal((await call(b, postJson(`/board/posts/${id}/replies`, { authorName: "가", body: "?" }, keyOf(21)))).status, 404);
});

test("답글 신고도 3건이면 숨긴다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({}, keyOf(22)));
  const reply = await call(b, postJson(`/board/posts/${body.post.id}/replies`, { authorName: "가", body: "광고" }, keyOf(23)));
  const rid = reply.body.reply.id;
  for (const n of [24, 25, 26]) await call(b, postJson(`/board/replies/${rid}/report`, {}, keyOf(n), { "CF-Connecting-IP": ipOf(n) }));
  const detail = await call(b, get(`/board/posts/${body.post.id}`));
  assert.deepEqual(detail.body.replies, []);
  assert.equal(detail.body.post.replyCount, 0);
});

test("관리자 API는 토큰이 맞아야 하고 숨김·되살림·삭제를 한다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({ images: [{ bytes: png(8, 8), name: "a.png" }] }, keyOf(27)));
  const id = body.post.id;
  await call(b, postJson(`/board/posts/${id}/replies`, { authorName: "가", body: "답" }, keyOf(28)));
  for (const n of [29, 30, 31]) await call(b, postJson(`/board/posts/${id}/report`, {}, keyOf(n), { "CF-Connecting-IP": ipOf(n) }));
  const admin = { Authorization: `Bearer ${ADMIN}` };

  assert.equal((await call(b, get("/admin/board/reported"))).status, 403);
  const wrong = new Request(`${BASE}/admin/board/posts/${id}/delete`, { method: "POST", headers: { Authorization: "Bearer wrong-token-0123456789" } });
  assert.equal((await call(b, wrong)).status, 403);

  const reported = await call(b, new Request(`${BASE}/admin/board/reported`, { headers: admin }));
  assert.equal(reported.status, 200);
  assert.equal(reported.body.posts[0].id, id);
  assert.equal(reported.body.posts[0].state, "reported");
  assert.equal(reported.body.posts[0].reports, 3);

  const show = await call(b, new Request(`${BASE}/admin/board/posts/${id}/show`, { method: "POST", headers: admin }));
  assert.deepEqual(show.body, { id, state: "kept" });
  assert.equal((await call(b, get(`/board/posts/${id}`))).status, 200);
  await call(b, postJson(`/board/posts/${id}/report`, {}, keyOf(32), { "CF-Connecting-IP": ipOf(32) }));
  assert.equal((await call(b, get(`/board/posts/${id}`))).status, 200);

  await call(b, new Request(`${BASE}/admin/board/posts/${id}/hide`, { method: "POST", headers: admin }));
  assert.equal((await call(b, get(`/board/posts/${id}`))).status, 404);

  const removed = await call(b, new Request(`${BASE}/admin/board/posts/${id}/delete`, { method: "POST", headers: admin }));
  assert.deepEqual(removed.body, { id, deleted: true, images: 1 });
  assert.equal(b.media.objects.size, 0);
  for (const table of ["board_posts", "board_post_tags", "board_replies", "board_images", "board_reports"]) {
    assert.equal(b.db.count(`SELECT COUNT(*) AS n FROM ${table}`), 0, table);
  }
  assert.equal((await call(b, new Request(`${BASE}/admin/board/posts/${id}/delete`, { method: "POST", headers: admin }))).status, 404);
});

test("태그 목록은 기본 태그와 많이 쓴 태그를 준다", async () => {
  const b = board();
  await call(b, await postForm({ tags: "기능제안,스킨" }, keyOf(33)));
  await call(b, await postForm({ tags: "스킨" }, keyOf(34)));
  const tags = await call(b, get("/board/tags"));
  assert.deepEqual(tags.body.defaults, ["스킨", "기능제안", "질문", "버그"]);
  assert.deepEqual(tags.body.popular, [
    { tag: "스킨", count: 2 },
    { tag: "기능제안", count: 1 },
  ]);
});

test("D1 바인딩이 없으면 503이고 없는 주소와 메서드는 404·405다", async () => {
  const b = board();
  const noDb = { ...b, env: { ...b.env, DB: undefined } };
  assert.equal((await call(noDb, get("/board/posts"))).body.error, "board_unavailable");
  assert.equal((await call(b, get("/board/nothing"))).status, 404);
  assert.equal((await call(b, get("/board/posts/abc"))).status, 404);
  assert.equal((await call(b, get("/board/images/../../index"))).status, 404);
  assert.equal((await call(b, postJson("/board/tags", {}))).status, 405);
});

function setting(b: Board, sql: string, ...args: (string | number)[]): Row {
  return b.db.db.prepare(sql).get(...args) as Row;
}

test("같은 IP는 설치 키를 바꿔도 같은 대상을 한 번만 신고하고 IP 3곳이 모여야 숨긴다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({}, keyOf(40)));
  const id = body.post.id;
  const report = (n: number, ip: string) => call(b, postJson(`/board/posts/${id}/report`, {}, keyOf(n), { "CF-Connecting-IP": ip }));
  assert.deepEqual((await report(41, "198.51.100.77")).body, { counted: true, hidden: false });
  assert.deepEqual((await report(42, "198.51.100.77")).body, { counted: false, hidden: false });
  assert.deepEqual((await report(43, "198.51.100.77")).body, { counted: false, hidden: false });
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_reports"), 1);
  assert.deepEqual((await report(44, "198.51.100.78")).body, { counted: true, hidden: false });
  assert.equal((await call(b, get(`/board/posts/${id}`))).status, 200);
  assert.deepEqual((await report(45, "198.51.100.79")).body, { counted: true, hidden: true });
  assert.equal((await call(b, get(`/board/posts/${id}`))).status, 404);
});

test("IP 하루 신고 한도를 넘으면 429이고 다른 IP는 영향이 없다", async () => {
  const b = board();
  const ids: number[] = [];
  for (let i = 0; i < 3; i++) ids.push((await call(b, await postForm({}, keyOf(50 + i), ipOf(50 + i)))).body.post.id);
  const first = await call(b, postJson(`/board/posts/${ids[0]}/report`, {}, keyOf(60), { "CF-Connecting-IP": "198.51.100.90" }));
  assert.equal(first.body.counted, true);
  const ipHash = String(setting(b, "SELECT ip_hash FROM board_reports").ip_hash);
  const insert = b.db.db.prepare("INSERT INTO board_reports (kind, target_id, reporter, ip_hash, created_at) VALUES ('post', ?, ?, ?, ?)");
  const stamp = new Date().toISOString().replace(/\.\d{3}Z$/, "Z");
  for (let i = 1; i < BOARD_LIMITS.reportsPerIpDay; i++) insert.run(900000 + i, `seed-${i}`, ipHash, stamp);
  const over = await call(b, postJson(`/board/posts/${ids[1]}/report`, {}, keyOf(61), { "CF-Connecting-IP": "198.51.100.90" }));
  assert.equal(over.status, 429);
  assert.equal(over.body.error, "report_daily_limit");
  const other = await call(b, postJson(`/board/posts/${ids[1]}/report`, {}, keyOf(61), { "CF-Connecting-IP": "198.51.100.91" }));
  assert.equal(other.body.counted, true);
});

test("좋아요 수는 posts.like_count에 두고 좋아요와 취소 때 함께 바꾼다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({}, keyOf(70)));
  const id = body.post.id;
  const stored = () => Number(setting(b, "SELECT like_count AS n FROM board_posts WHERE id = ?", id).n);
  const like = (n: number, liked: boolean) => call(b, postJson(`/board/posts/${id}/like`, { liked }, keyOf(n)));
  await like(71, true);
  await like(71, true);
  await like(72, true);
  assert.equal(stored(), 2);
  assert.equal(stored(), b.db.count("SELECT COUNT(*) AS n FROM board_likes"));
  await like(71, false);
  await like(71, false);
  await like(73, false);
  assert.equal(stored(), 1);
  assert.deepEqual((await like(72, false)).body, { liked: false, likeCount: 0 });
  assert.equal(stored(), 0);
  seedPost(b, 555, ["버그"], "hidden");
  assert.equal((await call(b, postJson("/board/posts/555/like", { liked: true }, keyOf(71)))).status, 404);
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_likes"), 0);
  assert.equal(Number(setting(b, "SELECT like_count AS n FROM board_posts WHERE id = 555").n), 0);
});

test("목록의 좋아요 수와 답글 수는 posts의 열을 그대로 읽는다", async () => {
  const b = board();
  seedPost(b, 1000, ["버그"]);
  b.db.db.prepare("UPDATE board_posts SET like_count = 7, reply_count = 3 WHERE id = 1000").run();
  const list = await call(b, get("/board/posts"));
  assert.equal(list.body.posts[0].likeCount, 7);
  assert.equal(list.body.posts[0].replyCount, 3);
});

test("IP 하루 좋아요 한도는 켰다 끄는 반복도 세고 넘으면 429이다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({}, keyOf(75)));
  const id = body.post.id;
  const like = (n: number, liked: boolean, ip: string) => call(b, postJson(`/board/posts/${id}/like`, { liked }, keyOf(n), { "CF-Connecting-IP": ip }));
  assert.equal((await like(76, true, "198.51.100.60")).status, 200);
  assert.equal((await like(76, false, "198.51.100.60")).status, 200);
  assert.equal(Number(setting(b, "SELECT n FROM board_attempts WHERE action = 'like'").n), 2);
  b.db.db.prepare("UPDATE board_attempts SET n = ? WHERE action = 'like'").run(BOARD_LIMITS.likesPerIpDay);
  const over = await like(76, true, "198.51.100.60");
  assert.equal(over.status, 429);
  assert.equal(over.body.error, "ip_daily_limit");
  assert.equal(Number(setting(b, "SELECT n FROM board_attempts WHERE action = 'like'").n), BOARD_LIMITS.likesPerIpDay);
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_likes"), 0);
  assert.equal((await like(77, true, "198.51.100.61")).status, 200);
});

test("답글 수는 posts.reply_count에 두고 달기, 숨김, 되살림, 삭제에 맞춰 바뀐다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({}, keyOf(80)));
  const id = body.post.id;
  const count = () => Number(setting(b, "SELECT reply_count AS n FROM board_posts WHERE id = ?", id).n);
  const admin = { Authorization: `Bearer ${ADMIN}` };
  const moderate = (rid: number, action: string) =>
    call(b, new Request(`${BASE}/admin/board/replies/${rid}/${action}`, { method: "POST", headers: admin }));
  const rids: number[] = [];
  for (let i = 0; i < 3; i++) {
    const r = await call(b, postJson(`/board/posts/${id}/replies`, { authorName: "가", body: `답 ${i}` }, keyOf(81 + i), { "CF-Connecting-IP": ipOf(81 + i) }));
    rids.push(r.body.reply.id);
  }
  assert.equal(count(), 3);
  assert.equal((await call(b, postJson(`/board/posts/${id}/replies`, { authorName: "가", body: "" }, keyOf(81)))).status, 400);
  assert.equal(count(), 3);

  for (const n of [84, 85, 86]) await call(b, postJson(`/board/replies/${rids[0]}/report`, {}, keyOf(n), { "CF-Connecting-IP": ipOf(n) }));
  assert.equal(count(), 2);
  await moderate(rids[1], "hide");
  assert.equal(count(), 1);
  await moderate(rids[1], "hide");
  assert.equal(count(), 1);
  await moderate(rids[1], "show");
  assert.equal(count(), 2);
  await moderate(rids[1], "delete");
  assert.equal(count(), 1);
  await moderate(rids[0], "delete");
  assert.equal(count(), 1);
  await moderate(rids[2], "delete");
  assert.equal(count(), 0);
  const detail = await call(b, get(`/board/posts/${id}`));
  assert.equal(detail.body.post.replyCount, 0);
});

test("답글 id가 이미 있으면 500 대신 503 busy를 주고 글의 답글 수는 그대로다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({}, keyOf(90)));
  const id = body.post.id;
  const taken = newId(Date.now()) + 1;
  b.db.db
    .prepare("INSERT INTO board_replies (id, post_id, author_id, author_name, ip_hash, body, created_at) VALUES (?, ?, 'x', '씨앗', 'seed', '답', '2026-11-20T00:00:00Z')")
    .run(taken, id);
  b.db.db.prepare("UPDATE board_posts SET reply_count = 1 WHERE id = ?").run(id);
  const clock = mock.method(Date, "now", () => 1_000_000);
  const quiet = mock.method(console, "error", () => {});
  try {
    const clash = await call(b, postJson(`/board/posts/${id}/replies`, { authorName: "가", body: "충돌" }, keyOf(91)));
    assert.equal(clash.status, 503);
    assert.equal(clash.body.error, "busy");
  } finally {
    clock.mock.restore();
    quiet.mock.restore();
  }
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_replies"), 1);
  assert.equal(Number(setting(b, "SELECT reply_count AS n FROM board_posts WHERE id = ?", id).n), 1);
  assert.equal((await call(b, postJson(`/board/posts/${id}/replies`, { authorName: "가", body: "다시" }, keyOf(91)))).status, 201);
});

test("글 삭제 때 KV 삭제가 실패해도 200을 주고 D1 행은 지운다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({ images: [{ bytes: png(8, 8), name: "a.png" }] }, keyOf(95)));
  const id = body.post.id;
  b.media.delete = async () => {
    throw new Error("kv down");
  };
  const quiet = mock.method(console, "error", () => {});
  try {
    const removed = await call(b, new Request(`${BASE}/admin/board/posts/${id}/delete`, { method: "POST", headers: { Authorization: `Bearer ${ADMIN}` } }));
    assert.deepEqual(removed.body, { id, deleted: true, images: 1 });
    assert.equal(quiet.mock.callCount(), 1);
  } finally {
    quiet.mock.restore();
  }
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_posts"), 0);
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_images"), 0);
});

test("태그 목록과 새 글 수는 공개 캐시 헤더를 주고 목록과 쓰기는 캐시하지 않는다", async () => {
  const b = board();
  assert.equal((await call(b, get("/board/tags"))).response.headers.get("Cache-Control"), "public, max-age=60");
  assert.equal((await call(b, get("/board/posts/count"))).response.headers.get("Cache-Control"), "public, max-age=15");
  assert.equal((await call(b, get("/board/posts", keyOf(100)))).response.headers.get("Cache-Control"), "no-store");
  assert.equal((await call(b, get("/board/posts"))).response.headers.get("Cache-Control"), "no-store");
  assert.equal((await call(b, await postForm({}, keyOf(100)))).response.headers.get("Cache-Control"), "no-store");
  assert.equal((await call(b, get("/board/posts/abc"))).response.headers.get("Cache-Control"), "no-store");
});

test("검증에 실패한 글·답글 요청도 IP 시도 횟수에 올리고 한도를 넘으면 429이다", async () => {
  const b = board();
  const key = keyOf(110);
  const ip = "198.51.100.110";
  assert.equal((await call(b, await postForm({ body: "" }, key, ip))).status, 400);
  assert.equal((await call(b, await postForm({ tags: "" }, key, ip))).status, 400);
  assert.equal(Number(setting(b, "SELECT n FROM board_attempts WHERE action = 'post'").n), 2);
  b.db.db.prepare("UPDATE board_attempts SET n = ? WHERE action = 'post'").run(POST_QUOTA.attemptsPerIpDay);
  const over = await call(b, await postForm({ body: "" }, key, ip));
  assert.equal(over.status, 429);
  assert.equal(over.body.error, "ip_attempt_limit");
  assert.equal((await call(b, await postForm({}, keyOf(111), ip))).status, 429);
  assert.equal((await call(b, await postForm({}, keyOf(112), "198.51.100.111"))).status, 201);

  const post = (await call(b, await postForm({}, keyOf(113), "198.51.100.112"))).body.post.id;
  const reply = (body: string, address: string) => call(b, postJson(`/board/posts/${post}/replies`, { authorName: "가", body }, keyOf(114), { "CF-Connecting-IP": address }));
  assert.equal((await reply("", "198.51.100.113")).status, 400);
  assert.equal(Number(setting(b, "SELECT n FROM board_attempts WHERE action = 'reply'").n), 1);
  b.db.db.prepare("UPDATE board_attempts SET n = ? WHERE action = 'reply'").run(REPLY_QUOTA.attemptsPerIpDay);
  const replyOver = await reply("", "198.51.100.113");
  assert.equal(replyOver.status, 429);
  assert.equal(replyOver.body.error, "ip_attempt_limit");
  assert.equal((await reply("안녕", "198.51.100.114")).status, 201);
});

test("IPv6는 /64 단위로 묶어 같은 대역이 시도 횟수와 IP 한도를 나눠 쓴다", async () => {
  assert.equal(ipNetwork("203.0.113.5"), "203.0.113.5");
  assert.equal(ipNetwork("::ffff:203.0.113.5"), "203.0.113.5");
  assert.equal(ipNetwork("2001:db8:0:0:1:2:3:4"), "2001:db8:0:0::/64");
  assert.equal(ipNetwork("2001:DB8::1"), "2001:db8:0:0::/64");
  assert.equal(ipNetwork("2001:db8:0:0:ffff::2"), "2001:db8:0:0::/64");
  assert.equal(ipNetwork("2001:db8:0:1::1"), "2001:db8:0:1::/64");
  assert.equal(ipNetwork("2001:db8::1%en0"), "2001:db8:0:0::/64");
  assert.equal(ipNetwork("::1"), "0:0:0:0::/64");
  assert.equal(ipNetwork("unknown"), "unknown");
  assert.equal(ipNetwork("1:2:3"), "1:2:3");
  assert.equal(ipNetwork("1::2::3"), "1::2::3");

  const b = board();
  assert.equal((await call(b, await postForm({ body: "" }, keyOf(120), "2001:db8:aa:bb:1::1"))).status, 400);
  b.db.db.prepare("UPDATE board_attempts SET n = ? WHERE action = 'post'").run(POST_QUOTA.attemptsPerIpDay);
  const sameNet = await call(b, await postForm({}, keyOf(121), "2001:db8:aa:bb:ffff:ffff:ffff:ffff"));
  assert.equal(sameNet.body.error, "ip_attempt_limit");
  const otherNet = await call(b, await postForm({}, keyOf(122), "2001:db8:aa:bc::1"));
  assert.equal(otherNet.status, 201);
});

test("어제까지의 IP 시도 횟수 행만 정리한다", async () => {
  const b = board();
  const insert = b.db.db.prepare("INSERT INTO board_attempts (ip_hash, action, day, n) VALUES (?, 'post', ?, 5)");
  insert.run("old", "2020-01-01");
  insert.run("today", new Date().toISOString().slice(0, 10));
  await purgeBoardAttempts(b.env);
  assert.deepEqual(
    (b.db.db.prepare("SELECT ip_hash FROM board_attempts").all() as Row[]).map((r) => r.ip_hash),
    ["today"],
  );
  await purgeBoardAttempts({ ...b.env, DB: undefined });
});

function adminJson(path: string, body: unknown, authorization?: string, extra: Record<string, string> = {}): Request {
  return postJson(path, body, undefined, { ...(authorization ? { Authorization: authorization } : {}), ...extra });
}

test("관리자는 글을 반영됨으로 표시하고 되돌리며 목록·상세·내 글에 status가 실린다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({}, keyOf(60)));
  const id = body.post.id;
  assert.equal(body.post.status, null);
  const set = await call(b, adminJson(`/admin/board/posts/${id}/status`, { status: "done" }, `Bearer ${ADMIN}`));
  assert.equal(set.status, 200);
  assert.deepEqual(set.body, { id, status: "done" });
  assert.equal((await call(b, get("/board/posts"))).body.posts[0].status, "done");
  assert.equal((await call(b, get(`/board/posts/${id}`))).body.post.status, "done");
  assert.equal(setting(b, "SELECT status FROM board_posts WHERE id = ?", id).status, "done");

  const cleared = await call(b, adminJson(`/admin/board/posts/${id}/status`, { status: null }, `Bearer ${ADMIN}`));
  assert.deepEqual(cleared.body, { id, status: null });
  assert.equal((await call(b, get(`/board/posts/${id}`))).body.post.status, null);

  for (const bad of [{ status: "planned" }, { status: "" }, { status: true }, {}]) {
    assert.equal((await call(b, adminJson(`/admin/board/posts/${id}/status`, bad, `Bearer ${ADMIN}`))).status, 400, JSON.stringify(bad));
  }
  assert.equal((await call(b, adminJson("/admin/board/posts/12345/status", { status: "done" }, `Bearer ${ADMIN}`))).status, 404);
  assert.equal((await call(b, get(`/admin/board/posts/${id}/status`))).status, 405);
  assert.throws(() => b.db.db.prepare("UPDATE board_posts SET status = 'planned' WHERE id = ?").run(id), /CHECK/);
});

test("관리자 답글은 운영자 이름과 official로 저장되고 답글 수를 올리며 신고로 숨겨지지 않는다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({}, keyOf(61)));
  const id = body.post.id;
  const plain = await call(b, postJson(`/board/posts/${id}/replies`, { authorName: "가", body: "저도요" }, keyOf(62)));
  assert.equal(plain.body.reply.official, false);
  const official = await call(b, adminJson(`/admin/board/posts/${id}/replies`, { body: "2.5.0에 반영했습니다" }, `Bearer ${ADMIN}`));
  assert.equal(official.status, 201);
  assert.equal(official.body.reply.official, true);
  assert.equal(official.body.reply.author.name, "운영자");
  assert.equal(official.body.reply.body, "2.5.0에 반영했습니다");

  const detail = await call(b, get(`/board/posts/${id}`));
  assert.deepEqual(
    detail.body.replies.map((r: { author: { name: string }; official: boolean }) => [r.author.name, r.official]),
    [["가", false], ["운영자", true]],
  );
  assert.equal(detail.body.post.replyCount, 2);
  const row = setting(b, "SELECT official, state, author_id FROM board_replies WHERE id = ?", official.body.reply.id);
  assert.deepEqual({ ...row }, { official: 1, state: "kept", author_id: "admin" });

  const rid = official.body.reply.id;
  for (const n of [63, 64, 65]) await call(b, postJson(`/board/replies/${rid}/report`, {}, keyOf(n), { "CF-Connecting-IP": ipOf(n) }));
  assert.equal((await call(b, get(`/board/posts/${id}`))).body.replies.length, 2);

  for (const bad of [{ body: "" }, { body: "가".repeat(BOARD_LIMITS.replyChars + 1) }, { body: 3 }]) {
    assert.equal((await call(b, adminJson(`/admin/board/posts/${id}/replies`, bad, `Bearer ${ADMIN}`))).status, 400);
  }
  assert.equal((await call(b, adminJson("/admin/board/posts/12345/replies", { body: "?" }, `Bearer ${ADMIN}`))).status, 404);
  seedPost(b, 7000, ["버그"], "hidden");
  assert.equal((await call(b, adminJson("/admin/board/posts/7000/replies", { body: "?" }, `Bearer ${ADMIN}`))).status, 404);
});

test("토큰이 없거나 틀리거나 설치 키만 있으면 상태와 운영자 답글을 바꾸지 못한다", async () => {
  const b = board();
  const { body } = await call(b, await postForm({}, keyOf(66)));
  const id = body.post.id;
  const attempts: [string, Record<string, string>][] = [
    ["토큰 없음", {}],
    ["틀린 토큰", { Authorization: "Bearer wrong-token-0123456789" }],
    ["Bearer 없이 토큰 원문", { Authorization: ADMIN }],
    ["설치 키만", { "X-Board-Key": keyOf(66) }],
    ["설치 키를 Bearer로", { Authorization: `Bearer ${keyOf(66)}` }],
  ];
  for (const [label, headers] of attempts) {
    const status = await call(b, adminJson(`/admin/board/posts/${id}/status`, { status: "done" }, undefined, headers));
    assert.equal(status.status, 403, `status ${label}`);
    assert.equal(status.body.error, "forbidden", `status ${label}`);
    const reply = await call(b, adminJson(`/admin/board/posts/${id}/replies`, { body: "운영자인 척" }, undefined, headers));
    assert.equal(reply.status, 403, `reply ${label}`);
  }
  const noAdmin = { ...b, env: { ...b.env, ADMIN_TOKEN: "" } };
  assert.equal((await call(noAdmin, adminJson(`/admin/board/posts/${id}/status`, { status: "done" }, "Bearer "))).status, 403);
  assert.equal(setting(b, "SELECT status FROM board_posts WHERE id = ?", id).status, null);
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_replies"), 0);
});

test("일반 답글에 official을 넣어도 0으로 저장하고 일반 사용자는 status를 바꿀 경로가 없다", async () => {
  const b = board();
  const created = await call(b, await postForm({ body: "상태를 넣어 본 글" }, keyOf(67)));
  const id = created.body.post.id;
  for (const official of [true, 1, "1"]) {
    const reply = await call(b, postJson(`/board/posts/${id}/replies`, { authorName: "별이", body: "흉내", official }, keyOf(68)));
    assert.equal(reply.status, 201);
    assert.equal(reply.body.reply.official, false);
  }
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_replies WHERE official != 0"), 0);
  assert.deepEqual(
    (await call(b, get(`/board/posts/${id}`))).body.replies.map((r: { official: boolean }) => r.official),
    [false, false, false],
  );

  const form = new FormData();
  form.set("authorName", "일주");
  form.set("body", "status 필드를 붙인 글");
  form.set("tags", "기능제안");
  form.set("status", "done");
  const encoded = new Request(BASE, { method: "POST", body: form });
  const bytes = new Uint8Array(await encoded.arrayBuffer());
  const withStatus = await call(
    b,
    new Request(`${BASE}/board/posts`, {
      method: "POST",
      headers: { "Content-Type": encoded.headers.get("Content-Type") ?? "", "Content-Length": String(bytes.length), "X-Board-Key": keyOf(69) },
      body: bytes,
    }),
  );
  assert.equal(withStatus.status, 201);
  assert.equal(withStatus.body.post.status, null);

  assert.equal((await call(b, postJson(`/board/posts/${id}/status`, { status: "done" }, keyOf(67)))).status, 404);
  assert.equal((await call(b, postJson(`/board/replies/${id}/status`, { status: "done" }, keyOf(67)))).status, 404);
  assert.equal((await call(b, postJson(`/board/posts/${id}/like`, { liked: true, status: "done" }, keyOf(67)))).status, 200);
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_posts WHERE status IS NOT NULL"), 0);
});

test("태그 별칭 의견은 기능제안으로 저장·검색하고 기본 태그는 스킨부터다", async () => {
  const b = board();
  const created = await call(b, await postForm({ tags: "#의견, 기능제안 스킨" }, keyOf(70)));
  assert.equal(created.status, 201);
  assert.deepEqual(created.body.post.tags, ["기능제안", "스킨"]);
  const filtered = await call(b, get("/board/posts?tags=" + encodeURIComponent("의견")));
  assert.deepEqual(filtered.body.posts.map((p: { id: number }) => p.id), [created.body.post.id]);
  assert.equal(b.db.count("SELECT COUNT(*) AS n FROM board_post_tags WHERE tag = '의견'"), 0);
  const tags = await call(b, get("/board/tags"));
  assert.deepEqual(tags.body.defaults, ["스킨", "기능제안", "질문", "버그"]);
  const plain = await call(b, await postForm({ tags: "constructor,의견들" }, keyOf(71)));
  assert.deepEqual(plain.body.post.tags, ["constructor", "의견들"]);
});

test("tools/board.sh status·reply는 관리자 주소로 JSON 본문을 보내고 토큰은 명령줄에 넣지 않는다", () => {
  const script = new URL("../../../tools/board.sh", import.meta.url).pathname;
  const dir = mkdtempSync(join(tmpdir(), "board-sh-"));
  try {
    const argsFile = join(dir, "curl-args");
    const stdinFile = join(dir, "curl-stdin");
    writeFileSync(
      join(dir, "curl"),
      `#!/bin/sh\nprintf '%s\\n' "$@" > "${argsFile}"\ncat > "${stdinFile}"\nprintf '{"ok":true}'\n`,
    );
    chmodSync(join(dir, "curl"), 0o755);
    const token = "dummy-token-for-test-0123456789";
    const run = (...args: string[]) =>
      spawnSync("/bin/bash", [script, ...args], {
        env: { PATH: `${dir}:/usr/bin:/bin`, HOME: dir, SESSIONPET_ADMIN_URL: "https://board.example.test/", ADMIN_TOKEN: token },
        encoding: "utf8",
      });
    const sent = () => {
      const args = readFileSync(argsFile, "utf8").split("\n");
      return { args, url: args.find((a) => a.startsWith("https://")), data: args[args.indexOf("--data-binary") + 1] };
    };

    assert.equal(run("status", "123", "done").status, 0);
    let call1 = sent();
    assert.equal(call1.url, "https://board.example.test/admin/board/posts/123/status");
    assert.deepEqual(JSON.parse(call1.data), { status: "done" });
    assert.ok(call1.args.includes("Content-Type: application/json"));
    assert.ok(!call1.args.some((a) => a.includes(token)));
    assert.match(readFileSync(stdinFile, "utf8"), /^Authorization: Bearer /);

    assert.equal(run("status", "123", "clear").status, 0);
    assert.deepEqual(JSON.parse(sent().data), { status: null });

    const text = `반영했습니다 "2.5.0" \\ 줄바꿈\n끝`;
    assert.equal(run("reply", "456", text).status, 0);
    call1 = sent();
    assert.equal(call1.url, "https://board.example.test/admin/board/posts/456/replies");
    assert.deepEqual(JSON.parse(call1.data), { body: text });

    for (const bad of [["status", "123", "planned"], ["status", "abc", "done"], ["reply", "456", ""], ["reply", "x", "본문"], ["status", "123"]]) {
      rmSync(argsFile, { force: true });
      const refused = run(...bad);
      assert.equal(refused.status, 2, bad.join(" "));
      assert.equal(existsSync(argsFile), false, bad.join(" "));
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("tools/board.sh는 https가 아닌 주소로는 토큰을 보내지 않고 끝난다", () => {
  const script = new URL("../../../tools/board.sh", import.meta.url).pathname;
  const dir = mkdtempSync(join(tmpdir(), "board-sh-"));
  try {
    const marker = join(dir, "curl-called");
    writeFileSync(join(dir, "curl"), `#!/bin/sh\ntouch "${marker}"\nexit 0\n`);
    chmodSync(join(dir, "curl"), 0o755);
    const run = (url: string) =>
      spawnSync("/bin/bash", [script, "reported"], {
        env: { PATH: `${dir}:/usr/bin:/bin`, HOME: dir, SESSIONPET_ADMIN_URL: url, ADMIN_TOKEN: "dummy-token-for-test-0123456789" },
        encoding: "utf8",
      });
    for (const url of ["http://board.example.test/", "ftp://board.example.test/", "board.example.test", " https://board.example.test/"]) {
      const refused = run(url);
      assert.equal(refused.status, 2, url);
      assert.match(refused.stderr, /https:\/\//);
      assert.equal(existsSync(marker), false, url);
    }
    run("https://board.example.test/");
    assert.equal(existsSync(marker), true);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
