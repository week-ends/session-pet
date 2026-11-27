#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOKS_MODE="ask"
SRC=""
for arg in "$@"; do
    case "$arg" in
        --hooks) HOOKS_MODE="yes" ;;
        --no-hooks) HOOKS_MODE="no" ;;
        -*)
            echo "알 수 없는 옵션: $arg" >&2
            echo "사용법: $0 [--hooks|--no-hooks] [SessionPet.app 경로]" >&2
            exit 1
            ;;
        *) SRC="$arg" ;;
    esac
done
SRC="${SRC:-$HERE/SessionPet.app}"
LABEL="io.github.week-ends.sessionpet"
LEGACY_LABEL="com.placen.sessionpet"
OLD_LABEL="com.iljoo.session-pet"
OLD_DEFAULTS="com.iljoo.SessionPet"
DEST_DIR="$HOME/Applications"
DEST="$DEST_DIR/SessionPet.app"
BIN="$DEST/Contents/MacOS/SessionPet"
AGENTS="$HOME/Library/LaunchAgents"
PLIST="$AGENTS/$LABEL.plist"
LEGACY_PLIST="$AGENTS/$LEGACY_LABEL.plist"
OLD_PLIST="$AGENTS/$OLD_LABEL.plist"
DOMAIN="gui/$(id -u)"

if [ ! -d "$SRC/Contents/MacOS" ]; then
    echo "앱을 찾지 못했습니다: $SRC" >&2
    echo "사용법: $0 [--hooks|--no-hooks] [SessionPet.app 경로]" >&2
    exit 1
fi

mkdir -p "$DEST_DIR" "$AGENTS"
TMP="$(mktemp -d "$DEST_DIR/.SessionPet-install-XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

ditto "$SRC" "$TMP/SessionPet.app"
xattr -dr com.apple.quarantine "$TMP/SessionPet.app" 2>/dev/null || true
if ! codesign --verify --strict "$TMP/SessionPet.app" 2>/dev/null; then
    echo "서명이 유효하지 않아 ad-hoc 으로 다시 서명합니다."
    codesign --force --deep --sign - "$TMP/SessionPet.app"
fi

stopped=0
for label in "$LABEL" "$LEGACY_LABEL"; do
    if launchctl print "$DOMAIN/$label" >/dev/null 2>&1; then
        launchctl bootout "$DOMAIN/$label" 2>/dev/null || true
        stopped=1
    fi
done
if [ "$stopped" = 1 ]; then
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -f "$BIN" >/dev/null || break
        sleep 0.5
    done
fi

if [ -e "$DEST" ]; then mv "$DEST" "$TMP/previous.app"; fi
mv "$TMP/SessionPet.app" "$DEST"

LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [ -x "$LSREGISTER" ]; then
    SRC_ABS="$(cd "$(dirname "$SRC")" && pwd)/$(basename "$SRC")"
    if [ "$SRC_ABS" != "$DEST" ]; then "$LSREGISTER" -u "$SRC_ABS" >/dev/null 2>&1 || true; fi
    "$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true
fi

cat > "$PLIST" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$BIN</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardErrorPath</key>
    <string>$HOME/Library/Logs/SessionPet.log</string>
</dict>
</plist>
PLIST_EOF

if defaults read "$LEGACY_LABEL" >/dev/null 2>&1; then
    if ! defaults read "$LABEL" >/dev/null 2>&1; then
        echo "기존 설정은 앱이 처음 실행될 때 새 번들 ID로 옮깁니다."
    fi
elif defaults read "$OLD_DEFAULTS" >/dev/null 2>&1 && ! defaults read "$LABEL" >/dev/null 2>&1; then
    defaults export "$OLD_DEFAULTS" - | defaults import "$LABEL" -
    echo "이전 설정(위치, 크기)을 옮겼습니다."
fi

if [ -f "$LEGACY_PLIST" ]; then
    rm -f "$LEGACY_PLIST"
    echo "기존 LaunchAgent($LEGACY_LABEL)를 내리고 지웠습니다. 번들 ID가 바뀌어 손쉬운 사용·자동화 허용을 다시 해야 할 수 있습니다."
fi

launchctl bootstrap "$DOMAIN" "$PLIST"

alive=0
for _ in 1 2 3 4 5 6; do
    sleep 1
    if pgrep -f "$BIN" >/dev/null; then alive=$((alive + 1)); else alive=0; fi
done

if [ "$alive" -lt 3 ]; then
    echo "SessionPet 이 실행되지 않았습니다. launchd 기록:" >&2
    launchctl print "$DOMAIN/$LABEL" 2>/dev/null | grep -E "last exit|state =" >&2 || true
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    echo "반복 실행을 막으려고 새 LaunchAgent 를 내렸습니다. 이전 펫이 있었다면 그대로 둡니다." >&2
    echo "보안 프로그램이 실행을 막았을 수 있습니다. 보안 프로그램에서 SessionPet 을 허용한 뒤 이 스크립트를 다시 실행하세요." >&2
    exit 2
fi

if launchctl print "$DOMAIN/$OLD_LABEL" >/dev/null 2>&1 || [ -f "$OLD_PLIST" ]; then
    launchctl bootout "$DOMAIN/$OLD_LABEL" 2>/dev/null || true
    rm -f "$OLD_PLIST"
    echo "이전 LaunchAgent($OLD_LABEL)를 내리고 지웠습니다."
fi

echo "설치 완료: $DEST (pid $(pgrep -f "$BIN" | head -1))"

SETTINGS="$HOME/.claude/settings.json"
EVENTS_FILE="$HOME/Library/Application Support/SessionPet/events.ndjson"

install_hooks() {
    if "$BIN" --install-hooks; then
        echo "훅을 추가했습니다. 제거하려면: \"$BIN\" --uninstall-hooks"
    else
        echo "훅을 추가하지 못했습니다. settings.json 은 바꾸지 않았습니다. 앱은 훅 없이 동작합니다." >&2
        echo "나중에 다시 시도하려면: \"$BIN\" --install-hooks" >&2
    fi
}

case "$HOOKS_MODE" in
yes)
    install_hooks
    ;;
no)
    echo "훅 추가를 건너뛰었습니다. 나중에 추가하려면: \"$BIN\" --install-hooks"
    ;;
*)
    if [ -t 0 ] && [ -t 1 ]; then
        echo
        echo "Claude Code 이벤트 훅을 추가할까요? (선택)"
        echo "  무엇을: $SETTINGS 의 hooks 에 Notification, Stop, SessionStart, SessionEnd 항목 4개를 추가합니다."
        echo "  왜: 턴이 끝나고 답을 기다리는 세션을 유휴가 아닌 대기로 보여 주기 위해서입니다. 훅이 없으면 이 세션이 유휴로 보입니다."
        echo "  기록: 세션 ID, 작업 폴더, 시각, 알림 종류만 $EVENTS_FILE 에 씁니다. 대화 내용은 기록하지 않습니다."
        echo "  백업: $SETTINGS.bak-sessionpet-<시각> (바꾸기 전에 자동 생성)"
        echo "  제거: \"$BIN\" --uninstall-hooks"
        read -r -p "추가하시겠습니까? [y/N] " answer || answer=""
        case "$answer" in
        y | Y | yes | YES) install_hooks ;;
        *) echo "훅 추가를 건너뛰었습니다. 나중에 추가하려면: \"$BIN\" --install-hooks" ;;
        esac
    else
        echo "터미널이 아니라서 훅 추가를 묻지 않고 건너뛰었습니다. 나중에 추가하려면: \"$BIN\" --install-hooks"
    fi
    ;;
esac
