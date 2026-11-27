import assert from "node:assert/strict";
import { test } from "node:test";
import { callerOf } from "../src/board.ts";
import type { Env } from "../src/common.ts";
import { recentSince } from "../src/creator.ts";
import { base64Encode } from "../src/crypto.ts";
import worker from "../src/index.ts";
import { useOfficialDeps } from "../src/officialSkins.ts";
import { creditName } from "../src/sharePage.ts";
import { SqliteD1 } from "./d1.ts";

useOfficialDeps({ fetcher: async () => { throw new Error("시험 중에는 GitHub를 부르지 않는다") }, cache: null });

const BASE = "https://store.test";
const ADMIN = "featured-test-admin-token-0123456789";
const MIGRATIONS = ["0001_downloads.sql", "0003_board.sql", "0004_creator.sql", "0005_share.sql", "0006_featured.sql"];
const OWNER = `k${"1".repeat(42)}`;
const encoder = new TextEncoder();

class FakeKV {
  readonly data = new Map<string, { value: string | Uint8Array; metadata?: unknown }>();
  readonly writes: string[] = [];

  private read(key: string, type: string): unknown {
    const entry = this.data.get(key);
    if (!entry) return null;
    const bytes = typeof entry.value === "string" ? encoder.encode(entry.value) : entry.value;
    if (type === "json") return JSON.parse(new TextDecoder().decode(bytes));
    if (type === "arrayBuffer") return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
    if (type === "stream") return new Response(bytes).body;
    return new TextDecoder().decode(bytes);
  }

  async get(key: string, type = "text"): Promise<unknown> {
    return this.read(key, type);
  }

  async getWithMetadata(key: string, type = "text"): Promise<{ value: unknown; metadata: unknown }> {
    return { value: this.read(key, type), metadata: this.data.get(key)?.metadata ?? null };
  }

  async put(key: string, value: string | Uint8Array, options?: { metadata?: unknown }): Promise<void> {
    this.writes.push(key);
    this.data.set(key, { value, metadata: options?.metadata });
  }

  async delete(key: string): Promise<void> {
    this.data.delete(key);
  }

  async list(options?: { prefix?: string }): Promise<{ keys: { name: string }[]; list_complete: boolean }> {
    return { keys: [...this.data.keys()].filter((k) => k.startsWith(options?.prefix ?? "")).map((name) => ({ name })), list_complete: true };
  }
}

interface Fixture {
  env: Env;
  kv: FakeKV;
  db: SqliteD1;
  waits: Promise<unknown>[];
  ctx: ExecutionContext;
}

function entry(id: string, author = "쿠리작가", description = "") {
  return {
    id, name: `스킨 ${id}`, author, description, tags: [], file: `${id}.sessionpet-skin`, preview: `${id}.png`,
    sha256: "a".repeat(64), previewSha256: "b".repeat(64), size: 10, minAppVersion: "2.2.0",
  };
}

function seed(f: Fixture, id: string, opts: { hidden?: boolean; createdAt?: string; author?: string; description?: string; authorId?: string | null } = {}): void {
  const createdAt = opts.createdAt ?? "2026-11-20T00:00:00Z";
  f.kv.data.set(`meta:${id}`, {
    value: JSON.stringify({
      entry: entry(id, opts.author, opts.description), previewSize: 1, createdAt, deleteTokenHash: "0".repeat(64),
      reports: 0, reporters: [], hidden: opts.hidden === true,
    }),
  });
  f.kv.data.set(`skin:${id}`, { value: "zip" });
  f.kv.data.set(`preview:${id}`, { value: "png" });
  f.db.db.prepare("INSERT INTO skins (id, author_id, created_at, state) VALUES (?, ?, ?, ?)").run(id, opts.authorId ?? null, createdAt, opts.hidden ? "hidden" : "visible");
  const index = indexBody(f);
  index.skins = [entry(id, opts.author, opts.description), ...index.skins.filter((s: { id: string }) => s.id !== id)].filter(() => !opts.hidden);
  if (opts.hidden) index.skins = indexBody(f).skins;
  f.kv.data.set("index", { value: JSON.stringify(index), metadata: { sig: "", day: "", ips: "", count: index.skins.length, bytes: 0 } });
}

function indexBody(f: Fixture): { version: 1; publishedAt: string; skins: any[]; featured?: string[] } {
  const raw = f.kv.data.get("index")?.value;
  return raw === undefined ? { version: 1, publishedAt: "2026-11-20T00:00:00Z", skins: [] } : JSON.parse(String(raw));
}

function like(f: Fixture, id: string, n: number, own = 0, at = "2026-11-21T00:00:00Z"): void {
  for (let i = 0; i < n; i++) {
    f.db.db.prepare("INSERT INTO skin_likes (skin_id, author_id, created_at, own) VALUES (?, ?, ?, ?)").run(id, `${own ? "own" : "fan"}-${id}-${i}-${at}`, at, own);
  }
}

function fixture(): Fixture {
  const db = new SqliteD1(MIGRATIONS);
  const kv = new FakeKV();
  const waits: Promise<unknown>[] = [];
  const ctx = { waitUntil: (p: Promise<unknown>) => waits.push(p), passThroughOnException() {} } as unknown as ExecutionContext;
  const env = {
    STORE: kv as unknown as KVNamespace,
    DB: db as unknown as D1Database,
    ADMIN_TOKEN: ADMIN,
    MIN_APP_VERSION: "2.2.0",
    COMMUNITY_SIGNING_KEY: base64Encode(crypto.getRandomValues(new Uint8Array(32))),
  } as Env;
  return { env, kv, db, waits, ctx };
}

async function call(f: Fixture, method: string, path: string, init: { body?: unknown; admin?: boolean; key?: string } = {}): Promise<{ status: number; body: any; text: string }> {
  const headers: Record<string, string> = { "CF-Connecting-IP": "198.51.100.7" };
  if (init.admin) headers.Authorization = `Bearer ${ADMIN}`;
  if (init.key) headers["X-Board-Key"] = init.key;
  if (init.body !== undefined) headers["Content-Type"] = "application/json";
  const response = await worker.fetch(
    new Request(BASE + path, { method, headers, body: init.body === undefined ? undefined : JSON.stringify(init.body) }),
    f.env,
    f.ctx,
  );
  await Promise.all(f.waits.splice(0));
  const text = await response.text();
  let body: unknown = null;
  try {
    body = JSON.parse(text);
  } catch {
    body = null;
  }
  return { status: response.status, body, text };
}

const A = "aaaaa11111";
const B = "bbbbb22222";
const C = "ccccc33333";

test("제작자 요약은 서로 다른 설치 수와 최근 7일 새 하트·새 설치를 스킨별·합계로 주고 KV에 쓰지 않는다", async () => {
  const f = fixture();
  const author = await callerOf(new Request(BASE, { headers: { "X-Board-Key": OWNER } }));
  const now = new Date();
  const since = recentSince(now);
  const old = new Date(Date.parse(`${since}T00:00:00Z`) - 86_400_000);
  const oldDay = old.toISOString().slice(0, 10);
  seed(f, A, { authorId: author });
  seed(f, B, { authorId: author });
  like(f, A, 2, 0, `${oldDay}T12:00:00Z`);
  like(f, A, 1, 0, now.toISOString());
  like(f, A, 1, 1, now.toISOString());
  for (const [i, day] of [[1, oldDay], [2, since], [3, now.toISOString().slice(0, 10)]] as const) {
    f.db.db.prepare("INSERT INTO skin_installs (skin_id, installer, day) VALUES (?, ?, ?)").run(A, `inst${i}`, day);
  }
  f.db.db.prepare("INSERT INTO skin_installs (skin_id, installer, day) VALUES (?, ?, ?)").run(B, "inst9", oldDay);
  f.kv.writes.length = 0;

  const r = await call(f, "GET", "/me/creator", { key: OWNER });
  assert.equal(r.status, 200);
  const byId = Object.fromEntries(r.body.skins.map((s: { id: string }) => [s.id, s]));
  assert.deepEqual(byId[A], { id: A, likes: 3, downloads: 0, installs: 3, newLikes: 1, newInstalls: 2 });
  assert.deepEqual(byId[B], { id: B, likes: 0, downloads: 0, installs: 1, newLikes: 0, newInstalls: 0 });
  assert.equal(r.body.installs, 4);
  assert.equal(r.body.newLikes, 1);
  assert.equal(r.body.newInstalls, 2);
  assert.equal(r.body.likes, 3);
  assert.equal(r.body.recentSince, since);
  assert.deepEqual(f.kv.writes, []);
});

test("recentSince는 오늘(UTC)을 포함한 7개 날짜의 첫날이다", () => {
  assert.equal(recentSince(new Date("2026-11-21T23:59:59Z")), "2026-11-15");
  assert.equal(recentSince(new Date("2026-03-01T00:00:00Z")), "2026-02-23");
});

test("추천 후보는 관리자만 보고, 자기 하트를 뺀 하트 3개 이상인 숨기지 않은 커뮤니티 스킨만 하트 많은 순이다", async () => {
  const f = fixture();
  seed(f, A);
  seed(f, B);
  seed(f, C, { hidden: true });
  like(f, A, 3);
  like(f, B, 2);
  like(f, B, 1, 1);
  like(f, C, 5);
  f.db.db.prepare("INSERT INTO skins (id, author_id, created_at, state) VALUES ('official10', NULL, '2026-11-20T00:00:00Z', 'visible')").run();
  like(f, "official10", 4);
  f.db.db.prepare("UPDATE skins SET state = 'visible' WHERE id = ?").run(C);

  assert.equal((await call(f, "GET", "/admin/recommend/candidates")).status, 403);
  const r = await call(f, "GET", "/admin/recommend/candidates", { admin: true });
  assert.equal(r.status, 200);
  assert.equal(r.body.minLikes, 3);
  assert.deepEqual(r.body.candidates, [
    { id: A, name: `스킨 ${A}`, author: "쿠리작가", likes: 3, installs: 0, createdAt: "2026-11-20T00:00:00Z", featuredAt: null },
  ]);
});

test("추천 확정은 커뮤니티 목록에 featured를 싣고 다시 서명하며, 해제·삭제·숨김이면 빠진다", async () => {
  const f = fixture();
  seed(f, A);
  seed(f, B);
  seed(f, C, { hidden: true });

  assert.equal((await call(f, "POST", "/admin/recommend", { body: { skinId: A } })).status, 403);
  assert.equal((await call(f, "POST", "/admin/recommend", { admin: true, body: { skinId: "../x" } })).status, 400);
  assert.equal((await call(f, "POST", "/admin/recommend", { admin: true, body: { skinId: "zzzzz99999" } })).status, 404);
  assert.equal((await call(f, "POST", "/admin/recommend", { admin: true, body: { skinId: C } })).status, 404);
  assert.equal((await call(f, "GET", "/admin/recommend")).status, 405);

  const first = await call(f, "POST", "/admin/recommend", { admin: true, body: { skinId: A } });
  assert.equal(first.status, 200);
  assert.deepEqual(first.body, { id: A, featured: [A] });
  const at = f.db.rows("SELECT featured_at FROM skin_featured WHERE skin_id = ?", A)[0].featured_at;
  f.db.db.prepare("UPDATE skin_featured SET featured_at = '2026-11-01T00:00:00Z' WHERE skin_id = ?").run(A);
  assert.deepEqual((await call(f, "POST", "/admin/recommend", { admin: true, body: { skinId: B } })).body, { id: B, featured: [B, A] });
  assert.deepEqual((await call(f, "POST", "/admin/recommend", { admin: true, body: { skinId: A } })).body.featured, [B, A]);
  assert.equal(f.db.rows("SELECT featured_at FROM skin_featured WHERE skin_id = ?", A)[0].featured_at, "2026-11-01T00:00:00Z");
  assert.ok(typeof at === "string");

  const index = await call(f, "GET", "/index.json");
  assert.deepEqual(index.body.featured, [B, A]);
  assert.ok((f.kv.data.get("index")?.metadata as { sig: string }).sig.length > 0);

  const off = await call(f, "DELETE", `/admin/recommend/${B}`, { admin: true });
  assert.deepEqual(off.body, { id: B, removed: true, featured: [A] });
  assert.deepEqual((await call(f, "DELETE", `/admin/recommend/${B}`, { admin: true })).body, { id: B, removed: false, featured: [A] });
  assert.equal((await call(f, "DELETE", `/admin/recommend/${B}`)).status, 403);

  assert.equal((await call(f, "POST", `/delete/${B}`, { admin: true })).status, 200);
  assert.deepEqual(indexBody(f).featured, [A], "다른 스킨을 지워도 추천은 남는다");

  for (const ip of ["198.51.100.1", "198.51.100.2", "198.51.100.3"]) {
    await worker.fetch(new Request(`${BASE}/report/${A}`, { method: "POST", headers: { "CF-Connecting-IP": ip } }), f.env, f.ctx);
  }
  assert.equal(indexBody(f).featured, undefined, "숨긴 스킨은 목록과 추천에서 빠지고 추천이 없으면 키를 넣지 않는다");
  assert.deepEqual(f.db.rows("SELECT skin_id FROM skin_featured"), []);
});

test("지운 스킨은 D1 추천도 지우고, 재구성은 올린 시각을 채우고 D1 추천으로 featured를 다시 만든다", async () => {
  const f = fixture();
  seed(f, A, { createdAt: "2026-11-18T01:02:03Z" });
  seed(f, B, { createdAt: "2026-11-19T01:02:03Z" });
  await call(f, "POST", "/admin/recommend", { admin: true, body: { skinId: A } });
  await call(f, "POST", "/admin/recommend", { admin: true, body: { skinId: B } });
  assert.equal((await call(f, "POST", `/delete/${B}`, { admin: true })).status, 200);
  assert.deepEqual(f.db.rows("SELECT skin_id FROM skin_featured").map((r) => r.skin_id), [A]);

  const stale = indexBody(f);
  stale.skins = stale.skins.map(({ createdAt: _drop, ...rest }) => rest);
  delete stale.featured;
  f.kv.data.set("index", { value: JSON.stringify(stale), metadata: { sig: "", day: "", ips: "", count: 1, bytes: 0 } });
  const rebuilt = await call(f, "POST", "/admin/rebuild", { admin: true });
  assert.equal(rebuilt.status, 200);
  const body = indexBody(f);
  assert.deepEqual(body.skins.map((s) => [s.id, s.createdAt]), [[A, "2026-11-18T01:02:03Z"]]);
  assert.deepEqual(body.featured, [A]);
});

test("공유 페이지는 추천 표시와 제작자 크레딧을 보이고, 설명의 URL은 링크로 만들지 않는다", async () => {
  const f = fixture();
  seed(f, A, { author: "쿠리작가", description: "후원 https://toss.me/kuri" });
  seed(f, B, { author: "다른작가" });
  await call(f, "POST", "/admin/recommend", { admin: true, body: { skinId: A } });

  const picked = await call(f, "GET", `/s/${A}`);
  assert.equal(picked.status, 200);
  assert.ok(picked.text.includes("운영자 추천 · 만든 사람 쿠리작가 · 하트 0"));
  assert.ok(picked.text.includes("후원 https://toss.me/kuri"));
  assert.ok(!picked.text.includes('href="https://toss.me'));
  const plain = await call(f, "GET", `/s/${B}`);
  assert.ok(plain.text.includes("만든 사람 다른작가 · 하트 0"));
  assert.ok(!plain.text.includes("운영자 추천"));

  assert.equal(creditName("  "), "커뮤니티 제작자");
  assert.equal(creditName("쿠리작가"), "쿠리작가");
});
