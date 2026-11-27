/** 클라이언트에 그대로 돌려줄 오류. `code`는 앱이 분기에 쓰는 고정 문자열이고 `message`는 사람이 읽는 문구다. */
export class HttpError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

/** JSON 본문 응답을 만든다. */
export function json(status: number, body: unknown, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store", ...headers },
  });
}

/** 오류 응답 본문은 `{error, message}` 형식이다. */
export function errorResponse(e: HttpError): Response {
  return json(e.status, { error: e.code, message: e.message });
}
