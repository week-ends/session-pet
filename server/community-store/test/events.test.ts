import assert from "node:assert/strict";
import { test } from "node:test";
import type { Env } from "../src/common.ts";
import { handleEvent, handleUsage, refreshUsage } from "../src/events.ts";

interface Point {
  indexes: string[];
  blobs: string[];
  doubles: number[];
}

class FakeEvents {
  readonly points: Point[] = [];

  writeDataPoint(point: Point): void {
    this.points.push(point);
  }
}

class FakeD1 {
  readonly rows = new Map<string, { installs: number; events: number }>();
  batches = 0;

  prepare(sql: string) {
    return {
      bind: (...args: unknown[]) => ({
        sql,
        args,
        all: async () => {
          const [from, to] = args.map(String);
          const sums = new Map<string, { installs: number; events: number; days: number }>();
          for (const [key, v] of this.rows) {
            const [day, feature] = key.split("|");
            if (day < from || day > to) continue;
            const s = sums.get(feature) ?? { installs: 0, events: 0, days: 0 };
            s.installs += v.installs;
            s.events += v.events;
            s.days += 1;
            sums.set(feature, s);
          }
          return { results: [...sums].map(([feature, s]) => ({ feature, ...s })) };
        },
      }),
    };
  }

  async batch(statements: { args: unknown[] }[]): Promise<void> {
    this.batches += 1;
    for (const s of statements) {
      const [day, feature, installs, events] = s.args;
      this.rows.set(`${day}|${feature}`, { installs: Number(installs), events: Number(events) });
    }
  }
}

const ID = "6f1d2c3e-4b5a-4c6d-8e7f-0a1b2c3d4e5f";
const TS = 1_732_000_000;

function post(body: unknown, headers: Record<string, string> = {}): Request {
  return new Request("https://x.test/event", {
    method: "POST",
    headers,
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

function batch(events: unknown[], overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return { installId: ID, appVersion: "2.3.0", osVersion: "27.2", events, ...overrides };
}

function envOf(events?: FakeEvents, db?: FakeD1, extra: Partial<Env> = {}): Env {
  return {
    STORE: {} as KVNamespace,
    EVENTS: events as unknown as AnalyticsEngineDataset | undefined,
    DB: db as unknown as D1Database | undefined,
    ...extra,
  };
}

test("허용 이벤트 5종은 Analytics Engine에 필드 순서대로 쓰고 204를 준다", async () => {
  const events = new FakeEvents();
  const response = await handleEvent(
    post(
      batch([
        { name: "app_launch", ts: TS },
        { name: "session", value: 3600, ts: TS },
        { name: "feature_used", feature: "skin.apply", ts: TS },
        { name: "setting_changed", feature: "pet-size", ts: TS },
        { name: "screen_shown", feature: "settings", ts: TS },
      ]),
    ),
    envOf(events),
  );
  assert.equal(response.status, 204);
  assert.equal(events.points.length, 5);
  assert.deepEqual(events.points[1], {
    indexes: [ID],
    blobs: ["session", "", "2.3.0", "27.2"],
    doubles: [3600, TS],
  });
  assert.deepEqual(events.points[2].blobs, ["feature_used", "skin.apply", "2.3.0", "27.2"]);
});

test("EVENTS 바인딩이 없으면 검사만 하고 204로 버린다", async () => {
  const response = await handleEvent(post(batch([{ name: "app_launch", ts: TS }])), envOf());
  assert.equal(response.status, 204);
});

test("바인딩이 없어도 검증 위반은 400이다", async () => {
  const response = await handleEvent(post(batch([{ name: "nope", ts: TS }])), envOf());
  assert.equal(response.status, 400);
});

const invalid: [string, unknown][] = [
  ["JSON이 아님", "{"],
  ["배열 본문", []],
  ["installId가 UUID가 아님", batch([{ name: "app_launch", ts: TS }], { installId: "abc" })],
  ["appVersion 형식 위반", batch([{ name: "app_launch", ts: TS }], { appVersion: "2.3.0-beta" })],
  ["osVersion 누락", batch([{ name: "app_launch", ts: TS }], { osVersion: undefined })],
  ["events 비어 있음", batch([])],
  ["events 51건", batch(Array.from({ length: 51 }, () => ({ name: "app_launch", ts: TS })))],
  ["허용하지 않는 이름", batch([{ name: "page_view", ts: TS }])],
  ["feature에 대문자", batch([{ name: "feature_used", feature: "Skin.apply", ts: TS }])],
  ["feature 49자", batch([{ name: "feature_used", feature: "a".repeat(49), ts: TS }])],
  ["feature_used에 feature 없음", batch([{ name: "feature_used", ts: TS }])],
  ["ts 누락", batch([{ name: "app_launch" }])],
  ["ts가 소수", batch([{ name: "app_launch", ts: 1.5 }])],
  ["value가 음수", batch([{ name: "session", value: -1, ts: TS }])],
  ["value가 문자열", batch([{ name: "session", value: "9", ts: TS }])],
];

for (const [title, body] of invalid) {
  test(`검증 위반 400: ${title}`, async () => {
    const events = new FakeEvents();
    const response = await handleEvent(post(body), envOf(events));
    assert.equal(response.status, 400);
    assert.equal(events.points.length, 0);
  });
}

test("한 건이라도 위반이면 나머지도 쓰지 않는다", async () => {
  const events = new FakeEvents();
  const response = await handleEvent(
    post(batch([{ name: "app_launch", ts: TS }, { name: "bad", ts: TS }])),
    envOf(events),
  );
  assert.equal(response.status, 400);
  assert.equal(events.points.length, 0);
});

test("본문이 64KB를 넘으면 400이다", async () => {
  const filler = "a".repeat(65 * 1024);
  const response = await handleEvent(post(batch([{ name: "app_launch", ts: TS }], { note: filler })), envOf(new FakeEvents()));
  assert.equal(response.status, 400);
});

test("Content-Length가 64KB를 넘는다고 선언하면 본문을 읽지 않고 400이다", async () => {
  const response = await handleEvent(
    post(batch([{ name: "app_launch", ts: TS }]), { "Content-Length": String(70 * 1024) }),
    envOf(new FakeEvents()),
  );
  assert.equal(response.status, 400);
});

test("집계는 비밀값이 없으면 SQL을 부르지 않고 건너뛴다", async () => {
  let called = 0;
  const db = new FakeD1();
  const fetcher = async (): Promise<Response> => {
    called += 1;
    return new Response("{}");
  };
  await refreshUsage(envOf(undefined, db), { now: new Date("2026-11-19T03:17:00Z"), fetcher });
  await refreshUsage(envOf(undefined, db, { CF_ACCOUNT_ID: "acc" }), { fetcher });
  assert.equal(called, 0);
  assert.equal(db.batches, 0);
});

test("집계는 전날 이벤트를 기능별 행과 active 행으로 쓴다", async () => {
  const db = new FakeD1();
  const sqls: string[] = [];
  let auth = "";
  let url = "";
  const fetcher = async (u: string, init?: RequestInit): Promise<Response> => {
    url = u;
    auth = String((init?.headers as Record<string, string>).Authorization);
    const sql = String(init?.body);
    sqls.push(sql);
    const data = sql.includes("GROUP BY")
      ? [
          { name: "feature_used", feature: "skin.apply", installs: "7", events: "12" },
          { name: "app_launch", feature: "", installs: "9", events: "20" },
        ]
      : [{ installs: "10", events: "40" }];
    return new Response(JSON.stringify({ data }));
  };
  await refreshUsage(envOf(undefined, db, { CF_ACCOUNT_ID: "acc1", ANALYTICS_API_TOKEN: "tok" }), {
    now: new Date("2026-11-19T03:17:00Z"),
    fetcher,
  });
  assert.equal(url, "https://api.cloudflare.com/client/v4/accounts/acc1/analytics_engine/sql");
  assert.equal(auth, "Bearer tok");
  assert.ok(sqls[0].includes("toDateTime('2026-11-18 00:00:00')"));
  assert.ok(sqls[0].includes("toDateTime('2026-11-19 00:00:00')"));
  assert.deepEqual(Object.fromEntries(db.rows), {
    "2026-11-18|feature_used:skin.apply": { installs: 7, events: 12 },
    "2026-11-18|app_launch": { installs: 9, events: 20 },
    "2026-11-18|active": { installs: 10, events: 40 },
  });
});

test("SQL API가 실패하면 쓰지 않고 예외도 던지지 않는다", async () => {
  const db = new FakeD1();
  await refreshUsage(envOf(undefined, db, { CF_ACCOUNT_ID: "a", ANALYTICS_API_TOKEN: "t" }), {
    fetcher: async () => new Response("denied", { status: 403 }),
  });
  assert.equal(db.rows.size, 0);
});

test("admin/usage는 기능별 도달률을 큰 순서로 준다", async () => {
  const db = new FakeD1();
  db.rows.set("2026-11-17|active", { installs: 10, events: 100 });
  db.rows.set("2026-11-18|active", { installs: 10, events: 100 });
  db.rows.set("2026-11-17|feature_used:skin.apply", { installs: 2, events: 3 });
  db.rows.set("2026-11-18|feature_used:skin.apply", { installs: 4, events: 6 });
  db.rows.set("2026-11-18|feature_used:store.sort", { installs: 1, events: 1 });
  db.rows.set("2026-10-01|feature_used:old", { installs: 5, events: 5 });
  const response = await handleUsage(new Request("https://x.test/admin/usage?days=7"), envOf(undefined, db), new Date("2026-11-19T10:00:00Z"));
  assert.equal(response.status, 200);
  const body = (await response.json()) as { from: string; to: string; activeInstallDays: number; features: { feature: string; reach: number; events: number }[] };
  assert.equal(body.from, "2026-11-12");
  assert.equal(body.to, "2026-11-18");
  assert.equal(body.activeInstallDays, 20);
  assert.deepEqual(body.features, [
    { feature: "feature_used:skin.apply", events: 9, installDays: 6, reach: 0.3 },
    { feature: "feature_used:store.sort", events: 1, installDays: 1, reach: 0.05 },
  ]);
});

test("admin/usage는 days가 범위 밖이면 400, D1이 없으면 503이다", async () => {
  const db = new FakeD1();
  assert.equal((await handleUsage(new Request("https://x.test/admin/usage?days=0"), envOf(undefined, db))).status, 400);
  assert.equal((await handleUsage(new Request("https://x.test/admin/usage"), envOf())).status, 503);
});
