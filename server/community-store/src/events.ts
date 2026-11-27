import type { Env } from "./common";
import type { Fetcher } from "./stats";

/** 허용하는 이벤트 이름. 이 밖의 이름은 400이다. */
export const EVENT_NAMES = ["app_launch", "session", "feature_used", "setting_changed", "screen_shown"] as const;

export type EventName = (typeof EVENT_NAMES)[number];

export interface RefreshUsageOptions {
  now?: Date;
  fetcher?: Fetcher;
}

/** `usage_daily`에서 활성 설치 수를 담는 행의 `feature` 값. */
export const ACTIVE_KEY = "active";

const LIMITS = {
  bodyBytes: 64 * 1024,
  events: 50,
  valueMax: 1e9,
  tsMax: 4_102_444_800,
  usageDaysDefault: 28,
  usageDaysMax: 365,
  rowsPerDay: 500,
  sqlTimeoutMs: 15_000,
};

const NAMES: ReadonlySet<string> = new Set(EVENT_NAMES);
const FEATURE_REQUIRED: ReadonlySet<string> = new Set(["feature_used", "setting_changed", "screen_shown"]);
const INSTALL_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const VERSION = /^[0-9]+(\.[0-9]+){0,3}$/;
const FEATURE = /^[a-z0-9._-]{1,48}$/;
const DATASET = "sessionpet_events";
const DAY_MS = 24 * 60 * 60 * 1000;

const UPSERT_USAGE =
  "INSERT INTO usage_daily (day, feature, installs, events) VALUES (?1, ?2, ?3, ?4) " +
  "ON CONFLICT(day, feature) DO UPDATE SET installs = excluded.installs, events = excluded.events";
const SELECT_USAGE =
  "SELECT feature, SUM(installs) AS installs, SUM(events) AS events, COUNT(*) AS days FROM usage_daily " +
  "WHERE day >= ?1 AND day <= ?2 GROUP BY feature";

interface ParsedEvent {
  name: EventName;
  feature: string;
  value: number;
  ts: number;
}

interface ParsedBatch {
  installId: string;
  appVersion: string;
  osVersion: string;
  events: ParsedEvent[];
}

class Invalid extends Error {}

function reply(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
  });
}

function badRequest(message: string): Response {
  return reply(400, { error: "invalid_event", message });
}

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

function parseEvent(raw: unknown, index: number): ParsedEvent {
  if (!isRecord(raw)) throw new Invalid(`events[${index}]가 객체가 아닙니다`);
  const name = raw.name;
  if (typeof name !== "string" || !NAMES.has(name)) throw new Invalid(`events[${index}].name이 허용 목록에 없습니다`);
  const feature = raw.feature ?? "";
  if (typeof feature !== "string") throw new Invalid(`events[${index}].feature가 문자열이 아닙니다`);
  if (feature !== "" && !FEATURE.test(feature)) throw new Invalid(`events[${index}].feature 형식이 올바르지 않습니다`);
  if (feature === "" && FEATURE_REQUIRED.has(name)) throw new Invalid(`events[${index}].feature가 필요합니다`);
  const value = raw.value ?? 0;
  if (typeof value !== "number" || !Number.isFinite(value) || value < 0 || value > LIMITS.valueMax) {
    throw new Invalid(`events[${index}].value가 올바르지 않습니다`);
  }
  const ts = raw.ts;
  if (typeof ts !== "number" || !Number.isInteger(ts) || ts <= 0 || ts > LIMITS.tsMax) {
    throw new Invalid(`events[${index}].ts가 올바르지 않습니다`);
  }
  return { name: name as EventName, feature, value, ts };
}

function parseBatch(text: string): ParsedBatch {
  let body: unknown;
  try {
    body = JSON.parse(text);
  } catch {
    throw new Invalid("JSON 본문을 읽지 못했습니다");
  }
  if (!isRecord(body)) throw new Invalid("본문이 객체가 아닙니다");
  const { installId, appVersion, osVersion, events } = body;
  if (typeof installId !== "string" || !INSTALL_ID.test(installId)) throw new Invalid("installId가 UUID가 아닙니다");
  if (typeof appVersion !== "string" || !VERSION.test(appVersion)) throw new Invalid("appVersion 형식이 올바르지 않습니다");
  if (typeof osVersion !== "string" || !VERSION.test(osVersion)) throw new Invalid("osVersion 형식이 올바르지 않습니다");
  if (!Array.isArray(events) || events.length === 0) throw new Invalid("events가 비어 있습니다");
  if (events.length > LIMITS.events) throw new Invalid(`events는 ${LIMITS.events}건까지입니다`);
  return {
    installId: installId.toLowerCase(),
    appVersion,
    osVersion,
    events: events.map((e, i) => parseEvent(e, i)),
  };
}

/**
 * `POST /event`. 본문을 검사하고 Analytics Engine에 한 건씩 쓴다. 성공은 204다.
 * `EVENTS` 바인딩이 없으면 검사만 하고 버린다. IP와 User-Agent는 읽지도 저장하지도 않는다.
 */
export async function handleEvent(request: Request, env: Env): Promise<Response> {
  const length = Number(request.headers.get("Content-Length") ?? "0");
  if (Number.isFinite(length) && length > LIMITS.bodyBytes) return badRequest("본문은 64KB까지입니다");
  const bytes = new Uint8Array(await request.arrayBuffer());
  if (bytes.length > LIMITS.bodyBytes) return badRequest("본문은 64KB까지입니다");
  let batch: ParsedBatch;
  try {
    batch = parseBatch(new TextDecoder().decode(bytes));
  } catch (e) {
    if (e instanceof Invalid) return badRequest(e.message);
    throw e;
  }
  if (env.EVENTS) {
    for (const event of batch.events) {
      env.EVENTS.writeDataPoint({
        indexes: [batch.installId],
        blobs: [event.name, event.feature, batch.appVersion, batch.osVersion],
        doubles: [event.value, event.ts],
      });
    }
  }
  return new Response(null, { status: 204 });
}

function addDays(day: string, delta: number): string {
  return new Date(Date.parse(`${day}T00:00:00Z`) + delta * DAY_MS).toISOString().slice(0, 10);
}

/** 이벤트 한 종류의 `usage_daily.feature` 값. `feature_used:skin.apply`, `setting_changed:pet-size`, `app_launch` 형태다. */
export function usageKey(name: string, feature: string): string {
  return feature === "" ? name : `${name}:${feature}`;
}

interface SqlRow {
  name?: string;
  feature?: string;
  installs: number | string;
  events: number | string;
}

async function runSql(env: Env, fetcher: Fetcher, sql: string): Promise<SqlRow[]> {
  const response = await fetcher(
    `https://api.cloudflare.com/client/v4/accounts/${encodeURIComponent(env.CF_ACCOUNT_ID ?? "")}/analytics_engine/sql`,
    {
      method: "POST",
      headers: { Authorization: `Bearer ${env.ANALYTICS_API_TOKEN ?? ""}` },
      body: sql,
      signal: AbortSignal.timeout(LIMITS.sqlTimeoutMs),
    },
  );
  if (!response.ok) throw new Error(`Analytics Engine SQL 응답 ${response.status}`);
  const body = (await response.json()) as { data?: unknown };
  if (!Array.isArray(body.data)) throw new Error("Analytics Engine SQL 응답에 data가 없습니다");
  return body.data as SqlRow[];
}

function between(day: string): string {
  return `timestamp >= toDateTime('${day} 00:00:00') AND timestamp < toDateTime('${addDays(day, 1)} 00:00:00')`;
}

/**
 * 하루 한 번 도는 Cron 작업. 전날(UTC) 이벤트를 Analytics Engine SQL API로 집계해 D1 `usage_daily`에 쓴다.
 * `CF_ACCOUNT_ID`, `ANALYTICS_API_TOKEN`, `DB` 중 하나라도 없으면 로그만 남기고 건너뛴다. 같은 날을 다시 돌려도 같은 행을 덮어쓴다.
 */
export async function refreshUsage(env: Env, options: RefreshUsageOptions = {}): Promise<void> {
  if (!env.CF_ACCOUNT_ID || !env.ANALYTICS_API_TOKEN || !env.DB) {
    console.log("사용 통계 집계 건너뜀: CF_ACCOUNT_ID, ANALYTICS_API_TOKEN, DB 바인딩이 모두 필요합니다");
    return;
  }
  const fetcher = options.fetcher ?? ((url, init) => fetch(url, init));
  const day = addDays((options.now ?? new Date()).toISOString().slice(0, 10), -1);
  try {
    const grouped = await runSql(
      env,
      fetcher,
      `SELECT blob1 AS name, blob2 AS feature, COUNT(DISTINCT index1) AS installs, SUM(_sample_interval) AS events ` +
        `FROM ${DATASET} WHERE ${between(day)} GROUP BY name, feature ORDER BY installs DESC LIMIT ${LIMITS.rowsPerDay} FORMAT JSON`,
    );
    const active = await runSql(
      env,
      fetcher,
      `SELECT COUNT(DISTINCT index1) AS installs, SUM(_sample_interval) AS events FROM ${DATASET} WHERE ${between(day)} FORMAT JSON`,
    );
    const rows: { feature: string; installs: number; events: number }[] = grouped.map((r) => ({
      feature: usageKey(String(r.name ?? ""), String(r.feature ?? "")),
      installs: Number(r.installs),
      events: Number(r.events),
    }));
    const total = active[0];
    if (total && Number(total.installs) > 0) {
      rows.push({ feature: ACTIVE_KEY, installs: Number(total.installs), events: Number(total.events) });
    }
    if (rows.length === 0) {
      console.log("사용 통계 집계: 이벤트 없음", day);
      return;
    }
    await env.DB.batch(rows.map((r) => env.DB!.prepare(UPSERT_USAGE).bind(day, r.feature, r.installs, r.events)));
    console.log("사용 통계 집계 완료", day, rows.length);
  } catch (e) {
    console.error("사용 통계 집계 실패", e instanceof Error ? e.message : String(e));
  }
}

/**
 * `GET /admin/usage?days=28`. 어제까지 `days`일의 `usage_daily`를 기능별로 합친다.
 * `reach`는 기능별 설치·일 합계를 활성 설치·일 합계로 나눈 값(하루 평균 도달률)이다. 인증은 호출하는 쪽이 한다.
 */
export async function handleUsage(request: Request, env: Env, now: Date = new Date()): Promise<Response> {
  if (!env.DB) return reply(503, { error: "no_database", message: "D1 바인딩이 없습니다" });
  const raw = new URL(request.url).searchParams.get("days");
  const days = raw === null ? LIMITS.usageDaysDefault : Number(raw);
  if (!Number.isInteger(days) || days < 1 || days > LIMITS.usageDaysMax) {
    return reply(400, { error: "invalid_days", message: `days는 1~${LIMITS.usageDaysMax} 정수입니다` });
  }
  const to = addDays(now.toISOString().slice(0, 10), -1);
  const from = addDays(to, -(days - 1));
  const { results } = await env.DB.prepare(SELECT_USAGE)
    .bind(from, to)
    .all<{ feature: string; installs: number; events: number; days: number }>();
  const activeRow = results.find((r) => r.feature === ACTIVE_KEY);
  const activeInstallDays = Number(activeRow?.installs ?? 0);
  const features = results
    .filter((r) => r.feature !== ACTIVE_KEY)
    .map((r) => ({
      feature: r.feature,
      events: Number(r.events),
      installDays: Number(r.installs),
      reach: activeInstallDays > 0 ? Math.round((Number(r.installs) / activeInstallDays) * 10000) / 10000 : 0,
    }))
    .sort((a, b) => b.reach - a.reach || a.feature.localeCompare(b.feature));
  return reply(200, {
    from,
    to,
    days,
    daysWithData: Number(activeRow?.days ?? 0),
    activeInstallDays,
    events: Number(activeRow?.events ?? 0),
    features,
  });
}
