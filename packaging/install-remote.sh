#!/usr/bin/env bash
set -euo pipefail

BASE="https://github.com/week-ends/session-pet-releases/releases"
FEED="latest-v2.json"
WORK=""

cleanup() {
    if [ -n "$WORK" ] && [ -d "$WORK" ]; then
        find "$WORK" -delete 2>/dev/null || true
    fi
}
trap cleanup EXIT

die() {
    echo "오류: $1" >&2
    exit 1
}

on_error() {
    echo "오류: 설치 중 예상하지 못한 문제가 생겨 멈췄습니다(줄 $1). 위 메시지를 확인하세요." >&2
}
trap 'on_error $LINENO' ERR

[ "$(uname -s)" = "Darwin" ] || die "macOS에서만 설치할 수 있습니다."
for tool in curl shasum ditto; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool 명령을 찾지 못했습니다."
done
[ -x /usr/bin/plutil ] || die "/usr/bin/plutil 을 찾지 못했습니다."

WORK="$(mktemp -d "${TMPDIR:-/tmp}/sessionpet-install.XXXXXX")" || die "임시 폴더를 만들지 못했습니다."

echo "최신 버전을 확인합니다."
curl -fsSL --retry 2 "$BASE/latest/download/$FEED" -o "$WORK/latest.json" \
    || die "$FEED 을 받지 못했습니다. 네트워크를 확인한 뒤 다시 실행하세요."

read_field() {
    /usr/bin/plutil -extract "$1" raw -o - "$WORK/latest.json" 2>/dev/null || true
}
VERSION="$(read_field version)"
ZIP_NAME="$(read_field zipName)"
ZIP_SHA="$(read_field zipSha256)"

case "$VERSION" in
    *[!0-9.]* | "" | .* | *. | *..*) die "latest.json 의 버전 값이 올바르지 않습니다." ;;
esac
[ "$ZIP_NAME" = "SessionPet-$VERSION.zip" ] || die "latest.json 의 zip 이름이 버전과 맞지 않습니다."
case "$ZIP_SHA" in
    *[!0-9a-f]* | "") die "latest.json 의 sha256 값이 올바르지 않습니다." ;;
esac
[ "${#ZIP_SHA}" -eq 64 ] || die "latest.json 의 sha256 길이가 올바르지 않습니다."

echo "SessionPet $VERSION 을 내려받습니다."
curl -fSL --retry 2 --progress-bar "$BASE/download/v$VERSION/$ZIP_NAME" -o "$WORK/$ZIP_NAME" \
    || die "$ZIP_NAME 을 받지 못했습니다. 네트워크를 확인한 뒤 다시 실행하세요."

ACTUAL_SHA="$(shasum -a 256 "$WORK/$ZIP_NAME" | awk '{print $1}')"
if [ "$ACTUAL_SHA" != "$ZIP_SHA" ]; then
    die "내려받은 파일의 sha256 이 latest.json 과 다릅니다. 설치하지 않았습니다."
fi
echo "sha256 이 일치합니다."

mkdir "$WORK/extract"
ditto -x -k "$WORK/$ZIP_NAME" "$WORK/extract" || die "zip 을 풀지 못했습니다."
INSTALLER="$WORK/extract/SessionPet-$VERSION/SessionPet 설치.command"
[ -f "$INSTALLER" ] || die "zip 안에서 설치 스크립트를 찾지 못했습니다."

if [ "${DRY_RUN:-}" = "1" ]; then
    echo "DRY_RUN=1: 다운로드, sha256 대조, 압축 해제까지 마쳤고 설치는 하지 않았습니다."
    echo "설치 스크립트 위치(종료 때 지워짐): $INSTALLER"
    exit 0
fi

INPUT=/dev/null
if { : </dev/tty; } 2>/dev/null; then INPUT=/dev/tty; fi

echo "설치를 시작합니다."
bash "$INSTALLER" <"$INPUT"
