import { HttpError } from "./http";

/** 업로드 양식의 문자 필드를 정리한 값. */
export interface UploadFields {
  name: string;
  author: string;
  description: string;
  tags: string[];
}

export const PREVIEW_MAX_SIDE = 512;
export const VERSION_MAX_CHARS = 20;

/** 업로드 양식의 선택 필드. 비어 있거나 없으면 undefined다. */
export interface OptionalFields {
  character?: string;
  version?: string;
}

const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

/** 제어 문자(Cc)와 보이지 않게 글자 방향·간격을 바꾸는 문자. */
const INVISIBLE = /[\p{Cc}​‎‏‪-‮⁦-⁩﻿]/gu;

/** 탭과 줄바꿈을 뺀 제어 문자(Cc)와 보이지 않게 글자 방향·간격을 바꾸는 문자. */
const INVISIBLE_EXCEPT_LINES = /[^\P{Cc}\t\n]|[​‎‏‪-‮⁦-⁩﻿]/gu;

function invalid(message: string): never {
  throw new HttpError(400, "invalid_field", message);
}

/** NFC로 맞추고 제어 문자를 지운 뒤 앞뒤 공백을 자른다. HTML 특수문자는 그대로 둔다. */
export function cleanText(raw: string): string {
  return raw.normalize("NFC").replace(INVISIBLE, "").trim();
}

/** 여러 줄 글. CRLF와 CR을 LF로 바꾸고 탭과 줄바꿈은 남긴 채 나머지 제어 문자를 지운 뒤 앞뒤 공백을 자른다. */
export function cleanMultiline(raw: string): string {
  return raw.normalize("NFC").replace(/\r\n?/g, "\n").replace(INVISIBLE_EXCEPT_LINES, "").trim();
}

/** 유니코드 코드 포인트 기준 글자 수. */
export function charCount(s: string): number {
  return Array.from(s).length;
}

function textField(form: FormData, key: string, label: string, min: number, max: number): string {
  const raw = form.get(key);
  if (raw === null) {
    if (min === 0) return "";
    invalid(`${label}(${key})이 필요합니다`);
  }
  if (typeof raw !== "string") invalid(`${label}(${key})은 문자열이어야 합니다`);
  const value = cleanText(raw);
  const n = charCount(value);
  if (n < min || n > max) invalid(`${label}(${key})은 ${min}~${max}자여야 합니다`);
  return value;
}

/** name, author, description, tags 필드를 읽고 길이 규칙을 검사한다. */
export function readFields(form: FormData): UploadFields {
  const name = textField(form, "name", "이름", 1, 20);
  const author = textField(form, "author", "제작자", 1, 20);
  const description = textField(form, "description", "설명", 0, 120);
  const rawTags = form.get("tags") ?? "";
  if (typeof rawTags !== "string") invalid("태그(tags)는 문자열이어야 합니다");
  const tags: string[] = [];
  for (const part of rawTags.split(",")) {
    const tag = cleanText(part);
    if (tag === "" || tags.includes(tag)) continue;
    if (charCount(tag) > 10) invalid("태그는 한 개에 10자까지입니다");
    tags.push(tag);
  }
  if (tags.length > 3) invalid("태그는 3개까지입니다");
  return { name, author, description, tags };
}

/** `character`(공식 캐릭터 id)와 `version`(버전 이름) 선택 필드를 읽는다. version은 공백 연속을 한 칸으로 줄이고 1~20자만 받는다. character의 공식 목록 확인은 호출한 쪽이 한다. */
export function readOptionalFields(form: FormData): OptionalFields {
  const out: OptionalFields = {};
  const rawCharacter = form.get("character");
  if (rawCharacter !== null) {
    if (typeof rawCharacter !== "string") invalid("캐릭터(character)는 문자열이어야 합니다");
    const character = cleanText(rawCharacter);
    if (character !== "") out.character = character;
  }
  const rawVersion = form.get("version");
  if (rawVersion !== null) {
    if (typeof rawVersion !== "string") invalid("버전(version)은 문자열이어야 합니다");
    const version = cleanText(rawVersion.replace(/\s+/gu, " ")).replace(/ {2,}/g, " ");
    if (version !== "") {
      if (charCount(version) > VERSION_MAX_CHARS) invalid(`버전(version)은 1~${VERSION_MAX_CHARS}자여야 합니다`);
      out.version = version;
    }
  }
  return out;
}

/** PNG 시그니처와 IHDR의 가로·세로가 1~512인지 확인한다. */
export function checkPreview(bytes: Uint8Array): { width: number; height: number } {
  const fail = (message: string): never => {
    throw new HttpError(400, "invalid_preview", message);
  };
  if (bytes.length < 33 || PNG_SIGNATURE.some((b, i) => bytes[i] !== b)) fail("미리보기가 PNG 파일이 아닙니다");
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const ihdr = String.fromCharCode(bytes[12], bytes[13], bytes[14], bytes[15]);
  if (view.getUint32(8) !== 13 || ihdr !== "IHDR") fail("미리보기 PNG의 IHDR 블록이 올바르지 않습니다");
  const width = view.getUint32(16);
  const height = view.getUint32(20);
  if (width < 1 || height < 1 || width > PREVIEW_MAX_SIDE || height > PREVIEW_MAX_SIDE) {
    fail(`미리보기는 가로·세로 ${PREVIEW_MAX_SIDE}픽셀 이하여야 합니다 (받은 크기 ${width}x${height})`);
  }
  return { width, height };
}
