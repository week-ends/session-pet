import { type Env, requireAdmin, utcDay } from "./common";
import { base64Encode, sha256 } from "./crypto";
import { HttpError, json } from "./http";
import { OFFICIAL_INDEX_URL, officialCatalog, type OfficialCatalog, type OfficialSkin } from "./officialSkins";

/** 앱이 없는 사람에게 보이는 설치 안내 주소. */
export const INSTALL_GUIDE_URL = "https://github.com/week-ends/session-pet-releases/releases/latest";
/** 앱이 등록한 URL 스킴. 스킨은 `sessionpet://skin/<id>`, 묶음은 `sessionpet://pack/<id>`다. */
export const APP_SCHEME = "sessionpet";

/** 공유 페이지에 그리는 커뮤니티 스킨. 숨긴 스킨과 없는 스킨은 조회 함수가 null을 돌려준다. */
export interface CommunityShareEntry {
  id: string;
  name: string;
  author: string;
  description: string;
  character?: string;
  version?: string;
  /** 운영자가 추천한 스킨이면 true. */
  featured?: boolean;
}

/** 커뮤니티 스킨 조회. 숨겼거나 없으면 null이다. */
export type CommunityLookup = (id: string) => Promise<CommunityShareEntry | null>;

type ShareKind = "skin" | "pack";
type ShareStep = "view" | "bot" | "open";

interface PageSkin {
  id: string;
  name: string;
  author: string;
  description: string;
  previewUrl: string;
  characterName?: string;
  version?: string;
  official: boolean;
  featured: boolean;
}

const SHARE_PATH = /^\/(s|p)\/([^/]+)(\/open)?$/;
const COMMUNITY_ID = /^[a-z0-9]{10}$/;
const OFFICIAL_ID = /^[a-z0-9]+(-[a-z0-9]+)*$/;
const MAX_ID_LENGTH = 40;
const OFFICIAL_ASSET_BASE = OFFICIAL_INDEX_URL.slice(0, OFFICIAL_INDEX_URL.lastIndexOf("/") + 1);
const BOT_AGENT = /bot|crawl|spider|slurp|facebookexternalhit|kakaotalk-scrap|whatsapp|preview|embedly/i;
const PAGE_CACHE = "public, max-age=300";
const OG_DESCRIPTION_CHARS = 150;
const SHARE_DAYS_DEFAULT = 28;
const SHARE_DAYS_MAX = 365;
const SHARE_ROWS_MAX = 1000;

const UPSERT_VIEW =
  "INSERT INTO share_views (kind, target, day, step, n) VALUES (?1, ?2, ?3, ?4, 1) " +
  "ON CONFLICT(kind, target, day, step) DO UPDATE SET n = n + 1";
const SELECT_LIKES = "SELECT like_count FROM skins WHERE id = ?1 AND state = 'visible'";
const SELECT_SHARES =
  "SELECT kind, target, step, SUM(n) AS n FROM share_views WHERE day >= ?1 GROUP BY kind, target, step " +
  "ORDER BY kind, target, step LIMIT ?2";

const STYLE = [
  ":root{color-scheme:light dark;font-family:-apple-system,BlinkMacSystemFont,'Apple SD Gothic Neo',sans-serif}",
  "body{margin:0;background:#f6f6f8;color:#1d1d1f}",
  "@media (prefers-color-scheme:dark){body{background:#1c1c1e;color:#f2f2f7}.card{background:#2c2c2e}}",
  "main{max-width:560px;margin:0 auto;padding:32px 20px}",
  ".card{background:#fff;border-radius:16px;padding:24px}",
  ".preview{display:block;width:100%;height:auto;border-radius:12px;image-rendering:auto}",
  "h1{font-size:24px;margin:18px 0 6px}",
  ".meta{margin:4px 0;color:#86868b;font-size:14px}",
  ".desc{white-space:pre-line;line-height:1.55;margin:14px 0}",
  ".open{display:inline-block;margin-top:10px;padding:12px 20px;border-radius:10px;background:#5b6cf0;color:#fff;text-decoration:none;font-weight:600}",
  ".install{font-size:13px;color:#86868b;margin-top:14px}",
  ".install a{color:inherit}",
  ".skins{list-style:none;padding:0;margin:18px 0 0;display:grid;grid-template-columns:repeat(auto-fill,minmax(120px,1fr));gap:12px}",
  ".skins a{display:block;color:inherit;text-decoration:none;font-size:13px}",
  ".skins img{display:block;width:100%;height:auto;border-radius:8px;margin-bottom:4px}",
].join("");

let styleHash: Promise<string> | null = null;

function styleSource(): Promise<string> {
  styleHash ??= sha256(STYLE).then((h) => `'sha256-${base64Encode(h)}'`);
  return styleHash;
}

/** 커뮤니티 스킨의 제작자 크레딧. 업로드 때 "상점에 그대로 보여요"로 받은 닉네임이고, 비어 있으면 "커뮤니티 제작자"다. */
export function creditName(author: string): string {
  return author.trim() === "" ? "커뮤니티 제작자" : author;
}

/** HTML 본문과 속성 값에 넣을 문자열을 이스케이프한다. */
export function escapeHtml(text: string): string {
  return text.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c] as string);
}

/** 메신저 미리보기 크롤러면 true. User-Agent만 본다. */
export function isPreviewBot(request: Request): boolean {
  return BOT_AGENT.test(request.headers.get("User-Agent") ?? "");
}

/** 공유 페이지가 처리하는 주소면 true. `/s/<id>`, `/s/<id>/open`, `/p/<id>`, `/p/<id>/open`이다. */
export function isSharePath(path: string): boolean {
  return SHARE_PATH.test(path);
}

function clip(text: string, max: number): string {
  const chars = Array.from(text.replace(/\s+/g, " ").trim());
  return chars.length > max ? `${chars.slice(0, max - 1).join("")}…` : chars.join("");
}

async function contentSecurityPolicy(): Promise<string> {
  return [
    "default-src 'none'",
    "img-src 'self' https://github.com https://*.githubusercontent.com",
    `style-src ${await styleSource()}`,
    "base-uri 'none'",
    "form-action 'none'",
    "frame-ancestors 'none'",
  ].join("; ");
}

async function htmlResponse(status: number, html: string, cache: string): Promise<Response> {
  return new Response(html, {
    status,
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Content-Security-Policy": await contentSecurityPolicy(),
      "Referrer-Policy": "no-referrer",
      "Cache-Control": cache,
    },
  });
}

interface PageHead {
  title: string;
  description: string;
  url: string;
  image?: string;
}

function document(head: PageHead, body: string): string {
  const title = escapeHtml(head.title);
  const description = escapeHtml(clip(head.description, OG_DESCRIPTION_CHARS));
  const image = head.image === undefined ? "" : escapeHtml(head.image);
  const meta = [
    `<meta name="description" content="${description}">`,
    `<meta property="og:type" content="website">`,
    `<meta property="og:site_name" content="SessionPet">`,
    `<meta property="og:title" content="${title}">`,
    `<meta property="og:description" content="${description}">`,
    `<meta property="og:url" content="${escapeHtml(head.url)}">`,
    ...(image === "" ? [] : [`<meta property="og:image" content="${image}">`, `<meta name="twitter:card" content="summary_large_image">`]),
  ].join("\n");
  return [
    "<!doctype html>",
    '<html lang="ko">',
    "<head>",
    '<meta charset="utf-8">',
    '<meta name="viewport" content="width=device-width, initial-scale=1">',
    '<meta name="robots" content="noindex">',
    `<title>${title}</title>`,
    meta,
    `<style>${STYLE}</style>`,
    "</head>",
    "<body>",
    '<main><div class="card">',
    body,
    "</div></main>",
    "</body>",
    "</html>",
  ].join("\n");
}

function installLine(): string {
  return `<p class="install">앱이 없으면 <a href="${INSTALL_GUIDE_URL}" rel="noopener">SessionPet 설치 안내</a>에서 먼저 설치해 주세요.</p>`;
}

function notFoundPage(origin: string, path: string, kind: ShareKind): string {
  const what = kind === "skin" ? "스킨" : "묶음";
  return document(
    { title: `${what}을 찾을 수 없어요 · SessionPet`, description: `지워졌거나 숨겨진 ${what}입니다.`, url: origin + path },
    [`<h1>${what}을 찾을 수 없어요</h1>`, `<p class="meta">지워졌거나 숨겨진 ${what}입니다.</p>`, installLine()].join("\n"),
  );
}

function versionLine(skin: PageSkin): string | null {
  if (skin.characterName !== undefined) return `${skin.characterName} · ${skin.version ?? "기본"} 버전`;
  if (skin.version !== undefined) return `${skin.version} 버전`;
  return null;
}

function skinPage(origin: string, skin: PageSkin, likes: number): string {
  const name = escapeHtml(skin.name);
  const version = versionLine(skin);
  const description = skin.description.trim() === "" ? `${skin.name} 스킨` : skin.description;
  const body = [
    `<img class="preview" src="${escapeHtml(skin.previewUrl)}" alt="${name} 미리보기">`,
    `<h1>${name}</h1>`,
    ...(version === null ? [] : [`<p class="meta">${escapeHtml(version)}</p>`]),
    `<p class="meta">${skin.featured ? "운영자 추천 · " : ""}${skin.official ? "공식 스킨" : `만든 사람 ${escapeHtml(creditName(skin.author))}`} · 하트 ${likes}</p>`,
    ...(skin.description.trim() === "" ? [] : [`<p class="desc">${escapeHtml(skin.description)}</p>`]),
    `<a class="open" href="/s/${skin.id}/open">SessionPet에서 열기</a>`,
    installLine(),
  ].join("\n");
  return document(
    { title: `${skin.name} · SessionPet 스킨`, description, url: `${origin}/s/${skin.id}`, image: skin.previewUrl },
    body,
  );
}

function packPage(origin: string, pack: { id: string; name: string; description: string }, skins: PageSkin[], cover?: PageSkin): string {
  const name = escapeHtml(pack.name);
  const description = pack.description.trim() === "" ? `${pack.name} 묶음, 스킨 ${skins.length}개` : pack.description;
  const items = skins.map(
    (s) => `<li><a href="/s/${s.id}"><img src="${escapeHtml(s.previewUrl)}" alt="${escapeHtml(s.name)} 미리보기">${escapeHtml(s.name)}</a></li>`,
  );
  const body = [
    ...(cover === undefined ? [] : [`<img class="preview" src="${escapeHtml(cover.previewUrl)}" alt="${name} 대표 미리보기">`]),
    `<h1>${name}</h1>`,
    `<p class="meta">공식 묶음 · 스킨 ${skins.length}개</p>`,
    ...(pack.description.trim() === "" ? [] : [`<p class="desc">${escapeHtml(pack.description)}</p>`]),
    `<a class="open" href="/p/${pack.id}/open">SessionPet에서 열기</a>`,
    installLine(),
    `<ul class="skins">${items.join("")}</ul>`,
  ].join("\n");
  return document(
    { title: `${pack.name} 묶음 · SessionPet`, description, url: `${origin}/p/${pack.id}`, image: cover?.previewUrl },
    body,
  );
}

function officialPageSkin(skin: OfficialSkin, catalog: OfficialCatalog): PageSkin {
  const character = skin.character === undefined ? undefined : catalog.characters.find((c) => c.id === skin.character)?.name;
  return {
    id: skin.id,
    name: skin.name,
    author: skin.author,
    description: skin.description,
    previewUrl: OFFICIAL_ASSET_BASE + encodeURIComponent(skin.preview),
    ...(character !== undefined ? { characterName: character } : {}),
    ...(skin.version !== undefined ? { version: skin.version } : {}),
    official: true,
    featured: false,
  };
}

function isOfficialId(id: string): boolean {
  return id.length <= MAX_ID_LENGTH && OFFICIAL_ID.test(id);
}

/** 커뮤니티 스킨을 먼저 찾고, 없으면 서명을 확인한 공식 목록에서 찾는다. 하트 수 표시와 같은 순서다. */
async function findSkin(origin: string, id: string, community: CommunityLookup): Promise<PageSkin | null> {
  if (COMMUNITY_ID.test(id)) {
    const entry = await community(id);
    if (entry) {
      const catalog = entry.character === undefined ? null : await officialCatalog();
      const character = catalog?.characters.find((c) => c.id === entry.character)?.name;
      return {
        id,
        name: entry.name,
        author: entry.author,
        description: entry.description,
        previewUrl: `${origin}/previews/${id}.png`,
        ...(character !== undefined ? { characterName: character } : {}),
        ...(entry.version !== undefined ? { version: entry.version } : {}),
        official: false,
        featured: entry.featured === true,
      };
    }
  }
  if (!isOfficialId(id)) return null;
  const catalog = await officialCatalog();
  const skin = catalog?.skins.find((s) => s.id === id);
  return skin && catalog ? officialPageSkin(skin, catalog) : null;
}

async function likesOf(env: Env, id: string): Promise<number> {
  if (!env.DB) return 0;
  try {
    const row = await env.DB.prepare(SELECT_LIKES).bind(id).first<{ like_count: number }>();
    return Number(row?.like_count ?? 0);
  } catch (e) {
    console.error("공유 페이지 하트 수 읽기 실패", e instanceof Error ? e.message : String(e));
    return 0;
  }
}

/** 공유 페이지 열람·앱 열기 한 건을 D1 `share_views`에 더한다. 바인딩이 없거나 쓰기에 실패하면 로그만 남긴다. KV에는 쓰지 않는다. */
export async function countShare(env: Env, kind: ShareKind, target: string, step: ShareStep, day: string = utcDay()): Promise<void> {
  if (!env.DB) return;
  try {
    await env.DB.prepare(UPSERT_VIEW).bind(kind, target, day, step).run();
  } catch (e) {
    console.error("공유 열람 계수 실패", e instanceof Error ? e.message : String(e));
  }
}

function openRedirect(kind: ShareKind, id: string): Response {
  const target = `${APP_SCHEME}://${kind}/${id}`;
  return new Response(`<!doctype html><meta charset="utf-8"><a href="${target}">SessionPet에서 열기</a>`, {
    status: 302,
    headers: { Location: target, "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store", "Referrer-Policy": "no-referrer" },
  });
}

/**
 * GET·HEAD `/s/<스킨 id>`, `/p/<묶음 id>`는 공유 페이지, GET `/s/<id>/open`, `/p/<id>/open`은 앱 딥링크로 보낸다.
 * 숨긴 스킨과 없는 스킨·묶음은 404 페이지다. GET 열람은 크롤러(`bot`)와 사람(`view`)을 나눠 세고, 사람이 누른 열기는 `open`으로 센다.
 */
export async function routeShare(request: Request, env: Env, ctx: ExecutionContext, path: string, community: CommunityLookup): Promise<Response> {
  const m = SHARE_PATH.exec(path);
  if (!m) throw new HttpError(404, "not_found", "없는 주소입니다");
  const kind: ShareKind = m[1] === "s" ? "skin" : "pack";
  const id = m[2];
  const opening = m[3] !== undefined;
  const method = request.method;
  if (opening ? method !== "GET" : method !== "GET" && method !== "HEAD") {
    throw new HttpError(405, "method_not_allowed", opening ? "GET만 받습니다" : "GET 또는 HEAD만 받습니다");
  }
  const origin = new URL(request.url).origin;
  const bot = isPreviewBot(request);

  if (kind === "skin") {
    const skin = await findSkin(origin, id, community);
    if (!skin) return htmlResponse(404, notFoundPage(origin, path, kind), "no-store");
    if (opening) {
      if (!bot) ctx.waitUntil(countShare(env, kind, id, "open"));
      return openRedirect(kind, id);
    }
    if (method === "GET") ctx.waitUntil(countShare(env, kind, id, bot ? "bot" : "view"));
    return htmlResponse(200, skinPage(origin, skin, await likesOf(env, id)), PAGE_CACHE);
  }

  const catalog = isOfficialId(id) ? await officialCatalog() : null;
  const pack = catalog?.collections.find((c) => c.id === id);
  if (!catalog || !pack) return htmlResponse(404, notFoundPage(origin, path, kind), "no-store");
  if (opening) {
    if (!bot) ctx.waitUntil(countShare(env, kind, id, "open"));
    return openRedirect(kind, id);
  }
  const skins = pack.skinIds
    .map((skinId) => catalog.skins.find((s) => s.id === skinId))
    .filter((s): s is OfficialSkin => s !== undefined)
    .map((s) => officialPageSkin(s, catalog));
  const cover = skins.find((s) => s.id === pack.coverSkinId) ?? skins[0];
  if (method === "GET") ctx.waitUntil(countShare(env, kind, id, bot ? "bot" : "view"));
  return htmlResponse(200, packPage(origin, pack, skins, cover), PAGE_CACHE);
}

/** GET `/admin/shares?days=28`. 오늘 포함 `days`일 동안 스킨·묶음별 열람(`view`), 크롤러(`bot`), 앱 열기(`open`) 합계. */
export async function handleShareStats(request: Request, env: Env, now: Date = new Date()): Promise<Response> {
  await requireAdmin(request, env);
  if (!env.DB) throw new HttpError(503, "no_database", "D1 바인딩이 없습니다");
  const raw = new URL(request.url).searchParams.get("days");
  const days = raw === null ? SHARE_DAYS_DEFAULT : Number(raw);
  if (!Number.isInteger(days) || days < 1 || days > SHARE_DAYS_MAX) {
    throw new HttpError(400, "invalid_days", `days는 1~${SHARE_DAYS_MAX} 정수입니다`);
  }
  const from = new Date(Date.parse(`${now.toISOString().slice(0, 10)}T00:00:00Z`) - (days - 1) * 86_400_000).toISOString().slice(0, 10);
  const { results } = await env.DB.prepare(SELECT_SHARES)
    .bind(from, SHARE_ROWS_MAX)
    .all<{ kind: ShareKind; target: string; step: ShareStep; n: number }>();
  const items = new Map<string, { kind: ShareKind; id: string; view: number; bot: number; open: number }>();
  for (const r of results) {
    const key = `${r.kind}:${r.target}`;
    const item = items.get(key) ?? { kind: r.kind, id: r.target, view: 0, bot: 0, open: 0 };
    item[r.step] = Number(r.n);
    items.set(key, item);
  }
  return json(200, { from, days, items: [...items.values()].sort((a, b) => b.view - a.view || a.id.localeCompare(b.id)) });
}
