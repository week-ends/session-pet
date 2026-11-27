import { HttpError } from "./http";

export const ZIP_MAX_ENTRIES = 64;
export const ZIP_MAX_UNCOMPRESSED = 30 * 1024 * 1024;
export const ZIP_MAX_RATIO = 100;
export const MANIFEST_MAX_BYTES = 64 * 1024;

const IMAGE_EXTENSIONS = new Set(["png", "jpg", "jpeg", "gif", "heic", "webp"]);
const ORIGINALS_FOLDER = "sources";
const MANIFEST_NAME = "skin.json";

const SIG_EOCD = 0x06054b50;
const SIG_CENTRAL = 0x02014b50;
const SIG_LOCAL = 0x04034b50;

const S_IFMT = 0o170000;
const S_IFREG = 0o100000;
const S_IFDIR = 0o040000;
const S_IFLNK = 0o120000;
const EXEC_BITS = 0o111;
const HOST_UNIX = 3;

const utf8 = new TextDecoder("utf-8", { fatal: true, ignoreBOM: false });

/** 검사를 통과한 스킨 파일의 요약. */
export interface SkinArchiveSummary {
  entries: number;
  images: number;
  uncompressed: number;
  manifest: Record<string, unknown>;
}

function fail(reason: string): never {
  throw new HttpError(400, "invalid_skin", `스킨 파일을 받을 수 없습니다: ${reason}`);
}

function shortName(name: string): string {
  const chars = Array.from(name.replace(/[\p{Cc}]/gu, "?"));
  return chars.length > 60 ? chars.slice(0, 60).join("") + "…" : chars.join("");
}

function isSafeName(part: string): boolean {
  return part !== "" && !part.startsWith(".") && Array.from(part).length <= 80;
}

function extensionOf(name: string): string {
  const dot = name.lastIndexOf(".");
  return dot < 0 ? "" : name.slice(dot + 1).toLowerCase();
}

async function inflateRaw(data: Uint8Array, limit: number): Promise<Uint8Array> {
  const reader = new Blob([data]).stream().pipeThrough(new DecompressionStream("deflate-raw")).getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > limit) {
        await reader.cancel();
        fail(`skin.json이 ${limit / 1024}KB를 넘습니다`);
      }
      chunks.push(value);
    }
  } catch (e) {
    if (e instanceof HttpError) throw e;
    fail("skin.json 압축을 풀지 못했습니다");
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (const c of chunks) {
    out.set(c, offset);
    offset += c.byteLength;
  }
  return out;
}

/**
 * `.sessionpet-skin`(zip)의 중앙 디렉터리를 직접 읽어 검사한다. 압축은 skin.json만 푼다.
 *
 * 최상위 폴더 하나 아래의 skin.json과 이미지(png, jpg, jpeg, gif, heic, webp), 그 아래 `sources/` 폴더의 이미지만 허용한다.
 * 경로 이탈, 링크, 암호화, 실행 권한, zip64, 분할 zip, 항목 데이터 겹침, 압축 해제 합계 30MB 초과,
 * 압축률 100배 초과 항목이 하나라도 있으면 전체를 거부한다. 이미지 항목의 실제 압축 해제 크기는 헤더 값을 믿는다.
 */
export async function checkSkinArchive(buf: Uint8Array): Promise<SkinArchiveSummary> {
  const n = buf.length;
  const view = new DataView(buf.buffer, buf.byteOffset, buf.byteLength);
  const u16 = (o: number) => view.getUint16(o, true);
  const u32 = (o: number) => view.getUint32(o, true);

  if (n < 22) fail("zip 파일이 아닙니다");
  let eocd = -1;
  for (let i = n - 22, low = Math.max(0, n - 22 - 0xffff); i >= low; i--) {
    if (u32(i) === SIG_EOCD) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) fail("zip 끝 레코드가 없습니다");
  const count = u16(eocd + 10);
  const cdSize = u32(eocd + 12);
  const cdStart = u32(eocd + 16);
  const commentLen = u16(eocd + 20);
  if (u16(eocd + 4) !== 0 || u16(eocd + 6) !== 0 || u16(eocd + 8) !== count) fail("분할 zip은 받지 않습니다");
  if (count === 0xffff || cdSize === 0xffffffff || cdStart === 0xffffffff) fail("zip64는 받지 않습니다");
  if (eocd + 22 + commentLen !== n) fail("zip 뒤에 다른 데이터가 붙어 있습니다");
  if (cdStart + cdSize !== eocd) fail("중앙 디렉터리 위치가 맞지 않습니다");
  if (count === 0) fail("빈 zip입니다");
  if (count > ZIP_MAX_ENTRIES) fail(`항목 ${count}개가 상한 ${ZIP_MAX_ENTRIES}개를 넘습니다`);

  let top: string | undefined;
  let total = 0;
  let images = 0;
  let manifest: { method: number; start: number; end: number; size: number } | undefined;
  const seen = new Set<string>();
  const ranges: Array<[number, number]> = [];
  let p = cdStart;

  for (let k = 0; k < count; k++) {
    if (p + 46 > eocd || u32(p) !== SIG_CENTRAL) fail("중앙 디렉터리 항목이 깨져 있습니다");
    const madeBy = u16(p + 4) >> 8;
    const flags = u16(p + 8);
    const method = u16(p + 10);
    const csize = u32(p + 20);
    const usize = u32(p + 24);
    const nameLen = u16(p + 28);
    const extraLen = u16(p + 30);
    const entryCommentLen = u16(p + 32);
    const diskStart = u16(p + 34);
    const external = u32(p + 38);
    const local = u32(p + 42);
    const next = p + 46 + nameLen + extraLen + entryCommentLen;
    if (next > eocd) fail("중앙 디렉터리 항목이 깨져 있습니다");
    const nameBytes = buf.subarray(p + 46, p + 46 + nameLen);
    let name: string;
    try {
      name = utf8.decode(nameBytes);
    } catch {
      fail("항목 이름이 UTF-8이 아닙니다");
    }
    const label = shortName(name);
    p = next;

    if (diskStart !== 0) fail(`분할 zip 항목입니다 (${label})`);
    if (flags & 0x0001 || flags & 0x0040 || flags & 0x2000) fail(`암호화 항목입니다 (${label})`);
    if (csize === 0xffffffff || usize === 0xffffffff || local === 0xffffffff) fail(`zip64 항목입니다 (${label})`);
    if (name === "" || name.startsWith("/") || name.includes("\\") || name.includes("\0") || /^[A-Za-z]:/.test(name)) {
      fail(`경로가 허용되지 않습니다 (${label})`);
    }
    const mode = madeBy === HOST_UNIX ? external >>> 16 : 0;
    const kind = mode & S_IFMT;
    if (kind === S_IFLNK) fail(`링크 항목입니다 (${label})`);
    if (kind !== 0 && kind !== S_IFREG && kind !== S_IFDIR) fail(`일반 파일이 아닌 항목입니다 (${label})`);
    const isDir = name.endsWith("/") || kind === S_IFDIR;
    const parts = (name.endsWith("/") ? name.slice(0, -1) : name).split("/");
    if (parts.some((s) => s === "" || s === "." || s === "..")) fail(`경로가 허용되지 않습니다 (${label})`);
    const first = parts[0];
    if (!isSafeName(first) || first === "__MACOSX") fail(`최상위 폴더 이름이 허용되지 않습니다 (${label})`);
    if (top !== undefined && top !== first) fail("최상위 폴더가 하나가 아닙니다");
    top = first;

    if (isDir) {
      if (!(parts.length === 1 || (parts.length === 2 && parts[1] === ORIGINALS_FOLDER))) {
        fail(`허용하지 않는 폴더입니다 (${label})`);
      }
      if (usize !== 0) fail(`폴더 항목에 데이터가 있습니다 (${label})`);
      continue;
    }

    let fileName: string;
    if (parts.length === 2) {
      fileName = parts[1];
    } else if (parts.length === 3 && parts[1] === ORIGINALS_FOLDER) {
      fileName = parts[2];
    } else {
      fail(`허용하지 않는 위치의 파일입니다 (${label})`);
    }
    const isManifest = parts.length === 2 && fileName === MANIFEST_NAME;
    if (!isSafeName(fileName) || !(isManifest || IMAGE_EXTENSIONS.has(extensionOf(fileName)))) {
      fail(`허용하지 않는 파일입니다 (${label})`);
    }
    if (madeBy === HOST_UNIX && mode & EXEC_BITS) fail(`실행 권한이 있는 파일입니다 (${label})`);
    if (method !== 0 && method !== 8) fail(`지원하지 않는 압축 방식입니다 (${label})`);
    if (method === 0 && csize !== usize) fail(`압축하지 않은 항목의 크기가 맞지 않습니다 (${label})`);
    if (usize > csize * ZIP_MAX_RATIO) fail(`압축률이 ${ZIP_MAX_RATIO}배를 넘습니다 (${label})`);
    total += usize;
    if (total > ZIP_MAX_UNCOMPRESSED) fail(`압축 해제 크기 합계가 ${ZIP_MAX_UNCOMPRESSED / 1024 / 1024}MB를 넘습니다`);
    const key = (parts.length === 3 ? `${ORIGINALS_FOLDER}/` : "") + fileName.toLowerCase();
    if (seen.has(key)) fail(`같은 이름의 파일이 두 번 들어 있습니다 (${label})`);
    seen.add(key);

    if (local + 30 > cdStart || u32(local) !== SIG_LOCAL) fail(`로컬 헤더가 없습니다 (${label})`);
    if (u16(local + 6) & 0x0001) fail(`암호화 항목입니다 (${label})`);
    const localNameLen = u16(local + 26);
    const localExtraLen = u16(local + 28);
    const localName = buf.subarray(local + 30, local + 30 + localNameLen);
    if (localNameLen !== nameLen || localName.some((b, i) => b !== nameBytes[i])) {
      fail(`로컬 헤더와 중앙 디렉터리의 이름이 다릅니다 (${label})`);
    }
    const dataStart = local + 30 + localNameLen + localExtraLen;
    const dataEnd = dataStart + csize;
    if (dataEnd > cdStart) fail(`항목 데이터가 파일 범위를 벗어납니다 (${label})`);
    ranges.push([local, dataEnd]);

    if (isManifest) {
      if (usize > MANIFEST_MAX_BYTES) fail(`skin.json이 ${MANIFEST_MAX_BYTES / 1024}KB를 넘습니다`);
      manifest = { method, start: dataStart, end: dataEnd, size: usize };
    } else if (parts.length === 2) {
      images += 1;
    }
  }
  if (p !== eocd) fail("중앙 디렉터리 크기가 맞지 않습니다");

  ranges.sort((a, b) => a[0] - b[0]);
  for (let i = 1; i < ranges.length; i++) {
    if (ranges[i][0] < ranges[i - 1][1]) fail("항목 데이터가 서로 겹칩니다");
  }
  if (!manifest) fail("skin.json이 없습니다");
  if (images === 0) fail("이미지가 없습니다");

  const packed = buf.subarray(manifest.start, manifest.end);
  const raw = manifest.method === 0 ? packed : await inflateRaw(packed, MANIFEST_MAX_BYTES);
  if (raw.length !== manifest.size) fail("skin.json 크기가 헤더와 다릅니다");
  let parsed: unknown;
  try {
    parsed = JSON.parse(utf8.decode(raw));
  } catch {
    fail("skin.json이 올바른 JSON이 아닙니다");
  }
  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) fail("skin.json이 JSON 객체가 아닙니다");

  return { entries: count, images, uncompressed: total, manifest: parsed as Record<string, unknown> };
}
