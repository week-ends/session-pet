#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="$ROOT/build/SessionPet.app"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
BUNDLE_ID="$(sed -n 's/^ *static let bundleId = "\([^"]*\)".*/\1/p' "$ROOT/Sources/SessionPet/AppIdentity.swift")"
[ -n "$BUNDLE_ID" ] || { echo "AppIdentity.swift 에서 bundleId 를 읽지 못했습니다" >&2; exit 1; }
PUBKEY_FILE="$HOME/.config/sessionpet/update-signing.pub"
PUBKEY_ENTRY=""
if [ -f "$PUBKEY_FILE" ]; then
    PUBKEY="$(tr -d '[:space:]' < "$PUBKEY_FILE")"
    PUBKEY_ENTRY="    <key>SPUpdatePublicKey</key>
    <string>$PUBKEY</string>"
else
    echo "경고: $PUBKEY_FILE 가 없어 업데이트 공개키 없이 빌드합니다. 이 앱은 업데이트 파일을 받지 않습니다." >&2
fi

COMMUNITY_PUBKEY_FILE="$HOME/.config/sessionpet/community-signing.pub"
COMMUNITY_URL="${SESSIONPET_COMMUNITY_STORE_URL:-https://sessionpet-community-store.iljoomoon.workers.dev/}"
COMMUNITY_ENTRY="    <key>SPCommunityStoreURL</key>
    <string>$COMMUNITY_URL</string>"
if [ -f "$COMMUNITY_PUBKEY_FILE" ]; then
    COMMUNITY_PUBKEY="$(tr -d '[:space:]' < "$COMMUNITY_PUBKEY_FILE")"
    COMMUNITY_ENTRY="$COMMUNITY_ENTRY
    <key>SPCommunityPublicKey</key>
    <string>$COMMUNITY_PUBKEY</string>"
else
    echo "경고: $COMMUNITY_PUBKEY_FILE 가 없어 커뮤니티 공개키 없이 빌드합니다. 이 앱은 커뮤니티 상점 목록을 확인하지 못해 숨깁니다." >&2
fi

sdk_builds_swiftui() {
    local sdk="$1" probe
    probe="$(mktemp -d "${TMPDIR:-/tmp}/sessionpet-sdk-XXXXXX")"
    cat > "$probe/probe.swift" <<'SWIFT'
import SwiftUI
struct SDKProbeView: View {
    @State private var on = false
    var body: some View { Toggle("probe", isOn: $on) }
}
SWIFT
    local ok=1
    if (cd "$probe" && xcrun swiftc -sdk "$sdk" -typecheck probe.swift >"$probe/log" 2>&1); then ok=0; fi
    rm -rf "$probe"
    return "$ok"
}

if [ -n "${SDKROOT:-}" ]; then
    echo "SDK: $SDKROOT (SDKROOT 지정)"
else
    DEFAULT_SDK="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
    CANDIDATES=()
    if [ -n "$DEFAULT_SDK" ]; then
        CANDIDATES+=("$DEFAULT_SDK")
        while IFS= read -r name; do
            CANDIDATES+=("$(dirname "$DEFAULT_SDK")/$name")
        done < <(ls "$(dirname "$DEFAULT_SDK")" 2>/dev/null | grep -E '^MacOSX[0-9]+(\.[0-9]+)*\.sdk$' | sort -rV)
    fi
    SEEN=" "
    TRIED=()
    for sdk in ${CANDIDATES[@]+"${CANDIDATES[@]}"}; do
        [ -d "$sdk" ] || continue
        real="$(cd -P "$sdk" && pwd)"
        case "$SEEN" in *" $real "*) continue ;; esac
        SEEN="$SEEN$real "
        TRIED+=("$real")
        if sdk_builds_swiftui "$real"; then
            export SDKROOT="$real"
            break
        fi
        echo "SDK $real 로는 SwiftUI @State 시험 파일을 컴파일하지 못해 다음 SDK를 봅니다." >&2
    done
    if [ -z "${SDKROOT:-}" ]; then
        echo "SwiftUI를 컴파일할 수 있는 macOS SDK를 찾지 못했습니다. 시도한 SDK: ${TRIED[*]:-없음}. SDKROOT=/경로/MacOSX.sdk 로 지정해 주세요." >&2
        exit 1
    fi
    echo "SDK: $SDKROOT (자동 선택)"
fi

cd "$ROOT"
ARCHS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCHS[@]}"
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)/SessionPet"
FOUND_ARCHS="$(lipo -archs "$BIN")"
for want in arm64 x86_64; do
    case " $FOUND_ARCHS " in
        *" $want "*) ;;
        *) echo "실행 파일에 $want 가 없습니다(현재: $FOUND_ARCHS). Intel Mac과 Apple Silicon Mac을 함께 지원하려면 둘 다 필요합니다." >&2; exit 1 ;;
    esac
done

mkdir -p "$ROOT/build"
STAGE="$(mktemp -d "$ROOT/build/.stage-XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
STAGED="$STAGE/SessionPet.app"
mkdir -p "$STAGED/Contents/MacOS" "$STAGED/Contents/Resources"
ditto "$BIN" "$STAGED/Contents/MacOS/SessionPet"
cp "$ROOT/uninstall.sh" "$STAGED/Contents/Resources/uninstall.sh"
chmod +x "$STAGED/Contents/Resources/uninstall.sh"
mkdir -p "$STAGED/Contents/Resources/Samples" "$STAGED/Contents/Resources/BundledSkins"
if [ -d "$ROOT/samples/skins" ] && [ -n "$(ls -A "$ROOT/samples/skins")" ]; then
    ditto --norsrc --noextattr "$ROOT/samples/skins" "$STAGED/Contents/Resources/Samples"
fi
if [ -d "$ROOT/bundled-skins" ] && [ -n "$(ls -A "$ROOT/bundled-skins")" ]; then
    ditto --norsrc --noextattr "$ROOT/bundled-skins" "$STAGED/Contents/Resources/BundledSkins"
fi
for font_file in Jua/Jua-Regular.ttf Jua/OFL.txt DoHyeon/DoHyeon-Regular.ttf DoHyeon/OFL.txt NanumPenScript/NanumPenScript-Regular.ttf NanumPenScript/OFL.txt NanumGothic/NanumGothic-Regular.ttf NanumGothic/OFL.txt Gaegu/Gaegu-Regular.ttf Gaegu/OFL.txt Sunflower/Sunflower-Medium.ttf Sunflower/OFL.txt SongMyung/SongMyung-Regular.ttf SongMyung/OFL.txt CuteFont/CuteFont-Regular.ttf CuteFont/OFL.txt PoorStory/PoorStory-Regular.ttf PoorStory/OFL.txt SingleDay/SingleDay-Regular.ttf SingleDay/OFL.txt YeonSung/YeonSung-Regular.ttf YeonSung/OFL.txt; do
    if [ ! -f "$ROOT/Resources/Fonts/$font_file" ]; then
        echo "Resources/Fonts/$font_file 가 없습니다. 글꼴 11종과 OFL.txt 가 모두 있어야 합니다." >&2
        exit 1
    fi
done
ditto --norsrc --noextattr "$ROOT/Resources/Fonts" "$STAGED/Contents/Resources/Fonts"
if [ ! -f "$ROOT/packaging/AppIcon.icns" ]; then
    echo "packaging/AppIcon.icns 가 없습니다. tools/app-icon/make-icon.sh 로 만들어 주세요." >&2
    exit 1
fi
cp "$ROOT/packaging/AppIcon.icns" "$STAGED/Contents/Resources/AppIcon.icns"

ICON_NAME_ENTRY=""
MIN_MACOS="$(sed -n 's/.*\.macOS(\.v\([0-9]*\)).*/\1/p' "$ROOT/Package.swift" | head -1)"
if [ -z "$MIN_MACOS" ]; then
    echo "Package.swift 에서 macOS 최소 버전을 찾지 못했습니다." >&2
    exit 1
fi
ACTOOL_OUT="$STAGE/actool"
mkdir -p "$ACTOOL_OUT"
if xcrun --find actool >/dev/null 2>&1 \
    && xcrun actool --compile "$ACTOOL_OUT" --platform macosx --minimum-deployment-target "$MIN_MACOS.0" \
        --app-icon AppIcon --output-partial-info-plist "$STAGE/actool-partial.plist" \
        "$ROOT/packaging/Assets.xcassets" >"$STAGE/actool.log" 2>&1 \
    && [ -f "$ACTOOL_OUT/Assets.car" ]; then
    cp "$ACTOOL_OUT/Assets.car" "$STAGED/Contents/Resources/Assets.car"
    ICON_NAME_ENTRY="    <key>CFBundleIconName</key>
    <string>AppIcon</string>"
else
    echo "경고: actool 로 Assets.car 를 만들지 못해 AppIcon.icns 만 넣습니다. 최신 macOS 알림 배너의 앱 아이콘이 빈 자리표시 아이콘으로 보일 수 있습니다. Xcode 전체 설치가 필요합니다." >&2
fi

BUILD_NUMBER="${SESSIONPET_BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"

cat > "$STAGED/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>SessionPet</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
$ICON_NAME_ENTRY
    <key>CFBundleName</key>
    <string>SessionPet</string>
    <key>CFBundleDisplayName</key>
    <string>Claude 세션 펫</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION.$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>$BUNDLE_ID.skin</string>
            <key>UTTypeDescription</key>
            <string>SessionPet 스킨</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
                <string>public.archive</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>sessionpet-skin</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>$BUNDLE_ID.update</string>
            <key>UTTypeDescription</key>
            <string>SessionPet 업데이트</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
                <string>public.archive</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>sessionpet-update</string>
                </array>
            </dict>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>SessionPet 스킨</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Owner</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>$BUNDLE_ID.skin</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>SessionPet 업데이트</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Owner</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>$BUNDLE_ID.update</string>
            </array>
        </dict>
    </array>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>$BUNDLE_ID.link</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>sessionpet</string>
            </array>
        </dict>
    </array>
$PUBKEY_ENTRY
$COMMUNITY_ENTRY
    <key>NSDownloadsFolderUsageDescription</key>
    <string>다운로드 폴더에서 SessionPet 새 버전을 찾기 위해 필요합니다</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>세션이 열려 있는 터미널(Ghostty, iTerm2, Terminal) 창을 앞으로 가져오기 위해 필요합니다.</string>
</dict>
</plist>
PLIST

SELF_IDENTITY="${SESSIONPET_SIGN_IDENTITY:-SessionPet Self-Signed}"
if [ -n "${SIGN_IDENTITY:-}" ]; then
    SIGN_LABEL="$SIGN_IDENTITY"
    codesign --force --deep --options runtime --timestamp \
        --entitlements "$ROOT/SessionPet.entitlements" --sign "$SIGN_IDENTITY" "$STAGED"
elif security find-certificate -c "$SELF_IDENTITY" "$HOME/Library/Keychains/login.keychain-db" >/dev/null 2>&1; then
    SIGN_LABEL="$SELF_IDENTITY"
    codesign --force --deep --sign "$SELF_IDENTITY" "$STAGED"
else
    SIGN_LABEL="ad-hoc"
    echo "경고: 서명 인증서 \"$SELF_IDENTITY\" 가 키체인에 없어 ad-hoc 으로 서명합니다. 업데이트·재설치마다 손쉬운 사용·자동화 허용이 풀립니다. tools/signing/make-identity.sh 로 만들 수 있습니다." >&2
    codesign --force --deep --sign - "$STAGED"
fi
codesign --verify --strict "$STAGED"

if [ -e "$APP" ]; then mv "$APP" "$STAGE/previous.app"; fi
mv "$STAGED" "$APP"
echo "빌드 완료: $APP (버전 $VERSION, 빌드 $BUILD_NUMBER, 아키텍처 $FOUND_ARCHS, 서명 $SIGN_LABEL)"
