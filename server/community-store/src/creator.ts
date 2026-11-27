import { ipHashOf, requireAttempt, requireCaller } from "./board";
import { type Env, isoNow } from "./common";
import { forgetFeatured } from "./featured";
import { HttpError, json } from "./http";

export const CREATOR_LIMITS = {
  likesPerIpDay: 300,
  likesCache: "public, max-age=60",
  pageDefault: 50,
  pageMax: 200,
  creatorSkins: 500,
  recentDays: 7,
};

/** 스킨의 숨김 여부와 올린 시각. 커뮤니티 스킨은 KV `meta:<id>`에서, 공식 스킨은 목록에 있으면 지금 시각으로 돌려준다. 스킨이 없으면 null이다. */
export type SkinLookup = (id: string) => Promise<{ hidden: boolean; createdAt: string } | null>;

const SKIN_ID = /^[a-z0-9]{10}$/;
const OFFICIAL_SKIN_ID = /^[a-z0-9][a-z0-9-]{1,39}$/;
const CURSOR = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z)_([a-z0-9][a-z0-9-]{1,39})$/;
const CURSOR_START = { at: "9999-12-31T23:59:59Z", id: "zzzzzzzzzz" };
const LIKE_PATH = /^\/skins\/([^/]+)\/like$/;

function notFound(): never {
  throw new HttpError(404, "not_found", "스킨이 없습니다");
}

function creatorDb(env: Env): D1Database {
  if (!env.DB) throw new HttpError(503, "likes_unavailable", "하트 기능이 아직 준비되지 않았습니다");
  return env.DB;
}

function message(e: unknown): string {
  return e instanceof Error ? e.message : String(e);
}

/** 업로드한 스킨을 D1 `skins`에 남긴다. `author`는 `X-Board-Key` 해시이고 헤더가 없었으면 null이다. 바인딩이 없거나 쓰기에 실패하면 로그만 남긴다. */
export async function recordSkin(env: Env, id: string, author: string | null, createdAt: string): Promise<void> {
  if (!env.DB) return;
  try {
    await env.DB.prepare("INSERT OR IGNORE INTO skins (id, author_id, created_at, state) VALUES (?1, ?2, ?3, 'visible')")
      .bind(id, author, createdAt)
      .run();
  } catch (e) {
    console.error("스킨 작성자 기록 실패", message(e));
  }
}

/** 신고로 숨긴 스킨을 D1에서도 숨긴다. 하트 수 목록과 내 하트 목록, 운영자 추천에서 빠진다. */
export async function hideSkin(env: Env, id: string): Promise<void> {
  if (!env.DB) return;
  try {
    await env.DB.prepare("UPDATE skins SET state = 'hidden' WHERE id = ?1").bind(id).run();
  } catch (e) {
    console.error("스킨 숨김 기록 실패", message(e));
  }
  await forgetFeatured(env, id);
}

/** 지운 스킨의 하트, 설치별 받기 기록, 작성자 행, 운영자 추천을 지운다. */
export async function dropSkin(env: Env, id: string): Promise<void> {
  if (!env.DB) return;
  try {
    await env.DB.batch([
      env.DB.prepare("DELETE FROM skin_likes WHERE skin_id = ?1").bind(id),
      env.DB.prepare("DELETE FROM skins WHERE id = ?1").bind(id),
    ]);
  } catch (e) {
    console.error("스킨 하트 정리 실패", message(e));
  }
  try {
    await env.DB.prepare("DELETE FROM skin_installs WHERE skin_id = ?1").bind(id).run();
  } catch (e) {
    console.error("스킨 받기 기록 정리 실패", message(e));
  }
  await forgetFeatured(env, id);
}

/**
 * POST(하트 누름)·DELETE(취소) /skins/<id>/like. 설치마다 스킨 하나에 한 번만 센다.
 * 올린 사람이 자기 스킨에 누른 하트는 `own = 1`로 저장해 제작자 합계에서 뺀다. 표시하는 `likeCount`에는 들어간다.
 * 목록에 없는 스킨과 숨긴 스킨은 404다. 작성자 행이 없는 예전 스킨과 공식 스킨은 이때 `author_id` 없이 행을 만든다(공식은 `created_at`이 첫 하트 시각).
 */
async function handleLike(request: Request, env: Env, rawId: string, liked: boolean, lookup: SkinLookup): Promise<Response> {
  const db = creatorDb(env);
  if (!SKIN_ID.test(rawId) && !OFFICIAL_SKIN_ID.test(rawId)) notFound();
  const author = await requireCaller(request);
  const ip = await ipHashOf(env, request);
  await requireAttempt(
    db, ip, "skin_like", CREATOR_LIMITS.likesPerIpDay, "ip_daily_limit",
    `한 곳에서 하루 하트는 ${CREATOR_LIMITS.likesPerIpDay}번까지 누를 수 있습니다`,
  );
  const meta = await lookup(rawId);
  if (!meta || meta.hidden) notFound();
  const mine = "SELECT 1 FROM skin_likes WHERE skin_id = ?1 AND author_id = ?2";
  const write = liked
    ? [
        db
          .prepare(`UPDATE skins SET like_count = like_count + 1 WHERE id = ?1 AND state = 'visible' AND NOT EXISTS (${mine})`)
          .bind(rawId, author),
        db
          .prepare(
            "INSERT OR IGNORE INTO skin_likes (skin_id, author_id, created_at, own) " +
              "SELECT ?1, ?2, ?3, CASE WHEN author_id = ?2 THEN 1 ELSE 0 END FROM skins WHERE id = ?1 AND state = 'visible'",
          )
          .bind(rawId, author, isoNow()),
      ]
    : [
        db
          .prepare(`UPDATE skins SET like_count = like_count - 1 WHERE id = ?1 AND like_count > 0 AND EXISTS (${mine})`)
          .bind(rawId, author),
        db.prepare("DELETE FROM skin_likes WHERE skin_id = ?1 AND author_id = ?2").bind(rawId, author),
      ];
  const results = await db.batch<{ state: string; likes: number; liked: number }>([
    db
      .prepare("INSERT OR IGNORE INTO skins (id, author_id, created_at, state) VALUES (?1, NULL, ?2, 'visible')")
      .bind(rawId, meta.createdAt),
    ...write,
    db.prepare(`SELECT state, like_count AS likes, EXISTS (${mine}) AS liked FROM skins WHERE id = ?1`).bind(rawId, author),
  ]);
  const row = results[results.length - 1].results[0];
  if (!row || row.state !== "visible") notFound();
  return json(200, { id: rawId, liked: row.liked === 1, likeCount: row.likes });
}

/** GET /skins/likes. 하트가 하나 이상인 공개 스킨의 id별 하트 수. 60초 캐시한다. */
async function handleLikeCounts(env: Env): Promise<Response> {
  const db = creatorDb(env);
  const { results } = await db
    .prepare("SELECT id, like_count FROM skins WHERE state = 'visible' AND like_count > 0")
    .all<{ id: string; like_count: number }>();
  const likes = Object.fromEntries(results.map((r) => [r.id, r.like_count]));
  return json(200, { generatedAt: isoNow(), likes }, { "Cache-Control": CREATOR_LIMITS.likesCache });
}

function limitParam(url: URL): number {
  const raw = url.searchParams.get("limit");
  if (raw === null || raw === "") return CREATOR_LIMITS.pageDefault;
  const n = Number(raw);
  if (!Number.isInteger(n) || n < 1 || n > CREATOR_LIMITS.pageMax) {
    throw new HttpError(400, "invalid_field", `limit는 1~${CREATOR_LIMITS.pageMax}이어야 합니다`);
  }
  return n;
}

function cursorParam(url: URL): { at: string; id: string } {
  const raw = url.searchParams.get("before");
  if (raw === null || raw === "") return CURSOR_START;
  const m = CURSOR.exec(raw);
  if (!m) throw new HttpError(400, "invalid_field", "before 형식이 올바르지 않습니다");
  return { at: m[1], id: m[2] };
}

/** GET /me/likes?limit=50&before=<next>. 이 설치가 하트를 누른 공개 스킨 id. 최근에 누른 것부터이고 `next`가 있으면 그 값으로 다음 쪽을 받는다. */
async function handleMyLikes(request: Request, env: Env): Promise<Response> {
  const db = creatorDb(env);
  const author = await requireCaller(request);
  const url = new URL(request.url);
  const limit = limitParam(url);
  const before = cursorParam(url);
  const { results } = await db
    .prepare(
      "SELECT l.skin_id AS id, l.created_at FROM skin_likes l JOIN skins s ON s.id = l.skin_id " +
        "WHERE l.author_id = ?1 AND s.state = 'visible' AND (l.created_at < ?2 OR (l.created_at = ?2 AND l.skin_id < ?3)) " +
        "ORDER BY l.created_at DESC, l.skin_id DESC LIMIT ?4",
    )
    .bind(author, before.at, before.id, limit + 1)
    .all<{ id: string; created_at: string }>();
  const page = results.slice(0, limit);
  const last = page[page.length - 1];
  return json(200, {
    likes: page.map((r) => ({ id: r.id, likedAt: r.created_at })),
    next: results.length > limit && last ? `${last.created_at}_${last.id}` : null,
  });
}

/** 오늘(UTC)을 포함한 최근 `CREATOR_LIMITS.recentDays`개 날짜의 첫날. `YYYY-MM-DD`다. */
export function recentSince(now: Date): string {
  const today = Date.parse(`${now.toISOString().slice(0, 10)}T00:00:00Z`);
  return new Date(today - (CREATOR_LIMITS.recentDays - 1) * 86_400_000).toISOString().slice(0, 10);
}

/**
 * GET /me/creator. 이 설치가 올린 공개 스킨별 받은 하트(자기 하트 제외), 내려받기 수, 받은 서로 다른 설치 수(`skin_installs`)와 그 합계.
 * `newLikes`·`newInstalls`는 `recentSince`(오늘 포함 7개 날짜의 첫날, UTC) 이후의 새 하트와 새 설치다. D1 읽기만 하고 KV는 쓰지 않는다.
 * 업로드 때 설치 키를 보낸 스킨만 잡힌다.
 */
async function handleCreator(request: Request, env: Env, now: Date = new Date()): Promise<Response> {
  const db = creatorDb(env);
  const author = await requireCaller(request);
  const since = recentSince(now);
  const { results } = await db
    .prepare(
      "SELECT s.id, " +
        "(SELECT COUNT(*) FROM skin_likes l WHERE l.skin_id = s.id AND l.own = 0) AS likes, " +
        "(SELECT COUNT(*) FROM skin_likes l WHERE l.skin_id = s.id AND l.own = 0 AND l.created_at >= ?3) AS new_likes, " +
        "COALESCE((SELECT SUM(d.n) FROM downloads d WHERE d.id = s.id), 0) AS downloads, " +
        "(SELECT COUNT(*) FROM skin_installs i WHERE i.skin_id = s.id) AS installs, " +
        "(SELECT COUNT(*) FROM skin_installs i WHERE i.skin_id = s.id AND i.day >= ?4) AS new_installs " +
        "FROM skins s WHERE s.author_id = ?1 AND s.state = 'visible' ORDER BY s.created_at DESC, s.id DESC LIMIT ?2",
    )
    .bind(author, CREATOR_LIMITS.creatorSkins, `${since}T00:00:00Z`, since)
    .all<{ id: string; likes: number; new_likes: number; downloads: number; installs: number; new_installs: number }>();
  const skins = results.map((r) => ({
    id: r.id,
    likes: Number(r.likes),
    downloads: Number(r.downloads),
    installs: Number(r.installs),
    newLikes: Number(r.new_likes),
    newInstalls: Number(r.new_installs),
  }));
  const sum = (pick: (s: (typeof skins)[number]) => number) => skins.reduce((n, s) => n + pick(s), 0);
  return json(200, {
    skins,
    likes: sum((s) => s.likes),
    downloads: sum((s) => s.downloads),
    installs: sum((s) => s.installs),
    newLikes: sum((s) => s.newLikes),
    newInstalls: sum((s) => s.newInstalls),
    recentSince: since,
  });
}

/** 이 모듈이 처리하는 주소면 true. */
export function isCreatorPath(path: string): boolean {
  return path === "/skins/likes" || path === "/me/likes" || path === "/me/creator" || LIKE_PATH.test(path);
}

/** `/skins/likes`, `/skins/<id>/like`, `/me/likes`, `/me/creator`를 처리한다. */
export async function routeCreator(request: Request, env: Env, path: string, lookup: SkinLookup): Promise<Response> {
  const method = request.method;
  const like = LIKE_PATH.exec(path);
  if (like) {
    if (method !== "POST" && method !== "DELETE") throw new HttpError(405, "method_not_allowed", "POST 또는 DELETE만 받습니다");
    return handleLike(request, env, like[1], method === "POST", lookup);
  }
  if (method !== "GET") throw new HttpError(405, "method_not_allowed", "GET만 받습니다");
  if (path === "/skins/likes") return handleLikeCounts(env);
  if (path === "/me/likes") return handleMyLikes(request, env);
  return handleCreator(request, env);
}
