import { HttpError } from "./http";

const encoder = new TextEncoder();

/** 32바이트 Ed25519 시드를 PKCS8로 감쌀 때 앞에 붙이는 고정 헤더(RFC 8410). */
const PKCS8_ED25519_PREFIX = Uint8Array.from([
  0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20,
]);

const ID_ALPHABET = "abcdefghijklmnopqrstuvwxyz0123456789";

let cachedKey: { secret: string; key: Promise<CryptoKey> } | undefined;

export function base64Encode(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s);
}

export function base64UrlEncode(bytes: Uint8Array): string {
  return base64Encode(bytes).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** base64 문자열을 바이트로 바꾼다. 형식이 틀리면 null. */
export function base64Decode(s: string): Uint8Array | null {
  try {
    const bin = atob(s.trim());
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  } catch {
    return null;
  }
}

export function hex(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += b.toString(16).padStart(2, "0");
  return s;
}

export async function sha256(data: Uint8Array | string): Promise<Uint8Array> {
  const input = typeof data === "string" ? encoder.encode(data) : data;
  return new Uint8Array(await crypto.subtle.digest("SHA-256", input));
}

export async function sha256Hex(data: Uint8Array | string): Promise<string> {
  return hex(await sha256(data));
}

/** 길이가 같은 두 바이트열을 실행 시간이 내용에 따라 달라지지 않게 비교한다. */
export function equalBytes(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}

/** 두 비밀 문자열을 SHA-256 다이제스트로 바꿔 비교한다. 길이 차이가 시간으로 드러나지 않는다. */
export async function equalSecrets(a: string, b: string): Promise<boolean> {
  return equalBytes(await sha256(a), await sha256(b));
}

/** 소문자 영문과 숫자로 된 임의 문자열. 균등 분포를 위해 252 이상 바이트는 버린다. */
export function randomId(length: number): string {
  let out = "";
  while (out.length < length) {
    for (const b of crypto.getRandomValues(new Uint8Array(length * 2))) {
      if (b < 252 && out.length < length) out += ID_ALPHABET[b % 36];
    }
  }
  return out;
}

/** 삭제 토큰. 32바이트 난수의 base64url 표기다. */
export function randomToken(): string {
  return base64UrlEncode(crypto.getRandomValues(new Uint8Array(32)));
}

function importSigningKey(secret: string): Promise<CryptoKey> {
  const seed = base64Decode(secret);
  if (!seed || seed.length !== 32) {
    return Promise.reject(new HttpError(500, "signing_key", "서명 키 설정이 올바르지 않습니다"));
  }
  const der = new Uint8Array(PKCS8_ED25519_PREFIX.length + 32);
  der.set(PKCS8_ED25519_PREFIX);
  der.set(seed, PKCS8_ED25519_PREFIX.length);
  return crypto.subtle.importKey("pkcs8", der, { name: "Ed25519" }, false, ["sign"]);
}

/** `COMMUNITY_SIGNING_KEY`(base64 32바이트 시드)로 바이트를 Ed25519 서명해 base64로 돌려준다. */
export async function signBase64(secret: string | undefined, data: Uint8Array): Promise<string> {
  if (!secret) throw new HttpError(500, "signing_key", "서명 키가 설정돼 있지 않습니다");
  if (!cachedKey || cachedKey.secret !== secret) {
    cachedKey = { secret, key: importSigningKey(secret) };
  }
  let key: CryptoKey;
  try {
    key = await cachedKey.key;
  } catch (e) {
    cachedKey = undefined;
    if (e instanceof HttpError) throw e;
    throw new HttpError(500, "signing_key", "서명 키를 읽지 못했습니다");
  }
  const sig = await crypto.subtle.sign({ name: "Ed25519" }, key, data);
  return base64Encode(new Uint8Array(sig));
}

const importedPublicKeys = new Map<string, Promise<CryptoKey>>();

/** base64 Ed25519 공개키(32바이트 raw)로 `data`의 base64 서명을 확인한다. 키나 서명 형식이 틀리면 false다. */
export async function verifyBase64(publicKeyBase64: string, data: Uint8Array, signatureBase64: string): Promise<boolean> {
  const raw = base64Decode(publicKeyBase64);
  const sig = base64Decode(signatureBase64);
  if (!raw || raw.length !== 32 || !sig) return false;
  try {
    let key = importedPublicKeys.get(publicKeyBase64);
    if (!key) {
      key = crypto.subtle.importKey("raw", raw, { name: "Ed25519" }, false, ["verify"]);
      importedPublicKeys.set(publicKeyBase64, key);
    }
    return await crypto.subtle.verify({ name: "Ed25519" }, await key, sig, data);
  } catch {
    importedPublicKeys.delete(publicKeyBase64);
    return false;
  }
}
