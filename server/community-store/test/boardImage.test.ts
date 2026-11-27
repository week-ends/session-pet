import assert from "node:assert/strict";
import { test } from "node:test";
import { exifOrientation, inspectImage, stripMetadata } from "../src/boardImage.ts";
import { HttpError } from "../src/http.ts";
import { chunk, contains, exifTiff, gif, jpeg, png, webpExtended, webpLossless } from "./fixtures.ts";

function rejects(bytes: Uint8Array): void {
  assert.throws(() => inspectImage(bytes), (e: unknown) => e instanceof HttpError && e.status === 400 && e.code === "invalid_image");
}

test("네 형식의 매직 바이트와 가로·세로를 읽는다", () => {
  assert.deepEqual(inspectImage(png(640, 480)), { type: "image/png", ext: "png", width: 640, height: 480 });
  assert.deepEqual(inspectImage(gif(320, 200)), { type: "image/gif", ext: "gif", width: 320, height: 200 });
  assert.deepEqual(inspectImage(jpeg(1024, 768)), { type: "image/jpeg", ext: "jpg", width: 1024, height: 768 });
  assert.deepEqual(inspectImage(webpExtended(5120, 2880)), { type: "image/webp", ext: "webp", width: 5120, height: 2880 });
  assert.deepEqual(inspectImage(webpLossless(300, 1000)), { type: "image/webp", ext: "webp", width: 300, height: 1000 });
});

test("이미지가 아니거나 구조가 깨졌거나 너무 크면 400이다", () => {
  rejects(new TextEncoder().encode("<svg xmlns='http://www.w3.org/2000/svg'></svg>"));
  rejects(new TextEncoder().encode("GIF89"));
  rejects(new Uint8Array(0));
  rejects(png(8193, 10));
  rejects(png(8000, 8000));
  rejects(png(0, 10));
  rejects(jpeg(100, 100).subarray(0, 30));
  const full = jpeg(100, 100);
  rejects(full.subarray(0, full.indexOf(0xc0) - 1));
});

test("JPEG은 Exif·XMP·IPTC를 지우고 회전 값만 남긴다", () => {
  const raw = jpeg(400, 300, 6, true);
  assert.ok(contains(raw, "GPS") && contains(raw, "IPTC"));
  const clean = stripMetadata(raw, inspectImage(raw));
  assert.equal(contains(clean, "GPS"), false);
  assert.equal(contains(clean, "IPTC"), false);
  assert.equal(contains(clean, "N\0"), false);
  assert.ok(contains(clean, "JFIF"));
  assert.deepEqual(inspectImage(clean), { type: "image/jpeg", ext: "jpg", width: 400, height: 300 });
  const exif = Buffer.from(clean).indexOf(Buffer.from("Exif\0\0", "latin1"));
  assert.ok(exif > 0);
  assert.equal(exifOrientation(clean.subarray(exif + 6)), 6);
  assert.deepEqual([...clean.subarray(clean.length - 5)], [1, 2, 3, 0xff, 0xd9]);
});

test("회전 값이 1이면 Exif 세그먼트를 아예 남기지 않는다", () => {
  const raw = jpeg(10, 10, 1);
  const clean = stripMetadata(raw, inspectImage(raw));
  assert.equal(contains(clean, "Exif"), false);
  assert.ok(clean.length < raw.length);
});

test("PNG은 eXIf·tEXt·zTXt·iTXt 블록만 뺀다", () => {
  const raw = png(32, 32, [
    chunk("eXIf", exifTiff(1)),
    chunk("tEXt", new TextEncoder().encode("Comment\0GPS 37.5")),
    chunk("iTXt", new TextEncoder().encode("XML:com.adobe.xmp\0\0\0\0\0GPS")),
    chunk("sRGB", Uint8Array.from([0])),
  ]);
  const clean = stripMetadata(raw, inspectImage(raw));
  assert.equal(contains(clean, "GPS"), false);
  assert.equal(contains(clean, "eXIf"), false);
  assert.ok(contains(clean, "sRGB") && contains(clean, "IDAT") && contains(clean, "IEND"));
  assert.deepEqual(clean, png(32, 32, [chunk("sRGB", Uint8Array.from([0]))]));
});

test("WebP은 EXIF·XMP 블록을 빼고 VP8X 표시와 RIFF 길이를 고친다", () => {
  const raw = webpExtended(64, 48);
  const clean = stripMetadata(raw, inspectImage(raw));
  assert.equal(contains(clean, "GPS"), false);
  assert.equal(contains(clean, "EXIF"), false);
  const view = new DataView(clean.buffer, clean.byteOffset, clean.byteLength);
  assert.equal(view.getUint32(4, true), clean.length - 8);
  assert.equal(clean[20] & 0x0c, 0);
  assert.deepEqual(inspectImage(clean), { type: "image/webp", ext: "webp", width: 64, height: 48 });
});

test("GIF과 단순 WebP은 그대로 둔다", () => {
  const g = gif(5, 5);
  assert.equal(stripMetadata(g, inspectImage(g)), g);
  const w = webpLossless(5, 5);
  assert.equal(stripMetadata(w, inspectImage(w)), w);
});
