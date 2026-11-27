const CRC_TABLE = Array.from({ length: 256 }, (_, n) => {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c >>> 0;
});

/** PNG 청크용 CRC-32. */
function crc32(bytes: Uint8Array): number {
  let c = 0xffffffff;
  for (const b of bytes) c = CRC_TABLE[(c ^ b) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

/** 시험용 이미지 바이트. 서버는 픽셀을 풀지 않으므로 머리 구조만 맞춘다. */
export function chunk(type: string, data: Uint8Array): Uint8Array {
  const out = new Uint8Array(12 + data.length);
  const view = new DataView(out.buffer);
  view.setUint32(0, data.length);
  out.set(new TextEncoder().encode(type), 4);
  out.set(data, 8);
  view.setUint32(8 + data.length, crc32(out.subarray(4, 8 + data.length)));
  return out;
}

export function join(...parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.length;
  }
  return out;
}

const text = (s: string) => new TextEncoder().encode(s);

export function png(width: number, height: number, extra: Uint8Array[] = []): Uint8Array {
  const ihdr = new Uint8Array(13);
  const v = new DataView(ihdr.buffer);
  v.setUint32(0, width);
  v.setUint32(4, height);
  ihdr[8] = 8;
  ihdr[9] = 6;
  return join(
    Uint8Array.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk("IHDR", ihdr),
    ...extra,
    chunk("IDAT", Uint8Array.from([0x78, 0x9c, 0x63, 0, 0, 0, 0, 1])),
    chunk("IEND", new Uint8Array(0)),
  );
}

export function gif(width: number, height: number): Uint8Array {
  return join(text("GIF89a"), Uint8Array.from([width & 0xff, width >> 8, height & 0xff, height >> 8, 0, 0, 0]), Uint8Array.from([0x3b]));
}

/** IFD0에 Orientation과 GPS IFD 포인터를 둔 Exif 본문(리틀 엔디언). GPS IFD에는 위도 기준 "N"이 있다. */
export function exifTiff(orientation: number): Uint8Array {
  const b = new Uint8Array(64);
  const v = new DataView(b.buffer);
  b.set(text("II"), 0);
  v.setUint16(2, 42, true);
  v.setUint32(4, 8, true);
  v.setUint16(8, 2, true);
  v.setUint16(10, 0x0112, true);
  v.setUint16(12, 3, true);
  v.setUint32(14, 1, true);
  v.setUint16(18, orientation, true);
  v.setUint16(22, 0x8825, true);
  v.setUint16(24, 4, true);
  v.setUint32(26, 1, true);
  v.setUint32(30, 38, true);
  v.setUint32(34, 0, true);
  v.setUint16(38, 1, true);
  v.setUint16(40, 0x0001, true);
  v.setUint16(42, 2, true);
  v.setUint32(44, 2, true);
  b.set(text("N\0"), 48);
  return b;
}

function segment(marker: number, data: Uint8Array): Uint8Array {
  const n = data.length + 2;
  return join(Uint8Array.from([0xff, marker, n >> 8, n & 0xff]), data);
}

export function jpeg(width: number, height: number, orientation = 1, xmp = false): Uint8Array {
  const app0 = segment(0xe0, join(text("JFIF\0"), Uint8Array.from([1, 1, 0, 0, 1, 0, 1, 0, 0])));
  const app1 = segment(0xe1, join(text("Exif\0\0"), exifTiff(orientation)));
  const xmpSeg = segment(0xe1, text("http://ns.adobe.com/xap/1.0/\0<x:xmpmeta>GPSLatitude 37.5</x:xmpmeta>"));
  const app13 = segment(0xed, text("Photoshop 3.0\0IPTC location"));
  const dqt = segment(0xdb, new Uint8Array(65));
  const sof = segment(0xc0, Uint8Array.from([8, height >> 8, height & 0xff, width >> 8, width & 0xff, 1, 1, 0x11, 0]));
  const sos = segment(0xda, Uint8Array.from([1, 1, 0, 0, 0x3f, 0]));
  return join(Uint8Array.from([0xff, 0xd8]), app0, app1, ...(xmp ? [xmpSeg] : []), app13, dqt, sof, sos, Uint8Array.from([1, 2, 3, 0xff, 0xd9]));
}

function riffChunk(type: string, data: Uint8Array): Uint8Array {
  const head = new Uint8Array(8);
  head.set(text(type), 0);
  new DataView(head.buffer).setUint32(4, data.length, true);
  return join(head, data, data.length % 2 === 1 ? new Uint8Array(1) : new Uint8Array(0));
}

export function webpExtended(width: number, height: number): Uint8Array {
  const vp8x = new Uint8Array(10);
  vp8x[0] = 0x08 | 0x04;
  const w = width - 1;
  const h = height - 1;
  vp8x.set([w & 0xff, (w >> 8) & 0xff, (w >> 16) & 0xff, h & 0xff, (h >> 8) & 0xff, (h >> 16) & 0xff], 4);
  const body = join(
    text("WEBP"),
    riffChunk("VP8X", vp8x),
    riffChunk("VP8L", Uint8Array.from([0x2f, 0, 0, 0, 0])),
    riffChunk("EXIF", exifTiff(1)),
    riffChunk("XMP ", text("<x:xmpmeta>GPS</x:xmpmeta>")),
  );
  const head = new Uint8Array(8);
  head.set(text("RIFF"), 0);
  new DataView(head.buffer).setUint32(4, body.length, true);
  return join(head, body);
}

export function webpLossless(width: number, height: number): Uint8Array {
  const w = width - 1;
  const h = height - 1;
  const bits = Uint8Array.from([0x2f, w & 0xff, ((w >> 8) & 0x3f) | ((h & 0x03) << 6), (h >> 2) & 0xff, (h >> 10) & 0x0f]);
  const body = join(text("WEBP"), riffChunk("VP8L", bits));
  const head = new Uint8Array(8);
  head.set(text("RIFF"), 0);
  new DataView(head.buffer).setUint32(4, body.length, true);
  return join(head, body);
}

export function contains(hay: Uint8Array, needle: string): boolean {
  return Buffer.from(hay).includes(Buffer.from(needle, "latin1"));
}
