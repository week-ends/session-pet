import assert from "node:assert/strict";
import { test } from "node:test";
import type { Env } from "../src/common.ts";
import { base64Encode } from "../src/crypto.ts";
import worker from "../src/index.ts";
import { OFFICIAL_INDEX_URL, useOfficialDeps } from "../src/officialSkins.ts";
import { INSTALL_GUIDE_URL, escapeHtml } from "../src/sharePage.ts";
import { SqliteD1 } from "./d1.ts";

const BASE = "https://store.test";
const ADMIN = "share-test-admin-token-0123456789";
const MIGRATIONS = ["0001_downloads.sql", "0003_board.sql", "0004_creator.sql", "0005_share.sql", "0006_featured.sql"];
const KEY_A = "a".repeat(64);
const KEY_B = "b".repeat(64);
const encoder = new TextEncoder();

const pair = (await crypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"])) as CryptoKeyPair;
const officialKey = base64Encode(new Uint8Array((await crypto.subtle.exportKey("raw", pair.publicKey)) as ArrayBuffer));
const officialBody = JSON.stringify({
  version: 1,
  publishedAt: "2026-11-21T00:00:00Z",
  skins: [
    { id: "yoo-jaesuk", name: "유재석", author: "SessionPet", description: "기본 유재석", preview: "yoo-jaesuk.png", character: "yoo-jaesuk" },
    { id: "muhan-sangsa-yoo", name: "유재석 (무한상사)", author: "SessionPet", description: "유부장", preview: "muhan-sangsa-yoo.png", character: "yoo-jaesuk", version: "무한상사" },
    { id: "bad-preview", name: "경로", author: "SessionPet", description: "", preview: "../x.png" },
  ],
  characters: [{ id: "yoo-jaesuk", name: "유재석" }],
  collections: [
    { id: "muhan-sangsa-pack", name: "무한상사", description: "멤버 <7>명", skinIds: ["muhan-sangsa-yoo", "missing-skin"], coverSkinId: "muhan-sangsa-yoo" },
  ],
});
useOfficialDeps({
  cache: null,
  publicKey: officialKey,
  fetcher: async (url) => {
    if (url === OFFICIAL_INDEX_URL) return new Response(officialBody);
    return new Response(base64Encode(new Uint8Array(await crypto.subtle.sign({ name: "Ed25519" }, pair.privateKey, encoder.encode(officialBody)))));
  },
});

interface Fixture {
  env: Env;
  db: SqliteD1;
  kvWrites: string[];
  waits: Promise<unknown>[];
  ctx: ExecutionContext;
}

const EVIL = '<script>alert("x")</script>';
const COMMUNITY = "abcde12345";
const HIDDEN = "hidden1234";

function fixture(): Fixture {
  const db = new SqliteD1(MIGRATIONS);
  const kvWrites: string[] = [];
  const metas: Record<string, unknown> = {
    [COMMUNITY]: {
      entry: { id: COMMUNITY, name: `쿠리${EVIL}`, author: `작가"'&`, description: `설명 ${EVIL}`, tags: [], character: "yoo-jaesuk", version: "커스텀" },
      hidden: false,
    },
    [HIDDEN]: { entry: { id: HIDDEN, name: "숨김", author: "a", description: "" }, hidden: true },
  };
  const kv = {
    async get(key: string, type?: string): Promise<unknown> {
      const [prefix, id] = key.split(":");
      if (prefix === "meta") return metas[id] ?? null;
      if (prefix === "skin" && type === "stream" && metas[id]) return new Response(encoder.encode("zip")).body;
      return null;
    },
    async put(key: string): Promise<void> {
      kvWrites.push(key);
    },
  };
  const waits: Promise<unknown>[] = [];
  const ctx = { waitUntil: (p: Promise<unknown>) => waits.push(p), passThroughOnException() {} } as unknown as ExecutionContext;
  const env = { STORE: kv as unknown as KVNamespace, DB: db as unknown as D1Database, ADMIN_TOKEN: ADMIN, MIN_APP_VERSION: "2.2.0" } as Env;
  return { env, db, kvWrites, waits, ctx };
}

async function call(f: Fixture, path: string, init: RequestInit = {}): Promise<Response> {
  const response = await worker.fetch(new Request(BASE + path, init), f.env, f.ctx);
  await Promise.all(f.waits.splice(0));
  return response;
}

function views(f: Fixture): Record<string, number> {
  const out: Record<string, number> = {};
  for (const r of f.db.rows("SELECT kind, target, step, n FROM share_views")) out[`${r.kind}:${r.target}:${r.step}`] = Number(r.n);
  return out;
}

function downloads(f: Fixture, id: string): number {
  return Number(f.db.rows("SELECT COALESCE(SUM(n), 0) AS n FROM downloads WHERE id = ?", id)[0].n);
}

test("escapeHtml은 다섯 문자를 엔티티로 바꾼다", () => {
  assert.equal(escapeHtml(`<a href="x">'&'</a>`), "&lt;a href=&quot;x&quot;&gt;&#39;&amp;&#39;&lt;/a&gt;");
});

test("커뮤니티 스킨 공유 페이지는 입력을 이스케이프하고 OG·CSP를 싣는다", async () => {
  const f = fixture();
  f.db.db.exec(`INSERT INTO skins (id, author_id, created_at, state, like_count) VALUES ('${COMMUNITY}', NULL, '2026-11-21T00:00:00Z', 'visible', 3)`);
  const r = await call(f, `/s/${COMMUNITY}`);
  assert.equal(r.status, 200);
  assert.match(r.headers.get("content-type") ?? "", /^text\/html/);
  const csp = r.headers.get("content-security-policy") ?? "";
  assert.match(csp, /default-src 'none'/);
  assert.match(csp, /style-src 'sha256-[A-Za-z0-9+/=]+'/);
  assert.doesNotMatch(csp, /script-src|unsafe-inline/);
  const html = await r.text();
  assert.doesNotMatch(html, /<script/i);
  assert.match(html, /쿠리&lt;script&gt;alert\(&quot;x&quot;\)&lt;\/script&gt;/);
  assert.match(html, /작가&quot;&#39;&amp;/);
  assert.match(html, /<meta property="og:title" content="쿠리&lt;script&gt;/);
  assert.match(html, new RegExp(`<meta property="og:image" content="${BASE}/previews/${COMMUNITY}\\.png">`));
  assert.match(html, new RegExp(`<meta property="og:url" content="${BASE}/s/${COMMUNITY}">`));
  assert.match(html, /유재석 · 커스텀 버전/);
  assert.match(html, /하트 3/);
  assert.match(html, new RegExp(`href="/s/${COMMUNITY}/open"`));
  assert.ok(html.includes(`href="${INSTALL_GUIDE_URL}"`));
  assert.deepEqual(views(f), { [`skin:${COMMUNITY}:view`]: 1 });
  assert.deepEqual(f.kvWrites, []);
});

test("공식 스킨과 묶음 페이지는 서명된 목록에서 그린다", async () => {
  const f = fixture();
  const skin = await call(f, "/s/muhan-sangsa-yoo");
  assert.equal(skin.status, 200);
  const html = await skin.text();
  assert.match(html, /유재석 · 무한상사 버전/);
  assert.match(html, /공식 스킨 · 하트 0/);
  assert.match(html, /og:image" content="https:\/\/github\.com\/week-ends\/session-pet-skins\/releases\/download\/skins\/muhan-sangsa-yoo\.png"/);
  const basic = await (await call(f, "/s/yoo-jaesuk")).text();
  assert.match(basic, /유재석 · 기본 버전/);
  const pack = await call(f, "/p/muhan-sangsa-pack");
  assert.equal(pack.status, 200);
  const packHtml = await pack.text();
  assert.match(packHtml, /공식 묶음 · 스킨 1개/);
  assert.match(packHtml, /멤버 &lt;7&gt;명/);
  assert.match(packHtml, /href="\/s\/muhan-sangsa-yoo"/);
  assert.match(packHtml, /href="\/p\/muhan-sangsa-pack\/open"/);
  assert.equal((await call(f, "/s/bad-preview")).status, 404);
  assert.deepEqual(views(f), { "skin:muhan-sangsa-yoo:view": 1, "skin:yoo-jaesuk:view": 1, "pack:muhan-sangsa-pack:view": 1 });
});

test("숨긴 스킨, 없는 스킨·묶음, 규칙 밖 id는 404 페이지이고 세지 않는다", async () => {
  const f = fixture();
  for (const path of [`/s/${HIDDEN}`, "/s/zzzzzzzzzz", "/s/no-such-skin", "/s/UPPER", "/s/a%3Cb", "/p/no-such-pack", `/s/${HIDDEN}/open`, "/p/x/open"]) {
    const r = await call(f, path);
    assert.equal(r.status, 404, path);
    assert.match(r.headers.get("content-type") ?? "", /^text\/html/, path);
    assert.match(r.headers.get("content-security-policy") ?? "", /default-src 'none'/, path);
    const html = await r.text();
    assert.match(html, /찾을 수 없어요/, path);
    assert.doesNotMatch(html, /<script/i, path);
  }
  assert.deepEqual(views(f), {});
});

test("열기는 앱 딥링크로 보내고 사람의 열기만 센다", async () => {
  const f = fixture();
  const r = await call(f, `/s/${COMMUNITY}/open`, { redirect: "manual" });
  assert.equal(r.status, 302);
  assert.equal(r.headers.get("location"), `sessionpet://skin/${COMMUNITY}`);
  const p = await call(f, "/p/muhan-sangsa-pack/open", { redirect: "manual" });
  assert.equal(p.headers.get("location"), "sessionpet://pack/muhan-sangsa-pack");
  const bot = { headers: { "User-Agent": "facebookexternalhit/1.1; kakaotalk-scrap/1.0" } };
  await call(f, `/s/${COMMUNITY}`, bot);
  await call(f, `/s/${COMMUNITY}/open`, { ...bot, redirect: "manual" });
  await call(f, `/s/${COMMUNITY}`, { method: "HEAD" });
  assert.deepEqual(views(f), {
    [`skin:${COMMUNITY}:open`]: 1,
    "pack:muhan-sangsa-pack:open": 1,
    [`skin:${COMMUNITY}:bot`]: 1,
  });
  assert.equal((await call(f, `/s/${COMMUNITY}`, { method: "POST" })).status, 405);
});

test("스킨 파일 받기는 자세히를 세지 않고 받기는 설치당 1회만 센다", async () => {
  const f = fixture();
  const file = `/skins/${COMMUNITY}.sessionpet-skin`;
  const purpose = (p: string, token?: string) => ({ headers: { "X-SessionPet-Purpose": p, ...(token ? { "X-SessionPet-Install": token } : {}) } });
  assert.equal((await call(f, file, purpose("detail", KEY_A))).status, 200);
  assert.equal(downloads(f, COMMUNITY), 0);
  await call(f, file, purpose("install", KEY_A));
  await call(f, file, purpose("install", KEY_A));
  assert.equal(downloads(f, COMMUNITY), 1);
  await call(f, file, purpose("install", KEY_B));
  assert.equal(downloads(f, COMMUNITY), 2);
  await call(f, file, purpose("install"));
  await call(f, file, purpose("install", "A".repeat(64)));
  assert.equal(downloads(f, COMMUNITY), 2);
  await call(f, file);
  await call(f, file);
  assert.equal(downloads(f, COMMUNITY), 4);
  const installers = f.db.rows("SELECT installer FROM skin_installs").map((r) => String(r.installer));
  assert.equal(installers.length, 2);
  assert.ok(installers.every((h) => /^[0-9a-f]{64}$/.test(h) && !h.includes(KEY_A)));
  assert.deepEqual(f.kvWrites, []);
});

test("관리자 공유 집계는 토큰이 필요하고 단계별로 합친다", async () => {
  const f = fixture();
  await call(f, `/s/${COMMUNITY}`);
  await call(f, `/s/${COMMUNITY}`);
  await call(f, `/s/${COMMUNITY}/open`, { redirect: "manual" });
  assert.equal((await call(f, "/admin/shares")).status, 403);
  const r = await call(f, "/admin/shares?days=7", { headers: { Authorization: `Bearer ${ADMIN}` } });
  assert.equal(r.status, 200);
  const body = (await r.json()) as { days: number; items: unknown[] };
  assert.equal(body.days, 7);
  assert.deepEqual(body.items, [{ kind: "skin", id: COMMUNITY, view: 2, bot: 0, open: 1 }]);
  assert.equal((await call(f, "/admin/shares?days=0", { headers: { Authorization: `Bearer ${ADMIN}` } })).status, 400);
});
