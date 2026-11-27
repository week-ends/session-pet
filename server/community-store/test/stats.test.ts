import assert from "node:assert/strict";
import { test } from "node:test";
import type { Env } from "../src/common.ts";
import { countDownload, handleStats, officialIdsFromStats, refreshStats, STATS_KEY } from "../src/stats.ts";
import type { Fetcher, StatsBody } from "../src/stats.ts";

interface Put {
  key: string;
  value: string;
  options?: { expirationTtl?: number; metadata?: unknown };
}

class FakeKV {
  readonly data = new Map<string, { value: string; metadata?: unknown }>();
  readonly puts: Put[] = [];

  async get(key: string, type?: string): Promise<unknown> {
    const hit = this.data.get(key);
    if (!hit) return null;
    return type === "json" ? JSON.parse(hit.value) : hit.value;
  }

  async put(key: string, value: string, options?: Put["options"]): Promise<void> {
    this.puts.push({ key, value, options });
    this.data.set(key, { value, metadata: options?.metadata });
  }

  async list(options: { prefix?: string }): Promise<{ keys: { name: string; metadata?: unknown }[]; list_complete: true }> {
    const keys = [...this.data]
      .filter(([name]) => name.startsWith(options.prefix ?? ""))
      .map(([name, v]) => ({ name, metadata: v.metadata }));
    return { keys, list_complete: true };
  }

  seed(key: string, value: unknown, metadata?: unknown): void {
    this.data.set(key, { value: typeof value === "string" ? value : JSON.stringify(value), metadata });
  }
}

interface Statement {
  sql: string;
  args: unknown[];
}

class FakeD1 {
  readonly rows = new Map<string, number>();
  readonly writes: Statement[] = [];
  failWrites = false;

  prepare(sql: string) {
    return {
      bind: (...args: unknown[]) => ({
        run: async () => {
          if (this.failWrites) throw new Error("D1 장애");
          this.writes.push({ sql, args });
          const key = `${args[0]}|${args[1]}`;
          this.rows.set(key, (this.rows.get(key) ?? 0) + 1);
        },
        all: async () => {
          const weekStart = String(args[0]);
          const sums = new Map<string, { total: number; week: number }>();
          for (const [key, n] of this.rows) {
            const [id, day] = key.split("|");
            const s = sums.get(id) ?? { total: 0, week: 0 };
            s.total += n;
            if (day >= weekStart) s.week += n;
            sums.set(id, s);
          }
          return { results: [...sums].map(([id, s]) => ({ id, ...s })) };
        },
      }),
    };
  }
}

function envOf(kv: FakeKV, db?: FakeD1): Env {
  return { STORE: kv as unknown as KVNamespace, DB: db as unknown as D1Database | undefined };
}

function githubOf(counts: Record<string, number>): Fetcher {
  return async () =>
    new Response(
      JSON.stringify({
        assets: [
          ...Object.entries(counts).map(([id, download_count]) => ({ name: `${id}.sessionpet-skin`, download_count })),
          { name: "notes.txt", download_count: 999 },
        ],
      }),
    );
}

const NOW = new Date("2026-11-19T03:17:00Z");

async function latestOf(kv: FakeKV): Promise<StatsBody> {
  return (await kv.get(STATS_KEY, "json")) as StatsBody;
}

test("week는 오늘 누적에서 7일 전 스냅샷 누적을 뺀다", async () => {
  const kv = new FakeKV();
  kv.seed("gh:2026-11-12", { a: 10, b: 5 });
  kv.seed("gh:2026-11-18", { a: 22, b: 5 });
  await refreshStats(envOf(kv), { now: NOW, fetcher: githubOf({ a: 25, b: 5 }) });
  const body = await latestOf(kv);
  assert.deepEqual(body.official, { a: { total: 25, week: 15 }, b: { total: 5, week: 0 } });
  assert.equal(body.generatedAt, "2026-11-19T03:17:00Z");
});

test("7일 전 스냅샷이 없으면 가장 오래된 스냅샷을 기준으로 한다", async () => {
  const kv = new FakeKV();
  kv.seed("gh:2026-11-16", { a: 10 });
  kv.seed("gh:2026-11-18", { a: 14 });
  await refreshStats(envOf(kv), { now: NOW, fetcher: githubOf({ a: 20 }) });
  assert.deepEqual((await latestOf(kv)).official, { a: { total: 20, week: 10 } });
});

test("스냅샷이 오늘 것 하나뿐이면 week는 0이다", async () => {
  const kv = new FakeKV();
  await refreshStats(envOf(kv), { now: NOW, fetcher: githubOf({ a: 20 }) });
  assert.deepEqual((await latestOf(kv)).official, { a: { total: 20, week: 0 } });
});

test("7일 전 스냅샷에 없던 새 스킨은 total 전체가 week다", async () => {
  const kv = new FakeKV();
  kv.seed("gh:2026-11-12", { a: 10 });
  await refreshStats(envOf(kv), { now: NOW, fetcher: githubOf({ a: 10, fresh: 7 }) });
  assert.deepEqual((await latestOf(kv)).official, {
    a: { total: 10, week: 0 },
    fresh: { total: 7, week: 7 },
  });
});

test("download_count가 줄면 줄어든 만큼 gh:base에 더해 누적이 줄지 않는다", async () => {
  const kv = new FakeKV();
  kv.seed("gh:2026-11-18", { a: 100 });
  await refreshStats(envOf(kv), { now: NOW, fetcher: githubOf({ a: 3 }) });
  const first = await latestOf(kv);
  assert.deepEqual(first.official.a, { total: 100, week: 0 });
  assert.equal(kv.data.get("gh:base:a")?.value, "97");

  const next = new Date("2026-11-20T03:17:00Z");
  await refreshStats(envOf(kv), { now: next, fetcher: githubOf({ a: 10 }) });
  assert.deepEqual((await latestOf(kv)).official.a, { total: 107, week: 7 });
  assert.equal(kv.data.get("gh:base:a")?.value, "97");
});

test("보정값은 메타데이터 없이 값만 있어도 읽는다", async () => {
  const kv = new FakeKV();
  kv.seed("gh:base:a", "50");
  await refreshStats(envOf(kv), { now: NOW, fetcher: githubOf({ a: 5 }) });
  assert.equal((await latestOf(kv)).official.a.total, 55);
});

test("정상 실행의 KV 쓰기는 스냅샷과 stats:latest 2건이고 스냅샷은 8일 보관이다", async () => {
  const kv = new FakeKV();
  kv.seed("gh:2026-11-12", { a: 1 });
  await refreshStats(envOf(kv), { now: NOW, fetcher: githubOf({ a: 5, b: 6 }) });
  assert.deepEqual(
    kv.puts.map((p) => p.key),
    ["gh:2026-11-19", STATS_KEY],
  );
  assert.equal(kv.puts[0].options?.expirationTtl, 8 * 24 * 60 * 60);
});

test("누적이 줄어든 스킨이 있으면 그 수만큼 KV 쓰기가 늘어난다", async () => {
  const kv = new FakeKV();
  kv.seed("gh:2026-11-18", { a: 100, b: 50, c: 9 });
  await refreshStats(envOf(kv), { now: NOW, fetcher: githubOf({ a: 1, b: 2, c: 9 }) });
  assert.equal(kv.puts.length, 4);
  assert.deepEqual(kv.puts.map((p) => p.key).sort(), ["gh:2026-11-19", "gh:base:a", "gh:base:b", STATS_KEY].sort());
});

test("GitHub 호출이 실패하면 직전 공식 숫자를 유지하고 커뮤니티는 새로 계산한다", async () => {
  const kv = new FakeKV();
  const db = new FakeD1();
  db.rows.set("s1|2026-11-19", 4);
  kv.seed(STATS_KEY, { generatedAt: "2026-11-18T03:17:00Z", official: { a: { total: 9, week: 2 } }, community: {} });
  const failing: Fetcher = async () => new Response("rate limited", { status: 403 });
  await refreshStats(envOf(kv, db), { now: NOW, fetcher: failing });
  const body = await latestOf(kv);
  assert.deepEqual(body.official, { a: { total: 9, week: 2 } });
  assert.deepEqual(body.community, { s1: { total: 4, week: 4 } });
  assert.deepEqual(
    kv.puts.map((p) => p.key),
    [STATS_KEY],
  );
});

test("D1 바인딩이 없으면 커뮤니티는 빈 객체이고 오류 없이 끝난다", async () => {
  const kv = new FakeKV();
  await refreshStats(envOf(kv), { now: NOW, fetcher: githubOf({ a: 1 }) });
  assert.deepEqual((await latestOf(kv)).community, {});
});

test("커뮤니티 total은 전체 합이고 week는 오늘 포함 7개 날짜의 합이다", async () => {
  const kv = new FakeKV();
  const db = new FakeD1();
  db.rows.set("s1|2026-11-12", 100);
  db.rows.set("s1|2026-11-13", 3);
  db.rows.set("s1|2026-11-19", 2);
  db.rows.set("s2|2026-11-10", 8);
  await refreshStats(envOf(kv, db), { now: NOW, fetcher: githubOf({}) });
  assert.deepEqual((await latestOf(kv)).community, {
    s1: { total: 105, week: 5 },
    s2: { total: 8, week: 0 },
  });
});

test("GET /stats는 stats:latest를 그대로 돌려주고 KV에 쓰지 않는다", async () => {
  const kv = new FakeKV();
  const stored = JSON.stringify({ generatedAt: "2026-11-19T03:17:00Z", official: { a: { total: 1, week: 1 } }, community: {} });
  kv.seed(STATS_KEY, stored);
  const response = await handleStats(envOf(kv), NOW);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("content-type"), "application/json");
  assert.equal(response.headers.get("cache-control"), "public, max-age=600");
  assert.equal(await response.text(), stored);
  assert.equal(kv.puts.length, 0);
});

test("stats:latest가 없으면 빈 구조와 현재 시각으로 200을 돌려준다", async () => {
  const kv = new FakeKV();
  const response = await handleStats(envOf(kv), NOW);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("cache-control"), "public, max-age=600");
  assert.deepEqual(await response.json(), { generatedAt: "2026-11-19T03:17:00Z", official: {}, community: {} });
  assert.equal(kv.puts.length, 0);
});

test("stats 대체 출처는 stats:latest의 official 키만 보고 KV에 쓰지 않는다", async () => {
  const kv = new FakeKV();
  assert.equal((await officialIdsFromStats(envOf(kv))).has("kbo-lg"), false);
  kv.seed(STATS_KEY, { generatedAt: "2026-11-19T03:17:00Z", official: { "kbo-lg": { total: 1, week: 1 } }, community: { abc1234567: { total: 1, week: 1 } } });
  const ids = await officialIdsFromStats(envOf(kv));
  assert.deepEqual([...ids], ["kbo-lg"]);
  assert.equal(ids.has("constructor"), false);
  assert.equal(kv.puts.length, 0);
});

test("내려받기 계수는 D1 UPSERT 한 번이고 KV에 쓰지 않는다", async () => {
  const kv = new FakeKV();
  const db = new FakeD1();
  await countDownload(envOf(kv, db), "abc1234567", "2026-11-19");
  await countDownload(envOf(kv, db), "abc1234567", "2026-11-19");
  assert.equal(db.writes.length, 2);
  assert.match(db.writes[0].sql, /ON CONFLICT\(id, day\) DO UPDATE SET n = n \+ 1/);
  assert.deepEqual(db.writes[0].args, ["abc1234567", "2026-11-19"]);
  assert.equal(db.rows.get("abc1234567|2026-11-19"), 2);
  assert.equal(kv.puts.length, 0);
});

test("D1 바인딩이 없거나 쓰기가 실패해도 계수는 예외를 던지지 않는다", async () => {
  const kv = new FakeKV();
  await countDownload(envOf(kv), "abc1234567", "2026-11-19");
  const db = new FakeD1();
  db.failWrites = true;
  await countDownload(envOf(kv, db), "abc1234567", "2026-11-19");
  assert.equal(db.rows.size, 0);
});
