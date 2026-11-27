import { type BoardImageInfo, inspectImage, stripMetadata } from "./boardImage";
import { type Env, clientIp, requireAdmin, utcDay } from "./common";
import { randomId, sha256Hex } from "./crypto";
import { HttpError, json } from "./http";
import { charCount, cleanMultiline, cleanText } from "./validate";

/** 앱이 작성란에 먼저 보여 주는 태그. 목록 순서 그대로 쓴다. */
export const DEFAULT_TAGS = ["스킨", "기능제안", "질문", "버그"];

/** 정리한 태그를 저장 키로 바꾸는 별칭. 분야 표시 이름으로 적어도 같은 분야에 모이게 한다. */
export const TAG_ALIASES: ReadonlyMap<string, string> = new Map([["의견", "기능제안"]]);

/** 운영자 답글의 작성자 id와 이름. 설치 키 해시(64자 16진수)와 겹치지 않는다. */
export const OFFICIAL_AUTHOR = { id: "admin", name: "운영자", ipHash: "admin" };

export const BOARD_LIMITS = {
  bodyChars: 1000,
  replyChars: 500,
  nameChars: 20,
  tagChars: 20,
  tagsPerPost: 5,
  filterTags: 10,
  images: 4,
  imageBytes: 5 * 1024 * 1024,
  formOverhead: 64 * 1024,
  jsonBytes: 8 * 1024,
  imageBytesDaily: 1024 * 1024 * 1024,
  imageBytesStored: 8 * 1024 * 1024 * 1024,
  imageUploadsDaily: 600,
  reportsPerDay: 30,
  reportsPerIpDay: 60,
  reportsToHide: 3,
  likesPerIpDay: 300,
  tagsCache: "public, max-age=60",
  countCache: "public, max-age=15",
  pageDefault: 20,
  pageMax: 50,
  repliesPage: 50,
  countCap: 99,
  popularTags: 20,
  popularDays: 30,
  adminListMax: 200,
  previewChars: 100,
  popularOffsetMax: 200,
};

/** 작성 속도 제한. 설치(X-Board-Key)별 1분·24시간, IP별 UTC 하루, 전체 24시간 건수다. `attemptsPerIpDay`는 검증에 실패한 요청까지 센 IP별 UTC 하루 시도 횟수다. */
interface Quota {
  label: string;
  perMinute: number;
  perDay: number;
  perIpDay: number;
  daily: number;
  attemptsPerIpDay: number;
}

export const POST_QUOTA: Quota = { label: "글", perMinute: 3, perDay: 20, perIpDay: 60, daily: 500, attemptsPerIpDay: 120 };
export const REPLY_QUOTA: Quota = { label: "답글", perMinute: 10, perDay: 200, perIpDay: 400, daily: 3000, attemptsPerIpDay: 800 };

export const VISIBLE = "('visible', 'kept')";
const KEY_HEADER = "X-Board-Key";
const KEY_PATTERN = /^[A-Za-z0-9_-]{43}$/;
const TAG_PATTERN = /^[\p{L}\p{N}_-]+$/u;
export const ID_PATTERN = /^[1-9][0-9]{0,15}$/;
const IMAGE_KEY = /^[a-z0-9]{16}\.(png|jpg|gif|webp)$/;
const IMAGE_CACHE = "public, max-age=86400";
const IMAGE_KV_PREFIX = "board-media/";
const IMAGE_UPLOAD_ACTION = "image_upload";
const MINUTE_MS = 60_000;
export const DAY_MS = 86_400_000;

type Table = "board_posts" | "board_replies";
type Body = Record<string, unknown>;

export interface PostRow {
  id: number;
  author_id: string;
  author_name: string;
  body: string;
  created_at: string;
  reply_count: number;
  like_count: number;
  liked: number;
  saved: number;
  mine: number;
  status: PostStatus;
}

/** 글 진행 표시. 운영자가 반영했다고 표시한 글만 `done`이고 나머지는 null이다. */
export type PostStatus = "done" | null;

interface ReplyRow {
  id: number;
  author_id: string;
  author_name: string;
  body: string;
  created_at: string;
}

/**
 * 목록·상세 응답의 글 한 건. `author.tag`는 같은 설치가 쓴 글을 구분하는 6자 표시다.
 * `saved`·`mine`은 요청한 설치 기준이다. `community`는 첫 태그가 운영자 지정 커뮤니티일 때만 있다. `status`는 관리자만 바꾼다.
 */
export interface PostView {
  id: number;
  author: { name: string; tag: string };
  body: string;
  createdAt: string;
  tags: string[];
  images: { path: string; type: string; width: number; height: number; size: number }[];
  replyCount: number;
  likeCount: number;
  liked: boolean;
  saved: boolean;
  mine: boolean;
  status: PostStatus;
  community?: { name: string; emoji: string };
}

/** 답글 한 건. `official`은 관리자 API로 단 운영자 답글일 때만 true다. */
export interface ReplyView {
  id: number;
  author: { name: string; tag: string };
  body: string;
  createdAt: string;
  official: boolean;
}

export function invalid(message: string): never {
  throw new HttpError(400, "invalid_field", message);
}

export function notFound(): never {
  throw new HttpError(404, "not_found", "글이 없습니다");
}

export function isoAt(ms: number): string {
  return new Date(ms).toISOString().replace(/\.\d{3}Z$/, "Z");
}

export function idAt(ms: number): number {
  return ms * 1000;
}

let lastId = 0;

/** 글·답글 id. 밀리초 시각 × 1000에 0~999 난수를 더하고, 같은 isolate 안에서는 직전 id보다 크게 해 작성 순서와 같게 한다. 2255년까지 2^53 안이다. */
export function newId(nowMs: number): number {
  lastId = Math.max(idAt(nowMs) + (crypto.getRandomValues(new Uint16Array(1))[0] % 1000), lastId + 1);
  return lastId;
}

function parseId(raw: string): number {
  if (!ID_PATTERN.test(raw)) notFound();
  const id = Number(raw);
  if (!Number.isSafeInteger(id)) notFound();
  return id;
}

export function boardDb(env: Env): D1Database {
  if (!env.DB) throw new HttpError(503, "board_unavailable", "게시판이 아직 준비되지 않았습니다");
  return env.DB;
}

function only(request: Request, method: "GET" | "POST"): void {
  if (request.method !== method) throw new HttpError(405, "method_not_allowed", `${method}만 받습니다`);
}

/** `X-Board-Key`(앱 설치마다 만든 32바이트 난수의 base64url)를 해시한 작성자 id. 헤더가 없으면 null. */
export async function callerOf(request: Request): Promise<string | null> {
  const raw = request.headers.get(KEY_HEADER);
  if (raw === null || raw === "") return null;
  if (!KEY_PATTERN.test(raw)) throw new HttpError(400, "invalid_board_key", `${KEY_HEADER} 형식이 올바르지 않습니다`);
  return sha256Hex(`board-author\n${raw}`);
}

export async function requireCaller(request: Request): Promise<string> {
  const author = await callerOf(request);
  if (!author) throw new HttpError(401, "board_key_required", `${KEY_HEADER}가 필요합니다`);
  return author;
}

/** IPv6는 앞 64비트(/64)만 남겨 같은 가입자 대역을 한 곳으로 묶는다. IPv4와 IPv4 매핑 주소는 그대로 두고, 읽지 못하는 값도 그대로 둔다. */
export function ipNetwork(ip: string): string {
  const raw = ip.split("%")[0];
  if (!raw.includes(":")) return ip;
  const mapped = /^::ffff:(\d{1,3}(?:\.\d{1,3}){3})$/i.exec(raw);
  if (mapped) return mapped[1];
  const halves = raw.split("::");
  if (halves.length > 2) return ip;
  const left = halves[0] === "" ? [] : halves[0].split(":");
  const right = halves.length === 2 && halves[1] !== "" ? halves[1].split(":") : [];
  const fill = 8 - left.length - right.length;
  if (halves.length === 1 ? left.length !== 8 : fill < 1) return ip;
  const groups = [...left, ...Array.from({ length: halves.length === 2 ? fill : 0 }, () => "0"), ...right];
  if (groups.length !== 8 || !groups.every((g) => /^[0-9a-f]{1,4}$/i.test(g))) return ip;
  return `${groups.slice(0, 4).map((g) => parseInt(g, 16).toString(16)).join(":")}::/64`;
}

/** IP 원문 대신 저장하는 해시. UTC 날짜와 `ADMIN_TOKEN`을 솔트로 섞어 날이 바뀌면 이어지지 않는다. IPv6는 /64 단위로 묶는다. */
export async function ipHashOf(env: Env, request: Request): Promise<string> {
  return (await sha256Hex(`board:${utcDay()}\n${env.ADMIN_TOKEN ?? ""}\n${ipNetwork(clientIp(request))}`)).slice(0, 16);
}

/** 요청 한 건(`step` 기본 1)을 시도 횟수에 올린다. 검증에 실패할 요청도 센다. 올리면 한도를 넘게 되면 올리지 않고 false다. */
async function countAttempt(db: D1Database, ip: string, action: string, limit: number, step = 1): Promise<boolean> {
  const row = await db
    .prepare(
      "INSERT INTO board_attempts (ip_hash, action, day, n) VALUES (?1, ?2, ?3, ?5) " +
        "ON CONFLICT (ip_hash, action) DO UPDATE SET n = n + ?5 WHERE n + ?5 <= ?4 RETURNING n",
    )
    .bind(ip, action, utcDay(), limit, step)
    .first<{ n: number }>();
  return row !== null;
}

/** 이미지 업로드 총량을 UTC 하루 단위 전체 카운터에 올린다. KV 무료 쓰기 한도를 지키려고 넘으면 429다. 행의 키에 날짜가 들어가 날이 바뀌면 새로 센다. */
async function requireImageUploads(db: D1Database, count: number): Promise<void> {
  const counter = `board-image:${utcDay()}`;
  if (!(await countAttempt(db, counter, IMAGE_UPLOAD_ACTION, BOARD_LIMITS.imageUploadsDaily, count))) {
    throw new HttpError(429, "image_upload_daily_limit", "오늘 이미지 업로드 한도를 넘었습니다. 이미지를 빼고 올리거나 내일 다시 시도해 주세요");
  }
}

export async function requireAttempt(db: D1Database, ip: string, action: string, limit: number, code: string, message: string): Promise<void> {
  if (!(await countAttempt(db, ip, action, limit))) throw new HttpError(429, code, message);
}

/** 어제까지의 IP 시도 횟수 행을 지운다. Cron이 하루 한 번 부른다. */
export async function purgeBoardAttempts(env: Env): Promise<void> {
  if (!env.DB) return;
  try {
    await env.DB.prepare("DELETE FROM board_attempts WHERE day < ?1").bind(utcDay()).run();
  } catch (e) {
    console.error("게시판 시도 횟수 정리 실패", e instanceof Error ? e.message : String(e));
  }
}

/** 태그 하나를 정리한다. NFC, 제어 문자 제거, 앞의 `#` 제거, 소문자, 별칭(`TAG_ALIASES`) 치환. 빈 값이면 null이고 형식이 틀리면 400이다. */
export function normalizeTag(raw: string): string | null {
  const tag = cleanText(raw).replace(/^#+/, "").toLowerCase();
  if (tag === "") return null;
  if (charCount(tag) > BOARD_LIMITS.tagChars || !TAG_PATTERN.test(tag)) {
    invalid(`태그는 글자·숫자·_·-로 ${BOARD_LIMITS.tagChars}자까지입니다`);
  }
  return TAG_ALIASES.get(tag) ?? tag;
}

/** 쉼표나 공백으로 나눈 태그 목록. 중복은 한 번만 남기고 순서를 지킨다. */
export function parseTagList(raw: string, min: number, max: number): string[] {
  const tags: string[] = [];
  for (const part of raw.split(/[,\s]+/)) {
    const tag = normalizeTag(part);
    if (tag !== null && !tags.includes(tag)) tags.push(tag);
  }
  if (tags.length < min || tags.length > max) invalid(`태그는 ${min}~${max}개여야 합니다`);
  return tags;
}

const RESERVED_NAMES: ReadonlySet<string> = new Set([
  "운영자", "운영진", "운영팀", "관리자", "공식", "admin", "administrator", "moderator", "official", "staff",
]);
const RESERVED_BRAND = "sessionpet";
const RESERVED_BRAND_SUFFIXES: ReadonlySet<string> = new Set([
  "", "운영", "운영자", "운영진", "운영팀", "관리", "관리자", "공식", "팀", "team", "admin", "official", "staff",
]);

/** 운영 이름과 헷갈리는 별칭인지. NFKC로 맞추고 소문자로 바꾼 뒤 공백·기호·보이지 않는 문자를 모두 지운 값으로 견준다. */
export function isReservedName(name: string): boolean {
  const key = name.normalize("NFKC").toLowerCase().replace(/[^\p{L}\p{N}]/gu, "");
  if (RESERVED_NAMES.has(key)) return true;
  return key.startsWith(RESERVED_BRAND) && RESERVED_BRAND_SUFFIXES.has(key.slice(RESERVED_BRAND.length));
}

function authorName(raw: string): string {
  const name = cleanText(raw);
  const n = charCount(name);
  if (n < 1 || n > BOARD_LIMITS.nameChars) invalid(`별칭(authorName)은 1~${BOARD_LIMITS.nameChars}자여야 합니다`);
  if (isReservedName(name)) throw new HttpError(400, "reserved_name", "사용할 수 없는 별칭(authorName)입니다");
  return name;
}

function bodyText(raw: string, max: number): string {
  const body = cleanMultiline(raw);
  const n = charCount(body);
  if (n < 1 || n > max) invalid(`본문(body)은 1~${max}자여야 합니다`);
  return body;
}

export function stringOf(value: unknown, key: string): string {
  if (value === undefined || value === null) return "";
  if (typeof value !== "string") invalid(`${key}는 문자열이어야 합니다`);
  return value;
}

function contentLength(request: Request, max: number, label: string): void {
  const header = request.headers.get("Content-Length");
  if (header === null) throw new HttpError(411, "length_required", "Content-Length가 필요합니다");
  const length = Number(header);
  if (!Number.isSafeInteger(length) || length < 0) invalid("Content-Length가 올바르지 않습니다");
  if (length > max) throw new HttpError(413, "too_large", `요청이 너무 큽니다. ${label}`);
}

export async function readJson(request: Request): Promise<Body> {
  const type = (request.headers.get("Content-Type") ?? "").toLowerCase();
  if (!type.startsWith("application/json")) {
    throw new HttpError(415, "unsupported_media_type", "application/json으로 보내 주세요");
  }
  contentLength(request, BOARD_LIMITS.jsonBytes, `본문은 ${BOARD_LIMITS.jsonBytes / 1024}KB까지입니다`);
  const bytes = await request.arrayBuffer();
  if (bytes.byteLength > BOARD_LIMITS.jsonBytes) {
    throw new HttpError(413, "too_large", `요청이 너무 큽니다. 본문은 ${BOARD_LIMITS.jsonBytes / 1024}KB까지입니다`);
  }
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

interface Windows {
  minute: number;
  day: number;
  ipDay: number;
}

function windowsAt(now: number): Windows {
  return { minute: idAt(now - MINUTE_MS), day: idAt(now - DAY_MS), ipDay: idAt(Date.parse(`${utcDay()}T00:00:00Z`)) };
}

const QUOTA_SQL: Record<Table, string> = {
  board_posts:
    "SELECT (SELECT COUNT(*) FROM board_posts WHERE author_id = ?1 AND id >= ?2) AS minute, " +
    "(SELECT COUNT(*) FROM board_posts WHERE author_id = ?1 AND id >= ?3) AS day, " +
    "(SELECT COUNT(*) FROM board_posts WHERE ip_hash = ?4 AND id >= ?5) AS ip, " +
    "(SELECT COUNT(*) FROM board_posts WHERE id >= ?3) AS total",
  board_replies:
    "SELECT (SELECT COUNT(*) FROM board_replies WHERE author_id = ?1 AND id >= ?2) AS minute, " +
    "(SELECT COUNT(*) FROM board_replies WHERE author_id = ?1 AND id >= ?3) AS day, " +
    "(SELECT COUNT(*) FROM board_replies WHERE ip_hash = ?4 AND id >= ?5) AS ip, " +
    "(SELECT COUNT(*) FROM board_replies WHERE id >= ?3) AS total",
};

/** 한도를 넘었으면 어느 한도인지 밝혀 429를 던진다. 저장 문장도 같은 조건을 다시 걸어 동시 요청이 한도를 넘지 못하게 한다. */
async function checkQuota(db: D1Database, table: Table, quota: Quota, author: string, ip: string, now: number): Promise<void> {
  const w = windowsAt(now);
  const row = await db
    .prepare(QUOTA_SQL[table])
    .bind(author, w.minute, w.day, ip, w.ipDay)
    .first<{ minute: number; day: number; ip: number; total: number }>();
  if (!row) return;
  if (row.minute >= quota.perMinute) {
    throw new HttpError(429, "minute_limit", `${quota.label}은 1분에 ${quota.perMinute}개까지 쓸 수 있습니다. 잠시 뒤 다시 시도해 주세요`);
  }
  if (row.day >= quota.perDay) {
    throw new HttpError(429, "install_daily_limit", `${quota.label}은 하루 ${quota.perDay}개까지 쓸 수 있습니다`);
  }
  if (row.ip >= quota.perIpDay) {
    throw new HttpError(429, "ip_daily_limit", `한 곳에서 하루 ${quota.label} ${quota.perIpDay}개까지 쓸 수 있습니다`);
  }
  if (row.total >= quota.daily) {
    throw new HttpError(429, "daily_limit", `오늘 게시판 ${quota.label}이 전체 ${quota.daily}개에 도달했습니다. 내일 다시 시도해 주세요`);
  }
}

const INSERT_POST =
  "INSERT INTO board_posts (id, author_id, author_name, ip_hash, body, created_at) " +
  "SELECT ?1, ?2, ?3, ?4, ?5, ?6 " +
  "WHERE (SELECT COUNT(*) FROM board_posts WHERE author_id = ?2 AND id >= ?7) < ?8 " +
  "AND (SELECT COUNT(*) FROM board_posts WHERE author_id = ?2 AND id >= ?9) < ?10 " +
  "AND (SELECT COUNT(*) FROM board_posts WHERE ip_hash = ?4 AND id >= ?11) < ?12 " +
  "AND (SELECT COUNT(*) FROM board_posts WHERE id >= ?9) < ?13";

const INSERT_TAG =
  "INSERT INTO board_post_tags (tag, post_id, position) SELECT ?1, ?2, ?3 " +
  "WHERE EXISTS (SELECT 1 FROM board_posts WHERE id = ?2 AND author_id = ?4)";

const INSERT_IMAGE =
  "INSERT INTO board_images (key, post_id, position, content_type, size, width, height, created_at) " +
  "SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8 WHERE EXISTS (SELECT 1 FROM board_posts WHERE id = ?2 AND author_id = ?9)";

const INSERT_REPLY =
  "INSERT INTO board_replies (id, post_id, author_id, author_name, ip_hash, body, created_at) " +
  "SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7 " +
  `WHERE EXISTS (SELECT 1 FROM board_posts WHERE id = ?2 AND state IN ${VISIBLE}) ` +
  "AND (SELECT COUNT(*) FROM board_replies WHERE author_id = ?3 AND id >= ?8) < ?9 " +
  "AND (SELECT COUNT(*) FROM board_replies WHERE author_id = ?3 AND id >= ?10) < ?11 " +
  "AND (SELECT COUNT(*) FROM board_replies WHERE ip_hash = ?5 AND id >= ?12) < ?13 " +
  "AND (SELECT COUNT(*) FROM board_replies WHERE id >= ?10) < ?14";

const BUMP_REPLY_COUNT =
  "UPDATE board_posts SET reply_count = reply_count + 1 WHERE id = ?1 AND EXISTS (SELECT 1 FROM board_replies WHERE id = ?2 AND post_id = ?1)";

const RECOUNT_REPLIES =
  "UPDATE board_posts SET reply_count = (SELECT COUNT(*) FROM board_replies r WHERE r.post_id = board_posts.id " +
  `AND r.state IN ${VISIBLE}) WHERE id = (SELECT post_id FROM board_replies WHERE id = ?1)`;

const DROP_REPLY_COUNT =
  "UPDATE board_posts SET reply_count = reply_count - 1 WHERE reply_count > 0 AND " +
  `id = (SELECT post_id FROM board_replies WHERE id = ?1 AND state IN ${VISIBLE})`;

/** 글 열 목록. `?1`은 요청한 설치의 작성자 id이고 뒤에 오는 `?`는 2번부터 매겨진다. */
export const POST_COLUMNS =
  "p.id, p.author_id, p.author_name, p.body, p.created_at, p.reply_count, p.like_count, p.status, " +
  "EXISTS (SELECT 1 FROM board_likes l WHERE l.post_id = p.id AND l.author_id = ?1) AS liked, " +
  "EXISTS (SELECT 1 FROM saves s WHERE s.author_id = ?1 AND s.kind = 'post' AND s.target = CAST(p.id AS TEXT)) AS saved, " +
  "(p.author_id = ?1) AS mine";

export function marks(n: number): string {
  return Array.from({ length: n }, () => "?").join(", ");
}

export function authorView(id: string, name: string): { name: string; tag: string } {
  return { name, tag: id.slice(0, 6) };
}

/** 글 행에 태그, 이미지, 첫 태그의 운영자 지정 커뮤니티를 붙인다. 행 순서를 그대로 지킨다. */
export async function hydrate(db: D1Database, rows: PostRow[]): Promise<PostView[]> {
  if (rows.length === 0) return [];
  const ids = rows.map((r) => r.id);
  const [tags, images, communities] = await Promise.all([
    db
      .prepare(`SELECT post_id, tag FROM board_post_tags WHERE post_id IN (${marks(ids.length)}) ORDER BY post_id, position`)
      .bind(...ids)
      .all<{ post_id: number; tag: string }>(),
    db
      .prepare(
        "SELECT post_id, key, content_type, size, width, height FROM board_images " +
          `WHERE post_id IN (${marks(ids.length)}) ORDER BY post_id, position`,
      )
      .bind(...ids)
      .all<{ post_id: number; key: string; content_type: string; size: number; width: number; height: number }>(),
    db
      .prepare("SELECT tag, name, emoji FROM board_communities WHERE state = 'visible'")
      .all<{ tag: string; name: string; emoji: string }>(),
  ]);
  const official = new Map(communities.results.map((c) => [c.tag, { name: c.name, emoji: c.emoji }]));
  return rows.map((r) => {
    const postTags = tags.results.filter((t) => t.post_id === r.id).map((t) => t.tag);
    const community = postTags.length > 0 ? official.get(postTags[0]) : undefined;
    return {
      id: r.id,
      author: authorView(r.author_id, r.author_name),
      body: r.body,
      createdAt: r.created_at,
      tags: postTags,
      images: images.results
        .filter((i) => i.post_id === r.id)
        .map((i) => ({ path: `board/images/${i.key}`, type: i.content_type, width: i.width, height: i.height, size: i.size })),
      replyCount: r.reply_count,
      likeCount: r.like_count,
      liked: r.liked === 1,
      saved: r.saved === 1,
      mine: r.mine === 1,
      status: r.status,
      ...(community ? { community } : {}),
    };
  });
}

interface ListOptions {
  tags: string[];
  before: number | null;
  limit: number;
  me: string;
}

async function listPosts(db: D1Database, o: ListOptions): Promise<PostRow[]> {
  const where = [`p.state IN ${VISIBLE}`];
  const binds: unknown[] = [o.me];
  if (o.before !== null) {
    where.push("p.id < ?");
    binds.push(o.before);
  }
  if (o.tags.length > 0) {
    where.push(`p.id IN (SELECT post_id FROM board_post_tags WHERE tag IN (${marks(o.tags.length)}))`);
    binds.push(...o.tags);
  }
  binds.push(o.limit);
  const sql = `SELECT ${POST_COLUMNS} FROM board_posts p WHERE ${where.join(" AND ")} ORDER BY p.id DESC LIMIT ?`;
  return (await db.prepare(sql).bind(...binds).all<PostRow>()).results;
}

async function postById(db: D1Database, id: number, me: string): Promise<PostView | null> {
  const row = await db
    .prepare(`SELECT ${POST_COLUMNS} FROM board_posts p WHERE p.id = ? AND p.state IN ${VISIBLE}`)
    .bind(me, id)
    .first<PostRow>();
  if (!row) return null;
  return (await hydrate(db, [row]))[0];
}

export function intParam(url: URL, key: string, fallback: number, min: number, max: number): number {
  const raw = url.searchParams.get(key);
  if (raw === null || raw === "") return fallback;
  const n = Number(raw);
  if (!Number.isInteger(n) || n < min || n > max) invalid(`${key}는 ${min}~${max}이어야 합니다`);
  return n;
}

export function cursorParam(url: URL, key: string): number | null {
  const raw = url.searchParams.get(key);
  if (raw === null || raw === "") return null;
  if (!ID_PATTERN.test(raw) || !Number.isSafeInteger(Number(raw))) invalid(`${key} 형식이 올바르지 않습니다`);
  return Number(raw);
}

function tagsParam(url: URL): string[] {
  return parseTagList(url.searchParams.get("tags") ?? "", 0, BOARD_LIMITS.filterTags);
}

/**
 * 인기순 목록. 최근 30일 글을 `좋아요 수 + 2 × 다른 설치가 단 답글 수` 내림차순, 같으면 id 내림차순으로 고른다. `offset`은 0~`popularOffsetMax`다.
 */
async function listPopular(db: D1Database, o: { tags: string[]; offset: number; limit: number; me: string }): Promise<PostRow[]> {
  const where = [`p.state IN ${VISIBLE}`, "p.id >= ?"];
  const binds: unknown[] = [o.me, idAt(Date.now() - BOARD_LIMITS.popularDays * DAY_MS)];
  if (o.tags.length > 0) {
    where.push(`p.id IN (SELECT post_id FROM board_post_tags WHERE tag IN (${marks(o.tags.length)}))`);
    binds.push(...o.tags);
  }
  binds.push(o.limit, o.offset);
  const score =
    "(p.like_count + 2 * (SELECT COUNT(*) FROM board_replies r WHERE r.post_id = p.id " +
    `AND r.author_id != p.author_id AND r.state IN ${VISIBLE}))`;
  const sql = `SELECT ${POST_COLUMNS} FROM board_posts p WHERE ${where.join(" AND ")} ORDER BY ${score} DESC, p.id DESC LIMIT ? OFFSET ?`;
  return (await db.prepare(sql).bind(...binds).all<PostRow>()).results;
}

/**
 * GET /board/posts?tags=a,b&cursor=<id>&limit=20&sort=latest|popular. `sort`가 없으면 최신 글부터이고 `cursor`는 마지막 글 id다.
 * `sort=popular`면 `cursor`는 건너뛸 글 수(최대 200)다. 태그는 하나라도 붙은 글을 고른다.
 */
async function handleList(request: Request, env: Env): Promise<Response> {
  const db = boardDb(env);
  const url = new URL(request.url);
  const tags = tagsParam(url);
  const limit = intParam(url, "limit", BOARD_LIMITS.pageDefault, 1, BOARD_LIMITS.pageMax);
  const me = (await callerOf(request)) ?? "";
  const sort = url.searchParams.get("sort") ?? "latest";
  if (sort !== "latest" && sort !== "popular") invalid("sort는 latest 또는 popular여야 합니다");
  if (sort === "popular") {
    const offset = intParam(url, "cursor", 0, 0, BOARD_LIMITS.popularOffsetMax);
    const rows = await listPopular(db, { tags, offset, limit: limit + 1, me });
    const page = rows.slice(0, limit);
    const more = rows.length > limit && offset + limit <= BOARD_LIMITS.popularOffsetMax;
    return json(200, { posts: await hydrate(db, page), nextCursor: more ? String(offset + limit) : null });
  }
  const before = cursorParam(url, "cursor");
  const rows = await listPosts(db, { tags, before, limit: limit + 1, me });
  const page = rows.slice(0, limit);
  const posts = await hydrate(db, page);
  const nextCursor = rows.length > limit ? String(page[page.length - 1].id) : null;
  return json(200, { posts, nextCursor });
}

/** GET /board/posts/count?tags=a,b&after=<id>. `after`보다 새 글 수(최대 99)와 가장 새 글 id. 새 글 알림용이다. */
async function handleCount(request: Request, env: Env): Promise<Response> {
  const db = boardDb(env);
  const url = new URL(request.url);
  const tags = tagsParam(url);
  const after = cursorParam(url, "after") ?? 0;
  const where = [`p.state IN ${VISIBLE}`];
  const binds: unknown[] = [];
  if (tags.length > 0) {
    where.push(`p.id IN (SELECT post_id FROM board_post_tags WHERE tag IN (${marks(tags.length)}))`);
    binds.push(...tags);
  }
  const filter = where.join(" AND ");
  const [count, latest] = await Promise.all([
    db
      .prepare(`SELECT COUNT(*) AS n FROM (SELECT 1 FROM board_posts p WHERE ${filter} AND p.id > ? LIMIT ?)`)
      .bind(...binds, after, BOARD_LIMITS.countCap)
      .first<{ n: number }>(),
    db.prepare(`SELECT MAX(p.id) AS latest FROM board_posts p WHERE ${filter}`).bind(...binds).first<{ latest: number | null }>(),
  ]);
  return json(200, { count: count?.n ?? 0, latestId: latest?.latest ?? null }, { "Cache-Control": BOARD_LIMITS.countCache });
}

/** GET /board/tags. 기본 태그와 최근 30일 글에 많이 붙은 태그 20개. */
async function handleTags(env: Env): Promise<Response> {
  const db = boardDb(env);
  const since = idAt(Date.now() - BOARD_LIMITS.popularDays * DAY_MS);
  const rows = await db
    .prepare(
      "SELECT t.tag AS tag, COUNT(*) AS count FROM board_post_tags t JOIN board_posts p ON p.id = t.post_id " +
        `WHERE p.state IN ${VISIBLE} AND p.id >= ?1 GROUP BY t.tag ORDER BY count DESC, t.tag LIMIT ?2`,
    )
    .bind(since, BOARD_LIMITS.popularTags)
    .all<{ tag: string; count: number }>();
  return json(200, { defaults: DEFAULT_TAGS, popular: rows.results }, { "Cache-Control": BOARD_LIMITS.tagsCache });
}

/** GET /board/posts/<id>?after=<답글 id>&limit=50. 글과 답글(오래된 순). */
async function handleDetail(request: Request, env: Env, rawId: string): Promise<Response> {
  const db = boardDb(env);
  const id = parseId(rawId);
  const url = new URL(request.url);
  const after = cursorParam(url, "after") ?? 0;
  const limit = intParam(url, "limit", BOARD_LIMITS.repliesPage, 1, BOARD_LIMITS.repliesPage);
  const me = (await callerOf(request)) ?? "";
  const post = await postById(db, id, me);
  if (!post) notFound();
  const rows = (
    await db
      .prepare(
        "SELECT id, author_id, author_name, body, created_at, official FROM board_replies " +
          `WHERE post_id = ?1 AND state IN ${VISIBLE} AND id > ?2 ORDER BY id LIMIT ?3`,
      )
      .bind(id, after, limit + 1)
      .all<ReplyRow & { official: number }>()
  ).results;
  const page = rows.slice(0, limit);
  const replies: ReplyView[] = page.map((r) => ({
    id: r.id,
    author: authorView(r.author_id, r.author_name),
    body: r.body,
    createdAt: r.created_at,
    official: r.official === 1,
  }));
  const nextCursor = rows.length > limit ? String(page[page.length - 1].id) : null;
  return json(200, { post, replies, nextCursor });
}

async function dropObjects(store: KVNamespace, keys: string[]): Promise<void> {
  if (keys.length === 0) return;
  try {
    await Promise.all(keys.map((k) => store.delete(IMAGE_KV_PREFIX + k)));
  } catch (e) {
    console.error("게시판 이미지 정리 실패", keys.length, e instanceof Error ? e.message : String(e));
  }
}

async function checkImageBudget(db: D1Database, adding: number, now: number): Promise<void> {
  const row = await db
    .prepare(
      "SELECT COALESCE(SUM(size), 0) AS stored, COALESCE(SUM(CASE WHEN created_at >= ?1 THEN size ELSE 0 END), 0) AS recent FROM board_images",
    )
    .bind(isoAt(now - DAY_MS))
    .first<{ stored: number; recent: number }>();
  const stored = row?.stored ?? 0;
  const recent = row?.recent ?? 0;
  if (stored + adding > BOARD_LIMITS.imageBytesStored) {
    throw new HttpError(507, "storage_full", "게시판 이미지 저장 공간이 가득 찼습니다. 이미지를 빼고 올려 주세요");
  }
  if (recent + adding > BOARD_LIMITS.imageBytesDaily) {
    throw new HttpError(429, "image_daily_limit", "오늘 게시판에 올릴 수 있는 이미지 용량을 넘었습니다. 이미지를 빼고 올리거나 내일 다시 시도해 주세요");
  }
}

interface Upload {
  info: BoardImageInfo;
  bytes: Uint8Array;
}

/**
 * POST /board/posts. multipart로 `authorName`, `body`, `tags`(쉼표 구분 1~5개), `image`(0~4개)를 받는다.
 * 이미지는 형식·크기를 확인하고 메타데이터를 지워 KV(`board-media/<키>`)에 먼저 넣은 뒤, 글·태그·이미지 행을 한 트랜잭션으로 쓴다. 쓰지 못하면 넣은 이미지를 지운다.
 */
async function handleCreatePost(request: Request, env: Env): Promise<Response> {
  const db = boardDb(env);
  const author = await requireCaller(request);
  const type = (request.headers.get("Content-Type") ?? "").toLowerCase();
  if (!type.startsWith("multipart/form-data")) {
    throw new HttpError(415, "unsupported_media_type", "multipart/form-data로 보내 주세요");
  }
  contentLength(
    request,
    BOARD_LIMITS.images * BOARD_LIMITS.imageBytes + BOARD_LIMITS.formOverhead,
    `이미지는 장당 ${BOARD_LIMITS.imageBytes / 1024 / 1024}MB, 글당 ${BOARD_LIMITS.images}장까지입니다`,
  );
  const ip = await ipHashOf(env, request);
  await requireAttempt(
    db, ip, "post", POST_QUOTA.attemptsPerIpDay, "ip_attempt_limit",
    `한 곳에서 하루 글 요청은 ${POST_QUOTA.attemptsPerIpDay}번까지 보낼 수 있습니다`,
  );
  const now = Date.now();
  await checkQuota(db, "board_posts", POST_QUOTA, author, ip, now);

  let form: FormData;
  try {
    form = await request.formData();
  } catch {
    throw new HttpError(400, "invalid_form", "multipart 본문을 읽지 못했습니다");
  }
  const name = authorName(stringOf(form.get("authorName"), "authorName"));
  const body = bodyText(stringOf(form.get("body"), "body"), BOARD_LIMITS.bodyChars);
  const tags = parseTagList(stringOf(form.get("tags"), "tags"), 1, BOARD_LIMITS.tagsPerPost);
  const files = form.getAll("image");
  if (files.length > BOARD_LIMITS.images) invalid(`이미지는 글당 ${BOARD_LIMITS.images}장까지입니다`);
  const uploads: Upload[] = [];
  for (const file of files) {
    if (!(file instanceof File)) invalid("image는 파일이어야 합니다");
    if (file.size > BOARD_LIMITS.imageBytes) {
      throw new HttpError(413, "too_large", `이미지는 장당 ${BOARD_LIMITS.imageBytes / 1024 / 1024}MB까지입니다`);
    }
    const raw = new Uint8Array(await file.arrayBuffer());
    const info = inspectImage(raw);
    uploads.push({ info, bytes: stripMetadata(raw, info) });
  }
  if (uploads.length > 0) {
    await checkImageBudget(db, uploads.reduce((n, u) => n + u.bytes.length, 0), now);
    await requireImageUploads(db, uploads.length);
  }

  const id = newId(now);
  const createdAt = isoAt(now);
  const keys = uploads.map((u) => `${randomId(16)}.${u.info.ext}`);
  if (uploads.length > 0) {
    try {
      await Promise.all(
        uploads.map((u, i) =>
          env.STORE.put(IMAGE_KV_PREFIX + keys[i], u.bytes, { metadata: { contentType: u.info.type, size: u.bytes.length } }),
        ),
      );
    } catch (e) {
      console.error("게시판 이미지 저장 실패", e instanceof Error ? e.message : String(e));
      await dropObjects(env.STORE, keys);
      throw new HttpError(503, "busy", "이미지를 저장하지 못했습니다. 잠시 뒤 다시 시도해 주세요");
    }
  }
  const w = windowsAt(now);
  const statements = [
    db
      .prepare(INSERT_POST)
      .bind(id, author, name, ip, body, createdAt, w.minute, POST_QUOTA.perMinute, w.day, POST_QUOTA.perDay, w.ipDay, POST_QUOTA.perIpDay, POST_QUOTA.daily),
    ...tags.map((tag, i) => db.prepare(INSERT_TAG).bind(tag, id, i, author)),
    ...uploads.map((u, i) =>
      db.prepare(INSERT_IMAGE).bind(keys[i], id, i, u.info.type, u.bytes.length, u.info.width, u.info.height, createdAt, author),
    ),
  ];
  let inserted: boolean;
  try {
    const results = await db.batch(statements);
    inserted = (results[0]?.meta.changes ?? 0) > 0;
  } catch (e) {
    console.error("게시판 글 저장 실패", e instanceof Error ? e.message : String(e));
    await dropObjects(env.STORE, keys);
    throw new HttpError(503, "busy", "글을 저장하지 못했습니다. 잠시 뒤 다시 시도해 주세요");
  }
  if (!inserted) {
    await dropObjects(env.STORE, keys);
    await checkQuota(db, "board_posts", POST_QUOTA, author, ip, Date.now());
    throw new HttpError(429, "rate_limited", "잠시 뒤 다시 시도해 주세요");
  }
  const post = await postById(db, id, author);
  return json(201, { post });
}

/** POST /board/posts/<id>/replies. JSON `{authorName, body}`. 숨긴 글에는 달 수 없다. */
async function handleReply(request: Request, env: Env, rawId: string): Promise<Response> {
  const db = boardDb(env);
  const postId = parseId(rawId);
  const author = await requireCaller(request);
  const ip = await ipHashOf(env, request);
  await requireAttempt(
    db, ip, "reply", REPLY_QUOTA.attemptsPerIpDay, "ip_attempt_limit",
    `한 곳에서 하루 답글 요청은 ${REPLY_QUOTA.attemptsPerIpDay}번까지 보낼 수 있습니다`,
  );
  const input = await readJson(request);
  const name = authorName(stringOf(input.authorName, "authorName"));
  const body = bodyText(stringOf(input.body, "body"), BOARD_LIMITS.replyChars);
  const now = Date.now();
  const w = windowsAt(now);
  const id = newId(now);
  const createdAt = isoAt(now);
  let inserted: boolean;
  try {
    const results = await db.batch([
      db
        .prepare(INSERT_REPLY)
        .bind(
          id, postId, author, name, ip, body, createdAt,
          w.minute, REPLY_QUOTA.perMinute, w.day, REPLY_QUOTA.perDay, w.ipDay, REPLY_QUOTA.perIpDay, REPLY_QUOTA.daily,
        ),
      db.prepare(BUMP_REPLY_COUNT).bind(postId, id),
    ]);
    inserted = (results[0]?.meta.changes ?? 0) > 0;
  } catch (e) {
    console.error("게시판 답글 저장 실패", e instanceof Error ? e.message : String(e));
    throw new HttpError(503, "busy", "답글을 저장하지 못했습니다. 잠시 뒤 다시 시도해 주세요");
  }
  if (!inserted) {
    const post = await db.prepare(`SELECT 1 AS ok FROM board_posts WHERE id = ?1 AND state IN ${VISIBLE}`).bind(postId).first();
    if (!post) notFound();
    await checkQuota(db, "board_replies", REPLY_QUOTA, author, ip, Date.now());
    throw new HttpError(429, "rate_limited", "잠시 뒤 다시 시도해 주세요");
  }
  const reply: ReplyView = { id, author: authorView(author, name), body, createdAt, official: false };
  return json(201, { reply });
}

/**
 * POST /board/posts/<id>/like. JSON `{liked: true|false}`. 같은 설치는 글마다 한 번만 센다.
 * `board_posts.like_count`는 좋아요 행을 바꾸는 같은 batch에서 함께 바꾼다. 요청마다 IP 시도 횟수를 올려 켰다 껐다 하는 반복도 한도에 걸린다.
 */
async function handleLike(request: Request, env: Env, rawId: string): Promise<Response> {
  const db = boardDb(env);
  const postId = parseId(rawId);
  const author = await requireCaller(request);
  const ip = await ipHashOf(env, request);
  await requireAttempt(
    db, ip, "like", BOARD_LIMITS.likesPerIpDay, "ip_daily_limit",
    `한 곳에서 하루 좋아요는 ${BOARD_LIMITS.likesPerIpDay}번까지 누를 수 있습니다`,
  );
  const input = await readJson(request);
  if (typeof input.liked !== "boolean") invalid("liked는 true 또는 false여야 합니다");
  const mine = "SELECT 1 FROM board_likes WHERE post_id = ?1 AND author_id = ?2";
  const write = input.liked
    ? [
        db
          .prepare(`UPDATE board_posts SET like_count = like_count + 1 WHERE id = ?1 AND state IN ${VISIBLE} AND NOT EXISTS (${mine})`)
          .bind(postId, author),
        db
          .prepare(
            "INSERT OR IGNORE INTO board_likes (post_id, author_id, created_at) SELECT ?1, ?2, ?3 " +
              `WHERE EXISTS (SELECT 1 FROM board_posts WHERE id = ?1 AND state IN ${VISIBLE})`,
          )
          .bind(postId, author, isoAt(Date.now())),
      ]
    : [
        db
          .prepare(`UPDATE board_posts SET like_count = like_count - 1 WHERE id = ?1 AND like_count > 0 AND EXISTS (${mine})`)
          .bind(postId, author),
        db.prepare("DELETE FROM board_likes WHERE post_id = ?1 AND author_id = ?2").bind(postId, author),
      ];
  const read = db
    .prepare(
      `SELECT EXISTS (SELECT 1 FROM board_posts WHERE id = ?1 AND state IN ${VISIBLE}) AS visible, ` +
        "COALESCE((SELECT like_count FROM board_posts WHERE id = ?1), 0) AS likes, " +
        `EXISTS (${mine}) AS liked`,
    )
    .bind(postId, author);
  const results = await db.batch<{ visible: number; likes: number; liked: number }>([...write, read]);
  const row = results[results.length - 1].results[0];
  if (!row || row.visible !== 1) notFound();
  return json(200, { liked: row.liked === 1, likeCount: row.likes });
}

/**
 * POST /board/(posts|replies)/<id>/report. 설치마다, 같은 IP마다 한 번만 세고 서로 다른 IP 3곳이 신고하면 숨긴다.
 * 설치와 IP 모두 하루 한도가 있다. 관리자가 남기기로 한 글(`kept`)은 숨기지 않는다.
 */
async function handleReport(request: Request, env: Env, kind: "post" | "reply", rawId: string): Promise<Response> {
  const db = boardDb(env);
  const id = parseId(rawId);
  const reporter = await requireCaller(request);
  const ip = await ipHashOf(env, request);
  const table: Table = kind === "post" ? "board_posts" : "board_replies";
  const now = Date.now();
  const statements = [
    db
      .prepare(
        "INSERT OR IGNORE INTO board_reports (kind, target_id, reporter, ip_hash, created_at) SELECT ?1, ?2, ?3, ?4, ?5 " +
          `WHERE EXISTS (SELECT 1 FROM ${table} WHERE id = ?2 AND state IN ${VISIBLE}) ` +
          "AND (SELECT COUNT(*) FROM board_reports WHERE reporter = ?3 AND created_at >= ?6) < ?7 " +
          "AND (SELECT COUNT(*) FROM board_reports WHERE ip_hash = ?4 AND created_at >= ?8) < ?9",
      )
      .bind(
        kind, id, reporter, ip, isoAt(now),
        isoAt(now - DAY_MS), BOARD_LIMITS.reportsPerDay,
        isoAt(Date.parse(`${utcDay()}T00:00:00Z`)), BOARD_LIMITS.reportsPerIpDay,
      ),
    db
      .prepare(
        `UPDATE ${table} SET state = 'reported' WHERE id = ?1 AND state = 'visible' ` +
          "AND (SELECT COUNT(DISTINCT ip_hash) FROM board_reports WHERE kind = ?2 AND target_id = ?1) >= ?3",
      )
      .bind(id, kind, BOARD_LIMITS.reportsToHide),
  ];
  if (kind === "reply") statements.push(db.prepare(RECOUNT_REPLIES).bind(id));
  statements.push(
    db
      .prepare(
        "SELECT state, " +
          "EXISTS (SELECT 1 FROM board_reports WHERE kind = ?2 AND target_id = ?1 AND reporter = ?3) AS mine, " +
          `EXISTS (SELECT 1 FROM board_reports WHERE kind = ?2 AND target_id = ?1 AND ip_hash = ?4) AS same_ip FROM ${table} WHERE id = ?1`,
      )
      .bind(id, kind, reporter, ip),
  );
  const results = await db.batch<{ state: string; mine: number; same_ip: number }>(statements);
  const row = results[results.length - 1].results[0];
  if (!row) notFound();
  const hidden = row.state !== "visible" && row.state !== "kept";
  if ((results[0].meta.changes ?? 0) > 0) return json(200, { counted: true, hidden });
  if (row.mine === 1 || row.same_ip === 1) return json(200, { counted: false, hidden });
  if (hidden) notFound();
  throw new HttpError(429, "report_daily_limit", `신고는 하루 ${BOARD_LIMITS.reportsPerDay}건까지입니다`);
}

/** GET /board/images/<key>. 숨긴 글의 이미지는 404다. */
async function handleImage(env: Env, key: string): Promise<Response> {
  const missing = new HttpError(404, "not_found", "이미지가 없습니다");
  if (!IMAGE_KEY.test(key)) throw missing;
  const db = boardDb(env);
  const row = await db
    .prepare(
      "SELECT i.content_type AS type FROM board_images i JOIN board_posts p ON p.id = i.post_id " +
        `WHERE i.key = ?1 AND p.state IN ${VISIBLE}`,
    )
    .bind(key)
    .first<{ type: string }>();
  if (!row) throw missing;
  const body = await env.STORE.get(IMAGE_KV_PREFIX + key, "stream");
  if (!body) throw missing;
  return new Response(body, { headers: { "Content-Type": row.type, "Cache-Control": IMAGE_CACHE } });
}

function preview(s: string): string {
  return Array.from(s.replace(/\s+/g, " ").trim()).slice(0, BOARD_LIMITS.previewChars).join("");
}

/** GET /admin/board/reported?limit=50. 신고가 있거나 숨긴 글과 답글. 최신부터. */
async function handleReported(request: Request, env: Env): Promise<Response> {
  await requireAdmin(request, env);
  const db = boardDb(env);
  const limit = intParam(new URL(request.url), "limit", 50, 1, BOARD_LIMITS.adminListMax);
  const [posts, replies] = await Promise.all([
    db
      .prepare(
        "SELECT p.id, p.author_id, p.author_name, p.body, p.created_at, p.state, " +
          "(SELECT COUNT(*) FROM board_reports r WHERE r.kind = 'post' AND r.target_id = p.id) AS reports FROM board_posts p " +
          "WHERE p.state IN ('reported', 'hidden') OR p.id IN (SELECT target_id FROM board_reports WHERE kind = 'post') " +
          "ORDER BY p.id DESC LIMIT ?1",
      )
      .bind(limit)
      .all<ReplyRow & { state: string; reports: number }>(),
    db
      .prepare(
        "SELECT r.id, r.post_id, r.author_id, r.author_name, r.body, r.created_at, r.state, " +
          "(SELECT COUNT(*) FROM board_reports x WHERE x.kind = 'reply' AND x.target_id = r.id) AS reports FROM board_replies r " +
          "WHERE r.state IN ('reported', 'hidden') OR r.id IN (SELECT target_id FROM board_reports WHERE kind = 'reply') " +
          "ORDER BY r.id DESC LIMIT ?1",
      )
      .bind(limit)
      .all<ReplyRow & { post_id: number; state: string; reports: number }>(),
  ]);
  const view = (r: ReplyRow & { state: string; reports: number }) => ({
    id: r.id,
    author: authorView(r.author_id, r.author_name),
    body: preview(r.body),
    createdAt: r.created_at,
    state: r.state,
    reports: r.reports,
  });
  return json(200, {
    posts: posts.results.map(view),
    replies: replies.results.map((r) => ({ ...view(r), postId: r.post_id })),
  });
}

/** POST /admin/board/(posts|replies)/<id>/(hide|show|delete). `show`는 다시 보이게 하고 이후 신고로 숨기지 않는다. */
async function handleModerate(
  request: Request,
  env: Env,
  kind: "posts" | "replies",
  rawId: string,
  action: "hide" | "show" | "delete",
): Promise<Response> {
  await requireAdmin(request, env);
  const db = boardDb(env);
  const id = parseId(rawId);
  const table: Table = kind === "posts" ? "board_posts" : "board_replies";
  if (action !== "delete") {
    const state = action === "hide" ? "hidden" : "kept";
    const statements = [db.prepare(`UPDATE ${table} SET state = ?1 WHERE id = ?2`).bind(state, id)];
    if (kind === "replies") statements.push(db.prepare(RECOUNT_REPLIES).bind(id));
    const [result] = await db.batch(statements);
    if ((result.meta.changes ?? 0) === 0) notFound();
    return json(200, { id, state });
  }
  if (kind === "replies") {
    const [, , removed] = await db.batch([
      db.prepare("DELETE FROM board_reports WHERE kind = 'reply' AND target_id = ?1").bind(id),
      db.prepare(DROP_REPLY_COUNT).bind(id),
      db.prepare("DELETE FROM board_replies WHERE id = ?1").bind(id),
    ]);
    if ((removed.meta.changes ?? 0) === 0) notFound();
    return json(200, { id, deleted: true });
  }
  const keys = (await db.prepare("SELECT key FROM board_images WHERE post_id = ?1").bind(id).all<{ key: string }>()).results.map(
    (r) => r.key,
  );
  const results = await db.batch([
    db
      .prepare(
        "DELETE FROM board_reports WHERE (kind = 'post' AND target_id = ?1) " +
          "OR (kind = 'reply' AND target_id IN (SELECT id FROM board_replies WHERE post_id = ?1))",
      )
      .bind(id),
    db.prepare("DELETE FROM board_likes WHERE post_id = ?1").bind(id),
    db.prepare("DELETE FROM saves WHERE kind = 'post' AND target = ?1").bind(String(id)),
    db.prepare("DELETE FROM board_replies WHERE post_id = ?1").bind(id),
    db.prepare("DELETE FROM board_post_tags WHERE post_id = ?1").bind(id),
    db.prepare("DELETE FROM board_images WHERE post_id = ?1").bind(id),
    db.prepare("DELETE FROM board_posts WHERE id = ?1").bind(id),
  ]);
  if ((results[results.length - 1].meta.changes ?? 0) === 0) notFound();
  await dropObjects(env.STORE, keys);
  return json(200, { id, deleted: true, images: keys.length });
}

const INSERT_OFFICIAL_REPLY =
  "INSERT INTO board_replies (id, post_id, author_id, author_name, ip_hash, body, created_at, state, official) " +
  `SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, 'kept', 1 WHERE EXISTS (SELECT 1 FROM board_posts WHERE id = ?2 AND state IN ${VISIBLE})`;

/** POST /admin/board/posts/<id>/status. JSON `{status: "done"|null}`. 숨긴 글도 바꿀 수 있다. */
async function handlePostStatus(request: Request, env: Env, rawId: string): Promise<Response> {
  await requireAdmin(request, env);
  const db = boardDb(env);
  const id = parseId(rawId);
  const input = await readJson(request);
  if (input.status !== "done" && input.status !== null) invalid("status는 \"done\" 또는 null이어야 합니다");
  const status: PostStatus = input.status;
  const result = await db.prepare("UPDATE board_posts SET status = ?1 WHERE id = ?2").bind(status, id).run();
  if ((result.meta.changes ?? 0) === 0) notFound();
  return json(200, { id, status });
}

/**
 * POST /admin/board/posts/<id>/replies. JSON `{body}`. 작성자 이름 "운영자", `official` 1로 저장한다.
 * 설치·IP 한도를 세지 않고, 신고로 숨겨지지 않도록 `kept` 상태로 둔다. 보이는 글에만 달 수 있다.
 */
async function handleOfficialReply(request: Request, env: Env, rawId: string): Promise<Response> {
  await requireAdmin(request, env);
  const db = boardDb(env);
  const postId = parseId(rawId);
  const input = await readJson(request);
  const body = bodyText(stringOf(input.body, "body"), BOARD_LIMITS.replyChars);
  const now = Date.now();
  const id = newId(now);
  const createdAt = isoAt(now);
  const [inserted] = await db.batch([
    db
      .prepare(INSERT_OFFICIAL_REPLY)
      .bind(id, postId, OFFICIAL_AUTHOR.id, OFFICIAL_AUTHOR.name, OFFICIAL_AUTHOR.ipHash, body, createdAt),
    db.prepare(BUMP_REPLY_COUNT).bind(postId, id),
  ]);
  if ((inserted.meta.changes ?? 0) === 0) notFound();
  const reply: ReplyView = { id, author: authorView(OFFICIAL_AUTHOR.id, OFFICIAL_AUTHOR.name), body, createdAt, official: true };
  return json(201, { reply });
}

/** `/board/`와 `/admin/board/` 아래 주소를 처리한다. */
export async function routeBoard(request: Request, env: Env, path: string): Promise<Response> {
  if (path === "/board/posts") {
    if (request.method === "POST") return handleCreatePost(request, env);
    only(request, "GET");
    return handleList(request, env);
  }
  if (path === "/board/posts/count") {
    only(request, "GET");
    return handleCount(request, env);
  }
  if (path === "/board/tags") {
    only(request, "GET");
    return handleTags(env);
  }
  let m = /^\/board\/posts\/([^/]+)$/.exec(path);
  if (m) {
    only(request, "GET");
    return handleDetail(request, env, m[1]);
  }
  m = /^\/board\/posts\/([^/]+)\/(replies|like)$/.exec(path);
  if (m) {
    only(request, "POST");
    return m[2] === "replies" ? handleReply(request, env, m[1]) : handleLike(request, env, m[1]);
  }
  m = /^\/board\/(posts|replies)\/([^/]+)\/report$/.exec(path);
  if (m) {
    only(request, "POST");
    return handleReport(request, env, m[1] === "posts" ? "post" : "reply", m[2]);
  }
  m = /^\/board\/images\/([^/]+)$/.exec(path);
  if (m) {
    only(request, "GET");
    return handleImage(env, m[1]);
  }
  if (path === "/admin/board/reported") {
    only(request, "GET");
    return handleReported(request, env);
  }
  m = /^\/admin\/board\/(posts|replies)\/([^/]+)\/(hide|show|delete)$/.exec(path);
  if (m) {
    only(request, "POST");
    return handleModerate(request, env, m[1] as "posts" | "replies", m[2], m[3] as "hide" | "show" | "delete");
  }
  m = /^\/admin\/board\/posts\/([^/]+)\/(status|replies)$/.exec(path);
  if (m) {
    only(request, "POST");
    return m[2] === "status" ? handlePostStatus(request, env, m[1]) : handleOfficialReply(request, env, m[1]);
  }
  throw new HttpError(404, "not_found", "없는 주소입니다");
}
