import {
  BOARD_LIMITS,
  DAY_MS,
  ID_PATTERN,
  POST_COLUMNS,
  type PostRow,
  VISIBLE,
  authorView,
  boardDb,
  callerOf,
  cursorParam,
  hydrate,
  idAt,
  intParam,
  invalid,
  ipHashOf,
  isoAt,
  marks,
  normalizeTag,
  notFound,
  parseTagList,
  readJson,
  requireAttempt,
  requireCaller,
  stringOf,
} from "./board";
import { type Env, requireAdmin } from "./common";
import { HttpError, json } from "./http";
import { charCount, cleanText } from "./validate";

export const THREADS_LIMITS = {
  savesPerKind: 1000,
  savesPerIpDay: 300,
  subscriptions: 50,
  subscribesPerIpDay: 100,
  subscriberFloor: 3,
  activityDays: 30,
  activityPage: 50,
  activityPreview: 40,
  pulseCap: 99,
  communitiesCache: "public, max-age=300",
  skinsPage: 200,
  communityNameChars: 20,
  communityEmojiChars: 8,
  communityDescriptionChars: 80,
};

const SAVE_CURSOR = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z)_([A-Za-z0-9-]{1,40})$/;
const ISO_AT = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/;
const SKIN_ID = /^[a-z0-9][a-z0-9-]{1,39}$/;
const CURSOR_END = { at: "9999-12-31T23:59:59Z", target: "~" };
const COMMUNITY_PATH = /^\/board\/communities\/([^/]+)$/;
const ADMIN_COMMUNITY_PATH = /^\/admin\/board\/communities\/([^/]+)$/;

type SaveKind = "post" | "skin";

/** 활동 한 줄. `target.id`는 글 id 또는 스킨 id 문자열이다. `actor`는 답글에만, `preview`는 답글 본문이나 좋아요 받은 글 본문의 앞 40자다. */
export interface ActivityItem {
  kind: "reply" | "post_like" | "skin_like" | "skin_install";
  at: string;
  target: { type: "post" | "skin"; id: string };
  count: number;
  actor?: { name: string; tag: string };
  preview?: string;
}

function decodeTag(raw: string): string {
  let decoded: string;
  try {
    decoded = decodeURIComponent(raw);
  } catch {
    notFound();
  }
  const tag = normalizeTag(decoded);
  if (tag === null) notFound();
  return tag;
}

function shortText(s: string): string {
  return Array.from(s.replace(/\s+/g, " ").trim()).slice(0, THREADS_LIMITS.activityPreview).join("");
}

function saveCursor(url: URL): { at: string; target: string } {
  const raw = url.searchParams.get("before");
  if (raw === null || raw === "") return CURSOR_END;
  const m = SAVE_CURSOR.exec(raw);
  if (!m) invalid("before 형식이 올바르지 않습니다");
  return { at: m[1], target: m[2] };
}

function isoParam(url: URL, key: string): string | null {
  const raw = url.searchParams.get(key);
  if (raw === null || raw === "") return null;
  if (!ISO_AT.test(raw) || Number.isNaN(Date.parse(raw))) invalid(`${key}는 ISO 시각(YYYY-MM-DDTHH:MM:SSZ)이어야 합니다`);
  return raw;
}

function saveKind(raw: unknown): SaveKind {
  if (raw !== "post" && raw !== "skin") invalid("kind는 post 또는 skin이어야 합니다");
  return raw;
}

/**
 * POST /me/saves. JSON `{kind, id, saved}`. 저장은 설치마다 종류별 1,000개까지이고 넘으면 409 `save_limit`이다.
 * 요청마다 IP 시도 횟수를 올려 하루 300회를 넘으면 429다. 글은 보이는 글만 저장할 수 있고, 스킨은 id 형식만 확인한다.
 */
async function handleSave(request: Request, env: Env): Promise<Response> {
  const db = boardDb(env);
  const me = await requireCaller(request);
  const ip = await ipHashOf(env, request);
  await requireAttempt(
    db, ip, "save", THREADS_LIMITS.savesPerIpDay, "ip_daily_limit",
    `한 곳에서 하루 저장은 ${THREADS_LIMITS.savesPerIpDay}번까지 할 수 있습니다`,
  );
  const input = await readJson(request);
  const kind = saveKind(input.kind);
  const id = stringOf(input.id, "id");
  if (typeof input.saved !== "boolean") invalid("saved는 true 또는 false여야 합니다");
  if (kind === "post" ? !ID_PATTERN.test(id) : !SKIN_ID.test(id)) invalid("id 형식이 올바르지 않습니다");
  if (!input.saved) {
    await db.prepare("DELETE FROM saves WHERE author_id = ?1 AND kind = ?2 AND target = ?3").bind(me, kind, id).run();
    return json(200, { kind, id, saved: false });
  }
  if (kind === "post") {
    const post = await db.prepare(`SELECT 1 AS ok FROM board_posts WHERE id = ?1 AND state IN ${VISIBLE}`).bind(Number(id)).first();
    if (!post) notFound();
  }
  const result = await db
    .prepare(
      "INSERT OR IGNORE INTO saves (author_id, kind, target, created_at) SELECT ?1, ?2, ?3, ?4 " +
        "WHERE (SELECT COUNT(*) FROM saves WHERE author_id = ?1 AND kind = ?2) < ?5",
    )
    .bind(me, kind, id, isoAt(Date.now()), THREADS_LIMITS.savesPerKind)
    .run();
  if ((result.meta.changes ?? 0) === 0) {
    const kept = await db.prepare("SELECT 1 AS ok FROM saves WHERE author_id = ?1 AND kind = ?2 AND target = ?3").bind(me, kind, id).first();
    if (!kept) {
      throw new HttpError(409, "save_limit", `저장은 ${THREADS_LIMITS.savesPerKind.toLocaleString("en-US")}개까지입니다. 저장됨에서 정리해 주세요`);
    }
  }
  return json(200, { kind, id, saved: true });
}

/**
 * GET /me/saves?kind=post|skin&before=<next>&limit=. 최근 저장 순이다.
 * 글은 `{posts, next}`로 보이는 글만 돌려주고, 스킨은 `{skins: [{id, savedAt}], next}`로 id만 돌려준다.
 */
async function handleSaves(request: Request, env: Env): Promise<Response> {
  const db = boardDb(env);
  const me = await requireCaller(request);
  const url = new URL(request.url);
  const kind = saveKind(url.searchParams.get("kind") ?? "post");
  const before = saveCursor(url);
  if (kind === "skin") {
    const limit = intParam(url, "limit", THREADS_LIMITS.skinsPage, 1, THREADS_LIMITS.skinsPage);
    const { results } = await db
      .prepare(
        "SELECT target, created_at FROM saves WHERE author_id = ?1 AND kind = 'skin' " +
          "AND (created_at < ?2 OR (created_at = ?2 AND target < ?3)) ORDER BY created_at DESC, target DESC LIMIT ?4",
      )
      .bind(me, before.at, before.target, limit + 1)
      .all<{ target: string; created_at: string }>();
    const page = results.slice(0, limit);
    const last = page[page.length - 1];
    return json(200, {
      skins: page.map((r) => ({ id: r.target, savedAt: r.created_at })),
      next: results.length > limit && last ? `${last.created_at}_${last.target}` : null,
    });
  }
  const limit = intParam(url, "limit", BOARD_LIMITS.pageDefault, 1, BOARD_LIMITS.pageMax);
  const { results } = await db
    .prepare(
      `SELECT ${POST_COLUMNS}, v.created_at AS saved_at, v.target AS saved_target FROM saves v ` +
        "JOIN board_posts p ON p.id = CAST(v.target AS INTEGER) " +
        `WHERE v.author_id = ?1 AND v.kind = 'post' AND p.state IN ${VISIBLE} ` +
        "AND (v.created_at < ?2 OR (v.created_at = ?2 AND v.target < ?3)) ORDER BY v.created_at DESC, v.target DESC LIMIT ?4",
    )
    .bind(me, before.at, before.target, limit + 1)
    .all<PostRow & { saved_at: string; saved_target: string }>();
  const page = results.slice(0, limit);
  const last = page[page.length - 1];
  return json(200, {
    posts: await hydrate(db, page),
    next: results.length > limit && last ? `${last.saved_at}_${last.saved_target}` : null,
  });
}

/** GET /board/me/likes?before=<next>&limit=20. 이 설치가 좋아요를 누른 보이는 글. 최근에 누른 것부터다. */
async function handleMyLikedPosts(request: Request, env: Env): Promise<Response> {
  const db = boardDb(env);
  const me = await requireCaller(request);
  const url = new URL(request.url);
  const before = saveCursor(url);
  const limit = intParam(url, "limit", BOARD_LIMITS.pageDefault, 1, BOARD_LIMITS.pageMax);
  const { results } = await db
    .prepare(
      `SELECT ${POST_COLUMNS}, l.created_at AS liked_at FROM board_likes l JOIN board_posts p ON p.id = l.post_id ` +
        `WHERE l.author_id = ?1 AND p.state IN ${VISIBLE} ` +
        "AND (l.created_at < ?2 OR (l.created_at = ?2 AND CAST(l.post_id AS TEXT) < ?3)) ORDER BY l.created_at DESC, l.post_id DESC LIMIT ?4",
    )
    .bind(me, before.at, before.target, limit + 1)
    .all<PostRow & { liked_at: string }>();
  const page = results.slice(0, limit);
  const last = page[page.length - 1];
  return json(200, {
    posts: await hydrate(db, page),
    next: results.length > limit && last ? `${last.liked_at}_${last.id}` : null,
  });
}

/** GET /board/me/posts?cursor=<id>&limit=20. 이 설치가 쓴 보이는 글. 최신 글부터다. */
async function handleMyPosts(request: Request, env: Env): Promise<Response> {
  const db = boardDb(env);
  const me = await requireCaller(request);
  const url = new URL(request.url);
  const before = cursorParam(url, "cursor") ?? Number.MAX_SAFE_INTEGER;
  const limit = intParam(url, "limit", BOARD_LIMITS.pageDefault, 1, BOARD_LIMITS.pageMax);
  const { results } = await db
    .prepare(`SELECT ${POST_COLUMNS} FROM board_posts p WHERE p.author_id = ?1 AND p.state IN ${VISIBLE} AND p.id < ?2 ORDER BY p.id DESC LIMIT ?3`)
    .bind(me, before, limit + 1)
    .all<PostRow>();
  const page = results.slice(0, limit);
  return json(200, { posts: await hydrate(db, page), nextCursor: results.length > limit ? String(page[page.length - 1].id) : null });
}

/**
 * 내 글·내 스킨에 다른 설치가 남긴 반응을 기존 표에서 계산한다. `since` 이후이고 `before`보다 이른 것만, 최신부터 `limit`개다.
 * 답글은 한 줄씩, 좋아요·스킨 하트·스킨 받기는 대상과 UTC 날짜별로 묶는다.
 */
export async function collectActivity(
  db: D1Database,
  me: string,
  o: { since: string; before: string; limit: number },
): Promise<ActivityItem[]> {
  const sinceDay = o.since.slice(0, 10);
  const [replies, postLikes, skinLikes, installs] = await Promise.all([
    db
      .prepare(
        "SELECT r.post_id, r.author_id, r.author_name, r.body, r.created_at FROM board_posts p " +
          "JOIN board_replies r ON r.post_id = p.id " +
          `WHERE p.author_id = ?1 AND p.state IN ${VISIBLE} AND r.state IN ${VISIBLE} AND r.author_id != ?1 ` +
          "AND r.created_at > ?2 AND r.created_at < ?3 ORDER BY r.created_at DESC LIMIT ?4",
      )
      .bind(me, o.since, o.before, o.limit)
      .all<{ post_id: number; author_id: string; author_name: string; body: string; created_at: string }>(),
    db
      .prepare(
        "SELECT l.post_id, substr(l.created_at, 1, 10) AS day, COUNT(*) AS n, MAX(l.created_at) AS at, p.body FROM board_posts p " +
          "JOIN board_likes l ON l.post_id = p.id " +
          `WHERE p.author_id = ?1 AND p.state IN ${VISIBLE} AND l.author_id != ?1 AND l.created_at > ?2 ` +
          "GROUP BY l.post_id, day HAVING MAX(l.created_at) < ?3 ORDER BY at DESC LIMIT ?4",
      )
      .bind(me, o.since, o.before, o.limit)
      .all<{ post_id: number; day: string; n: number; at: string; body: string }>(),
    db
      .prepare(
        "SELECT l.skin_id, substr(l.created_at, 1, 10) AS day, COUNT(*) AS n, MAX(l.created_at) AS at FROM skins s " +
          "JOIN skin_likes l ON l.skin_id = s.id " +
          "WHERE s.author_id = ?1 AND s.state = 'visible' AND l.own = 0 AND l.created_at > ?2 " +
          "GROUP BY l.skin_id, day HAVING MAX(l.created_at) < ?3 ORDER BY at DESC LIMIT ?4",
      )
      .bind(me, o.since, o.before, o.limit)
      .all<{ skin_id: string; day: string; n: number; at: string }>(),
    db
      .prepare(
        "SELECT i.skin_id, i.day, COUNT(*) AS n FROM skins s JOIN skin_installs i ON i.skin_id = s.id " +
          "WHERE s.author_id = ?1 AND s.state = 'visible' AND i.day >= ?2 " +
          "AND (i.day || 'T00:00:00Z') > ?3 AND (i.day || 'T00:00:00Z') < ?4 " +
          "GROUP BY i.skin_id, i.day ORDER BY i.day DESC LIMIT ?5",
      )
      .bind(me, sinceDay, o.since, o.before, o.limit)
      .all<{ skin_id: string; day: string; n: number }>(),
  ]);
  const items: ActivityItem[] = [
    ...replies.results.map((r): ActivityItem => ({
      kind: "reply",
      at: r.created_at,
      target: { type: "post", id: String(r.post_id) },
      count: 1,
      actor: authorView(r.author_id, r.author_name),
      preview: shortText(r.body),
    })),
    ...postLikes.results.map((r): ActivityItem => ({
      kind: "post_like",
      at: r.at,
      target: { type: "post", id: String(r.post_id) },
      count: Number(r.n),
      preview: shortText(r.body),
    })),
    ...skinLikes.results.map((r): ActivityItem => ({
      kind: "skin_like",
      at: r.at,
      target: { type: "skin", id: r.skin_id },
      count: Number(r.n),
    })),
    ...installs.results.map((r): ActivityItem => ({
      kind: "skin_install",
      at: `${r.day}T00:00:00Z`,
      target: { type: "skin", id: r.skin_id },
      count: Number(r.n),
    })),
  ];
  items.sort((a, b) => (a.at === b.at ? 0 : a.at < b.at ? 1 : -1));
  return items.slice(0, o.limit);
}

function activityFloor(now: number): string {
  return isoAt(now - THREADS_LIMITS.activityDays * DAY_MS);
}

/**
 * GET /me/activity?before=<at>&limit=50[&since=<at>][&kind=skin]. 최근 30일 반응. `next`가 있으면 `before`로 넘겨 다음 쪽을 받는다.
 * `since`를 주면 그 시각 뒤 반응만 준다(30일보다 앞이면 30일). `kind=skin`이면 내 스킨 하트·받기만 준다.
 */
async function handleActivity(request: Request, env: Env): Promise<Response> {
  const db = boardDb(env);
  const me = await requireCaller(request);
  const url = new URL(request.url);
  const before = isoParam(url, "before") ?? CURSOR_END.at;
  const limit = intParam(url, "limit", THREADS_LIMITS.activityPage, 1, THREADS_LIMITS.activityPage);
  const floor = activityFloor(Date.now());
  const sinceRaw = isoParam(url, "since");
  const since = sinceRaw !== null && sinceRaw > floor ? sinceRaw : floor;
  const kind = url.searchParams.get("kind");
  if (kind !== null && kind !== "skin") invalid("kind는 skin만 받습니다");
  const all = await collectActivity(db, me, { since, before, limit: limit + 1 });
  const items = kind === "skin" ? all.filter((i) => i.target.type === "skin") : all;
  const page = items.slice(0, limit);
  const last = page[page.length - 1];
  return json(200, { items: page, next: items.length > limit && last ? last.at : null });
}

/** `after`가 하나면 모든 태그에 쓰고, 여럿이면 `tags`와 같은 순서·같은 개수여야 한다. */
function aftersParam(url: URL, count: number): number[] {
  const raw = url.searchParams.get("after") ?? "";
  const parts = raw === "" ? [] : raw.split(",");
  const values = parts.map((p) => {
    if (!/^(0|[1-9][0-9]{0,15})$/.test(p) || !Number.isSafeInteger(Number(p))) invalid("after 형식이 올바르지 않습니다");
    return Number(p);
  });
  if (values.length === 0) return Array.from({ length: count }, () => 0);
  if (values.length === 1) return Array.from({ length: count }, () => values[0]);
  if (values.length !== count) invalid("after는 하나이거나 tags와 같은 개수여야 합니다");
  return values;
}

/**
 * GET /me/pulse?tags=a,b&after=<id>[,<id>…]&activitySince=<at>. 구독 태그별 새 글 수와 활동 수를 한 번에 준다.
 * 태그 조건은 `board_post_tags`의 (태그, 글 id) 범위로 읽는다. 수는 최대 99다. `activitySince`가 없으면 활동은 최근 30일 전체를 센다.
 */
async function handlePulse(request: Request, env: Env): Promise<Response> {
  const db = boardDb(env);
  const me = await requireCaller(request);
  const url = new URL(request.url);
  const tags = parseTagList(url.searchParams.get("tags") ?? "", 0, BOARD_LIMITS.filterTags);
  const afters = aftersParam(url, tags.length);
  const floor = activityFloor(Date.now());
  const sinceRaw = isoParam(url, "activitySince");
  const since = sinceRaw !== null && sinceRaw > floor ? sinceRaw : floor;
  const cap = THREADS_LIMITS.pulseCap;
  let newPosts = { count: 0, latestId: null as number | null, byTag: {} as Record<string, number> };
  if (tags.length > 0) {
    const ranges = tags.map(() => "(t.tag = ? AND t.post_id > ?)").join(" OR ");
    const binds = tags.flatMap((tag, i) => [tag, afters[i]]);
    const from = `FROM board_post_tags t JOIN board_posts p ON p.id = t.post_id WHERE p.state IN ${VISIBLE} AND (${ranges})`;
    const [perTag, total] = await Promise.all([
      db.prepare(`SELECT t.tag AS tag, COUNT(*) AS n, MAX(t.post_id) AS latest ${from} GROUP BY t.tag`).bind(...binds)
        .all<{ tag: string; n: number; latest: number }>(),
      db.prepare(`SELECT COUNT(*) AS n FROM (SELECT DISTINCT t.post_id ${from} LIMIT ?)`).bind(...binds, cap).first<{ n: number }>(),
    ]);
    const byTag: Record<string, number> = {};
    let latest: number | null = null;
    for (const row of perTag.results) {
      byTag[row.tag] = Math.min(Number(row.n), cap);
      latest = latest === null ? Number(row.latest) : Math.max(latest, Number(row.latest));
    }
    newPosts = { count: Math.min(Number(total?.n ?? 0), cap), latestId: latest, byTag };
  }
  const activity = await collectActivity(db, me, { since, before: CURSOR_END.at, limit: cap });
  return json(200, { newPosts, activity: activity.length });
}

interface CommunityRow {
  tag: string;
  name: string;
  emoji: string;
  description: string;
  sort: number;
}

async function subscriberCounts(db: D1Database, tags: string[]): Promise<Map<string, number>> {
  if (tags.length === 0) return new Map();
  const { results } = await db
    .prepare(`SELECT target, COUNT(*) AS n FROM subscriptions WHERE kind = 'tag' AND target IN (${marks(tags.length)}) GROUP BY target`)
    .bind(...tags)
    .all<{ target: string; n: number }>();
  return new Map(results.map((r) => [r.target, Number(r.n)]));
}

function shownSubscribers(n: number | undefined): { subscribers?: number } {
  return n !== undefined && n >= THREADS_LIMITS.subscriberFloor ? { subscribers: n } : {};
}

/** GET /board/communities. 운영자가 지정하고 보이게 둔 커뮤니티만 `sort` 순으로. 구독자 수는 3명 미만이면 뺀다. */
async function handleCommunities(env: Env): Promise<Response> {
  const db = boardDb(env);
  const { results } = await db
    .prepare("SELECT tag, name, emoji, description, sort FROM board_communities WHERE state = 'visible' ORDER BY sort, tag")
    .all<CommunityRow>();
  const tags = results.map((r) => r.tag);
  const since = idAt(Date.now() - BOARD_LIMITS.popularDays * DAY_MS);
  const [subs, recent] = await Promise.all([
    subscriberCounts(db, tags),
    tags.length === 0
      ? Promise.resolve(new Map<string, number>())
      : db
          .prepare(
            `SELECT t.tag, COUNT(*) AS n FROM board_post_tags t JOIN board_posts p ON p.id = t.post_id WHERE t.tag IN (${marks(tags.length)}) ` +
              `AND t.post_id >= ? AND p.state IN ${VISIBLE} GROUP BY t.tag`,
          )
          .bind(...tags, since)
          .all<{ tag: string; n: number }>()
          .then((r) => new Map(r.results.map((x) => [x.tag, Number(x.n)]))),
  ]);
  const communities = results.map((r) => ({
    tag: r.tag,
    name: r.name,
    emoji: r.emoji,
    description: r.description,
    posts30: recent.get(r.tag) ?? 0,
    ...shownSubscribers(subs.get(r.tag)),
  }));
  return json(200, { communities }, { "Cache-Control": THREADS_LIMITS.communitiesCache });
}

/** GET /board/communities/<tag>. 지정 여부와 상관없이 태그 하나의 글 수, 최근 30일 글 수, 구독자 수(3명 이상일 때), 내 구독 여부. */
async function handleCommunity(request: Request, env: Env, rawTag: string): Promise<Response> {
  const db = boardDb(env);
  const tag = decodeTag(rawTag);
  const me = (await callerOf(request)) ?? "";
  const since = idAt(Date.now() - BOARD_LIMITS.popularDays * DAY_MS);
  const [meta, counts, subs] = await Promise.all([
    db.prepare("SELECT tag, name, emoji, description, sort FROM board_communities WHERE tag = ?1 AND state = 'visible'").bind(tag).first<CommunityRow>(),
    db
      .prepare(
        "SELECT COUNT(*) AS posts, COALESCE(SUM(CASE WHEN t.post_id >= ?2 THEN 1 ELSE 0 END), 0) AS posts30 " +
          `FROM board_post_tags t JOIN board_posts p ON p.id = t.post_id WHERE t.tag = ?1 AND p.state IN ${VISIBLE}`,
      )
      .bind(tag, since)
      .first<{ posts: number; posts30: number }>(),
    db
      .prepare(
        "SELECT (SELECT COUNT(*) FROM subscriptions WHERE kind = 'tag' AND target = ?1) AS n, " +
          "EXISTS (SELECT 1 FROM subscriptions WHERE author_id = ?2 AND kind = 'tag' AND target = ?1) AS mine",
      )
      .bind(tag, me)
      .first<{ n: number; mine: number }>(),
  ]);
  return json(200, {
    tag,
    official: meta !== null,
    name: meta?.name ?? tag,
    ...(meta ? { emoji: meta.emoji, description: meta.description } : {}),
    posts: Number(counts?.posts ?? 0),
    posts30: Number(counts?.posts30 ?? 0),
    ...shownSubscribers(Number(subs?.n ?? 0)),
    subscribed: subs?.mine === 1,
  });
}

/** GET /me/subscriptions. 이 설치가 구독한 커뮤니티(태그)와 캐릭터. 구독한 순서다. */
async function handleSubscriptions(request: Request, env: Env): Promise<Response> {
  const db = boardDb(env);
  const me = await requireCaller(request);
  const { results } = await db
    .prepare("SELECT kind, target, created_at FROM subscriptions WHERE author_id = ?1 ORDER BY created_at, target LIMIT ?2")
    .bind(me, THREADS_LIMITS.subscriptions * 2)
    .all<{ kind: string; target: string; created_at: string }>();
  return json(200, { subscriptions: results.map((r) => ({ kind: r.kind, target: r.target, createdAt: r.created_at })) });
}

/**
 * POST /me/subscriptions. JSON `{kind: "tag"|"character", target, subscribed}`. 설치마다 종류별 50개까지이고 넘으면 409 `subscription_limit`이다.
 * 요청마다 IP 시도 횟수를 올려 하루 100회를 넘으면 429다.
 */
async function handleSubscribe(request: Request, env: Env): Promise<Response> {
  const db = boardDb(env);
  const me = await requireCaller(request);
  const ip = await ipHashOf(env, request);
  await requireAttempt(
    db, ip, "subscribe", THREADS_LIMITS.subscribesPerIpDay, "ip_daily_limit",
    `한 곳에서 하루 구독 변경은 ${THREADS_LIMITS.subscribesPerIpDay}번까지 할 수 있습니다`,
  );
  const input = await readJson(request);
  if (input.kind !== "tag" && input.kind !== "character") invalid("kind는 tag 또는 character여야 합니다");
  const kind = input.kind;
  const raw = stringOf(input.target, "target");
  const target = kind === "tag" ? normalizeTag(raw) : SKIN_ID.test(raw) ? raw : null;
  if (target === null) invalid("target 형식이 올바르지 않습니다");
  if (typeof input.subscribed !== "boolean") invalid("subscribed는 true 또는 false여야 합니다");
  if (!input.subscribed) {
    await db.prepare("DELETE FROM subscriptions WHERE author_id = ?1 AND kind = ?2 AND target = ?3").bind(me, kind, target).run();
    return json(200, { kind, target, subscribed: false });
  }
  const result = await db
    .prepare(
      "INSERT OR IGNORE INTO subscriptions (author_id, kind, target, created_at) SELECT ?1, ?2, ?3, ?4 " +
        "WHERE (SELECT COUNT(*) FROM subscriptions WHERE author_id = ?1 AND kind = ?2) < ?5",
    )
    .bind(me, kind, target, isoAt(Date.now()), THREADS_LIMITS.subscriptions)
    .run();
  if ((result.meta.changes ?? 0) === 0) {
    const kept = await db.prepare("SELECT 1 AS ok FROM subscriptions WHERE author_id = ?1 AND kind = ?2 AND target = ?3").bind(me, kind, target).first();
    if (!kept) throw new HttpError(409, "subscription_limit", `구독은 ${THREADS_LIMITS.subscriptions}개까지입니다`);
  }
  return json(200, { kind, target, subscribed: true });
}

function limitedText(value: unknown, key: string, min: number, max: number): string {
  const text = cleanText(stringOf(value, key));
  const n = charCount(text);
  if (n < min || n > max) invalid(`${key}는 ${min}~${max}자여야 합니다`);
  return text;
}

/** POST /admin/board/communities/<tag>. `Bearer <ADMIN_TOKEN>`. JSON `{name, emoji, description, sort, state}`로 운영자 지정 커뮤니티를 넣거나 고친다. */
async function handleAdminCommunity(request: Request, env: Env, rawTag: string): Promise<Response> {
  await requireAdmin(request, env);
  const db = boardDb(env);
  const tag = decodeTag(rawTag);
  const input = await readJson(request);
  const name = limitedText(input.name, "name", 1, THREADS_LIMITS.communityNameChars);
  const emoji = limitedText(input.emoji, "emoji", 1, THREADS_LIMITS.communityEmojiChars);
  const description = limitedText(input.description ?? "", "description", 0, THREADS_LIMITS.communityDescriptionChars);
  const sort = input.sort ?? 0;
  if (typeof sort !== "number" || !Number.isInteger(sort) || sort < 0 || sort > 10_000) invalid("sort는 0~10000 정수여야 합니다");
  const state = input.state ?? "visible";
  if (state !== "visible" && state !== "hidden") invalid("state는 visible 또는 hidden이어야 합니다");
  await db
    .prepare(
      "INSERT INTO board_communities (tag, name, emoji, description, sort, state, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7) " +
        "ON CONFLICT (tag) DO UPDATE SET name = ?2, emoji = ?3, description = ?4, sort = ?5, state = ?6",
    )
    .bind(tag, name, emoji, description, sort, state, isoAt(Date.now()))
    .run();
  return json(200, { tag, name, emoji, description, sort, state });
}

/** 이 모듈이 처리하는 주소면 true. */
export function isThreadsPath(path: string): boolean {
  return (
    path === "/me/saves" ||
    path === "/me/activity" ||
    path === "/me/pulse" ||
    path === "/me/subscriptions" ||
    path === "/board/me/likes" ||
    path === "/board/me/posts" ||
    path === "/board/communities" ||
    COMMUNITY_PATH.test(path) ||
    ADMIN_COMMUNITY_PATH.test(path)
  );
}

function only(request: Request, method: "GET" | "POST"): void {
  if (request.method !== method) throw new HttpError(405, "method_not_allowed", `${method}만 받습니다`);
}

/** 저장됨, 좋아요한 글, 내 글, 활동, 새 소식 확인, 커뮤니티, 구독, 운영자 커뮤니티 지정을 처리한다. KV는 읽거나 쓰지 않는다. */
export async function routeThreads(request: Request, env: Env, path: string): Promise<Response> {
  if (path === "/me/saves") return request.method === "POST" ? handleSave(request, env) : (only(request, "GET"), handleSaves(request, env));
  if (path === "/me/subscriptions") {
    return request.method === "POST" ? handleSubscribe(request, env) : (only(request, "GET"), handleSubscriptions(request, env));
  }
  if (path === "/me/activity") {
    only(request, "GET");
    return handleActivity(request, env);
  }
  if (path === "/me/pulse") {
    only(request, "GET");
    return handlePulse(request, env);
  }
  if (path === "/board/me/likes") {
    only(request, "GET");
    return handleMyLikedPosts(request, env);
  }
  if (path === "/board/me/posts") {
    only(request, "GET");
    return handleMyPosts(request, env);
  }
  if (path === "/board/communities") {
    only(request, "GET");
    return handleCommunities(env);
  }
  const admin = ADMIN_COMMUNITY_PATH.exec(path);
  if (admin) {
    only(request, "POST");
    return handleAdminCommunity(request, env, admin[1]);
  }
  const community = COMMUNITY_PATH.exec(path);
  if (community) {
    only(request, "GET");
    return handleCommunity(request, env, community[1]);
  }
  throw new HttpError(404, "not_found", "없는 주소입니다");
}
