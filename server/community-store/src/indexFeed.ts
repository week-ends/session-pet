/** 저장된 목록이 없을 때 쓰는 빈 목록의 `publishedAt`. 요청마다 값이 바뀌면 `index.json`과 `index.json.sig`가 서로 다른 본문을 가리키므로 고정한다. */
export const EMPTY_PUBLISHED_AT = "1970-01-01T00:00:00Z";

/** `index` 키 한 번의 읽기 결과. 키가 없으면 `body`가 null이다. `sig`는 키 메타데이터의 서명이다. */
export interface StoredIndex {
  body: ArrayBuffer | null;
  sig: string | undefined;
}

/** 스킨이 0개인 목록 본문. 공식 상점 목록과 같은 형식이다. */
export function emptyIndexBody(): Uint8Array {
  return new TextEncoder().encode(JSON.stringify({ version: 1, publishedAt: EMPTY_PUBLISHED_AT, skins: [] }));
}

/** `index.json` 응답에 본문의 서명을 base64로 싣는 헤더 이름. */
export const SIGNATURE_HEADER = "X-SessionPet-Signature";

const INDEX_CACHE = "no-cache";

/**
 * `index.json` 또는 `index.json.sig` 응답을 만든다. 본문과 서명은 한 번 읽은 값 하나에서만 나온다.
 * `index.json` 응답에는 같은 본문의 서명을 `X-SessionPet-Signature` 헤더로 함께 싣는다. `index.json.sig`는 이전 앱용으로 유지한다.
 * 두 응답의 `Cache-Control`은 같다.
 * 저장된 목록이 없으면 KV에 쓰지 않고 빈 목록 본문을 만들어 `sign`으로 서명한다.
 * 저장된 본문에 서명이 없으면 그 본문을 `sign`으로 서명한다.
 */
export async function indexResponse(
  stored: StoredIndex,
  wantSig: boolean,
  sign: (body: Uint8Array) => Promise<string>,
): Promise<Response> {
  const body = stored.body === null ? emptyIndexBody() : new Uint8Array(stored.body);
  const sig = (stored.body !== null && stored.sig) || (await sign(body));
  if (wantSig) {
    return new Response(sig + "\n", {
      headers: { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": INDEX_CACHE },
    });
  }
  return new Response(body, {
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": INDEX_CACHE, [SIGNATURE_HEADER]: sig },
  });
}
