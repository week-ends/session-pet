import assert from "node:assert/strict";
import { test } from "node:test";
import { EMPTY_PUBLISHED_AT, SIGNATURE_HEADER, emptyIndexBody, indexResponse } from "../src/indexFeed.ts";

const keys = (await crypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"])) as CryptoKeyPair;

async function sign(body: Uint8Array): Promise<string> {
  return Buffer.from(await crypto.subtle.sign({ name: "Ed25519" }, keys.privateKey, body)).toString("base64");
}

async function verifies(body: Uint8Array, sigLine: string): Promise<boolean> {
  return crypto.subtle.verify({ name: "Ed25519" }, keys.publicKey, Buffer.from(sigLine.trim(), "base64"), body);
}

test("저장된 목록이 없으면 index.json은 skins가 빈 목록을 200으로 준다", async () => {
  const res = await indexResponse({ body: null, sig: undefined }, false, sign);
  assert.equal(res.status, 200);
  assert.equal(res.headers.get("Content-Type"), "application/json; charset=utf-8");
  assert.deepEqual(await res.json(), { version: 1, publishedAt: EMPTY_PUBLISHED_AT, skins: [] });
});

test("저장된 목록이 없으면 index.json.sig는 빈 목록 본문의 유효한 서명을 200으로 준다", async () => {
  const body = new Uint8Array(await (await indexResponse({ body: null, sig: undefined }, false, sign)).arrayBuffer());
  const res = await indexResponse({ body: null, sig: undefined }, true, sign);
  assert.equal(res.status, 200);
  assert.equal(await verifies(body, await res.text()), true);
});

test("빈 목록 본문과 서명은 요청을 거듭해도 같다", async () => {
  const first = await (await indexResponse({ body: null, sig: undefined }, false, sign)).text();
  const second = await (await indexResponse({ body: null, sig: undefined }, false, sign)).text();
  assert.equal(first, second);
  const sigA = await (await indexResponse({ body: null, sig: undefined }, true, sign)).text();
  const sigB = await (await indexResponse({ body: null, sig: undefined }, true, sign)).text();
  assert.equal(sigA, sigB);
});

test("저장된 목록이 있으면 저장된 본문과 저장된 서명을 그대로 준다", async () => {
  const stored = new TextEncoder().encode(JSON.stringify({ version: 1, publishedAt: "2026-11-19T00:00:00Z", skins: [] }));
  const buffer = stored.buffer.slice(stored.byteOffset, stored.byteOffset + stored.byteLength) as ArrayBuffer;
  const storedSig = await sign(stored);
  const forbidden = async (): Promise<string> => {
    throw new Error("저장된 서명이 있으면 다시 서명하지 않는다");
  };
  const json = await indexResponse({ body: buffer, sig: storedSig }, false, forbidden);
  assert.deepEqual(new Uint8Array(await json.arrayBuffer()), stored);
  const sig = await indexResponse({ body: buffer, sig: storedSig }, true, forbidden);
  assert.equal(await sig.text(), storedSig + "\n");
});

test("저장된 본문에 서명이 없으면 그 본문을 서명한다", async () => {
  const stored = new TextEncoder().encode(JSON.stringify({ version: 1, publishedAt: "2026-11-19T00:00:00Z", skins: [] }));
  const buffer = stored.buffer.slice(stored.byteOffset, stored.byteOffset + stored.byteLength) as ArrayBuffer;
  const res = await indexResponse({ body: buffer, sig: undefined }, true, sign);
  assert.equal(await verifies(stored, await res.text()), true);
});

test("빈 목록 본문은 공식 목록과 같은 필드를 가진다", () => {
  const parsed = JSON.parse(new TextDecoder().decode(emptyIndexBody())) as Record<string, unknown>;
  assert.deepEqual(Object.keys(parsed).sort(), ["publishedAt", "skins", "version"]);
});

function bufferOf(bytes: Uint8Array): ArrayBuffer {
  return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer;
}

test("index.json 응답의 서명 헤더는 같은 응답 본문과 검증된다", async () => {
  const stored = new TextEncoder().encode(JSON.stringify({ version: 1, publishedAt: "2026-11-19T00:00:00Z", skins: [] }));
  const res = await indexResponse({ body: bufferOf(stored), sig: await sign(stored) }, false, sign);
  const header = res.headers.get(SIGNATURE_HEADER);
  assert.ok(header);
  assert.equal(await verifies(new Uint8Array(await res.arrayBuffer()), header), true);
});

test("저장된 서명이 본문과 다르면 헤더 서명도 본문과 검증되지 않는다", async () => {
  const stored = new TextEncoder().encode(JSON.stringify({ version: 1, publishedAt: "2026-11-19T00:00:00Z", skins: [] }));
  const other = new TextEncoder().encode("다른 본문");
  const res = await indexResponse({ body: bufferOf(stored), sig: await sign(other) }, false, sign);
  const header = res.headers.get(SIGNATURE_HEADER);
  assert.ok(header);
  assert.equal(await verifies(new Uint8Array(await res.arrayBuffer()), header), false);
});

test("저장된 목록이 없거나 서명이 없어도 헤더 서명이 본문과 검증된다", async () => {
  const empty = await indexResponse({ body: null, sig: undefined }, false, sign);
  assert.equal(await verifies(new Uint8Array(await empty.arrayBuffer()), empty.headers.get(SIGNATURE_HEADER) ?? ""), true);
  const stored = new TextEncoder().encode(JSON.stringify({ version: 1, publishedAt: "2026-11-19T00:00:00Z", skins: [] }));
  const unsigned = await indexResponse({ body: bufferOf(stored), sig: undefined }, false, sign);
  assert.equal(await verifies(new Uint8Array(await unsigned.arrayBuffer()), unsigned.headers.get(SIGNATURE_HEADER) ?? ""), true);
});

test("헤더 서명은 index.json.sig 본문과 같고 두 응답의 Cache-Control이 같다", async () => {
  const stored = new TextEncoder().encode(JSON.stringify({ version: 1, publishedAt: "2026-11-19T00:00:00Z", skins: [] }));
  const state = { body: bufferOf(stored), sig: await sign(stored) };
  const feed = await indexResponse(state, false, sign);
  const sig = await indexResponse(state, true, sign);
  assert.equal(feed.headers.get(SIGNATURE_HEADER), (await sig.text()).trim());
  assert.equal(feed.headers.get("Cache-Control"), sig.headers.get("Cache-Control"));
  assert.equal(feed.headers.get("Cache-Control"), "no-cache");
});
