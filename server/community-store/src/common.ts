import { base64UrlEncode, equalSecrets, sha256 } from "./crypto";
import { HttpError } from "./http";

/** Worker 바인딩. KV 이름 공간 하나, 선택적 D1·Analytics Engine 하나씩, 시크릿 다섯, 일반 변수 하나다. `DB`가 없으면 커뮤니티 내려받기를 세지 않고 게시판은 503이며, `EVENTS`가 없으면 사용 이벤트를 버린다. 게시판 첨부 이미지는 `STORE`에 `board-media/` 접두어 키로 둔다. */
export interface Env {
  STORE: KVNamespace;
  DB?: D1Database;
  EVENTS?: AnalyticsEngineDataset;
  CF_ACCOUNT_ID?: string;
  ANALYTICS_API_TOKEN?: string;
  COMMUNITY_SIGNING_KEY?: string;
  ADMIN_TOKEN?: string;
  SLACK_WEBHOOK_URL?: string;
  MIN_APP_VERSION?: string;
}

/** 하루 계수 문자열에 한 건마다 붙이는 IP 조각의 글자 수. */
export const IP_TOKEN_LENGTH = 4;

const ADMIN_TOKEN_MIN_LENGTH = 16;

export function isoNow(): string {
  return new Date().toISOString().replace(/\.\d{3}Z$/, "Z");
}

export function utcDay(): string {
  return new Date().toISOString().slice(0, 10);
}

export function clientIp(request: Request): string {
  return request.headers.get("CF-Connecting-IP") ?? "unknown";
}

/** IP 원문 대신 저장하는 해시. 범위 문자열(날짜 또는 스킨 id)과 `ADMIN_TOKEN`을 솔트로 섞는다. */
export async function ipHash(env: Env, scope: string, ip: string): Promise<Uint8Array> {
  return sha256(`${scope}\n${env.ADMIN_TOKEN ?? ""}\n${ip}`);
}

/** 하루 계수에 붙이는 IP 조각. IP 해시 앞 3바이트의 base64url 4자다. */
export async function ipToken(env: Env, scope: string, request: Request): Promise<string> {
  return base64UrlEncode((await ipHash(env, scope, clientIp(request))).subarray(0, 3));
}

/** 계수 문자열에서 같은 IP 조각이 몇 번 나오는지 센다. */
export function countToken(tokens: string, token: string): number {
  let n = 0;
  for (let i = 0; i + IP_TOKEN_LENGTH <= tokens.length; i += IP_TOKEN_LENGTH) {
    if (tokens.slice(i, i + IP_TOKEN_LENGTH) === token) n += 1;
  }
  return n;
}

export function bearer(request: Request): string | null {
  const m = /^Bearer\s+(\S+)$/i.exec(request.headers.get("Authorization") ?? "");
  return m ? m[1] : null;
}

export async function isAdmin(env: Env, token: string): Promise<boolean> {
  const admin = env.ADMIN_TOKEN ?? "";
  if (admin.length < ADMIN_TOKEN_MIN_LENGTH) return false;
  return equalSecrets(token, admin);
}

/** `Authorization: Bearer <ADMIN_TOKEN>`이 맞지 않으면 403을 던진다. */
export async function requireAdmin(request: Request, env: Env): Promise<void> {
  const token = bearer(request);
  if (!token || !(await isAdmin(env, token))) throw new HttpError(403, "forbidden", "관리자 토큰이 필요합니다");
}
