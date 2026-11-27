import type { Env } from "./common";
import { verifyBase64 } from "./crypto";
import { officialIdsFromStats } from "./stats";

/** 앱 업데이트 키의 공개키(Ed25519 raw 32바이트, base64). 공식 `index.json`과 `index.json.sig`를 이 키로 확인한다. */
export const OFFICIAL_PUBLIC_KEY = "xFGGe5f9X5GGjEbG3jQ7LgV4k2PAgHa8JwRdpHSZ7K8=";
export const OFFICIAL_INDEX_URL = "https://github.com/week-ends/session-pet-skins/releases/download/skins/index.json";
export const OFFICIAL_INDEX_CACHE_KEY = "https://sessionpet-community-store.internal/official-skin-ids";
export const OFFICIAL_INDEX_TTL_SECONDS = 600;
export const OFFICIAL_FETCH_TIMEOUT_MS = 3_000;

const MAX_INDEX_BYTES = 1024 * 1024;
const OFFICIAL_ID = /^[a-z0-9]+(-[a-z0-9]+)*$/;
const MAX_ID_LENGTH = 40;
const PREVIEW_NAME = /^[A-Za-z0-9][A-Za-z0-9._-]*\.png$/;
const MAX_PREVIEW_NAME = 80;

/** 공식 `index.json`의 `characters` 한 건. */
export interface OfficialCharacter {
  id: string;
  name: string;
}

/** 공식 `index.json`의 스킨 한 건 중 공유 페이지에 쓰는 필드. `preview`는 목록 폴더 안 PNG 파일 이름이다. */
export interface OfficialSkin {
  id: string;
  name: string;
  author: string;
  description: string;
  preview: string;
  character?: string;
  version?: string;
}

/** 공식 `index.json`의 `collections` 한 건. */
export interface OfficialCollection {
  id: string;
  name: string;
  description: string;
  skinIds: string[];
  coverSkinId?: string;
}

/** 서명을 확인한 공식 목록 중 공유 페이지에 쓰는 부분. */
export interface OfficialCatalog {
  skins: OfficialSkin[];
  collections: OfficialCollection[];
  characters: OfficialCharacter[];
}

interface OfficialList extends OfficialCatalog {
  ids: Set<string>;
}

export type OfficialFetcher = (url: string, init?: RequestInit) => Promise<Response>;

/** 공식 판정의 외부 의존. 시험에서 GitHub 호출, Cache API, 공개키를 바꿔 끼운다. `cache`가 null이면 캐시를 쓰지 않는다. */
export interface OfficialDeps {
  fetcher?: OfficialFetcher;
  cache?: Pick<Cache, "match" | "put"> | null;
  publicKey?: string;
}

let override: OfficialDeps | null = null;

/** 시험 전용. 이후 `isOfficialSkin`이 기본 의존 대신 이 값을 쓴다. null이면 되돌린다. */
export function useOfficialDeps(deps: OfficialDeps | null): void {
  override = deps;
}

function defaultCache(): Pick<Cache, "match" | "put"> | null {
  return typeof caches === "undefined" ? null : caches.default;
}

function message(e: unknown): string {
  return e instanceof Error ? e.message : String(e);
}

function parseCharacters(raw: unknown): OfficialCharacter[] {
  if (!Array.isArray(raw)) return [];
  const characters: OfficialCharacter[] = [];
  for (const item of raw as { id?: unknown; name?: unknown }[]) {
    const id = item?.id;
    const name = item?.name;
    if (typeof id !== "string" || id.length > MAX_ID_LENGTH || !OFFICIAL_ID.test(id)) continue;
    if (typeof name !== "string" || characters.some((c) => c.id === id)) continue;
    characters.push({ id, name });
  }
  return characters;
}

function isOfficialId(v: unknown): v is string {
  return typeof v === "string" && v.length <= MAX_ID_LENGTH && OFFICIAL_ID.test(v);
}

function optionalText(v: unknown): string | undefined {
  return typeof v === "string" && v.trim() !== "" ? v.trim() : undefined;
}

function parseSkins(raw: unknown): OfficialSkin[] {
  if (!Array.isArray(raw)) return [];
  const skins: OfficialSkin[] = [];
  for (const item of raw as Record<string, unknown>[]) {
    if (typeof item !== "object" || item === null) continue;
    const { id, name, preview } = item;
    if (!isOfficialId(id) || typeof name !== "string" || typeof preview !== "string") continue;
    if (preview.length > MAX_PREVIEW_NAME || preview.includes("..") || !PREVIEW_NAME.test(preview)) continue;
    const character = isOfficialId(item.character) ? item.character : undefined;
    const version = optionalText(item.version);
    skins.push({
      id,
      name,
      author: typeof item.author === "string" ? item.author : "SessionPet",
      description: typeof item.description === "string" ? item.description : "",
      preview,
      ...(character !== undefined ? { character } : {}),
      ...(version !== undefined ? { version } : {}),
    });
  }
  return skins;
}

function parseCollections(raw: unknown): OfficialCollection[] {
  if (!Array.isArray(raw)) return [];
  const collections: OfficialCollection[] = [];
  for (const item of raw as Record<string, unknown>[]) {
    if (typeof item !== "object" || item === null) continue;
    const { id, name, skinIds } = item;
    if (!isOfficialId(id) || typeof name !== "string" || !Array.isArray(skinIds)) continue;
    if (collections.some((c) => c.id === id)) continue;
    const cover = isOfficialId(item.coverSkinId) ? item.coverSkinId : undefined;
    collections.push({
      id,
      name,
      description: typeof item.description === "string" ? item.description : "",
      skinIds: skinIds.filter(isOfficialId),
      ...(cover !== undefined ? { coverSkinId: cover } : {}),
    });
  }
  return collections;
}

async function readCached(cache: Pick<Cache, "match" | "put">): Promise<OfficialList | null> {
  try {
    const hit = await cache.match(OFFICIAL_INDEX_CACHE_KEY);
    if (!hit) return null;
    const body = (await hit.json()) as { ids?: unknown; characters?: unknown; skins?: unknown; collections?: unknown };
    if (!Array.isArray(body.ids) || !body.ids.every((id) => typeof id === "string")) return null;
    if (!Array.isArray(body.characters) || !Array.isArray(body.skins) || !Array.isArray(body.collections)) return null;
    return {
      ids: new Set(body.ids as string[]),
      characters: parseCharacters(body.characters),
      skins: parseSkins(body.skins),
      collections: parseCollections(body.collections),
    };
  } catch (e) {
    console.error("공식 목록 캐시 읽기 실패", message(e));
    return null;
  }
}

async function writeCached(cache: Pick<Cache, "match" | "put">, list: OfficialList): Promise<void> {
  try {
    await cache.put(
      OFFICIAL_INDEX_CACHE_KEY,
      new Response(JSON.stringify({ ids: [...list.ids], characters: list.characters, skins: list.skins, collections: list.collections }), {
        headers: { "Content-Type": "application/json", "Cache-Control": `public, max-age=${OFFICIAL_INDEX_TTL_SECONDS}` },
      }),
    );
  } catch (e) {
    console.error("공식 목록 캐시 쓰기 실패", message(e));
  }
}

async function fetchBytes(fetcher: OfficialFetcher, url: string): Promise<Uint8Array> {
  const response = await fetcher(url, { signal: AbortSignal.timeout(OFFICIAL_FETCH_TIMEOUT_MS) });
  if (!response.ok) throw new Error(`${url} 응답 ${response.status}`);
  const bytes = new Uint8Array(await response.arrayBuffer());
  if (bytes.length > MAX_INDEX_BYTES) throw new Error(`${url}가 상한 ${MAX_INDEX_BYTES}바이트를 넘음`);
  return bytes;
}

/**
 * 공식 `index.json`과 `index.json.sig`를 받아 서명을 확인하고 스킨 id 집합과 캐릭터 목록을 돌려준다.
 * 받기, 서명, 형식 중 하나라도 틀리면 던진다. 앱과 같이 응답 본문의 바이트 그대로 서명을 확인한다.
 * `characters`는 선택 키이고 없거나 배열이 아니면 빈 목록이다.
 */
async function fetchVerifiedList(fetcher: OfficialFetcher, publicKey: string): Promise<OfficialList> {
  const [json, sig] = await Promise.all([fetchBytes(fetcher, OFFICIAL_INDEX_URL), fetchBytes(fetcher, `${OFFICIAL_INDEX_URL}.sig`)]);
  if (!(await verifyBase64(publicKey, json, new TextDecoder().decode(sig)))) throw new Error("공식 index.json 서명이 맞지 않습니다");
  const index = JSON.parse(new TextDecoder().decode(json)) as { version?: unknown; skins?: unknown; characters?: unknown; collections?: unknown };
  if (index.version !== 1 || !Array.isArray(index.skins)) throw new Error("공식 index.json 형식이 맞지 않습니다");
  const ids = new Set<string>();
  for (const skin of index.skins as { id?: unknown }[]) {
    const id = skin?.id;
    if (typeof id === "string" && id.length <= MAX_ID_LENGTH && OFFICIAL_ID.test(id)) ids.add(id);
  }
  return { ids, characters: parseCharacters(index.characters), skins: parseSkins(index.skins), collections: parseCollections(index.collections) };
}

/**
 * 서명을 확인한 공식 목록. Cache API에 10분 둔다. 캐시에 있으면 GitHub를 부르지 않는다.
 * 받기(3초 제한)나 서명 확인이 실패하면 null이다.
 */
async function loadOfficialList(deps: OfficialDeps): Promise<OfficialList | null> {
  const cache = deps.cache === undefined ? defaultCache() : deps.cache;
  if (cache) {
    const cached = await readCached(cache);
    if (cached) return cached;
  }
  try {
    const list = await fetchVerifiedList(deps.fetcher ?? ((url, init) => fetch(url, init)), deps.publicKey ?? OFFICIAL_PUBLIC_KEY);
    if (cache) await writeCached(cache, list);
    return list;
  } catch (e) {
    console.error("공식 목록 확인 실패", message(e));
    return null;
  }
}

/**
 * 공식 스킨 id면 true. 판정은 이 함수 하나로 한다.
 * 서명을 확인한 공식 `index.json`의 id 집합을 Cache API에 10분 둔다. 캐시에 있으면 GitHub를 부르지 않고 KV에 쓰지 않는다.
 * 받기(3초 제한)나 서명 확인이 실패하면 `stats:latest`의 `official` 키로 대체한다.
 */
export async function isOfficialSkin(env: Env, id: string, deps: OfficialDeps = override ?? {}): Promise<boolean> {
  const list = await loadOfficialList(deps);
  if (list) return list.ids.has(id);
  return (await officialIdsFromStats(env)).has(id);
}

/**
 * 서명을 확인한 공식 `index.json`의 `characters`. `characters` 키가 없으면 빈 배열이고, 받기나 서명 확인이 실패해 목록을 읽지 못하면 null이다.
 * `isOfficialSkin`과 같은 10분 캐시를 쓴다.
 */
export async function officialCharacters(deps: OfficialDeps = override ?? {}): Promise<OfficialCharacter[] | null> {
  return (await loadOfficialList(deps))?.characters ?? null;
}

/**
 * 서명을 확인한 공식 목록의 스킨, 묶음, 캐릭터. 받기나 서명 확인이 실패하면 null이다.
 * `isOfficialSkin`과 같은 10분 캐시를 쓴다. 이전 형식 캐시(스킨·묶음 없음)는 버리고 다시 받는다.
 */
export async function officialCatalog(deps: OfficialDeps = override ?? {}): Promise<OfficialCatalog | null> {
  const list = await loadOfficialList(deps);
  return list ? { skins: list.skins, collections: list.collections, characters: list.characters } : null;
}
