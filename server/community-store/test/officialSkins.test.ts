import assert from "node:assert/strict";
import { test } from "node:test";
import type { Env } from "../src/common.ts";
import { base64Encode } from "../src/crypto.ts";
import {
  OFFICIAL_FETCH_TIMEOUT_MS,
  OFFICIAL_INDEX_CACHE_KEY,
  OFFICIAL_INDEX_TTL_SECONDS,
  OFFICIAL_INDEX_URL,
  OFFICIAL_PUBLIC_KEY,
  isOfficialSkin,
  officialCharacters,
  type OfficialDeps,
} from "../src/officialSkins.ts";
import { STATS_KEY } from "../src/stats.ts";

const encoder = new TextEncoder();

async function keyPair(): Promise<{ publicKey: string; sign: (data: Uint8Array) => Promise<string> }> {
  const pair = (await crypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const raw = new Uint8Array((await crypto.subtle.exportKey("raw", pair.publicKey)) as ArrayBuffer);
  return {
    publicKey: base64Encode(raw),
    sign: async (data) => base64Encode(new Uint8Array(await crypto.subtle.sign({ name: "Ed25519" }, pair.privateKey, data))),
  };
}

class FakeCache {
  readonly entries = new Map<string, Response>();
  matches = 0;
  puts = 0;

  async match(request: RequestInfo | URL): Promise<Response | undefined> {
    this.matches += 1;
    return this.entries.get(String(request))?.clone();
  }

  async put(request: RequestInfo | URL, response: Response): Promise<void> {
    this.puts += 1;
    this.entries.set(String(request), response);
  }
}

class FakeKV {
  readonly puts: string[] = [];

  constructor(private readonly official: string[] = []) {}

  async get(key: string, type?: string): Promise<unknown> {
    assert.equal(key, STATS_KEY);
    assert.equal(type, "json");
    return { generatedAt: "2026-11-20T03:17:00Z", official: Object.fromEntries(this.official.map((id) => [id, { total: 1, week: 1 }])), community: {} };
  }

  async put(key: string): Promise<void> {
    this.puts.push(key);
  }
}

function envOf(kv: FakeKV): Env {
  return { STORE: kv as unknown as KVNamespace } as Env;
}

interface Github {
  fetcher: NonNullable<OfficialDeps["fetcher"]>;
  calls: { url: string; timeout: boolean }[];
}

function github(files: Record<string, string | Error>): Github {
  const calls: Github["calls"] = [];
  return {
    calls,
    fetcher: async (url, init) => {
      calls.push({ url, timeout: init?.signal instanceof AbortSignal });
      const file = files[url];
      if (file === undefined) return new Response("없음", { status: 404 });
      if (file instanceof Error) throw file;
      return new Response(file);
    },
  };
}

async function signedIndex(
  ids: string[],
  signer: Awaited<ReturnType<typeof keyPair>>,
  tamper = false,
  characters?: unknown,
): Promise<Record<string, string>> {
  const body = JSON.stringify({
    version: 1,
    publishedAt: "2026-11-20T08:21:16Z",
    skins: ids.map((id) => ({ id })),
    ...(characters === undefined ? {} : { characters }),
  });
  const sig = await signer.sign(encoder.encode(body));
  return { [OFFICIAL_INDEX_URL]: tamper ? body.replace("haha", "hoho") : body, [`${OFFICIAL_INDEX_URL}.sig`]: `${sig}\n` };
}

test("공식 공개키는 Ed25519 raw 32바이트 base64다", () => {
  assert.equal(atob(OFFICIAL_PUBLIC_KEY).length, 32);
});

test("stats에 없는 새 id도 서명이 맞는 index.json에 있으면 공식이고 KV에 쓰지 않는다", async () => {
  const signer = await keyPair();
  const gh = github(await signedIndex(["kbo-lg", "haha", "pochacco"], signer));
  const kv = new FakeKV(["kbo-lg"]);
  const deps: OfficialDeps = { fetcher: gh.fetcher, cache: new FakeCache(), publicKey: signer.publicKey };
  assert.equal(await isOfficialSkin(envOf(kv), "haha", deps), true);
  assert.equal(await isOfficialSkin(envOf(kv), "pochacco", deps), true);
  assert.equal(await isOfficialSkin(envOf(kv), "unknown-skin", deps), false);
  assert.equal(await isOfficialSkin(envOf(kv), "constructor", deps), false);
  assert.equal(kv.puts.length, 0);
});

test("index.json과 .sig를 받을 때 3초 제한 신호를 붙인다", async () => {
  const signer = await keyPair();
  const gh = github(await signedIndex(["haha"], signer));
  await isOfficialSkin(envOf(new FakeKV()), "haha", { fetcher: gh.fetcher, cache: new FakeCache(), publicKey: signer.publicKey });
  assert.equal(OFFICIAL_FETCH_TIMEOUT_MS, 3000);
  assert.deepEqual(gh.calls.map((c) => c.url).sort(), [OFFICIAL_INDEX_URL, `${OFFICIAL_INDEX_URL}.sig`].sort());
  assert.ok(gh.calls.every((c) => c.timeout));
});

test("캐시에 있으면 GitHub를 부르지 않는다", async () => {
  const signer = await keyPair();
  const gh = github(await signedIndex(["haha"], signer));
  const cache = new FakeCache();
  const deps: OfficialDeps = { fetcher: gh.fetcher, cache, publicKey: signer.publicKey };
  assert.equal(await isOfficialSkin(envOf(new FakeKV()), "haha", deps), true);
  assert.equal(gh.calls.length, 2);
  assert.equal(cache.puts, 1);
  const stored = cache.entries.get(OFFICIAL_INDEX_CACHE_KEY);
  assert.equal(stored?.headers.get("cache-control"), `public, max-age=${OFFICIAL_INDEX_TTL_SECONDS}`);
  assert.equal(OFFICIAL_INDEX_TTL_SECONDS, 600);
  assert.equal(await isOfficialSkin(envOf(new FakeKV()), "haha", deps), true);
  assert.equal(await isOfficialSkin(envOf(new FakeKV()), "other-skin", deps), false);
  assert.equal(gh.calls.length, 2);
  assert.equal(cache.puts, 1);
});

test("서명이 틀리면 캐시에 넣지 않고 stats:latest로 대체한다", async () => {
  const signer = await keyPair();
  const other = await keyPair();
  const cache = new FakeCache();
  const kv = new FakeKV(["kbo-lg"]);
  for (const files of [await signedIndex(["haha"], signer, true), await signedIndex(["haha"], other)]) {
    const deps: OfficialDeps = { fetcher: github(files).fetcher, cache, publicKey: signer.publicKey };
    assert.equal(await isOfficialSkin(envOf(kv), "haha", deps), false);
    assert.equal(await isOfficialSkin(envOf(kv), "kbo-lg", deps), true);
  }
  assert.equal(cache.puts, 0);
  assert.equal(kv.puts.length, 0);
});

test("GitHub가 실패하거나 시간이 넘거나 형식이 틀려도 stats:latest로 대체한다", async () => {
  const signer = await keyPair();
  const kv = new FakeKV(["kbo-lg"]);
  const badFormat = JSON.stringify({ version: 2, skins: [] });
  const cases: Record<string, string | Error>[] = [
    {},
    { [OFFICIAL_INDEX_URL]: new Error("timeout"), [`${OFFICIAL_INDEX_URL}.sig`]: "x" },
    { [OFFICIAL_INDEX_URL]: badFormat, [`${OFFICIAL_INDEX_URL}.sig`]: await signer.sign(encoder.encode(badFormat)) },
  ];
  for (const files of cases) {
    const deps: OfficialDeps = { fetcher: github(files).fetcher, cache: new FakeCache(), publicKey: signer.publicKey };
    assert.equal(await isOfficialSkin(envOf(kv), "kbo-lg", deps), true);
    assert.equal(await isOfficialSkin(envOf(kv), "haha", deps), false);
  }
});

test("캐시가 없거나 깨져 있어도 판정은 index.json으로 이어진다", async () => {
  const signer = await keyPair();
  const gh = github(await signedIndex(["haha"], signer));
  assert.equal(await isOfficialSkin(envOf(new FakeKV()), "haha", { fetcher: gh.fetcher, cache: null, publicKey: signer.publicKey }), true);
  const broken = new FakeCache();
  broken.entries.set(OFFICIAL_INDEX_CACHE_KEY, new Response("{깨짐"));
  assert.equal(await isOfficialSkin(envOf(new FakeKV()), "haha", { fetcher: gh.fetcher, cache: broken, publicKey: signer.publicKey }), true);
});

test("officialCharacters는 서명이 맞는 index.json의 characters에서 형식이 맞는 항목만 돌려준다", async () => {
  const signer = await keyPair();
  const characters = [
    { id: "kurimanju", name: "쿠리만쥬" },
    { id: "pochacco", name: "포챠코" },
    { id: "Bad Id", name: "형식 오류" },
    { id: "no-name" },
    { id: "kurimanju", name: "중복" },
    "문자열",
    null,
  ];
  const gh = github(await signedIndex(["haha"], signer, false, characters));
  const deps: OfficialDeps = { fetcher: gh.fetcher, cache: new FakeCache(), publicKey: signer.publicKey };
  assert.deepEqual(await officialCharacters(deps), [
    { id: "kurimanju", name: "쿠리만쥬" },
    { id: "pochacco", name: "포챠코" },
  ]);
});

test("characters 키가 없거나 배열이 아니면 빈 목록이고 스킨 id 판정은 그대로다", async () => {
  const signer = await keyPair();
  for (const characters of [undefined, "kurimanju", { id: "kurimanju" }]) {
    const gh = github(await signedIndex(["haha"], signer, false, characters));
    const deps: OfficialDeps = { fetcher: gh.fetcher, cache: new FakeCache(), publicKey: signer.publicKey };
    assert.deepEqual(await officialCharacters(deps), []);
    assert.equal(await isOfficialSkin(envOf(new FakeKV()), "haha", deps), true);
  }
});

test("서명이 틀리거나 받기가 실패하면 characters는 null이다", async () => {
  const signer = await keyPair();
  const characters = [{ id: "kurimanju", name: "쿠리만쥬" }];
  const tampered = github(await signedIndex(["haha"], signer, true, characters));
  assert.deepEqual(await officialCharacters({ fetcher: tampered.fetcher, cache: new FakeCache(), publicKey: signer.publicKey }), null);
  assert.deepEqual(await officialCharacters({ fetcher: github({}).fetcher, cache: new FakeCache(), publicKey: signer.publicKey }), null);
});

test("스킨 판정과 characters가 같은 fetch 결과와 캐시를 나눠 쓴다", async () => {
  const signer = await keyPair();
  const gh = github(await signedIndex(["haha"], signer, false, [{ id: "kurimanju", name: "쿠리만쥬" }]));
  const cache = new FakeCache();
  const deps: OfficialDeps = { fetcher: gh.fetcher, cache, publicKey: signer.publicKey };
  assert.equal(await isOfficialSkin(envOf(new FakeKV()), "haha", deps), true);
  assert.deepEqual(await officialCharacters(deps), [{ id: "kurimanju", name: "쿠리만쥬" }]);
  assert.equal(gh.calls.length, 2);
  assert.equal(cache.puts, 1);
});

test("characters 없이 저장된 이전 형식 캐시는 버리고 다시 받는다", async () => {
  const signer = await keyPair();
  const gh = github(await signedIndex(["haha"], signer, false, [{ id: "kurimanju", name: "쿠리만쥬" }]));
  const cache = new FakeCache();
  cache.entries.set(OFFICIAL_INDEX_CACHE_KEY, new Response(JSON.stringify({ ids: ["haha"] })));
  const deps: OfficialDeps = { fetcher: gh.fetcher, cache, publicKey: signer.publicKey };
  assert.deepEqual(await officialCharacters(deps), [{ id: "kurimanju", name: "쿠리만쥬" }]);
  assert.equal(gh.calls.length, 2);
});
