import assert from "node:assert/strict";
import { test } from "node:test";
import type { Env } from "../src/common.ts";
import { base64Encode } from "../src/crypto.ts";
import worker from "../src/index.ts";
import { OFFICIAL_INDEX_URL, useOfficialDeps, type OfficialDeps } from "../src/officialSkins.ts";
import { png } from "./fixtures.ts";

const BASE = "https://store.test";
const ADMIN = "upload-test-admin-token-0123456789";
const MIB = 1024 * 1024;
const encoder = new TextEncoder();
const ctx = { waitUntil() {}, passThroughOnException() {} } as unknown as ExecutionContext;

const pair = (await crypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"])) as CryptoKeyPair;
const officialKey = base64Encode(new Uint8Array((await crypto.subtle.exportKey("raw", pair.publicKey)) as ArrayBuffer));

let officialCharacters: unknown = [
  { id: "kurimanju", name: "쿠리만쥬" },
  { id: "pochacco", name: "포챠코" },
];
let officialDown = false;

const defaultDeps: OfficialDeps = {
  cache: null,
  publicKey: officialKey,
  fetcher: async (url) => {
    if (officialDown) throw new Error("GitHub 불통");
    const body = JSON.stringify({
      version: 1,
      publishedAt: "2026-11-20T08:21:16Z",
      skins: [{ id: "kurimanju-basic" }],
      ...(officialCharacters === undefined ? {} : { characters: officialCharacters }),
    });
    if (url === OFFICIAL_INDEX_URL) return new Response(body);
    return new Response(base64Encode(new Uint8Array(await crypto.subtle.sign({ name: "Ed25519" }, pair.privateKey, encoder.encode(body)))));
  },
};
useOfficialDeps(defaultDeps);

class FakeKV {
  readonly data = new Map<string, { value: string | Uint8Array; metadata?: unknown }>();

  private read(key: string, type: string): unknown {
    const entry = this.data.get(key);
    if (!entry) return null;
    const bytes = typeof entry.value === "string" ? encoder.encode(entry.value) : entry.value;
    if (type === "json") return JSON.parse(new TextDecoder().decode(bytes));
    if (type === "arrayBuffer") return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
    return typeof entry.value === "string" ? entry.value : new TextDecoder().decode(bytes);
  }

  async get(key: string, type = "text"): Promise<unknown> {
    return this.read(key, type);
  }

  async getWithMetadata(key: string, type = "text"): Promise<{ value: unknown; metadata: unknown }> {
    return { value: this.read(key, type), metadata: this.data.get(key)?.metadata ?? null };
  }

  async put(key: string, value: string | Uint8Array, options?: { metadata?: unknown }): Promise<void> {
    this.data.set(key, { value, metadata: options?.metadata });
  }

  async delete(key: string): Promise<void> {
    this.data.delete(key);
  }

  async list(options?: { prefix?: string }): Promise<{ keys: { name: string }[]; list_complete: boolean }> {
    const keys = [...this.data.keys()].filter((k) => k.startsWith(options?.prefix ?? "")).map((name) => ({ name }));
    return { keys, list_complete: true };
  }
}

interface Store {
  env: Env;
  kv: FakeKV;
}

function store(): Store {
  const kv = new FakeKV();
  const env = {
    STORE: kv as unknown as KVNamespace,
    ADMIN_TOKEN: ADMIN,
    MIN_APP_VERSION: "2.2.0",
    COMMUNITY_SIGNING_KEY: base64Encode(crypto.getRandomValues(new Uint8Array(32))),
  } as Env;
  return { env, kv };
}

function u16(n: number): number[] {
  return [n & 0xff, (n >> 8) & 0xff];
}

function u32(n: number): number[] {
  return [n & 0xff, (n >> 8) & 0xff, (n >> 16) & 0xff, (n >>> 24) & 0xff];
}

/** 압축하지 않은 항목만 가진 zip. 서버 검사는 이미지 내용을 풀지 않으므로 이미지 항목은 채움 바이트로 둔다. */
function zip(entries: { name: string; data: Uint8Array }[]): Uint8Array {
  const parts: Uint8Array[] = [];
  const central: Uint8Array[] = [];
  let offset = 0;
  for (const e of entries) {
    const name = encoder.encode(e.name);
    const local = Uint8Array.from([...u32(0x04034b50), ...u16(20), ...u16(0), ...u16(0), ...u16(0), ...u16(0), ...u32(0), ...u32(e.data.length), ...u32(e.data.length), ...u16(name.length), ...u16(0), ...name]);
    central.push(
      Uint8Array.from([
        ...u32(0x02014b50), ...u16(20), ...u16(20), ...u16(0), ...u16(0), ...u16(0), ...u16(0), ...u32(0),
        ...u32(e.data.length), ...u32(e.data.length), ...u16(name.length), ...u16(0), ...u16(0), ...u16(0), ...u16(0), ...u32(0),
        ...u32(offset), ...name,
      ]),
    );
    parts.push(local, e.data);
    offset += local.length + e.data.length;
  }
  const cdSize = central.reduce((n, c) => n + c.length, 0);
  const eocd = Uint8Array.from([...u32(0x06054b50), ...u16(0), ...u16(0), ...u16(entries.length), ...u16(entries.length), ...u32(cdSize), ...u32(offset), ...u16(0)]);
  const all = [...parts, ...central, eocd];
  const out = new Uint8Array(all.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of all) {
    out.set(p, at);
    at += p.length;
  }
  return out;
}

function skinZip(totalBytes?: number): Uint8Array {
  const build = (filler: number) =>
    zip([
      { name: "skin/skin.json", data: encoder.encode('{"id":"x"}') },
      { name: "skin/a.png", data: new Uint8Array(filler) },
    ]);
  if (totalBytes === undefined) return build(100);
  const overhead = build(0).length;
  const out = build(totalBytes - overhead);
  assert.equal(out.length, totalBytes);
  return out;
}

let ipCounter = 0;

async function upload(
  s: Store,
  fields: Record<string, string>,
  skin: Uint8Array = skinZip(),
): Promise<{ status: number; body: any }> {
  const form = new FormData();
  form.set("skin", new File([skin], "x.sessionpet-skin"));
  form.set("preview", new File([png(64, 64)], "x.png"));
  form.set("name", "시험 스킨");
  form.set("author", "시험");
  for (const [k, v] of Object.entries(fields)) form.set(k, v);
  const encoded = new Request(BASE + "/upload", { method: "POST", body: form });
  const type = encoded.headers.get("content-type") ?? "";
  const bytes = new Uint8Array(await encoded.arrayBuffer());
  ipCounter += 1;
  const req = new Request(BASE + "/upload", {
    method: "POST",
    headers: { "Content-Type": type, "Content-Length": String(bytes.length), "CF-Connecting-IP": `198.51.100.${ipCounter % 250}` },
    body: bytes,
  });
  const response = await worker.fetch(req, s.env, ctx);
  return { status: response.status, body: await response.json() };
}

async function listed(s: Store): Promise<any[]> {
  const response = await worker.fetch(new Request(BASE + "/index.json"), s.env, ctx);
  return ((await response.json()) as { skins: any[] }).skins;
}

function skinKeys(s: Store): string[] {
  return [...s.kv.data.keys()].filter((k) => k.startsWith("skin:") || k.startsWith("meta:"));
}

test("스킨 파일은 정확히 16MiB까지 받고 1바이트 넘으면 413이다", async () => {
  const s = store();
  const exact = await upload(s, {}, skinZip(16 * MIB));
  assert.equal(exact.status, 201);
  assert.equal((await listed(s))[0].size, 16 * MIB);

  const over = await upload(s, {}, skinZip(16 * MIB + 1));
  assert.equal(over.status, 413);
  assert.equal(over.body.error, "too_large");
  assert.equal(over.body.message, "스킨 파일은 16MB까지입니다");
  assert.equal((await listed(s)).length, 1);
});

test("종전 상한 10MB를 넘는 스킨도 16MiB 안이면 받는다", async () => {
  const s = store();
  const r = await upload(s, {}, skinZip(11 * MIB));
  assert.equal(r.status, 201);
});

test("요청 본문이 스킨 16MiB와 미리보기 512KiB와 여유 64KiB를 넘으면 본문을 읽기 전에 413이다", async () => {
  const s = store();
  const limit = 16 * MIB + 512 * 1024 + 64 * 1024;
  const call = async (length: number) =>
    worker.fetch(
      new Request(BASE + "/upload", {
        method: "POST",
        headers: { "Content-Type": "multipart/form-data; boundary=x", "Content-Length": String(length) },
        body: "x",
      }),
      s.env,
      ctx,
    );
  const over = await call(limit + 1);
  assert.equal(over.status, 413);
  const body = (await over.json()) as { error: string; message: string };
  assert.equal(body.error, "too_large");
  assert.match(body.message, /스킨은 16MB/);
  const at = await call(limit);
  assert.equal(at.status, 400);
});

test("character와 version 없이 올린 기존 업로드는 그대로 받고 항목에 두 키가 없다", async () => {
  const s = store();
  const r = await upload(s, {});
  assert.equal(r.status, 201);
  const [entry] = await listed(s);
  assert.equal("character" in entry, false);
  assert.equal("version" in entry, false);
  assert.deepEqual(
    Object.keys(entry).sort(),
    ["author", "createdAt", "description", "file", "id", "minAppVersion", "name", "preview", "previewSha256", "sha256", "size", "tags"],
  );
  assert.match(entry.createdAt, /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/);
  assert.equal(entry.createdAt, JSON.parse(String(s.kv.data.get(`meta:${entry.id}`)?.value)).createdAt);
});

test("공식 목록에 있는 character와 정리한 version을 항목에 싣는다", async () => {
  const s = store();
  const r = await upload(s, { character: " kurimanju ", version: "  v1.0 \t\n 베타​  " });
  assert.equal(r.status, 201);
  const [entry] = await listed(s);
  assert.equal(entry.character, "kurimanju");
  assert.equal(entry.version, "v1.0 베타");
});

test("저장된 character와 version은 재생성 뒤에도 남는다", async () => {
  const s = store();
  await upload(s, { character: "pochacco", version: "2" });
  const rebuild = await worker.fetch(new Request(BASE + "/admin/rebuild", { method: "POST", headers: { Authorization: `Bearer ${ADMIN}` } }), s.env, ctx);
  assert.equal(rebuild.status, 200);
  const [entry] = await listed(s);
  assert.equal(entry.character, "pochacco");
  assert.equal(entry.version, "2");
});

test("공식 목록에 없는 character는 400 unknown_character이고 아무것도 저장하지 않는다", async () => {
  const s = store();
  const r = await upload(s, { character: "nobody" });
  assert.equal(r.status, 400);
  assert.equal(r.body.error, "unknown_character");
  assert.deepEqual(skinKeys(s), []);
  assert.equal((await upload(s, { character: "Kurimanju" })).body.error, "unknown_character");
});

test("공식 목록에 characters 키가 없으면 character가 있는 업로드는 400 unknown_character다", async () => {
  const s = store();
  officialCharacters = undefined;
  try {
    const r = await upload(s, { character: "kurimanju" });
    assert.equal(r.status, 400);
    assert.equal(r.body.error, "unknown_character");
    assert.equal((await upload(s, {})).status, 201);
  } finally {
    officialCharacters = [
      { id: "kurimanju", name: "쿠리만쥬" },
      { id: "pochacco", name: "포챠코" },
    ];
  }
});

test("공식 목록을 못 읽으면 character가 있는 업로드는 503 catalog_unavailable이고 아무것도 저장하지 않는다", async () => {
  const s = store();
  officialDown = true;
  try {
    const r = await upload(s, { character: "kurimanju" });
    assert.equal(r.status, 503);
    assert.equal(r.body.error, "catalog_unavailable");
    assert.equal(r.body.message, "공식 목록을 잠시 확인할 수 없어요. 잠시 뒤 다시 올려 주세요");
    assert.deepEqual(skinKeys(s), []);
    assert.equal((await upload(s, {})).status, 201);
  } finally {
    officialDown = false;
  }
});

test("공식 목록의 서명이 틀려도 character가 있는 업로드는 503 catalog_unavailable이다", async () => {
  const s = store();
  useOfficialDeps({
    cache: null,
    publicKey: officialKey,
    fetcher: async (url) => new Response(url === OFFICIAL_INDEX_URL ? '{"version":1,"skins":[],"characters":[{"id":"kurimanju","name":"x"}]}' : base64Encode(new Uint8Array(64))),
  });
  try {
    const r = await upload(s, { character: "kurimanju" });
    assert.equal(r.status, 503);
    assert.equal(r.body.error, "catalog_unavailable");
  } finally {
    useOfficialDeps(defaultDeps);
  }
});

test("character가 빈 문자열이면 보내지 않은 것으로 보고 목록을 확인하지 않는다", async () => {
  const s = store();
  officialDown = true;
  try {
    const r = await upload(s, { character: "  ", version: "" });
    assert.equal(r.status, 201);
  } finally {
    officialDown = false;
  }
  const [entry] = await listed(s);
  assert.equal("character" in entry, false);
  assert.equal("version" in entry, false);
});

test("version은 20자까지이고 코드 포인트로 세며 21자는 400이다", async () => {
  const s = store();
  const ok = await upload(s, { version: "가".repeat(20) });
  assert.equal(ok.status, 201);
  const emoji = await upload(s, { version: "😀".repeat(20) });
  assert.equal(emoji.status, 201);
  const over = await upload(s, { version: "가".repeat(21) });
  assert.equal(over.status, 400);
  assert.equal(over.body.error, "invalid_field");
  assert.match(over.body.message, /version/);
  assert.equal((await listed(s)).length, 2);
});

test("version의 안쪽 공백 연속은 한 칸이 되고 제어 문자만 있으면 없는 것으로 본다", async () => {
  const s = store();
  assert.equal((await upload(s, { version: "a   b　　c\u0000d" })).status, 201);
  assert.equal((await upload(s, { version: "\u0000​\t" })).status, 201);
  const skins = await listed(s);
  assert.equal(skins.find((e) => e.version !== undefined)?.version, "a b cd");
  assert.equal(skins.filter((e) => e.version === undefined).length, 1);
});
