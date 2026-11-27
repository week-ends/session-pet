import { callerOf, purgeBoardAttempts, routeBoard } from "./board";
import { isThreadsPath, routeThreads } from "./boardThreads";
import { type Env, IP_TOKEN_LENGTH, bearer, clientIp, countToken, ipToken, isAdmin, isoNow, requireAdmin, utcDay } from "./common";
import { dropSkin, hideSkin, isCreatorPath, recordSkin, routeCreator } from "./creator";
import { equalBytes, randomId, randomToken, sha256Hex, signBase64 } from "./crypto";
import { handleEvent, handleUsage, refreshUsage } from "./events";
import { FEATURED_LIMITS, addFeatured, candidateRows, featuredIds, isFeatured, removeFeatured } from "./featured";
import { HttpError, errorResponse, json } from "./http";
import { indexResponse } from "./indexFeed";
import { isOfficialSkin, officialCharacters } from "./officialSkins";
import { handleProblemGet, handleProblemList, handleProblemReport, handleProblemResolve } from "./problems";
import { handleShareStats, isSharePath, routeShare } from "./sharePage";
import { countDownload, countInstall, handleStats, refreshStats } from "./stats";
import { checkPreview, readFields, readOptionalFields } from "./validate";
import { checkSkinArchive } from "./zip";

/** `index.json`의 스킨 한 건. 공식 상점 목록과 같은 필드에 올린 시각 `createdAt`을 더한다. 이 필드가 생기기 전에 올린 스킨은 `/admin/rebuild` 뒤에 채워진다. */
interface IndexEntry {
  id: string;
  name: string;
  author: string;
  description: string;
  tags: string[];
  file: string;
  preview: string;
  sha256: string;
  previewSha256: string;
  size: number;
  minAppVersion: string;
  character?: string;
  version?: string;
  createdAt?: string;
}

/** 커뮤니티 `index.json` 본문. `featured`는 운영자가 추천한 스킨 id(최근 추천 순)이고 목록에 있는 스킨만 담는다. 추천이 없으면 키를 넣지 않는다. */
interface StoreIndex {
  version: 1;
  publishedAt: string;
  skins: IndexEntry[];
  featured?: string[];
}

/** 목록 본문과 KV 메타데이터. `featured`는 본문의 추천 id다. */
interface IndexState {
  skins: IndexEntry[];
  meta: Omit<IndexMeta, "sig">;
  featured: string[];
}

/**
 * `index` 키의 KV 메타데이터. 서명과 함께 그날의 업로드 계수와 저장량을 담는다.
 * `ips`는 그날 업로드 한 건마다 붙인 4자 IP 해시 조각이다. 길이/4가 그날 전체 업로드 수다.
 * `count`와 `bytes`는 숨김 스킨을 포함한 저장 스킨 수와 바이트 합계다.
 */
interface IndexMeta {
  sig: string;
  day: string;
  ips: string;
  count: number;
  bytes: number;
}

/** `meta:<id>` 값. 목록 재생성과 삭제·신고 판정에 쓴다. */
interface SkinMeta {
  entry: IndexEntry;
  previewSize: number;
  createdAt: string;
  deleteTokenHash: string;
  reports: number;
  reporters: string[];
  hidden: boolean;
}

const LIMITS = {
  skinBytes: 16 * 1024 * 1024,
  previewBytes: 512 * 1024,
  bodyOverhead: 64 * 1024,
  ipDaily: 5,
  daily: 150,
  skins: 500,
  storedBytes: 900 * 1024 * 1024,
  reportsToHide: 3,
};

const INDEX_KEY = "index";
const ID_LENGTH = 10;
const ID_PATTERN = /^[a-z0-9]{10}$/;
const SKIN_FILE = /^([a-z0-9]{10})\.sessionpet-skin$/;
const PREVIEW_FILE = /^([a-z0-9]{10})\.png$/;
const VERSION_PATTERN = /^[0-9]+(\.[0-9]+){0,3}$/;
const ASSET_CACHE = "public, max-age=86400";
/** 앱이 스킨 파일 요청에 싣는 용도 헤더. `detail`은 자세히 미리보기, `install`은 받기다. */
const PURPOSE_HEADER = "X-SessionPet-Purpose";
/** 받기 요청의 설치 토큰 헤더. 앱이 설치 키와 스킨 id로 만든 SHA-256 hex라 스킨마다 다르고 설치 키 원문을 담지 않는다. */
const INSTALL_HEADER = "X-SessionPet-Install";
const INSTALL_TOKEN = /^[0-9a-f]{64}$/;

const encoder = new TextEncoder();

function emptyMeta(): Omit<IndexMeta, "sig"> {
  return { day: "", ips: "", count: 0, bytes: 0 };
}

async function readIndex(env: Env): Promise<IndexState> {
  const { value, metadata } = await env.STORE.getWithMetadata<IndexMeta>(INDEX_KEY, "text");
  if (value === null) return { skins: [], meta: emptyMeta(), featured: [] };
  const index = JSON.parse(value) as StoreIndex;
  const m = metadata ?? { sig: "", ...emptyMeta() };
  return {
    skins: index.skins,
    meta: { day: m.day, ips: m.ips, count: Math.max(m.count, index.skins.length), bytes: m.bytes },
    featured: index.featured ?? [],
  };
}

/**
 * 목록을 새로 만들어 서명하고 `index` 키 하나에 본문과 서명을 함께 쓴다. `featured`는 `skins`에 있는 id만 남긴다.
 * 같은 키 쓰기는 초당 1회로 제한되므로 실패하면 1.1초 뒤 한 번 더 쓴다. 두 번 다 실패하면 false다.
 */
async function writeIndex(env: Env, skins: IndexEntry[], meta: Omit<IndexMeta, "sig">, featured: string[]): Promise<boolean> {
  const listed = new Set(skins.map((s) => s.id));
  const picks = featured.filter((id, i) => listed.has(id) && featured.indexOf(id) === i).slice(0, FEATURED_LIMITS.max);
  const index: StoreIndex = { version: 1, publishedAt: isoNow(), skins, ...(picks.length > 0 ? { featured: picks } : {}) };
  const body = JSON.stringify(index);
  const sig = await signBase64(env.COMMUNITY_SIGNING_KEY, encoder.encode(body));
  const metadata: IndexMeta = { sig, ...meta };
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      await env.STORE.put(INDEX_KEY, body, { metadata });
      return true;
    } catch (e) {
      console.error("index 쓰기 실패", attempt + 1, e instanceof Error ? e.message : String(e));
      if (attempt === 0) await new Promise((r) => setTimeout(r, 1100));
    }
  }
  return false;
}

async function readSkinMeta(env: Env, id: string): Promise<SkinMeta | null> {
  return env.STORE.get<SkinMeta>(`meta:${id}`, "json");
}

function minAppVersion(env: Env): string {
  const v = env.MIN_APP_VERSION ?? "";
  if (!VERSION_PATTERN.test(v)) throw new HttpError(500, "config", "MIN_APP_VERSION 설정이 올바르지 않습니다");
  return v;
}

async function freshId(env: Env): Promise<string> {
  for (let i = 0; i < 3; i++) {
    const id = randomId(ID_LENGTH);
    if ((await env.STORE.get(`meta:${id}`)) === null) return id;
  }
  throw new HttpError(503, "busy", "잠시 뒤 다시 시도해 주세요");
}

async function handleUpload(request: Request, env: Env): Promise<Response> {
  const type = (request.headers.get("Content-Type") ?? "").toLowerCase();
  if (!type.startsWith("multipart/form-data")) {
    throw new HttpError(415, "unsupported_media_type", "multipart/form-data로 보내 주세요");
  }
  const lengthHeader = request.headers.get("Content-Length");
  if (lengthHeader === null) throw new HttpError(411, "length_required", "Content-Length가 필요합니다");
  const length = Number(lengthHeader);
  if (!Number.isSafeInteger(length) || length < 0) throw new HttpError(400, "invalid_form", "Content-Length가 올바르지 않습니다");
  if (length > LIMITS.skinBytes + LIMITS.previewBytes + LIMITS.bodyOverhead) {
    throw new HttpError(413, "too_large", "요청이 너무 큽니다. 스킨은 16MB, 미리보기는 512KB까지입니다");
  }
  const version = minAppVersion(env);
  const author = await callerOf(request);

  const today = utcDay();
  const { skins, meta, featured } = await readIndex(env);
  const todayTokens = meta.day === today ? meta.ips : "";
  const token = await ipToken(env, `upload:${today}`, request);
  if (todayTokens.length / IP_TOKEN_LENGTH >= LIMITS.daily) {
    throw new HttpError(429, "daily_limit", `오늘 업로드가 전체 ${LIMITS.daily}건에 도달했습니다. 내일 다시 시도해 주세요`);
  }
  if (countToken(todayTokens, token) >= LIMITS.ipDaily) {
    throw new HttpError(429, "ip_daily_limit", `한 곳에서 하루 ${LIMITS.ipDaily}건까지 올릴 수 있습니다`);
  }
  if (meta.count >= LIMITS.skins) {
    throw new HttpError(507, "store_full", `상점에 스킨이 ${LIMITS.skins}개로 가득 찼습니다`);
  }

  let form: FormData;
  try {
    form = await request.formData();
  } catch {
    throw new HttpError(400, "invalid_form", "multipart 본문을 읽지 못했습니다");
  }
  const skin = form.get("skin");
  const preview = form.get("preview");
  if (!(skin instanceof File) || !(preview instanceof File)) {
    throw new HttpError(400, "invalid_form", "skin과 preview 파일이 필요합니다");
  }
  if (skin.size > LIMITS.skinBytes) throw new HttpError(413, "too_large", "스킨 파일은 16MB까지입니다");
  if (preview.size > LIMITS.previewBytes) throw new HttpError(413, "too_large", "미리보기는 512KB까지입니다");
  const fields = readFields(form);
  const optional = readOptionalFields(form);
  if (optional.character !== undefined) {
    const characters = await officialCharacters();
    if (characters === null) {
      throw new HttpError(503, "catalog_unavailable", "공식 목록을 잠시 확인할 수 없어요. 잠시 뒤 다시 올려 주세요");
    }
    if (!characters.some((c) => c.id === optional.character)) {
      throw new HttpError(400, "unknown_character", "공식 캐릭터 목록에 없는 character입니다");
    }
  }

  const previewBytes = new Uint8Array(await preview.arrayBuffer());
  checkPreview(previewBytes);
  const skinBytes = new Uint8Array(await skin.arrayBuffer());
  await checkSkinArchive(skinBytes);

  const added = skinBytes.length + previewBytes.length;
  if (meta.bytes + added > LIMITS.storedBytes) {
    throw new HttpError(507, "store_full", "상점 저장 공간이 가득 찼습니다");
  }

  const id = await freshId(env);
  const deleteToken = randomToken();
  const createdAt = isoNow();
  const entry: IndexEntry = {
    id,
    name: fields.name,
    author: fields.author,
    description: fields.description,
    tags: fields.tags,
    file: `${id}.sessionpet-skin`,
    preview: `${id}.png`,
    sha256: await sha256Hex(skinBytes),
    previewSha256: await sha256Hex(previewBytes),
    size: skinBytes.length,
    minAppVersion: version,
    ...(optional.character !== undefined ? { character: optional.character } : {}),
    ...(optional.version !== undefined ? { version: optional.version } : {}),
    createdAt,
  };
  const skinMeta: SkinMeta = {
    entry,
    previewSize: previewBytes.length,
    createdAt,
    deleteTokenHash: await sha256Hex(deleteToken),
    reports: 0,
    reporters: [],
    hidden: false,
  };
  await env.STORE.put(`skin:${id}`, skinBytes);
  await env.STORE.put(`preview:${id}`, previewBytes);
  await env.STORE.put(`meta:${id}`, JSON.stringify(skinMeta));
  const listed = await writeIndex(
    env,
    [entry, ...skins.filter((s) => s.id !== id)],
    { day: today, ips: todayTokens + token, count: meta.count + 1, bytes: meta.bytes + added },
    featured,
  );
  await recordSkin(env, id, author, skinMeta.createdAt);
  return json(201, { id, deleteToken, listed });
}

async function handleDelete(request: Request, env: Env, id: string): Promise<Response> {
  const token = bearer(request);
  if (!token) throw new HttpError(401, "unauthorized", "Authorization: Bearer <삭제 토큰>이 필요합니다");
  if (!ID_PATTERN.test(id)) throw new HttpError(404, "not_found", "스킨이 없습니다");
  const skinMeta = await readSkinMeta(env, id);
  if (!skinMeta) throw new HttpError(404, "not_found", "스킨이 없습니다");
  const owner = equalBytes(encoder.encode(await sha256Hex(token)), encoder.encode(skinMeta.deleteTokenHash));
  if (!owner && !(await isAdmin(env, token))) throw new HttpError(403, "forbidden", "삭제 토큰이 맞지 않습니다");

  const { skins, meta, featured } = await readIndex(env);
  const freed = skinMeta.entry.size + skinMeta.previewSize;
  const written = await writeIndex(
    env,
    skins.filter((s) => s.id !== id),
    { ...meta, count: Math.max(0, meta.count - 1), bytes: Math.max(0, meta.bytes - freed) },
    featured,
  );
  if (!written) throw new HttpError(503, "busy", "목록을 고치지 못했습니다. 잠시 뒤 다시 시도해 주세요");
  await Promise.all([
    env.STORE.delete(`skin:${id}`),
    env.STORE.delete(`preview:${id}`),
    env.STORE.delete(`meta:${id}`),
  ]);
  await dropSkin(env, id);
  return json(200, { deleted: id });
}

async function handleReport(request: Request, env: Env, id: string): Promise<Response> {
  if (!ID_PATTERN.test(id)) throw new HttpError(404, "not_found", "스킨이 없습니다");
  const skinMeta = await readSkinMeta(env, id);
  if (!skinMeta) throw new HttpError(404, "not_found", "스킨이 없습니다");
  if (skinMeta.hidden) return json(200, { reports: skinMeta.reports, hidden: true, counted: false });
  const reporter = (await sha256Hex(`report:${id}\n${env.ADMIN_TOKEN ?? ""}\n${clientIp(request)}`)).slice(0, 16);
  if (skinMeta.reporters.includes(reporter)) {
    return json(200, { reports: skinMeta.reports, hidden: false, counted: false });
  }
  skinMeta.reporters.push(reporter);
  skinMeta.reports += 1;
  skinMeta.hidden = skinMeta.reports >= LIMITS.reportsToHide;
  await env.STORE.put(`meta:${id}`, JSON.stringify(skinMeta));
  if (skinMeta.hidden) {
    await hideSkin(env, id);
    const { skins, meta, featured } = await readIndex(env);
    if (skins.some((s) => s.id === id)) {
      await writeIndex(env, skins.filter((s) => s.id !== id), meta, featured);
    }
  }
  return json(200, { reports: skinMeta.reports, hidden: skinMeta.hidden, counted: true });
}

async function handleRebuild(request: Request, env: Env): Promise<Response> {
  const token = bearer(request);
  if (!token || !(await isAdmin(env, token))) throw new HttpError(403, "forbidden", "관리자 토큰이 필요합니다");
  const metas: SkinMeta[] = [];
  let cursor: string | undefined;
  do {
    const page: KVNamespaceListResult<unknown> = await env.STORE.list({ prefix: "meta:", cursor });
    const loaded = await Promise.all(page.keys.map((k) => env.STORE.get<SkinMeta>(k.name, "json")));
    for (const m of loaded) if (m) metas.push(m);
    cursor = page.list_complete ? undefined : page.cursor;
  } while (cursor);

  const visible = metas
    .filter((m) => !m.hidden)
    .sort((a, b) => (a.createdAt < b.createdAt ? 1 : a.createdAt > b.createdAt ? -1 : 0))
    .map((m) => ({ ...m.entry, createdAt: m.createdAt }));
  const hidden = metas.filter((m) => m.hidden).map((m) => ({ id: m.entry.id, reports: m.reports }));
  const bytes = metas.reduce((sum, m) => sum + m.entry.size + m.previewSize, 0);
  const { meta, featured: previous } = await readIndex(env);
  let featured = previous;
  if (env.DB) {
    try {
      featured = await featuredIds(env);
    } catch (e) {
      console.error("추천 목록 읽기 실패", e instanceof Error ? e.message : String(e));
    }
  }
  const written = await writeIndex(env, visible, { day: meta.day, ips: meta.ips, count: metas.length, bytes }, featured);
  if (!written) throw new HttpError(503, "busy", "목록을 쓰지 못했습니다. 잠시 뒤 다시 시도해 주세요");
  return json(200, { listed: visible.length, hidden, stored: metas.length, bytes });
}

/** D1의 추천 목록으로 커뮤니티 목록의 `featured`를 다시 쓴다. 목록에 실린 추천 id를 돌려준다. */
async function publishFeatured(env: Env): Promise<string[]> {
  const ids = await featuredIds(env);
  const { skins, meta } = await readIndex(env);
  const written = await writeIndex(env, skins, meta, ids);
  if (!written) throw new HttpError(503, "busy", "목록을 고치지 못했습니다. 잠시 뒤 다시 시도해 주세요");
  const listed = new Set(skins.map((s) => s.id));
  return ids.filter((id) => listed.has(id)).slice(0, FEATURED_LIMITS.max);
}

/** GET `/admin/recommend/candidates`. 숨기지 않은 커뮤니티 스킨 중 하트(자기 하트 제외)가 3개 이상인 스킨. 하트 많은 순이고 이미 추천했으면 `featuredAt`이 있다. */
async function handleCandidates(request: Request, env: Env): Promise<Response> {
  await requireAdmin(request, env);
  const rows = await candidateRows(env);
  const metas = await Promise.all(rows.map((r) => readSkinMeta(env, r.id)));
  const candidates = rows.flatMap((r, i) => {
    const m = metas[i];
    if (!m || m.hidden) return [];
    return [{ id: r.id, name: m.entry.name, author: m.entry.author, likes: r.likes, installs: r.installs, createdAt: m.createdAt, featuredAt: r.featured_at }];
  });
  return json(200, { minLikes: FEATURED_LIMITS.minLikes, candidates });
}

/** POST `/admin/recommend` `{skinId}`. 숨기지 않은 커뮤니티 스킨을 추천에 넣고 목록을 다시 서명한다. 하트 수는 따지지 않는다(운영자 판단). */
async function handleRecommend(request: Request, env: Env): Promise<Response> {
  await requireAdmin(request, env);
  let body: unknown;
  try {
    body = await request.json();
  } catch {
    throw new HttpError(400, "invalid_json", "JSON 본문 {\"skinId\": \"<id>\"}가 필요합니다");
  }
  const id = typeof body === "object" && body !== null ? (body as { skinId?: unknown }).skinId : undefined;
  if (typeof id !== "string" || !ID_PATTERN.test(id)) {
    throw new HttpError(400, "invalid_field", "skinId는 커뮤니티 스킨 id(소문자·숫자 10자)여야 합니다");
  }
  const skinMeta = await readSkinMeta(env, id);
  if (!skinMeta || skinMeta.hidden) throw new HttpError(404, "not_found", "스킨이 없습니다");
  await addFeatured(env, id, isoNow());
  return json(200, { id, featured: await publishFeatured(env) });
}

/** DELETE `/admin/recommend/<id>`. 추천을 풀고 목록을 다시 서명한다. 추천하지 않은 스킨이면 `removed`가 false다. */
async function handleUnrecommend(request: Request, env: Env, id: string): Promise<Response> {
  await requireAdmin(request, env);
  if (!ID_PATTERN.test(id)) throw new HttpError(404, "not_found", "스킨이 없습니다");
  const removed = await removeFeatured(env, id);
  return json(200, { id, removed, featured: await publishFeatured(env) });
}

async function handleIndex(env: Env, wantSig: boolean): Promise<Response> {
  const { value, metadata } = await env.STORE.getWithMetadata<IndexMeta>(INDEX_KEY, "arrayBuffer");
  return indexResponse({ body: value, sig: metadata?.sig }, wantSig, (body) => signBase64(env.COMMUNITY_SIGNING_KEY, body));
}

/**
 * 스킨 파일 요청을 받기 수로 셀지 정한다. `detail`은 세지 않고, `install`은 설치 토큰이 있을 때만 설치당 1회 센다.
 * 용도 헤더가 없는 이전 앱 요청은 종전처럼 요청마다 센다.
 */
async function countSkinRequest(env: Env, request: Request, id: string): Promise<void> {
  const purpose = request.headers.get(PURPOSE_HEADER);
  const day = utcDay();
  if (purpose === null) return countDownload(env, id, day);
  if (purpose !== "install") return;
  const token = request.headers.get(INSTALL_HEADER);
  if (token === null || !INSTALL_TOKEN.test(token)) return;
  await countInstall(env, id, await sha256Hex(`skin-install\n${token}`), day);
}

async function handleAsset(request: Request, env: Env, ctx: ExecutionContext, kind: "skin" | "preview", file: string): Promise<Response> {
  const m = (kind === "skin" ? SKIN_FILE : PREVIEW_FILE).exec(file);
  if (!m) throw new HttpError(404, "not_found", "파일이 없습니다");
  const id = m[1];
  const [skinMeta, body] = await Promise.all([readSkinMeta(env, id), env.STORE.get(`${kind}:${id}`, "stream")]);
  if (!skinMeta || skinMeta.hidden || !body) {
    await body?.cancel();
    throw new HttpError(404, "not_found", "파일이 없습니다");
  }
  if (kind === "skin") ctx.waitUntil(countSkinRequest(env, request, id));
  return new Response(body, {
    headers: {
      "Content-Type": kind === "skin" ? "application/zip" : "image/png",
      "Cache-Control": ASSET_CACHE,
    },
  });
}

async function route(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const path = new URL(request.url).pathname;
  const method = request.method;
  const get = method === "GET";
  const post = method === "POST";

  if (path === "/index.json" || path === "/index.json.sig") {
    if (!get) throw new HttpError(405, "method_not_allowed", "GET만 받습니다");
    return handleIndex(env, path.endsWith(".sig"));
  }
  if (path === "/stats") {
    if (!get) throw new HttpError(405, "method_not_allowed", "GET만 받습니다");
    return handleStats(env);
  }
  if (path === "/upload") {
    if (!post) throw new HttpError(405, "method_not_allowed", "POST만 받습니다");
    return handleUpload(request, env);
  }
  if (path === "/problem-report") {
    if (!post) throw new HttpError(405, "method_not_allowed", "POST만 받습니다");
    return handleProblemReport(request, env, ctx);
  }
  if (path === "/event") {
    if (!post) throw new HttpError(405, "method_not_allowed", "POST만 받습니다");
    return handleEvent(request, env);
  }
  if (path === "/admin/usage") {
    if (!get) throw new HttpError(405, "method_not_allowed", "GET만 받습니다");
    await requireAdmin(request, env);
    return handleUsage(request, env);
  }
  if (path === "/admin/problems") {
    if (!get) throw new HttpError(405, "method_not_allowed", "GET만 받습니다");
    return handleProblemList(request, env);
  }
  const problem = /^\/admin\/problems\/([^/]+)(\/resolve)?$/.exec(path);
  if (problem) {
    if (problem[2]) {
      if (!post) throw new HttpError(405, "method_not_allowed", "POST만 받습니다");
      return handleProblemResolve(request, env, problem[1]);
    }
    if (!get) throw new HttpError(405, "method_not_allowed", "GET만 받습니다");
    return handleProblemGet(request, env, problem[1]);
  }
  if (isThreadsPath(path)) return routeThreads(request, env, path);
  if (isCreatorPath(path)) {
    return routeCreator(request, env, path, async (id) => {
      const m = ID_PATTERN.test(id) ? await readSkinMeta(env, id) : null;
      if (m) return { hidden: m.hidden, createdAt: m.createdAt };
      return (await isOfficialSkin(env, id)) ? { hidden: false, createdAt: isoNow() } : null;
    });
  }
  if (path.startsWith("/board/") || path.startsWith("/admin/board/")) {
    return routeBoard(request, env, path);
  }
  if (path === "/admin/shares") {
    if (!get) throw new HttpError(405, "method_not_allowed", "GET만 받습니다");
    return handleShareStats(request, env);
  }
  if (isSharePath(path)) {
    return routeShare(request, env, ctx, path, async (id) => {
      const m = ID_PATTERN.test(id) ? await readSkinMeta(env, id) : null;
      return m && !m.hidden ? { ...m.entry, featured: await isFeatured(env, id) } : null;
    });
  }
  if (path === "/admin/recommend/candidates") {
    if (!get) throw new HttpError(405, "method_not_allowed", "GET만 받습니다");
    return handleCandidates(request, env);
  }
  if (path === "/admin/recommend") {
    if (!post) throw new HttpError(405, "method_not_allowed", "POST만 받습니다");
    return handleRecommend(request, env);
  }
  const recommend = /^\/admin\/recommend\/([^/]+)$/.exec(path);
  if (recommend) {
    if (method !== "DELETE") throw new HttpError(405, "method_not_allowed", "DELETE만 받습니다");
    return handleUnrecommend(request, env, recommend[1]);
  }
  if (path === "/admin/rebuild") {
    if (!post) throw new HttpError(405, "method_not_allowed", "POST만 받습니다");
    return handleRebuild(request, env);
  }
  const action = /^\/(delete|report)\/([^/]+)$/.exec(path);
  if (action) {
    if (!post) throw new HttpError(405, "method_not_allowed", "POST만 받습니다");
    return action[1] === "delete" ? handleDelete(request, env, action[2]) : handleReport(request, env, action[2]);
  }
  const asset = /^\/(?:(skins|previews)\/)?([^/]+)$/.exec(path);
  if (asset && get) {
    const name = asset[2];
    const kind = asset[1] === "skins" || (!asset[1] && name.endsWith(".sessionpet-skin")) ? "skin" : "preview";
    return handleAsset(request, env, ctx, kind, name);
  }
  throw new HttpError(404, "not_found", "없는 주소입니다");
}

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    let response: Response;
    try {
      response = await route(request, env, ctx);
    } catch (e) {
      if (e instanceof HttpError) {
        response = errorResponse(e);
      } else {
        console.error("처리 실패", e instanceof Error ? e.message : String(e));
        response = errorResponse(new HttpError(500, "internal", "서버 오류가 났습니다"));
      }
    }
    response.headers.set("X-Content-Type-Options", "nosniff");
    return response;
  },

  async scheduled(_controller: ScheduledController, env: Env, ctx: ExecutionContext): Promise<void> {
    ctx.waitUntil(Promise.all([refreshStats(env), refreshUsage(env), purgeBoardAttempts(env)]));
  },
} satisfies ExportedHandler<Env>;
