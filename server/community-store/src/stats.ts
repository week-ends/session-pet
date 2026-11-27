import type { Env } from "./common";

/** 스킨 한 건의 내려받기 수. `total`은 누적, `week`는 최근 7일이다. */
export interface SkinCount {
  total: number;
  week: number;
}

/** `GET /stats` 본문이며 `stats:latest` 값과 같은 모양이다. */
export interface StatsBody {
  generatedAt: string;
  official: Record<string, SkinCount>;
  community: Record<string, SkinCount>;
}

/** 스킨 id를 키로 한 숫자 표. 임의 id가 객체 프로토타입을 건드리지 못하게 Map으로 다룬다. */
type Totals = Map<string, number>;

/** 테스트에서 GitHub 호출을 바꿔 끼우는 자리. */
export type Fetcher = (url: string, init?: RequestInit) => Promise<Response>;

export interface RefreshOptions {
  now?: Date;
  fetcher?: Fetcher;
}

export const STATS_KEY = "stats:latest";

const RELEASE_URL = "https://api.github.com/repos/week-ends/session-pet-skins/releases/tags/skins";
const USER_AGENT = "session-pet-stats";
const GITHUB_TIMEOUT_MS = 10_000;
const SNAPSHOT_LIST_PREFIX = "gh:20";
const SNAPSHOT_KEY = /^gh:(\d{4}-\d{2}-\d{2})$/;
const BASE_PREFIX = "gh:base:";
const SNAPSHOT_TTL_SECONDS = 8 * 24 * 60 * 60;
const WEEK_DAYS = 7;
const ASSET_NAME = /^(.+)\.sessionpet-skin$/;
const STATS_CACHE = "public, max-age=600";

const SELECT_COMMUNITY =
  "SELECT id, SUM(n) AS total, SUM(CASE WHEN day >= ?1 THEN n ELSE 0 END) AS week FROM downloads GROUP BY id";
const UPSERT_DOWNLOAD =
  "INSERT INTO downloads (id, day, n) VALUES (?1, ?2, 1) ON CONFLICT(id, day) DO UPDATE SET n = n + 1";
const UPSERT_FIRST_INSTALL =
  "INSERT INTO downloads (id, day, n) SELECT ?1, ?3, 1 WHERE NOT EXISTS (SELECT 1 FROM skin_installs WHERE skin_id = ?1 AND installer = ?2) " +
  "ON CONFLICT(id, day) DO UPDATE SET n = n + 1";
const INSERT_INSTALL = "INSERT OR IGNORE INTO skin_installs (skin_id, installer, day) VALUES (?1, ?2, ?3)";

function isoOf(now: Date): string {
  return now.toISOString().replace(/\.\d{3}Z$/, "Z");
}

function dayOf(now: Date): string {
  return now.toISOString().slice(0, 10);
}

/** `YYYY-MM-DD`에 일 수를 더한 날짜. */
function addDays(day: string, delta: number): string {
  const t = Date.parse(`${day}T00:00:00Z`) + delta * 24 * 60 * 60 * 1000;
  return new Date(t).toISOString().slice(0, 10);
}

function toRecord(totals: Totals, weeks: Totals): Record<string, SkinCount> {
  return Object.fromEntries([...totals].map(([id, total]) => [id, { total, week: weeks.get(id) ?? 0 }]));
}

function toTotals(value: unknown): Totals {
  const totals: Totals = new Map();
  if (typeof value !== "object" || value === null) return totals;
  for (const [id, n] of Object.entries(value)) {
    if (typeof n === "number" && Number.isFinite(n)) totals.set(id, n);
  }
  return totals;
}

function emptyStats(now: Date): StatsBody {
  return { generatedAt: isoOf(now), official: {}, community: {} };
}

/**
 * GitHub Release의 `<id>.sessionpet-skin` 자산별 `download_count`를 읽는다.
 * 인증 없이 부르며 응답이 200이 아니거나 자산 목록이 없으면 던진다.
 */
async function fetchOfficialCounts(fetcher: Fetcher): Promise<Totals> {
  const response = await fetcher(RELEASE_URL, {
    headers: { "User-Agent": USER_AGENT, Accept: "application/vnd.github+json" },
    signal: AbortSignal.timeout(GITHUB_TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`GitHub 응답 ${response.status}`);
  const release = (await response.json()) as { assets?: { name?: unknown; download_count?: unknown }[] };
  if (!Array.isArray(release.assets)) throw new Error("GitHub 응답에 assets가 없습니다");
  const counts: Totals = new Map();
  for (const asset of release.assets) {
    const m = typeof asset.name === "string" ? ASSET_NAME.exec(asset.name) : null;
    if (m && typeof asset.download_count === "number") counts.set(m[1], asset.download_count);
  }
  return counts;
}

async function listKeys<M>(env: Env, prefix: string): Promise<KVNamespaceListKey<M>[]> {
  const keys: KVNamespaceListKey<M>[] = [];
  let cursor: string | undefined;
  do {
    const page: KVNamespaceListResult<M> = await env.STORE.list<M>({ prefix, cursor });
    keys.push(...page.keys);
    cursor = page.list_complete ? undefined : page.cursor;
  } while (cursor);
  return keys;
}

/** `gh:YYYY-MM-DD` 스냅샷의 날짜를 오래된 순으로 돌려준다. `today` 이후 날짜는 무시한다. */
async function listSnapshotDays(env: Env, today: string): Promise<string[]> {
  const keys = await listKeys<unknown>(env, SNAPSHOT_LIST_PREFIX);
  const days: string[] = [];
  for (const k of keys) {
    const m = SNAPSHOT_KEY.exec(k.name);
    if (m && m[1] <= today) days.push(m[1]);
  }
  return days.sort();
}

async function readSnapshot(env: Env, day: string): Promise<Totals | null> {
  const value = await env.STORE.get<unknown>(`gh:${day}`, "json");
  return value === null ? null : toTotals(value);
}

/**
 * `gh:base:<id>` 보정값을 한 번의 목록 조회로 읽는다. 값은 메타데이터 `{base}`에도 함께 있어 키마다 읽지 않는다.
 * 메타데이터가 없는 키만 값을 따로 읽는다.
 */
async function readBases(env: Env): Promise<Totals> {
  const keys = await listKeys<{ base?: number }>(env, BASE_PREFIX);
  const bases: Totals = new Map();
  for (const k of keys) {
    const id = k.name.slice(BASE_PREFIX.length);
    const fromMeta = k.metadata?.base;
    const base = typeof fromMeta === "number" ? fromMeta : Number(await env.STORE.get(k.name, "text"));
    if (id !== "" && Number.isFinite(base)) bases.set(id, base);
  }
  return bases;
}

/**
 * 공식 상점 숫자를 계산하고 스냅샷과 보정값을 쓴다. KV 쓰기는 스냅샷 1건에 보정이 바뀐 스킨 수를 더한 만큼이다.
 *
 * 누적은 `download_count + gh:base:<id>`다. 이전 스냅샷보다 줄어들면(자산 재업로드로 0부터 다시 셈) 줄어든 만큼을 보정값에 더한다.
 * 주간은 오늘 누적에서 7일 전 스냅샷 누적을 뺀다. 그 날짜가 없으면 가장 오래된 스냅샷을 쓰고, 오늘뿐이면 0이다.
 */
async function computeOfficial(env: Env, now: Date, fetcher: Fetcher): Promise<Record<string, SkinCount>> {
  const today = dayOf(now);
  const raw = await fetchOfficialCounts(fetcher);
  const [existingDays, bases] = await Promise.all([listSnapshotDays(env, today), readBases(env)]);
  const previousDay = existingDays.length > 0 ? existingDays[existingDays.length - 1] : null;
  const previous = previousDay === null ? null : await readSnapshot(env, previousDay);

  const totals: Totals = new Map();
  const changedBases: Totals = new Map();
  for (const [id, count] of raw) {
    let base = bases.get(id) ?? 0;
    let total = count + base;
    const before = previous?.get(id);
    if (before !== undefined && total < before) {
      base += before - total;
      total = before;
      changedBases.set(id, base);
    }
    totals.set(id, total);
  }

  const days = existingDays.includes(today) ? existingDays : [...existingDays, today];
  const target = addDays(today, -WEEK_DAYS);
  const baselineDay = days.includes(target) ? target : days[0];
  let baseline: Totals | null = null;
  if (baselineDay !== today) {
    baseline = baselineDay === previousDay ? previous : await readSnapshot(env, baselineDay);
  }
  const weeks: Totals = new Map();
  for (const [id, total] of totals) {
    weeks.set(id, baseline === null ? 0 : Math.max(0, total - (baseline.get(id) ?? 0)));
  }

  for (const [id, base] of changedBases) {
    await env.STORE.put(`${BASE_PREFIX}${id}`, String(base), { metadata: { base } });
  }
  await env.STORE.put(`gh:${today}`, JSON.stringify(Object.fromEntries(totals)), {
    expirationTtl: SNAPSHOT_TTL_SECONDS,
  });
  return toRecord(totals, weeks);
}

/** D1 `downloads`에서 스킨별 전체 합과 최근 7일 합(오늘 포함 7개 날짜)을 읽는다. 바인딩이 없으면 빈 객체다. */
async function computeCommunity(env: Env, now: Date): Promise<Record<string, SkinCount>> {
  if (!env.DB) return {};
  const weekStart = addDays(dayOf(now), -(WEEK_DAYS - 1));
  const { results } = await env.DB.prepare(SELECT_COMMUNITY)
    .bind(weekStart)
    .all<{ id: string; total: number; week: number }>();
  return Object.fromEntries(results.map((r) => [r.id, { total: Number(r.total), week: Number(r.week) }]));
}

async function readLatest(env: Env): Promise<StatsBody | null> {
  return env.STORE.get<StatsBody>(STATS_KEY, "json");
}

function message(e: unknown): string {
  return e instanceof Error ? e.message : String(e);
}

/** `stats:latest`의 `official` 키에 있는 공식 스킨 id 집합. 하루 한 번 갱신되는 값이며 KV는 읽기만 한다. 공식 `index.json`을 확인하지 못할 때 대체 출처다. */
export async function officialIdsFromStats(env: Env): Promise<Set<string>> {
  const official = (await readLatest(env))?.official;
  return typeof official === "object" && official !== null ? new Set(Object.keys(official)) : new Set();
}

/**
 * 하루 한 번 도는 Cron 작업. 공식·커뮤니티 숫자를 계산해 `stats:latest`에 쓴다.
 * 한쪽 계산이 실패하면 직전 `stats:latest`의 그쪽 값을 그대로 쓴다. KV 쓰기는 `stats:latest` 1건이 기본이다.
 */
export async function refreshStats(env: Env, options: RefreshOptions = {}): Promise<void> {
  const now = options.now ?? new Date();
  const fetcher = options.fetcher ?? ((url, init) => fetch(url, init));
  const previous = await readLatest(env);
  let official = previous?.official ?? {};
  let community = previous?.community ?? {};
  try {
    official = await computeOfficial(env, now, fetcher);
  } catch (e) {
    console.error("공식 내려받기 수 갱신 실패", message(e));
  }
  try {
    community = await computeCommunity(env, now);
  } catch (e) {
    console.error("커뮤니티 내려받기 수 계산 실패", message(e));
  }
  const body: StatsBody = { generatedAt: isoOf(now), official, community };
  await env.STORE.put(STATS_KEY, JSON.stringify(body));
}

/** `GET /stats`. `stats:latest`를 그대로 돌려주고, 없으면 빈 구조에 현재 시각을 담는다. KV는 읽기만 한다. */
export async function handleStats(env: Env, now: Date = new Date()): Promise<Response> {
  const stored = await env.STORE.get(STATS_KEY, "text");
  return new Response(stored ?? JSON.stringify(emptyStats(now)), {
    status: 200,
    headers: { "Content-Type": "application/json", "Cache-Control": STATS_CACHE },
  });
}

/** 스킨 파일을 내려줄 때 D1 `downloads`에 오늘 몫 1을 더한다. 바인딩이 없거나 쓰기에 실패하면 로그만 남긴다. */
export async function countDownload(env: Env, id: string, day: string): Promise<void> {
  if (!env.DB) return;
  try {
    await env.DB.prepare(UPSERT_DOWNLOAD).bind(id, day).run();
  } catch (e) {
    console.error("내려받기 계수 실패", message(e));
  }
}

/**
 * 앱이 받기(설치)로 보낸 요청을 설치당 1회만 `downloads`에 더한다. `installer`는 설치 키 해시다.
 * 같은 설치가 같은 스킨을 다시 받으면 `downloads`는 그대로다. 바인딩이 없거나 쓰기에 실패하면 로그만 남긴다.
 */
export async function countInstall(env: Env, id: string, installer: string, day: string): Promise<void> {
  if (!env.DB) return;
  try {
    await env.DB.batch([
      env.DB.prepare(UPSERT_FIRST_INSTALL).bind(id, installer, day),
      env.DB.prepare(INSERT_INSTALL).bind(id, installer, day),
    ]);
  } catch (e) {
    console.error("받기 계수 실패", message(e));
  }
}
