import type { Env } from "./common";
import { HttpError } from "./http";

/** 운영자 추천 기준. `minLikes`는 후보에 오르는 하트 수(자기 하트 제외), `max`는 커뮤니티 목록에 싣는 추천 스킨 수 상한, `candidates`는 후보 목록 상한이다. */
export const FEATURED_LIMITS = {
  minLikes: 3,
  max: 50,
  candidates: 200,
};

/** 후보 한 건의 D1 행. `featured_at`은 이미 추천했으면 그 시각, 아니면 null이다. */
export interface CandidateRow {
  id: string;
  likes: number;
  installs: number;
  featured_at: string | null;
}

const SELECT_FEATURED = "SELECT skin_id FROM skin_featured ORDER BY featured_at DESC, skin_id LIMIT ?1";
const SELECT_ONE = "SELECT 1 AS f FROM skin_featured WHERE skin_id = ?1";
const INSERT_FEATURED = "INSERT INTO skin_featured (skin_id, featured_at) VALUES (?1, ?2) ON CONFLICT(skin_id) DO NOTHING";
const DELETE_FEATURED = "DELETE FROM skin_featured WHERE skin_id = ?1";
const SELECT_CANDIDATES =
  "SELECT id, likes, installs, featured_at FROM (" +
  "SELECT s.id, " +
  "(SELECT COUNT(*) FROM skin_likes l WHERE l.skin_id = s.id AND l.own = 0) AS likes, " +
  "(SELECT COUNT(*) FROM skin_installs i WHERE i.skin_id = s.id) AS installs, " +
  "f.featured_at " +
  "FROM skins s LEFT JOIN skin_featured f ON f.skin_id = s.id WHERE s.state = 'visible' AND length(s.id) = 10" +
  ") WHERE likes >= ?1 ORDER BY likes DESC, id LIMIT ?2";

function message(e: unknown): string {
  return e instanceof Error ? e.message : String(e);
}

function featuredDb(env: Env): D1Database {
  if (!env.DB) throw new HttpError(503, "no_database", "D1 바인딩이 없습니다");
  return env.DB;
}

/** 추천한 스킨 id. 최근에 추천한 것부터 `FEATURED_LIMITS.max`개다. */
export async function featuredIds(env: Env): Promise<string[]> {
  const { results } = await featuredDb(env).prepare(SELECT_FEATURED).bind(FEATURED_LIMITS.max).all<{ skin_id: string }>();
  return results.map((r) => r.skin_id);
}

/** 운영자가 추천한 스킨이면 true. 바인딩이 없거나 읽기에 실패하면 로그만 남기고 false다. */
export async function isFeatured(env: Env, id: string): Promise<boolean> {
  if (!env.DB) return false;
  try {
    return (await env.DB.prepare(SELECT_ONE).bind(id).first()) !== null;
  } catch (e) {
    console.error("추천 여부 읽기 실패", message(e));
    return false;
  }
}

/** 추천을 기록한다. 이미 추천한 스킨이면 처음 추천한 시각을 그대로 둔다. */
export async function addFeatured(env: Env, id: string, at: string): Promise<void> {
  await featuredDb(env).prepare(INSERT_FEATURED).bind(id, at).run();
}

/** 추천을 지운다. 지운 행이 있으면 true다. */
export async function removeFeatured(env: Env, id: string): Promise<boolean> {
  const r = await featuredDb(env).prepare(DELETE_FEATURED).bind(id).run();
  return r.meta.changes > 0;
}

/** 숨기거나 지운 스킨의 추천을 지운다. 바인딩이 없거나 쓰기에 실패하면 로그만 남긴다. */
export async function forgetFeatured(env: Env, id: string): Promise<void> {
  if (!env.DB) return;
  try {
    await env.DB.prepare(DELETE_FEATURED).bind(id).run();
  } catch (e) {
    console.error("추천 정리 실패", message(e));
  }
}

/** 공개 상태이고 하트(자기 하트 제외)가 `FEATURED_LIMITS.minLikes` 이상인 10자 id 스킨. 하트 많은 순이다. 공식 스킨 행도 섞일 수 있어 호출한 쪽이 KV 메타로 커뮤니티 스킨만 남긴다. */
export async function candidateRows(env: Env): Promise<CandidateRow[]> {
  const { results } = await featuredDb(env)
    .prepare(SELECT_CANDIDATES)
    .bind(FEATURED_LIMITS.minLikes, FEATURED_LIMITS.candidates)
    .all<CandidateRow>();
  return results.map((r) => ({ id: r.id, likes: Number(r.likes), installs: Number(r.installs), featured_at: r.featured_at ?? null }));
}
