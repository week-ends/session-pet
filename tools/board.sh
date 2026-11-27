#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat >&2 <<'USAGE'
SessionPet 커뮤니티 글 관리. 커뮤니티 서버의 /admin/board 를 부릅니다.

사용법:
  export SESSIONPET_ADMIN_URL=https://<서버 주소>/
  tools/board.sh reported [건수]          신고가 쌓였거나 숨긴 글·답글(기본 50건, 최대 200건)
  tools/board.sh hide <post|reply> <id>   숨김
  tools/board.sh show <post|reply> <id>   다시 보이기. 이후 신고로는 숨기지 않음
  tools/board.sh delete <post|reply> <id> 지움. 글이면 답글·태그·이미지까지 지움
  tools/board.sh status <글 id> <done|clear> 의견 글에 "반영됨" 표시, clear 는 표시 지움
  tools/board.sh reply <글 id> '<본문>'     "운영자" 배지가 붙는 답글(500자까지)

토큰은 ADMIN_TOKEN 환경변수, 없으면 ~/.config/sessionpet/community-admin-token 파일에서 읽습니다.
curl 에는 표준 입력으로 헤더를 넘깁니다. 명령줄 인자와 프로세스 목록에 드러나지 않습니다.
USAGE
    exit 2
}

[ $# -ge 1 ] || usage
: "${SESSIONPET_ADMIN_URL:?SESSIONPET_ADMIN_URL 에 서버 주소를 넣어 주세요. 예: https://sessionpet-community-store.<계정>.workers.dev/}"
case "$SESSIONPET_ADMIN_URL" in
    https://*) ;;
    *)
        echo "SESSIONPET_ADMIN_URL 은 https:// 로 시작해야 합니다. 토큰을 보내지 않고 끝냅니다." >&2
        exit 2
        ;;
esac
TOKEN_FILE="$HOME/.config/sessionpet/community-admin-token"
if [ -z "${ADMIN_TOKEN:-}" ]; then
    if [ ! -r "$TOKEN_FILE" ]; then
        echo "ADMIN_TOKEN 환경변수나 $TOKEN_FILE 파일이 필요합니다." >&2
        exit 2
    fi
    ADMIN_TOKEN="$(tr -d '\r\n' < "$TOKEN_FILE")"
fi
BASE="${SESSIONPET_ADMIN_URL%/}"

call() {
    local method="$1" path="$2" data="${3:-}" out
    local body=()
    [ -n "$data" ] && body=(-H 'Content-Type: application/json' --data-binary "$data")
    if ! out="$(printf 'Authorization: Bearer %s\n' "$ADMIN_TOKEN" |
        curl -sS --fail-with-body --max-time 30 -X "$method" -H @- ${body[@]+"${body[@]}"} "$BASE$path")"; then
        [ -n "$out" ] && printf '%s\n' "$out" >&2
        exit 1
    fi
    printf '%s' "$out"
}

json_field() {
    if command -v jq >/dev/null 2>&1; then
        jq -cn --arg key "$1" --arg value "$2" '{($key): $value}'
    else
        python3 -c 'import json, sys; print(json.dumps({sys.argv[1]: sys.argv[2]}, ensure_ascii=False))' "$1" "$2"
    fi
}

post_id() {
    if ! [[ "$1" =~ ^[0-9]{1,16}$ ]]; then
        echo "글 id 는 숫자로 적어 주세요: $1" >&2
        exit 2
    fi
}

pretty() {
    if command -v jq >/dev/null 2>&1; then jq .; else python3 -m json.tool; fi
}

target() {
    case "$1" in
        post) kind=posts ;;
        reply) kind=replies ;;
        *) echo "대상은 post 또는 reply 로 적어 주세요: $1" >&2; exit 2 ;;
    esac
    if ! [[ "$2" =~ ^[0-9]{1,16}$ ]]; then
        echo "id 는 숫자로 적어 주세요: $2" >&2
        exit 2
    fi
}

case "$1" in
    reported)
        limit="${2:-50}"
        if ! [[ "$limit" =~ ^[0-9]+$ ]]; then
            echo "건수는 숫자로 적어 주세요: $limit" >&2
            exit 2
        fi
        body="$(call GET "/admin/board/reported?limit=$limit")"
        if command -v jq >/dev/null 2>&1; then
            printf '%s' "$body" | jq -r '"글 \(.posts | length)건", (.posts[] | ["post", .id, .state, "신고 \(.reports)", .author.name, .body] | @tsv),
                "답글 \(.replies | length)건", (.replies[] | ["reply", .id, .state, "신고 \(.reports)", .author.name, .body] | @tsv)'
        else
            printf '%s' "$body" | python3 -m json.tool
        fi
        ;;
    hide|show|delete)
        [ $# -ge 3 ] || usage
        target "$2" "$3"
        call POST "/admin/board/$kind/$3/$1" | pretty
        ;;
    status)
        [ $# -eq 3 ] || usage
        post_id "$2"
        case "$3" in
            done) data='{"status":"done"}' ;;
            clear) data='{"status":null}' ;;
            *) echo "상태는 done 또는 clear 로 적어 주세요: $3" >&2; exit 2 ;;
        esac
        call POST "/admin/board/posts/$2/status" "$data" | pretty
        ;;
    reply)
        [ $# -eq 3 ] || usage
        post_id "$2"
        if [ -z "${3//[[:space:]]/}" ]; then
            echo "답글 본문을 적어 주세요" >&2
            exit 2
        fi
        call POST "/admin/board/posts/$2/replies" "$(json_field body "$3")" | pretty
        ;;
    *)
        usage
        ;;
esac
