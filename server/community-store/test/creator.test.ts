import assert from "node:assert/strict";
import { test } from "node:test";
import { callerOf } from "../src/board.ts";
import type { Env } from "../src/common.ts";
import { CREATOR_LIMITS, dropSkin, hideSkin, recentSince, recordSkin, routeCreator, type SkinLookup } from "../src/creator.ts";
import { HttpError, errorResponse } from "../src/http.ts";
import worker from "../src/index.ts";
import { OFFICIAL_INDEX_URL, useOfficialDeps } from "../src/officialSkins.ts";
import { SqliteD1 } from "./d1.ts";

useOfficialDeps({ fetcher: async () => { throw new Error("시험 중에는 GitHub를 부르지 않는다") }, cache: null });

const BASE = "https://store.test";
const ADMIN = "creator-test-admin-token-0123456789";
const MIGRATIONS = ["0001_downloads.sql", "0003_board.sql", "0004_creator.sql", "0005_share.sql", "0006_featured.sql"];

interface Meta {
  hidden: boolean;
  createdAt: string;
}

interface Store {
  env: Env;
  db: SqliteD1;
  metas: Map<string, Meta>;
  official: Set<string>;
  lookup: SkinLookup;
}

function store(): Store {
  const db = new SqliteD1(MIGRATIONS);
  const metas = new Map<string, Meta>();
  const official = new Set<string>();
  const kv = {
    async get(key: string, type?: string): Promise<unknown> {
      assert.equal(type, "json");
      if (key === "stats:latest") {
        return { generatedAt: "2026-11-20T03:17:00Z", official: Object.fromEntries([...official].map((id) => [id, { total: 1, week: 1 }])), community: {} };
      }
      const m = metas.get(key.replace(/^meta:/, ""));
      return m ? { ...m, entry: {}, reports: 0, reporters: [], previewSize: 0, deleteTokenHash: "" } : null;
    },
  };
  const env = { STORE: kv as unknown as KVNamespace, DB: db as unknown as D1Database, ADMIN_TOKEN: ADMIN, MIN_APP_VERSION: "2.2.0" } as Env;
  const lookup: SkinLookup = async (id) => metas.get(id) ?? (official.has(id) ? { hidden: false, createdAt: "2026-11-20T09:00:00Z" } : null);
  return { env, db, metas, official, lookup };
}

function skinId(n: number): string {
  return `skin${String(n).padStart(6, "0")}`;
}

function keyOf(n: number): string {
  return `k${String(n).padStart(42, "0")}`;
}

function seed(s: Store, n: number, hidden = false): string {
  const id = skinId(n);
  s.metas.set(id, { hidden, createdAt: `2026-11-${String(10 + n).padStart(2, "0")}T00:00:00Z` });
  return id;
}

function request(method: string, path: string, key?: string, ip = "198.51.100.1"): Request {
  const headers: Record<string, string> = { "CF-Connecting-IP": ip };
  if (key) headers["X-Board-Key"] = key;
  return new Request(BASE + path, { method, headers });
}

async function call(s: Store, req: Request): Promise<{ status: number; body: any; response: Response }> {
  let response: Response;
  try {
    response = await routeCreator(req, s.env, new URL(req.url).pathname, s.lookup);
  } catch (e) {
    if (!(e instanceof HttpError)) throw e;
    response = errorResponse(e);
  }
  return { status: response.status, body: await response.json(), response };
}

async function authorOf(key: string): Promise<string> {
  const id = await callerOf(request("GET", "/", key));
  assert.ok(id);
  return id;
}

test("하트를 누르면 1이 되고 같은 설치가 다시 눌러도 그대로이며 취소하면 0이다", async () => {
  const s = store();
  const id = seed(s, 1);
  const first = await call(s, request("POST", `/skins/${id}/like`, keyOf(1)));
  assert.equal(first.status, 200);
  assert.deepEqual(first.body, { id, liked: true, likeCount: 1 });
  const again = await call(s, request("POST", `/skins/${id}/like`, keyOf(1)));
  assert.deepEqual(again.body, { id, liked: true, likeCount: 1 });
  const other = await call(s, request("POST", `/skins/${id}/like`, keyOf(2)));
  assert.deepEqual(other.body, { id, liked: true, likeCount: 2 });
  const undo = await call(s, request("DELETE", `/skins/${id}/like`, keyOf(1)));
  assert.deepEqual(undo.body, { id, liked: false, likeCount: 1 });
  const undoAgain = await call(s, request("DELETE", `/skins/${id}/like`, keyOf(1)));
  assert.deepEqual(undoAgain.body, { id, liked: false, likeCount: 1 });
  assert.equal(s.db.rows("SELECT * FROM skin_likes").length, 1);
  assert.equal(s.db.rows("SELECT created_at FROM skins WHERE id = ?", id)[0].created_at, "2026-11-11T00:00:00Z");
});

test("설치 키가 없으면 401, 형식이 틀리면 400, 없는 스킨·숨긴 스킨·틀린 id는 404, 다른 메서드는 405다", async () => {
  const s = store();
  const id = seed(s, 1);
  const hidden = seed(s, 2, true);
  assert.equal((await call(s, request("POST", `/skins/${id}/like`))).body.error, "board_key_required");
  assert.equal((await call(s, request("POST", `/skins/${id}/like`, "short"))).body.error, "invalid_board_key");
  assert.equal((await call(s, request("POST", `/skins/${skinId(9)}/like`, keyOf(1)))).status, 404);
  assert.equal((await call(s, request("POST", `/skins/${hidden}/like`, keyOf(1)))).status, 404);
  assert.equal((await call(s, request("POST", "/skins/ABCDEFGHIJ/like", keyOf(1)))).status, 404);
  assert.equal((await call(s, request("GET", `/skins/${id}/like`, keyOf(1)))).status, 405);
  assert.equal((await call(s, request("POST", "/skins/likes", keyOf(1)))).status, 405);
  assert.equal(s.db.rows("SELECT * FROM skin_likes").length, 0);
});

test("D1 바인딩이 없으면 503이다", async () => {
  const s = store();
  s.env.DB = undefined;
  const r = await call(s, request("GET", "/skins/likes"));
  assert.equal(r.status, 503);
  assert.equal(r.body.error, "likes_unavailable");
});

test("자기 스킨 하트는 저장하고 표시 수에는 넣지만 제작자 합계에서는 뺀다", async () => {
  const s = store();
  const id = seed(s, 1);
  const owner = keyOf(1);
  await recordSkin(s.env, id, await authorOf(owner), "2026-11-11T00:00:00Z");
  const own = await call(s, request("POST", `/skins/${id}/like`, owner));
  assert.deepEqual(own.body, { id, liked: true, likeCount: 1 });
  await call(s, request("POST", `/skins/${id}/like`, keyOf(2)));
  assert.deepEqual(
    s.db.rows("SELECT own FROM skin_likes WHERE skin_id = ? ORDER BY own DESC", id).map((r) => r.own),
    [1, 0],
  );
  s.db.db.prepare("INSERT INTO downloads (id, day, n) VALUES (?, ?, ?)").run(id, "2026-11-19", 4);
  s.db.db.prepare("INSERT INTO downloads (id, day, n) VALUES (?, ?, ?)").run(id, "2026-11-20", 3);
  const creator = await call(s, request("GET", "/me/creator", owner));
  assert.equal(creator.status, 200);
  assert.deepEqual(creator.body, { skins: [{ id, likes: 1, downloads: 7, installs: 0, newLikes: 1, newInstalls: 0 }], likes: 1, downloads: 7, installs: 0, newLikes: 1, newInstalls: 0, recentSince: recentSince(new Date()) });
  const stranger = await call(s, request("GET", "/me/creator", keyOf(3)));
  assert.deepEqual(stranger.body, { skins: [], likes: 0, downloads: 0, installs: 0, newLikes: 0, newInstalls: 0, recentSince: recentSince(new Date()) });
  assert.equal((await call(s, request("GET", "/me/creator"))).status, 401);
});

test("작성자 없이 올린 예전 스킨은 author_id가 null로 남고 하트는 모두 남의 하트로 센다", async () => {
  const s = store();
  const id = seed(s, 1);
  await recordSkin(s.env, id, null, "2026-11-11T00:00:00Z");
  await call(s, request("POST", `/skins/${id}/like`, keyOf(1)));
  assert.deepEqual({ ...s.db.rows("SELECT author_id, like_count FROM skins")[0] }, { author_id: null, like_count: 1 });
  assert.equal(s.db.rows("SELECT own FROM skin_likes")[0].own, 0);
});

test("하트 수 목록은 하트가 있는 공개 스킨만 담고 60초 캐시한다", async () => {
  const s = store();
  const a = seed(s, 1);
  const b = seed(s, 2);
  seed(s, 3);
  await call(s, request("POST", `/skins/${a}/like`, keyOf(1)));
  await call(s, request("POST", `/skins/${a}/like`, keyOf(2)));
  await call(s, request("POST", `/skins/${b}/like`, keyOf(1)));
  const r = await call(s, request("GET", "/skins/likes"));
  assert.equal(r.status, 200);
  assert.deepEqual(r.body.likes, { [a]: 2, [b]: 1 });
  assert.equal(r.response.headers.get("Cache-Control"), CREATOR_LIMITS.likesCache);
  await hideSkin(s.env, b);
  assert.deepEqual((await call(s, request("GET", "/skins/likes"))).body.likes, { [a]: 2 });
  await dropSkin(s.env, a);
  assert.deepEqual((await call(s, request("GET", "/skins/likes"))).body.likes, {});
  assert.equal(s.db.rows("SELECT * FROM skin_likes WHERE skin_id = ?", a).length, 0);
});

test("내 하트 목록은 최근에 누른 것부터 쪽으로 나누고 숨긴 스킨은 뺀다", async () => {
  const s = store();
  const key = keyOf(1);
  const ids = [1, 2, 3, 4].map((n) => seed(s, n));
  for (const id of ids) await call(s, request("POST", `/skins/${id}/like`, key));
  await call(s, request("POST", `/skins/${ids[0]}/like`, keyOf(2)));
  const author = await authorOf(key);
  const times = ["2026-11-20T01:00:00Z", "2026-11-20T03:00:00Z", "2026-11-20T02:00:00Z", "2026-11-20T02:00:00Z"];
  ids.forEach((id, i) => s.db.db.prepare("UPDATE skin_likes SET created_at = ? WHERE skin_id = ? AND author_id = ?").run(times[i], id, author));
  await hideSkin(s.env, ids[0]);

  const first = await call(s, request("GET", "/me/likes?limit=2", key));
  assert.equal(first.status, 200);
  assert.deepEqual(first.body.likes, [
    { id: ids[1], likedAt: times[1] },
    { id: ids[3], likedAt: times[3] },
  ]);
  assert.equal(first.body.next, `${times[3]}_${ids[3]}`);
  const second = await call(s, request("GET", `/me/likes?limit=2&before=${encodeURIComponent(first.body.next)}`, key));
  assert.deepEqual(second.body, { likes: [{ id: ids[2], likedAt: times[2] }], next: null });
  const other = await call(s, request("GET", "/me/likes", keyOf(2)));
  assert.deepEqual(other.body, { likes: [], next: null });
  assert.equal((await call(s, request("GET", "/me/likes"))).status, 401);
  assert.equal((await call(s, request("GET", "/me/likes?limit=0", key))).status, 400);
  assert.equal((await call(s, request("GET", `/me/likes?limit=${CREATOR_LIMITS.pageMax + 1}`, key))).status, 400);
  assert.equal((await call(s, request("GET", "/me/likes?before=x'%20OR%201=1", key))).status, 400);
});

test("한 IP는 하루 하트 요청 수에 한도가 있고 넘으면 429다", async () => {
  const s = store();
  const id = seed(s, 1);
  for (let i = 0; i < CREATOR_LIMITS.likesPerIpDay; i++) {
    const r = await call(s, request(i % 2 === 0 ? "POST" : "DELETE", `/skins/${id}/like`, keyOf(1), "203.0.113.7"));
    assert.equal(r.status, 200);
  }
  const over = await call(s, request("POST", `/skins/${id}/like`, keyOf(2), "203.0.113.7"));
  assert.equal(over.status, 429);
  assert.equal(over.body.error, "ip_daily_limit");
  const elsewhere = await call(s, request("POST", `/skins/${id}/like`, keyOf(2), "203.0.113.8"));
  assert.equal(elsewhere.status, 200);
});

test("Worker 라우팅: /skins/likes는 스킨 파일로 읽지 않고, 하트는 KV meta로 존재를 확인한다", async () => {
  const s = store();
  const id = seed(s, 1);
  const ctx = { waitUntil() {}, passThroughOnException() {} } as unknown as ExecutionContext;
  const liked = await worker.fetch(request("POST", `/skins/${id}/like`, keyOf(1)), s.env, ctx);
  assert.equal(liked.status, 200);
  assert.deepEqual(await liked.json(), { id, liked: true, likeCount: 1 });
  const counts = await worker.fetch(request("GET", "/skins/likes"), s.env, ctx);
  assert.equal(counts.status, 200);
  assert.deepEqual(((await counts.json()) as { likes: unknown }).likes, { [id]: 1 });
  const missing = await worker.fetch(request("POST", `/skins/${skinId(8)}/like`, keyOf(1)), s.env, ctx);
  assert.equal(missing.status, 404);
});

test("공식 스킨도 하트를 받고 author_id가 null이며 created_at은 첫 하트 시각이고 자기 하트로 세지 않는다", async () => {
  const s = store();
  s.official.add("kbo-lg");
  const first = await call(s, request("POST", "/skins/kbo-lg/like", keyOf(1)));
  assert.equal(first.status, 200);
  assert.deepEqual(first.body, { id: "kbo-lg", liked: true, likeCount: 1 });
  const again = await call(s, request("POST", "/skins/kbo-lg/like", keyOf(1)));
  assert.deepEqual(again.body, { id: "kbo-lg", liked: true, likeCount: 1 });
  const other = await call(s, request("POST", "/skins/kbo-lg/like", keyOf(2)));
  assert.deepEqual(other.body, { id: "kbo-lg", liked: true, likeCount: 2 });
  assert.deepEqual({ ...s.db.rows("SELECT author_id, created_at, like_count FROM skins WHERE id = 'kbo-lg'")[0] }, {
    author_id: null,
    created_at: "2026-11-20T09:00:00Z",
    like_count: 2,
  });
  assert.deepEqual(s.db.rows("SELECT own FROM skin_likes").map((r) => r.own), [0, 0]);
  const undo = await call(s, request("DELETE", "/skins/kbo-lg/like", keyOf(1)));
  assert.deepEqual(undo.body, { id: "kbo-lg", liked: false, likeCount: 1 });
});

test("공식 스킨은 하트 수 목록과 내 하트 목록에 커뮤니티 스킨과 함께 나오고 쪽 나누기 커서가 동작한다", async () => {
  const s = store();
  s.official.add("kbo-lg");
  s.official.add("chiikawa");
  const community = seed(s, 1);
  const key = keyOf(1);
  for (const id of ["kbo-lg", community, "chiikawa"]) await call(s, request("POST", `/skins/${id}/like`, key));
  await call(s, request("POST", "/skins/kbo-lg/like", keyOf(2)));
  const counts = await call(s, request("GET", "/skins/likes"));
  assert.deepEqual(counts.body.likes, { "kbo-lg": 2, [community]: 1, chiikawa: 1 });
  const author = await authorOf(key);
  const times: Record<string, string> = { "kbo-lg": "2026-11-20T01:00:00Z", [community]: "2026-11-20T02:00:00Z", chiikawa: "2026-11-20T03:00:00Z" };
  for (const [id, at] of Object.entries(times)) {
    s.db.db.prepare("UPDATE skin_likes SET created_at = ? WHERE skin_id = ? AND author_id = ?").run(at, id, author);
  }
  const first = await call(s, request("GET", "/me/likes?limit=2", key));
  assert.deepEqual(first.body.likes.map((l: { id: string }) => l.id), ["chiikawa", community]);
  assert.equal(first.body.next, `${times[community]}_${community}`);
  const second = await call(s, request("GET", `/me/likes?limit=1&before=${encodeURIComponent(first.body.next)}`, key));
  assert.deepEqual(second.body.likes.map((l: { id: string }) => l.id), ["kbo-lg"]);
  const third = await call(s, request("GET", `/me/likes?limit=1&before=${encodeURIComponent(`${times["kbo-lg"]}_kbo-lg`)}`, key));
  assert.deepEqual(third.body, { likes: [], next: null });
});

test("공식 목록에 없는 id, 공식 id 형식이 아닌 값, 숨긴 공식 스킨은 404다", async () => {
  const s = store();
  s.official.add("kbo-lg");
  assert.equal((await call(s, request("POST", "/skins/kbo-kia/like", keyOf(1)))).status, 404);
  assert.equal((await call(s, request("POST", "/skins/KBO-LG/like", keyOf(1)))).status, 404);
  assert.equal((await call(s, request("POST", "/skins/-kbo/like", keyOf(1)))).status, 404);
  assert.equal((await call(s, request("POST", "/skins/a/like", keyOf(1)))).status, 404);
  assert.equal((await call(s, request("POST", `/skins/${"a".repeat(41)}/like`, keyOf(1)))).status, 404);
  await call(s, request("POST", "/skins/kbo-lg/like", keyOf(1)));
  await hideSkin(s.env, "kbo-lg");
  assert.equal((await call(s, request("POST", "/skins/kbo-lg/like", keyOf(2)))).status, 404);
  assert.equal(s.db.rows("SELECT * FROM skin_likes").length, 1);
});

test("Worker 라우팅: 공식 스킨 하트는 index.json을 받지 못하면 stats:latest의 official 목록으로 확인한다", async () => {
  const s = store();
  s.official.add("pengsoo");
  const ctx = { waitUntil() {}, passThroughOnException() {} } as unknown as ExecutionContext;
  const liked = await worker.fetch(request("POST", "/skins/pengsoo/like", keyOf(1)), s.env, ctx);
  assert.equal(liked.status, 200);
  assert.deepEqual(await liked.json(), { id: "pengsoo", liked: true, likeCount: 1 });
  const missing = await worker.fetch(request("POST", "/skins/unknown-skin/like", keyOf(1)), s.env, ctx);
  assert.equal(missing.status, 404);
});

test("Worker 라우팅: stats에 없는 새 공식 스킨도 서명된 index.json에 있으면 하트가 성공하고 서명이 틀리면 stats로 대체한다", async () => {
  const s = store();
  s.official.add("pengsoo");
  const pair = (await crypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const publicKey = btoa(String.fromCharCode(...new Uint8Array((await crypto.subtle.exportKey("raw", pair.publicKey)) as ArrayBuffer)));
  const body = JSON.stringify({ version: 1, publishedAt: "2026-11-20T08:21:16Z", skins: [{ id: "pengsoo" }, { id: "muhan-sangsa" }] });
  const sign = async (text: string) =>
    btoa(String.fromCharCode(...new Uint8Array(await crypto.subtle.sign({ name: "Ed25519" }, pair.privateKey, new TextEncoder().encode(text)))));
  let sig = await sign(body);
  let fetches = 0;
  useOfficialDeps({
    cache: null,
    publicKey,
    fetcher: async (url) => {
      fetches += 1;
      return new Response(url === OFFICIAL_INDEX_URL ? body : sig);
    },
  });
  try {
    const ctx = { waitUntil() {}, passThroughOnException() {} } as unknown as ExecutionContext;
    const fresh = await worker.fetch(request("POST", "/skins/muhan-sangsa/like", keyOf(1)), s.env, ctx);
    assert.equal(fresh.status, 200);
    assert.deepEqual(await fresh.json(), { id: "muhan-sangsa", liked: true, likeCount: 1 });
    assert.equal(fetches, 2);
    sig = await sign("다른 본문");
    const stale = await worker.fetch(request("POST", "/skins/muhan-sangsa/like", keyOf(2)), s.env, ctx);
    assert.equal(stale.status, 404);
    const known = await worker.fetch(request("POST", "/skins/pengsoo/like", keyOf(2)), s.env, ctx);
    assert.equal(known.status, 200);
  } finally {
    useOfficialDeps({ fetcher: async () => { throw new Error("시험 중에는 GitHub를 부르지 않는다") }, cache: null });
  }
});

test("업로드는 X-Board-Key 형식이 틀리면 본문을 읽기 전에 400이다", async () => {
  const s = store();
  const ctx = { waitUntil() {}, passThroughOnException() {} } as unknown as ExecutionContext;
  const req = new Request(`${BASE}/upload`, {
    method: "POST",
    headers: { "Content-Type": "multipart/form-data; boundary=x", "Content-Length": "10", "X-Board-Key": "not-a-key" },
    body: "0123456789",
  });
  const r = await worker.fetch(req, s.env, ctx);
  assert.equal(r.status, 400);
  assert.equal(((await r.json()) as { error: string }).error, "invalid_board_key");
});
