import { type Env, IP_TOKEN_LENGTH, countToken, ipToken, isoNow, requireAdmin, utcDay } from "./common";
import { randomId } from "./crypto";
import { HttpError, json } from "./http";
import { charCount, cleanMultiline, cleanText } from "./validate";

const LIMITS = {
  bodyBytes: 160 * 1024,
  diagnosticsBytes: 64 * 1024,
  noteChars: 2000,
  contactChars: 100,
  ipDaily: 5,
  daily: 100,
  dailyBytes: 512 * 1024,
  listDefault: 50,
  listMax: 200,
  previewChars: 100,
  slackTimeoutMs: 5000,
};

const TTL_SECONDS = 90 * 24 * 60 * 60;
const COUNT_TTL_SECONDS = 2 * 24 * 60 * 60;
const MIN_TTL_SECONDS = 60;
const PROBLEM_PREFIX = "problem:";
const COUNT_PREFIX = "problem-count:";
const ID_PATTERN = /^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z-[a-z0-9]{10}$/;
const VERSION_PATTERN = /^[0-9]+(\.[0-9]+){0,3}$/;
const ARCH_PATTERN = /^[a-z0-9_]{1,16}$/;

const encoder = new TextEncoder();

/** `problem:<id>` 값. 진단 원문과 처리 상태를 함께 둔다. `expiresAt`은 KV 만료 시각(초)이며 해결 처리로 다시 쓸 때 그대로 넘긴다. */
interface ProblemRecord {
  id: string;
  receivedAt: string;
  expiresAt: number;
  appVersion: string;
  macOS: string;
  arch: string;
  note: string;
  contact: string;
  diagnostics: string;
  resolved: boolean;
  resolvedAt: string | null;
}

/** `problem:<id>` 키의 메타데이터. 목록 조회가 값을 읽지 않고 이것만 쓴다. `note`는 한 줄로 편 앞 100자다. */
interface ProblemMeta {
  appVersion: string;
  macOS: string;
  arch: string;
  note: string;
  hasContact: boolean;
  resolved: boolean;
}

/** `problem-count:<날짜>` 값. 그날 접수 한 건마다 붙인 IP 조각과 저장한 바이트 합계다. */
interface DayCount {
  ips: string;
  bytes: number;
}

type Body = Record<string, unknown>;

function invalid(message: string): never {
  throw new HttpError(400, "invalid_field", message);
}

function stringField(body: Body, key: string, required: boolean): string {
  const raw = body[key];
  if (raw === undefined || raw === null) {
    if (required) invalid(`${key}가 필요합니다`);
    return "";
  }
  if (typeof raw !== "string") invalid(`${key}는 문자열이어야 합니다`);
  return raw;
}

function versionField(body: Body, key: string): string {
  const value = cleanText(stringField(body, key, true));
  if (value.length > 20 || !VERSION_PATTERN.test(value)) invalid(`${key} 형식이 올바르지 않습니다`);
  return value;
}

function prefixChars(s: string, n: number): string {
  return Array.from(s).slice(0, n).join("");
}

function oneLine(s: string): string {
  return s.replace(/\s+/g, " ").trim();
}

/** `20261119T051233Z` 형식의 UTC 시각. 사전순이 시간순과 같다. */
function compactTime(iso: string): string {
  return iso.replace(/[-:]/g, "");
}

function receivedAtOf(id: string): string {
  const m = ID_PATTERN.exec(id);
  return m ? `${m[1]}-${m[2]}-${m[3]}T${m[4]}:${m[5]}:${m[6]}Z` : "";
}

function metaOf(record: ProblemRecord): ProblemMeta {
  return {
    appVersion: record.appVersion,
    macOS: record.macOS,
    arch: record.arch,
    note: prefixChars(oneLine(record.note), LIMITS.previewChars),
    hasContact: record.contact !== "",
    resolved: record.resolved,
  };
}

async function readBody(request: Request): Promise<Body> {
  const type = (request.headers.get("Content-Type") ?? "").toLowerCase();
  if (!type.startsWith("application/json")) {
    throw new HttpError(415, "unsupported_media_type", "application/json으로 보내 주세요");
  }
  const lengthHeader = request.headers.get("Content-Length");
  if (lengthHeader === null) throw new HttpError(411, "length_required", "Content-Length가 필요합니다");
  const length = Number(lengthHeader);
  if (!Number.isSafeInteger(length) || length < 0) throw new HttpError(400, "invalid_json", "Content-Length가 올바르지 않습니다");
  const tooLarge = new HttpError(413, "too_large", `요청이 너무 큽니다. 본문은 ${LIMITS.bodyBytes / 1024}KB까지입니다`);
  if (length > LIMITS.bodyBytes) throw tooLarge;
  const bytes = await request.arrayBuffer();
  if (bytes.byteLength > LIMITS.bodyBytes) throw tooLarge;
  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(bytes));
  } catch {
    throw new HttpError(400, "invalid_json", "JSON 본문을 읽지 못했습니다");
  }
  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
    throw new HttpError(400, "invalid_json", "JSON 객체를 보내 주세요");
  }
  return parsed as Body;
}

/**
 * 그날 계수를 읽어 한도를 확인하고 이번 건을 더해 쓴다. 같은 키 쓰기는 초당 1회라 실패하면 1.1초 뒤 다시 읽고 한 번 더 쓴다.
 * 두 번 다 쓰지 못하면 503이다. 계수를 먼저 써야 한도를 넘는 연속 요청이 저장까지 가지 않는다.
 */
async function reserve(env: Env, request: Request, size: number): Promise<void> {
  const today = utcDay();
  const key = COUNT_PREFIX + today;
  const token = await ipToken(env, `problem:${today}`, request);
  for (let attempt = 0; attempt < 2; attempt++) {
    const count = (await env.STORE.get<DayCount>(key, "json")) ?? { ips: "", bytes: 0 };
    if (count.ips.length / IP_TOKEN_LENGTH >= LIMITS.daily) {
      throw new HttpError(429, "daily_limit", `오늘 문제 신고가 전체 ${LIMITS.daily}건에 도달했습니다. 내일 다시 시도해 주세요`);
    }
    if (countToken(count.ips, token) >= LIMITS.ipDaily) {
      throw new HttpError(429, "ip_daily_limit", `한 곳에서 하루 ${LIMITS.ipDaily}건까지 신고할 수 있습니다`);
    }
    if (count.bytes + size > LIMITS.dailyBytes) {
      throw new HttpError(429, "daily_limit", `오늘 받을 수 있는 신고 용량 ${LIMITS.dailyBytes / 1024}KB를 넘었습니다. 내일 다시 시도해 주세요`);
    }
    const next: DayCount = { ips: count.ips + token, bytes: count.bytes + size };
    try {
      await env.STORE.put(key, JSON.stringify(next), { expirationTtl: COUNT_TTL_SECONDS });
      return;
    } catch (e) {
      console.error("신고 계수 쓰기 실패", attempt + 1, e instanceof Error ? e.message : String(e));
      if (attempt === 0) await new Promise((r) => setTimeout(r, 1100));
    }
  }
  throw new HttpError(503, "busy", "잠시 뒤 다시 시도해 주세요");
}

/** Slack mrkdwn에서 링크·멘션으로 읽히지 않게 `&`, `<`, `>`를 바꾼다. */
function slackEscape(s: string): string {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

/** `SLACK_WEBHOOK_URL`이 있으면 접수 한 줄을 Incoming Webhook으로 보낸다. 실패는 로그만 남기고 접수 결과에 영향을 주지 않는다. */
async function notifySlack(env: Env, record: ProblemRecord): Promise<void> {
  const hook = (env.SLACK_WEBHOOK_URL ?? "").trim();
  if (hook === "") return;
  const note = prefixChars(oneLine(record.note), LIMITS.previewChars) || "(설명 없음)";
  const text = slackEscape(
    `SessionPet 문제 신고 · 앱 ${record.appVersion} · macOS ${record.macOS} (${record.arch}) · ${note} · id ${record.id}`,
  );
  try {
    const res = await fetch(hook, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ text }),
      signal: AbortSignal.timeout(LIMITS.slackTimeoutMs),
    });
    if (!res.ok) console.error("Slack 알림 실패", res.status);
    await res.body?.cancel();
  } catch (e) {
    console.error("Slack 알림 실패", e instanceof Error ? e.message : String(e));
  }
}

/** POST /problem-report. 검증해 `problem:<id>`에 90일 만료로 저장하고 `{id}`를 돌려준다. */
export async function handleProblemReport(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const body = await readBody(request);
  const appVersion = versionField(body, "appVersion");
  const macOS = versionField(body, "macOS");
  const arch = cleanText(stringField(body, "arch", true));
  if (!ARCH_PATTERN.test(arch)) invalid("arch 형식이 올바르지 않습니다");
  const diagnostics = cleanMultiline(stringField(body, "diagnostics", true));
  if (diagnostics === "") invalid("diagnostics가 비어 있습니다");
  if (encoder.encode(diagnostics).length > LIMITS.diagnosticsBytes) {
    throw new HttpError(413, "too_large", `진단 정보는 ${LIMITS.diagnosticsBytes / 1024}KB까지입니다`);
  }
  const note = cleanMultiline(stringField(body, "note", false));
  if (charCount(note) > LIMITS.noteChars) invalid(`note는 ${LIMITS.noteChars}자까지입니다`);
  const contact = cleanText(stringField(body, "contact", false));
  if (charCount(contact) > LIMITS.contactChars) invalid(`contact는 ${LIMITS.contactChars}자까지입니다`);

  const receivedAt = isoNow();
  const record: ProblemRecord = {
    id: `${compactTime(receivedAt)}-${randomId(10)}`,
    receivedAt,
    expiresAt: Math.floor(Date.now() / 1000) + TTL_SECONDS,
    appVersion,
    macOS,
    arch,
    note,
    contact,
    diagnostics,
    resolved: false,
    resolvedAt: null,
  };
  const value = JSON.stringify(record);
  await reserve(env, request, encoder.encode(value).length);
  await env.STORE.put(PROBLEM_PREFIX + record.id, value, { expiration: record.expiresAt, metadata: metaOf(record) });
  ctx.waitUntil(notifySlack(env, record));
  return json(201, { id: record.id });
}

/** GET /admin/problems?limit=50. 최근 접수부터 `limit`건을 메타데이터로만 돌려준다. */
export async function handleProblemList(request: Request, env: Env): Promise<Response> {
  await requireAdmin(request, env);
  const raw = new URL(request.url).searchParams.get("limit");
  const limit = raw === null ? LIMITS.listDefault : Number(raw);
  if (!Number.isInteger(limit) || limit < 1 || limit > LIMITS.listMax) invalid(`limit은 1~${LIMITS.listMax}이어야 합니다`);

  const keys: { name: string; metadata: ProblemMeta | undefined }[] = [];
  let cursor: string | undefined;
  do {
    const page: KVNamespaceListResult<ProblemMeta> = await env.STORE.list<ProblemMeta>({ prefix: PROBLEM_PREFIX, cursor });
    for (const k of page.keys) keys.push({ name: k.name, metadata: k.metadata });
    cursor = page.list_complete ? undefined : page.cursor;
  } while (cursor);

  keys.sort((a, b) => (a.name < b.name ? 1 : a.name > b.name ? -1 : 0));
  const problems = keys.slice(0, limit).map((k) => {
    const id = k.name.slice(PROBLEM_PREFIX.length);
    return { id, receivedAt: receivedAtOf(id), ...k.metadata };
  });
  const open = keys.filter((k) => k.metadata?.resolved !== true).length;
  return json(200, { total: keys.length, open, problems });
}

async function readProblem(env: Env, id: string): Promise<ProblemRecord> {
  const notFound = new HttpError(404, "not_found", "신고가 없습니다");
  if (!ID_PATTERN.test(id)) throw notFound;
  const record = await env.STORE.get<ProblemRecord>(PROBLEM_PREFIX + id, "json");
  if (!record) throw notFound;
  return record;
}

/** GET /admin/problems/<id>. 저장한 신고 전체를 돌려준다. */
export async function handleProblemGet(request: Request, env: Env, id: string): Promise<Response> {
  await requireAdmin(request, env);
  return json(200, await readProblem(env, id));
}

/** POST /admin/problems/<id>/resolve. 해결로 표시한다. 이미 해결이면 그대로 돌려준다. 만료 시각은 처음 값을 유지한다. */
export async function handleProblemResolve(request: Request, env: Env, id: string): Promise<Response> {
  await requireAdmin(request, env);
  const record = await readProblem(env, id);
  if (!record.resolved) {
    record.resolved = true;
    record.resolvedAt = isoNow();
    const expiration = Math.max(record.expiresAt, Math.floor(Date.now() / 1000) + MIN_TTL_SECONDS);
    await env.STORE.put(PROBLEM_PREFIX + id, JSON.stringify(record), { expiration, metadata: metaOf(record) });
  }
  return json(200, { id, resolved: true, resolvedAt: record.resolvedAt });
}
