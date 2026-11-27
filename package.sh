#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
NAME="SessionPet-$VERSION"
DIST="$ROOT/dist"
KEY="$HOME/.config/sessionpet/update-signing.key"
BIN="$ROOT/build/SessionPet.app/Contents/MacOS/SessionPet"

if [ -n "${NOTARY_PROFILE:-}" ] && [ -z "${SIGN_IDENTITY:-}" ]; then
    echo "공증하려면 SIGN_IDENTITY(Developer ID Application 인증서)도 지정해야 합니다." >&2
    exit 1
fi

LEGACY="${LEGACY_FEED_DIR:-}"
LEGACY_VERSION=""
LEGACY_ZIP=""
case "$VERSION" in
2.4.*)
    if [ -n "$LEGACY" ]; then
        echo "2.4.x 다리 버전은 latest.json도 이 버전을 가리키므로 LEGACY_FEED_DIR를 쓰지 않습니다." >&2
        exit 1
    fi
    ;;
*)
    if [ -z "$LEGACY" ]; then
        echo "버전 $VERSION 은 LEGACY_FEED_DIR가 필요합니다. 마지막 2.4.x Release의 latest.json, latest.json.sig, SessionPet-<버전>.zip을 받은 폴더를 지정하세요." >&2
        exit 1
    fi
    LEGACY_VERSION="$(/usr/bin/plutil -extract version raw -o - "$LEGACY/latest.json" 2>/dev/null || true)"
    case "$LEGACY_VERSION" in
    2.4.*) ;;
    *)
        echo "LEGACY_FEED_DIR의 latest.json 버전(${LEGACY_VERSION:-없음})이 2.4.x가 아닙니다." >&2
        exit 1
        ;;
    esac
    LEGACY_ZIP="SessionPet-$LEGACY_VERSION.zip"
    for f in latest.json.sig "$LEGACY_ZIP"; do
        if [ ! -f "$LEGACY/$f" ]; then
            echo "LEGACY_FEED_DIR에 $f 가 없습니다." >&2
            exit 1
        fi
    done
    if [ "$(shasum -a 256 "$LEGACY/$LEGACY_ZIP" | awk '{print $1}')" != "$(/usr/bin/plutil -extract zipSha256 raw -o - "$LEGACY/latest.json")" ]; then
        echo "LEGACY_FEED_DIR의 $LEGACY_ZIP sha256이 latest.json의 zipSha256과 다릅니다." >&2
        exit 1
    fi
    ;;
esac

"$ROOT/build.sh"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/$NAME" "$DIST"
if [ -n "$LEGACY" ]; then
    mkdir "$STAGE/legacy"
    cp "$LEGACY/latest.json" "$LEGACY/latest.json.sig" "$LEGACY/$LEGACY_ZIP" "$STAGE/legacy/"
    "$BIN" --verify-latest-json "$STAGE/legacy/latest.json" >/dev/null || {
        echo "LEGACY_FEED_DIR의 latest.json 서명을 이 앱의 공개키로 확인하지 못했습니다." >&2
        exit 1
    }
fi
ditto "$ROOT/build/SessionPet.app" "$STAGE/$NAME/SessionPet.app"

if [ -n "${NOTARY_PROFILE:-}" ]; then
    ditto -c -k --keepParent "$STAGE/$NAME/SessionPet.app" "$STAGE/notarize.zip"
    xcrun notarytool submit "$STAGE/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$STAGE/$NAME/SessionPet.app"
fi

TOP="$(awk '/^## /{print $2; exit}' "$ROOT/CHANGELOG.md")"
RELEASE_URL="https://github.com/week-ends/session-pet-releases/releases/tag/v$VERSION"
perl -CSD -Mutf8 -ne '
if (/^## /) { $n++; next }
if ($n == 1 && /^- / && $c < 3) {
    $t = substr($_, 2);
    $t =~ s/\s+$//;
    $t =~ s/^(.*?\.)\s.*$/$1/;
    $t = substr($t, 0, 90) . "…" if length($t) > 90;
    print "- $t\n";
    $c++;
}' "$ROOT/CHANGELOG.md" > "$STAGE/notes.txt"
printf '전체 변경 사항: %s\n' "$RELEASE_URL" >> "$STAGE/notes.txt"
if [ "$TOP" != "$VERSION" ]; then
    echo "경고: CHANGELOG.md 맨 위 절($TOP)이 VERSION($VERSION)과 다릅니다. 맨 위 절을 notes로 씁니다." >&2
fi

if [ -f "$KEY" ]; then
    "$BIN" --make-update "$STAGE/$NAME/SessionPet.app" "$STAGE/update.sessionpet-update" --notes-file "$STAGE/notes.txt"
    "$BIN" --verify-update "$STAGE/update.sessionpet-update" >/dev/null
    cp "$STAGE/update.sessionpet-update" "$STAGE/$NAME/update.sessionpet-update"
else
    echo "경고: 서명 비밀키($KEY)가 없어 업데이트 파일 없이 설치 zip만 만듭니다." >&2
fi

cp "$ROOT/install-app.sh" "$ROOT/README.md" "$ROOT/CHANGELOG.md" "$STAGE/$NAME/"
cp "$ROOT/packaging/SessionPet 설치.command" "$ROOT/packaging/먼저 읽어 주세요.txt" "$STAGE/$NAME/"
chmod +x "$STAGE/$NAME/install-app.sh" "$STAGE/$NAME/SessionPet 설치.command"

rm -f "$DIST/$NAME.zip" "$DIST/$NAME.sessionpet-update" "$DIST/latest.json" "$DIST/latest.json.sig" "$DIST/latest-v2.json" "$DIST/latest-v2.json.sig"
ditto -c -k --norsrc --noextattr --keepParent "$STAGE/$NAME" "$DIST/$NAME.zip"
cp "$ROOT/packaging/install-remote.sh" "$DIST/install.sh"
chmod +x "$DIST/install.sh"
echo "설치 파일: $DIST/$NAME.zip (서명 $(codesign -dvv "$ROOT/build/SessionPet.app" 2>&1 | sed -n "s/^Authority=//p" | head -1 | grep . || echo ad-hoc)${NOTARY_PROFILE:+, 공증 완료})"

for f in "$DIST/$NAME.zip"; do
    if zipinfo -1 "$f" | grep -v '/Contents/Resources/BundledSkins/' | grep -Eiq 'kirby|nonoka|local-skin-src'; then
        echo "개인 스킨이 들어가 있어 $f 를 지웁니다." >&2
        rm -f "$f"
        exit 1
    fi
done

if [ -f "$KEY" ]; then
    "$BIN" --make-latest-json "$DIST/$NAME.zip" "$DIST/latest-v2.json" --notes-file "$STAGE/notes.txt" ${MIN_VERSION:+--min-version "$MIN_VERSION"} >/dev/null
    if [ -n "$LEGACY" ]; then
        cp "$STAGE/legacy/latest.json" "$STAGE/legacy/latest.json.sig" "$STAGE/legacy/$LEGACY_ZIP" "$DIST/"
    else
        cp "$DIST/latest-v2.json" "$DIST/latest.json"
        cp "$DIST/latest-v2.json.sig" "$DIST/latest.json.sig"
    fi
    "$BIN" --verify-latest-json "$DIST/latest-v2.json" >/dev/null
    "$BIN" --verify-latest-json "$DIST/latest.json" >/dev/null
    echo ""
    echo "피드: latest-v2.json -> $VERSION, latest.json -> ${LEGACY_VERSION:-$VERSION}"
    echo "GitHub Release(week-ends/session-pet-releases)에 올릴 파일:"
    echo "  $DIST/$NAME.zip"
    echo "  $DIST/latest-v2.json"
    echo "  $DIST/latest-v2.json.sig"
    echo "  $DIST/latest.json"
    echo "  $DIST/latest.json.sig"
    if [ -n "$LEGACY" ]; then echo "  $DIST/$LEGACY_ZIP"; fi
    echo "  $DIST/install.sh"
else
    echo "경고: 서명 비밀키가 없어 latest-v2.json과 latest.json을 만들지 않았습니다. 온라인 알림용 Release를 올릴 수 없습니다." >&2
fi
