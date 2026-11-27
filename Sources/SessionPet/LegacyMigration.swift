import AppKit
import ApplicationServices
import Foundation

/// 옛 번들 ID(2.4.x)의 설정을 새 번들 ID 도메인으로 한 번 복사한다.
/// 새 도메인에 이미 있는 키는 덮어쓰지 않는다. 복사를 마치면 새 도메인에 완료 표시를 남기고, 그 뒤로는 옛 도메인이 바뀌어도 다시 복사하지 않는다.
enum LegacyDefaults {
    static let doneKey = "legacyDefaultsImported"
    /// 옛 도메인에 설정이 있었으면 남기는 표시. 권한 재허용 안내를 한 번 띄우는 데 쓴다.
    static let permissionPendingKey = "legacyPermissionReminderPending"

    struct Outcome: Equatable {
        let skipped: Bool
        let copied: [String]
        let legacyHadValues: Bool
    }

    /// 앱 시작 때 AppDelegate를 만들기 전에 한 번 부른다.
    static func runAtLaunch() {
        let out = importOnce()
        guard !out.skipped, out.legacyHadValues else { return }
        petLog("옛 번들 ID 설정 이전: 키 \(out.copied.count)개 복사")
    }

    /// `old` 도메인 값 가운데 `new` 도메인에 없는 키만 복사한다. `new`에 완료 표시가 있으면 아무것도 하지 않는다.
    @discardableResult
    static func importOnce(from old: String = AppIdentity.legacyBundleId, to new: String = AppIdentity.defaultsDomain) -> Outcome {
        let user = kCFPreferencesCurrentUser
        let host = kCFPreferencesAnyHost
        let target = new as CFString
        guard CFPreferencesCopyValue(doneKey as CFString, target, user, host) == nil else {
            return Outcome(skipped: true, copied: [], legacyHadValues: false)
        }
        let keys = ((CFPreferencesCopyKeyList(old as CFString, user, host) as? [String]) ?? []).sorted()
        var copied: [String] = []
        for key in keys where key != doneKey && key != permissionPendingKey {
            guard CFPreferencesCopyValue(key as CFString, target, user, host) == nil,
                  let value = CFPreferencesCopyValue(key as CFString, old as CFString, user, host) else { continue }
            CFPreferencesSetValue(key as CFString, value, target, user, host)
            copied.append(key)
        }
        CFPreferencesSetValue(doneKey as CFString, UpdateKit.runningVersion as CFString, target, user, host)
        if !keys.isEmpty {
            CFPreferencesSetValue(permissionPendingKey as CFString, kCFBooleanTrue, target, user, host)
        }
        CFPreferencesSynchronize(target, user, host)
        return Outcome(skipped: false, copied: copied, legacyHadValues: !keys.isEmpty)
    }
}

/// 옛 라벨 LaunchAgent가 남아 있으면 새 라벨로 바꾼다. 앱 시작 때 한 번만 시도한다.
/// 교체는 앱과 떨어진 스크립트가 한다. 앱이 옛 라벨로 떠 있으면 옛 라벨을 내리면서 앱도 끝나기 때문이다.
enum LegacyAgent {
    static let triedKey = "legacyAgentSwitchTried"

    /// 옛 라벨 등록 파일이 있고 아직 시도하지 않았으면 시도 표시를 남기고 true를 돌려준다.
    static func markAttempt(home: String, defaults: UserDefaults) -> Bool {
        guard FileManager.default.fileExists(atPath: AppIdentity.launchAgentPath(AppIdentity.legacyBundleId, home: home)),
              !defaults.bool(forKey: triedKey) else { return false }
        defaults.set(true, forKey: triedKey)
        return true
    }

    static func switchIfNeeded() {
        guard markAttempt(home: NSHomeDirectory(), defaults: .standard) else { return }
        let rc = UpdateKit.spawnDetached(["/bin/bash", "-c", script, "sessionpet-agent",
                                          AppIdentity.legacyBundleId, AppIdentity.launchAgentLabel,
                                          String(ProcessInfo.processInfo.processIdentifier)])
        petLog("옛 라벨 LaunchAgent 정리 스크립트 시작 (rc \(rc))")
    }

    /// 인자는 옛 라벨, 새 라벨, 앱 pid다.
    /// 새 라벨 등록 파일이 없으면 옛 파일을 복사해 라벨만 바꾸고, 옛 파일은 백업 폴더로 옮긴다.
    /// 앱이 옛 라벨로 떠 있으면 새 라벨로 다시 띄우고, 10초 안에 running이 아니면 옛 라벨로 되돌린다.
    static let script = #"""
set -u
OLD="$1"; NEW="$2"; APP_PID="$3"
DOMAIN="gui/$(id -u)"
AGENTS="$HOME/Library/LaunchAgents"
BACKUP_DIR="$HOME/Library/Application Support/SessionPet/backup"
LOG="$HOME/Library/Logs/SessionPet-update.log"
FROM="$AGENTS/$OLD.plist"
TO="$AGENTS/$NEW.plist"
SAVED="$BACKUP_DIR/$OLD.plist"
mkdir -p "$BACKUP_DIR" "$(dirname "$LOG")"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') 라벨 이전: $*" >> "$LOG"; }
job_pid() { launchctl print "$DOMAIN/$1" 2>/dev/null | awk '/^\tstate = /{s=$3} /^\tpid = /{p=$3} END{if (s=="running" && p!="") print p}'; }
wait_gone() { for _ in 1 2 3 4 5 6 7 8 9 10; do launchctl print "$DOMAIN/$1" >/dev/null 2>&1 || break; sleep 0.5; done; }
healthy() {
    local last="" streak=0 p
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        sleep 1
        p="$(job_pid "$1")"
        if [ -n "$p" ] && [ "$p" = "$last" ]; then streak=$((streak + 1)); elif [ -n "$p" ]; then streak=1; else streak=0; fi
        last="$p"
        if [ "$streak" -ge 3 ]; then echo "$p"; return 0; fi
    done
    return 1
}

[ -f "$FROM" ] || exit 0
CREATED=""
if [ ! -f "$TO" ]; then
    if ! { cp "$FROM" "$TO.tmp" && /usr/bin/plutil -replace Label -string "$NEW" "$TO.tmp" && mv "$TO.tmp" "$TO"; }; then
        rm -f "$TO.tmp"
        log "실패: $NEW 등록 파일을 만들지 못함"
        exit 1
    fi
    CREATED=1
fi
RUNNING="$(job_pid "$OLD")"
if ! mv -f "$FROM" "$SAVED"; then
    [ -n "$CREATED" ] && rm -f "$TO"
    log "실패: $OLD 등록 파일을 백업으로 옮기지 못함"
    exit 1
fi
launchctl bootout "$DOMAIN/$OLD" >/dev/null 2>&1
if [ -z "$RUNNING" ] || [ "$RUNNING" != "$APP_PID" ]; then
    log "$OLD 정리. 등록 파일 백업 $SAVED"
    exit 0
fi
wait_gone "$OLD"
if launchctl print "$DOMAIN/$NEW" >/dev/null 2>&1; then
    launchctl kickstart "$DOMAIN/$NEW" >/dev/null 2>&1
else
    launchctl bootstrap "$DOMAIN" "$TO" >/dev/null 2>&1
fi
if P="$(healthy "$NEW")"; then
    log "성공: $OLD -> $NEW running (pid $P)"
    exit 0
fi
log "실패: $NEW 가 10초 안에 running 이 아님. $OLD 로 되돌림"
launchctl bootout "$DOMAIN/$NEW" >/dev/null 2>&1
wait_gone "$NEW"
[ -n "$CREATED" ] && rm -f "$TO"
mv -f "$SAVED" "$FROM"
launchctl bootstrap "$DOMAIN" "$FROM" >/dev/null 2>&1
if P="$(healthy "$OLD")"; then log "되돌림 완료: $OLD running (pid $P)"; else log "되돌린 $OLD 도 running 이 아님"; fi
exit 1
"""#
}

/// 번들 ID가 바뀌어 사라진 권한(손쉬운 사용, 터미널 자동화)을 첫 실행 때 한 번 알린다.
/// 옛 번들 ID 설정을 이전한 Mac에서만 띄운다.
enum PermissionReminder {
    static let delay: TimeInterval = 10

    struct Needs: Equatable, Sendable {
        let accessibility: Bool
        let automation: Bool
    }

    /// 안내 대기 표시를 지우고, 표시가 있었는지 돌려준다.
    static func takePending(_ defaults: UserDefaults = .standard) -> Bool {
        guard defaults.bool(forKey: LegacyDefaults.permissionPendingKey) else { return false }
        defaults.removeObject(forKey: LegacyDefaults.permissionPendingKey)
        return true
    }

    /// 권한 상태를 백그라운드에서 확인하고 메인 스레드에서 `done`을 부른다. 권한을 묻는 창은 띄우지 않는다.
    static func evaluate(_ done: @escaping @MainActor @Sendable (Needs) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let ax = ClaudeAppAccess.enabledSetting() && !AXIsProcessTrusted()
            let ghostty = TerminalAccess.shared.settledState(waitUpTo: 4)
            let others = TerminalNavigator.OtherTerminal.allCases.contains { t in
                TerminalNavigator.isRunning(t.bundleId)
                    && [-1743, -1744].contains(TerminalNavigator.automationStatus(bundleId: t.bundleId, prompt: false))
            }
            let needs = Needs(accessibility: ax, automation: ghostty == .denied || ghostty == .notAsked || others)
            DispatchQueue.main.async { MainActor.assumeIsolated { done(needs) } }
        }
    }

    /// 띄울 문구와 말풍선을 눌렀을 때의 동작. 다시 허용할 권한이 없으면 nil.
    static func notice(_ needs: Needs) -> (text: String, action: BubbleAction)? {
        switch (needs.accessibility, needs.automation) {
        case (true, true):
            return ("앱 ID가 바뀌어 손쉬운 사용과 자동화 허용을 다시 해 주셔야 해요. 눌러서 손쉬운 사용 설정 열기", .openAccessibilitySettings)
        case (true, false):
            return ("앱 ID가 바뀌어 손쉬운 사용 허용을 다시 해 주셔야 해요. 눌러서 설정 열기", .openAccessibilitySettings)
        case (false, true):
            return ("앱 ID가 바뀌어 터미널 자동화 허용을 다시 해 주셔야 해요. 눌러서 설정 열기", .openAutomationSettings)
        case (false, false):
            return nil
        }
    }
}
