#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
APP_BIN="$HOME/Applications/SessionPet.app/Contents/MacOS/SessionPet"
INSTALLED_PLIST="$HOME/Applications/SessionPet.app/Contents/Info.plist"

version_cmp() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        na = split(a, x, "."); nb = split(b, y, "."); n = na > nb ? na : nb
        for (i = 1; i <= n; i++) { p = x[i] + 0; q = y[i] + 0; if (p > q) { print 1; exit } if (p < q) { print -1; exit } }
        print 0
    }'
}

xattr -dr com.apple.quarantine "$HERE" 2>/dev/null
NEW_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$HERE/SessionPet.app/Contents/Info.plist" 2>/dev/null || echo 0)"
OLD_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INSTALLED_PLIST" 2>/dev/null || echo "")"

if [ -n "$OLD_VERSION" ] && [ "$(version_cmp "$NEW_VERSION" "$OLD_VERSION")" = "-1" ]; then
    echo "이미 더 높은 버전($OLD_VERSION)이 설치돼 있어 이 버전($NEW_VERSION)으로 덮어쓰지 않았습니다."
    echo ""
    echo "이 창은 닫아도 됩니다."
    exit 0
fi
[ -n "$OLD_VERSION" ] && [ "$OLD_VERSION" = "$NEW_VERSION" ] && echo "같은 버전($NEW_VERSION)을 다시 설치합니다."

if bash "$HERE/install-app.sh" --hooks "$HERE/SessionPet.app"; then
    if [ -d "$HERE/skins" ] && [ -x "$APP_BIN" ]; then
        for f in "$HERE"/skins/*.sessionpet-skin; do
            [ -e "$f" ] || continue
            "$APP_BIN" --import-skin-file "$f" || echo "스킨을 넣지 못했습니다: $(basename "$f")" >&2
        done
        echo "스킨을 넣었습니다. 펫을 우클릭한 뒤 캐릭터 메뉴에서 고르세요."
    fi
fi
echo ""
echo "이 창은 닫아도 됩니다."
