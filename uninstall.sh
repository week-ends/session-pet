#!/usr/bin/env bash
set -euo pipefail

DOMAIN="gui/$(id -u)"
AGENTS="$HOME/Library/LaunchAgents"
APP="$HOME/Applications/SessionPet.app"
APP_BIN="$APP/Contents/MacOS/SessionPet"
SUPPORT="$HOME/Library/Application Support/SessionPet"

for label in io.github.week-ends.sessionpet com.placen.sessionpet com.iljoo.session-pet; do
    launchctl bootout "$DOMAIN/$label" 2>/dev/null || true
    rm -f "$AGENTS/$label.plist"
done

installed_version="$(defaults read "$APP/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo 0)"
if [ -x "$APP_BIN" ] && [ "$(printf '%s\n%s\n' "1.2.0" "$installed_version" | sort -V | head -1)" = "1.2.0" ]; then
    "$APP_BIN" --uninstall-hooks || echo "훅을 제거하지 못했습니다. settings.json 에서 SessionPet 항목을 직접 지워 주세요." >&2
else
    echo "훅 제거 기능이 있는 앱(1.2.0 이상)이 없어 settings.json 은 건드리지 않았습니다. 훅이 있었다면 앱이 없을 때 아무 일도 하지 않습니다." >&2
fi

rm -f "$SUPPORT/events.ndjson"
rmdir "$SUPPORT" 2>/dev/null || true
rm -rf "$APP"
for domain in io.github.week-ends.sessionpet com.placen.sessionpet; do
    defaults delete "$domain" 2>/dev/null || true
done
echo "SessionPet 을 제거했습니다(LaunchAgent, 앱, 설정, 훅 이벤트 파일)."
echo "스킨은 남겨 두었습니다. 지우려면: rm -rf \"$SUPPORT\""
