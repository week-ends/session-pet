#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat >&2 <<'USAGE'
SessionPet 문제 신고 관리. 커뮤니티 서버의 /admin/problems 를 부릅니다.

사용법:
  export SESSIONPET_ADMIN_URL=https://<서버 주소>/
  read -rs ADMIN_TOKEN && export ADMIN_TOKEN
  tools/problems.sh list [건수]      최근 신고 목록(기본 50건, 최대 200건)
  tools/problems.sh show <id>        신고 한 건과 진단 정보
  tools/problems.sh resolve <id>     해결로 표시

토큰은 환경변수로만 받고 curl 에는 표준 입력으로 헤더를 넘깁니다. 명령줄 인자와 프로세스 목록에 드러나지 않습니다.
USAGE
    exit 2
}

[ $# -ge 1 ] || usage
: "${SESSIONPET_ADMIN_URL:?SESSIONPET_ADMIN_URL 에 서버 주소를 넣어 주세요. 예: https://sessionpet-community-store.<계정>.workers.dev/}"
if [ -z "${ADMIN_TOKEN:-}" ]; then
    echo "ADMIN_TOKEN 환경변수가 필요합니다. 예: read -rs ADMIN_TOKEN && export ADMIN_TOKEN" >&2
    exit 2
fi
BASE="${SESSIONPET_ADMIN_URL%/}"

call() {
    local method="$1" path="$2" out
    if ! out="$(printf 'Authorization: Bearer %s\n' "$ADMIN_TOKEN" |
        curl -sS --fail-with-body --max-time 30 -X "$method" -H @- "$BASE$path")"; then
        [ -n "$out" ] && printf '%s\n' "$out" >&2
        exit 1
    fi
    printf '%s' "$out"
}

check_id() {
    if ! [[ "$1" =~ ^[0-9]{8}T[0-9]{6}Z-[a-z0-9]{10}$ ]]; then
        echo "신고 id 형식이 아닙니다: $1" >&2
        exit 2
    fi
}

pretty() {
    if command -v jq >/dev/null 2>&1; then jq .; else python3 -m json.tool; fi
}

case "$1" in
    list)
        limit="${2:-50}"
        if ! [[ "$limit" =~ ^[0-9]+$ ]]; then
            echo "건수는 숫자로 적어 주세요: $limit" >&2
            exit 2
        fi
        body="$(call GET "/admin/problems?limit=$limit")"
        if command -v jq >/dev/null 2>&1; then
            printf '%s' "$body" | jq -r '"전체 \(.total)건, 미해결 \(.open)건",
                (.problems[] | [.id, (if .resolved then "해결" else "미해결" end), "앱 \(.appVersion)", "macOS \(.macOS)", .arch,
                    (if .hasContact then "연락처 있음" else "-" end), .note] | @tsv)'
        else
            printf '%s' "$body" | python3 -m json.tool
        fi
        ;;
    show)
        [ $# -ge 2 ] || usage
        check_id "$2"
        body="$(call GET "/admin/problems/$2")"
        if command -v jq >/dev/null 2>&1; then
            printf '%s' "$body" | jq -r '"id: \(.id)", "접수: \(.receivedAt)", "상태: \(if .resolved then "해결 (\(.resolvedAt))" else "미해결" end)",
                "앱 \(.appVersion) · macOS \(.macOS) · \(.arch)", "연락처: \(if .contact == "" then "-" else .contact end)",
                "", "설명:", (if .note == "" then "(없음)" else .note end), "", "진단 정보:", .diagnostics'
        else
            printf '%s' "$body" | python3 -m json.tool
        fi
        ;;
    resolve)
        [ $# -ge 2 ] || usage
        check_id "$2"
        call POST "/admin/problems/$2/resolve" | pretty
        ;;
    *)
        usage
        ;;
esac
