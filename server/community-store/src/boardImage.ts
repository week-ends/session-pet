import { HttpError } from "./http";

/** 게시판 첨부 이미지 형식. 확장자는 저장 키에 붙인다. */
export interface BoardImageInfo {
  type: "image/png" | "image/jpeg" | "image/gif" | "image/webp";
  ext: "png" | "jpg" | "gif" | "webp";
  width: number;
  height: number;
}

/** 가로·세로 한 변의 상한과 전체 픽셀 상한. 앱이 그림을 펼 때 메모리를 막는다. */
export const IMAGE_MAX_SIDE = 8192;
export const IMAGE_MAX_PIXELS = 40_000_000;

const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const PNG_DROP = new Set(["eXIf", "tEXt", "zTXt", "iTXt"]);
const WEBP_DROP = new Set(["EXIF", "XMP "]);
const WEBP_FLAG_EXIF = 0x08;
const WEBP_FLAG_XMP = 0x04;
const JPEG_APP1 = 0xe1;
const JPEG_APP13 = 0xed;
const JPEG_SOS = 0xda;
const EXIF_HEADER = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00];

function fail(message: string): never {
  throw new HttpError(400, "invalid_image", message);
}

function ascii(bytes: Uint8Array, at: number, length: number): string {
  if (at + length > bytes.length) return "";
  return String.fromCharCode(...bytes.subarray(at, at + length));
}

function u16be(b: Uint8Array, at: number): number {
  return (b[at] << 8) | b[at + 1];
}

function u16le(b: Uint8Array, at: number): number {
  return b[at] | (b[at + 1] << 8);
}

function u24le(b: Uint8Array, at: number): number {
  return b[at] | (b[at + 1] << 8) | (b[at + 2] << 16);
}

function u32be(b: Uint8Array, at: number): number {
  return ((b[at] << 24) >>> 0) + ((b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3]);
}

function u32le(b: Uint8Array, at: number): number {
  return (b[at] | (b[at + 1] << 8) | (b[at + 2] << 16)) + ((b[at + 3] << 24) >>> 0);
}

function concat(parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.length;
  }
  return out;
}

function checkSize(width: number, height: number): void {
  if (width < 1 || height < 1) fail("이미지 크기를 읽지 못했습니다");
  if (width > IMAGE_MAX_SIDE || height > IMAGE_MAX_SIDE || width * height > IMAGE_MAX_PIXELS) {
    fail(`이미지는 한 변 ${IMAGE_MAX_SIDE}픽셀, 전체 ${IMAGE_MAX_PIXELS / 1_000_000}백만 픽셀까지입니다 (받은 크기 ${width}x${height})`);
  }
}

/** JPEG 세그먼트 하나. `start`는 0xFF 표지 위치이고 `end`는 다음 세그먼트 시작이다. SOS면 `end`가 파일 끝이다. */
interface JpegSegment {
  marker: number;
  start: number;
  end: number;
}

/** SOI 다음부터 SOS까지 세그먼트를 나눈다. SOS 뒤 압축 데이터는 한 덩어리로 둔다. 길이가 파일 밖을 가리키면 실패다. */
function jpegSegments(b: Uint8Array): JpegSegment[] {
  const out: JpegSegment[] = [];
  let i = 2;
  while (i < b.length) {
    if (b[i] !== 0xff) fail("JPEG 구조가 올바르지 않습니다");
    let m = i + 1;
    while (m < b.length && b[m] === 0xff) m++;
    if (m >= b.length) fail("JPEG 구조가 올바르지 않습니다");
    const marker = b[m];
    if (marker === JPEG_SOS) {
      out.push({ marker, start: i, end: b.length });
      return out;
    }
    if (marker === 0xd9) fail("JPEG에 이미지 데이터가 없습니다");
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      out.push({ marker, start: i, end: m + 1 });
      i = m + 1;
      continue;
    }
    if (m + 2 >= b.length) fail("JPEG 구조가 올바르지 않습니다");
    const length = u16be(b, m + 1);
    if (length < 2 || m + 1 + length > b.length) fail("JPEG 구조가 올바르지 않습니다");
    out.push({ marker, start: i, end: m + 1 + length });
    i = m + 1 + length;
  }
  fail("JPEG에 이미지 데이터가 없습니다");
}

/** 세그먼트 본문 시작 위치(표지 2바이트와 길이 2바이트 다음). */
function segmentData(b: Uint8Array, s: JpegSegment): number {
  let m = s.start + 1;
  while (b[m] === 0xff) m++;
  return m + 3;
}

function jpegSize(b: Uint8Array, segments: JpegSegment[]): { width: number; height: number } {
  for (const s of segments) {
    const sof = s.marker >= 0xc0 && s.marker <= 0xcf && s.marker !== 0xc4 && s.marker !== 0xc8 && s.marker !== 0xcc;
    if (!sof) continue;
    const d = segmentData(b, s);
    if (d + 5 > s.end) fail("JPEG 구조가 올바르지 않습니다");
    return { width: u16be(b, d + 3), height: u16be(b, d + 1) };
  }
  fail("JPEG 크기 정보를 찾지 못했습니다");
}

/** 형식(매직 바이트)과 가로·세로를 확인한다. PNG, JPEG, GIF, WebP만 받는다. */
export function inspectImage(b: Uint8Array): BoardImageInfo {
  if (b.length >= 24 && PNG_SIGNATURE.every((v, i) => b[i] === v)) {
    if (u32be(b, 8) !== 13 || ascii(b, 12, 4) !== "IHDR") fail("PNG의 IHDR 블록이 올바르지 않습니다");
    const info: BoardImageInfo = { type: "image/png", ext: "png", width: u32be(b, 16), height: u32be(b, 20) };
    checkSize(info.width, info.height);
    return info;
  }
  if (b.length >= 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) {
    const size = jpegSize(b, jpegSegments(b));
    checkSize(size.width, size.height);
    return { type: "image/jpeg", ext: "jpg", ...size };
  }
  const gif = ascii(b, 0, 6);
  if (b.length >= 13 && (gif === "GIF87a" || gif === "GIF89a")) {
    const info: BoardImageInfo = { type: "image/gif", ext: "gif", width: u16le(b, 6), height: u16le(b, 8) };
    checkSize(info.width, info.height);
    return info;
  }
  if (b.length >= 25 && ascii(b, 0, 4) === "RIFF" && ascii(b, 8, 4) === "WEBP") {
    const chunk = ascii(b, 12, 4);
    let width = 0;
    let height = 0;
    if (chunk !== "VP8L" && b.length < 30) fail("WebP 구조가 올바르지 않습니다");
    if (chunk === "VP8 ") {
      if (b[23] !== 0x9d || b[24] !== 0x01 || b[25] !== 0x2a) fail("WebP 구조가 올바르지 않습니다");
      width = u16le(b, 26) & 0x3fff;
      height = u16le(b, 28) & 0x3fff;
    } else if (chunk === "VP8L") {
      if (b[20] !== 0x2f) fail("WebP 구조가 올바르지 않습니다");
      width = 1 + (((b[22] & 0x3f) << 8) | b[21]);
      height = 1 + (((b[24] & 0x0f) << 10) | (b[23] << 2) | ((b[22] & 0xc0) >> 6));
    } else if (chunk === "VP8X") {
      width = 1 + u24le(b, 24);
      height = 1 + u24le(b, 27);
    } else {
      fail("WebP 구조가 올바르지 않습니다");
    }
    checkSize(width, height);
    return { type: "image/webp", ext: "webp", width, height };
  }
  fail("PNG, JPEG, GIF, WebP 이미지만 올릴 수 있습니다");
}

/** Exif(TIFF) 본문에서 IFD0의 Orientation(0x0112) 값을 읽는다. 없거나 읽지 못하면 1이다. */
export function exifOrientation(tiff: Uint8Array): number {
  if (tiff.length < 8) return 1;
  const order = ascii(tiff, 0, 2);
  if (order !== "II" && order !== "MM") return 1;
  const little = order === "II";
  const u16 = (at: number) => (little ? u16le(tiff, at) : u16be(tiff, at));
  const u32 = (at: number) => (little ? u32le(tiff, at) : u32be(tiff, at));
  const ifd = u32(4);
  if (ifd + 2 > tiff.length) return 1;
  const count = u16(ifd);
  for (let k = 0; k < count; k++) {
    const e = ifd + 2 + k * 12;
    if (e + 12 > tiff.length) return 1;
    if (u16(e) === 0x0112 && u16(e + 2) === 3) {
      const v = u16(e + 8);
      return v >= 1 && v <= 8 ? v : 1;
    }
  }
  return 1;
}

/** Orientation 태그 하나만 담은 APP1 Exif 세그먼트. */
function orientationSegment(orientation: number): Uint8Array {
  const tiff = [0x4d, 0x4d, 0x00, 0x2a, 0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, orientation, 0, 0, 0, 0, 0, 0];
  const body = [...EXIF_HEADER, ...tiff];
  const length = body.length + 2;
  return Uint8Array.from([0xff, JPEG_APP1, length >> 8, length & 0xff, ...body]);
}

function stripJpeg(b: Uint8Array): Uint8Array {
  const parts: Uint8Array[] = [b.subarray(0, 2)];
  let orientation = 1;
  let inserted = false;
  for (const s of jpegSegments(b)) {
    if (s.marker === JPEG_APP1 || s.marker === JPEG_APP13) {
      const d = segmentData(b, s);
      if (s.marker === JPEG_APP1 && EXIF_HEADER.every((v, i) => b[d + i] === v)) {
        orientation = exifOrientation(b.subarray(d + EXIF_HEADER.length, s.end));
      }
      continue;
    }
    if (!inserted && orientation !== 1 && s.marker !== 0xe0) {
      parts.push(orientationSegment(orientation));
      inserted = true;
    }
    parts.push(b.subarray(s.start, s.end));
  }
  return concat(parts);
}

function stripPng(b: Uint8Array): Uint8Array {
  const parts: Uint8Array[] = [b.subarray(0, 8)];
  let i = 8;
  while (i < b.length) {
    if (i + 12 > b.length) fail("PNG 구조가 올바르지 않습니다");
    const length = u32be(b, i);
    const end = i + 12 + length;
    if (end > b.length) fail("PNG 구조가 올바르지 않습니다");
    const type = ascii(b, i + 4, 4);
    if (!PNG_DROP.has(type)) parts.push(b.subarray(i, end));
    i = end;
    if (type === "IEND") break;
  }
  return concat(parts);
}

function stripWebp(b: Uint8Array): Uint8Array {
  if (ascii(b, 12, 4) !== "VP8X") return b;
  const parts: Uint8Array[] = [];
  let i = 12;
  while (i + 8 <= b.length) {
    const size = u32le(b, i + 4);
    const end = Math.min(b.length, i + 8 + size + (size & 1));
    if (i + 8 + size > b.length) fail("WebP 구조가 올바르지 않습니다");
    if (!WEBP_DROP.has(ascii(b, i, 4))) parts.push(b.subarray(i, end));
    i = end;
  }
  const body = concat(parts);
  body[8] &= ~(WEBP_FLAG_EXIF | WEBP_FLAG_XMP);
  const out = new Uint8Array(12 + body.length);
  out.set(b.subarray(0, 12));
  out.set(body, 12);
  new DataView(out.buffer).setUint32(4, out.length - 8, true);
  return out;
}

/**
 * 위치 정보가 들어갈 수 있는 메타데이터를 지운다. JPEG은 APP1(Exif·XMP)과 APP13(IPTC)을 빼고 회전 값만 남기며,
 * PNG는 eXIf·tEXt·zTXt·iTXt 블록, WebP는 EXIF·XMP 블록을 뺀다. GIF는 그대로 둔다. 픽셀 데이터는 다시 압축하지 않는다.
 */
export function stripMetadata(b: Uint8Array, info: BoardImageInfo): Uint8Array {
  switch (info.type) {
    case "image/jpeg":
      return stripJpeg(b);
    case "image/png":
      return stripPng(b);
    case "image/webp":
      return stripWebp(b);
    case "image/gif":
      return b;
  }
}
