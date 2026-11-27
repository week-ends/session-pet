import Foundation

/// 번들 ID 이전 점검(`--check-legacy-migration`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 설정 복사는 임시 UserDefaults 도메인에서, LaunchAgent 교체 스크립트는 임시 HOME과 가짜 `launchctl`로 돌린다.
/// 실제 설정 도메인, `~/Library/LaunchAgents`, 실행 중인 앱은 건드리지 않는다.
@MainActor
enum LegacyMigrationCheck {
    private static let oldId = AppIdentity.legacyBundleId
    private static let newId = AppIdentity.bundleId

    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }

        expect("알림 이름은 새 번들 ID 접두어", PetReveal.notification == newId + ".reveal")
        expect("허용 ID는 새 ID와 옛 ID", AppIdentity.knownBundleIds == [newId, oldId])
        checkDefaults(expect)
        checkReminder(expect)

        let root = NSTemporaryDirectory() + "sessionpet-legacy-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        checkLabel(root: root + "/label", expect)
        checkAgentScript(root: root + "/agent", expect)

        print(failures == 0 ? "번들 ID 이전 점검 통과" : "번들 ID 이전 점검 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }

    private static let user = kCFPreferencesCurrentUser
    private static let host = kCFPreferencesAnyHost

    private static func tempDomain(_ tag: String) -> String {
        "io.github.week-ends.sessionpet.check-legacy-\(tag).\(UUID().uuidString)"
    }

    private static func set(_ domain: String, _ values: [String: Any]) {
        for (k, v) in values {
            CFPreferencesSetValue(k as CFString, v as CFPropertyList, domain as CFString, user, host)
        }
        CFPreferencesSynchronize(domain as CFString, user, host)
    }

    private static func value(_ domain: String, _ key: String) -> Any? {
        CFPreferencesCopyValue(key as CFString, domain as CFString, user, host)
    }

    private static func erase(_ domains: [String]) {
        for d in domains {
            let keys = (CFPreferencesCopyKeyList(d as CFString, user, host) as? [String]) ?? []
            for k in keys { CFPreferencesSetValue(k as CFString, nil, d as CFString, user, host) }
            CFPreferencesSynchronize(d as CFString, user, host)
            UserDefaults.standard.removePersistentDomain(forName: d)
        }
    }

    private static func checkDefaults(_ expect: (String, Bool) -> Void) {
        let old = tempDomain("old")
        let new = tempDomain("new")
        let kept = tempDomain("kept")
        let keptOld = tempDomain("kept-old")
        let emptyOld = tempDomain("empty-old")
        let emptyNew = tempDomain("empty-new")
        defer { erase([old, new, kept, keptOld, emptyOld, emptyNew]) }

        set(old, [PetSize.defaultsKey: 96, "skin": "cat", Telemetry.installIdKey: "install-1", Telemetry.enabledKey: true])
        let first = LegacyDefaults.importOnce(from: old, to: new)
        expect("복사: 건너뛰지 않음", !first.skipped)
        expect("복사: 키 4개", first.copied.count == 4)
        expect("복사: 크기 값", (value(new, PetSize.defaultsKey) as? Int) == 96)
        expect("복사: 스킨 값", (value(new, "skin") as? String) == "cat")
        expect("복사: 원격 측정 설치 ID 유지", (value(new, Telemetry.installIdKey) as? String) == "install-1")
        expect("복사: 완료 표시", value(new, LegacyDefaults.doneKey) != nil)
        expect("복사: 권한 안내 대기 표시", (value(new, LegacyDefaults.permissionPendingKey) as? Bool) == true)
        expect("복사: 옛 도메인은 그대로", (value(old, "skin") as? String) == "cat")
        expect("복사: 기존 사용자로 판정", DefaultsBaseline.isExisting(domain: new))

        set(old, ["skin": "dog", "petX": 10])
        let second = LegacyDefaults.importOnce(from: old, to: new)
        expect("두 번째: 건너뜀", second.skipped && second.copied.isEmpty)
        expect("두 번째: 바뀐 옛 값으로 덮지 않음", (value(new, "skin") as? String) == "cat")
        expect("두 번째: 새로 생긴 옛 키도 복사 안 함", value(new, "petX") == nil)

        set(keptOld, ["skin": "cat", PetSize.defaultsKey: 96])
        set(kept, ["skin": "fox"])
        let partial = LegacyDefaults.importOnce(from: keptOld, to: kept)
        expect("덮어쓰기 없음: 새 도메인 값 유지", (value(kept, "skin") as? String) == "fox")
        expect("덮어쓰기 없음: 없는 키만 복사", partial.copied == [PetSize.defaultsKey] && (value(kept, PetSize.defaultsKey) as? Int) == 96)

        let empty = LegacyDefaults.importOnce(from: emptyOld, to: emptyNew)
        expect("옛 설정 없음: 복사 없음", !empty.skipped && empty.copied.isEmpty && !empty.legacyHadValues)
        expect("옛 설정 없음: 권한 안내 대기 없음", value(emptyNew, LegacyDefaults.permissionPendingKey) == nil)
        expect("옛 설정 없음: 완료 표시는 남김", value(emptyNew, LegacyDefaults.doneKey) != nil)
        expect("옛 설정 없음: 새로 설치한 Mac으로 판정", OnboardingModel.isFreshInstall(domain: emptyNew) && !DefaultsBaseline.isExisting(domain: emptyNew))
    }

    private static func checkReminder(_ expect: (String, Bool) -> Void) {
        let name = tempDomain("reminder")
        defer { erase([name]) }
        if let d = UserDefaults(suiteName: name) {
            d.set(true, forKey: LegacyDefaults.permissionPendingKey)
            expect("권한 안내: 첫 확인은 띄움", PermissionReminder.takePending(d))
            expect("권한 안내: 두 번째는 안 띄움", !PermissionReminder.takePending(d))
        } else {
            expect("권한 안내: 임시 도메인 준비", false)
        }
        typealias Needs = PermissionReminder.Needs
        expect("권한 안내: 다 허용돼 있으면 없음", PermissionReminder.notice(Needs(accessibility: false, automation: false)) == nil)
        expect("권한 안내: 손쉬운 사용은 손쉬운 사용 설정",
               PermissionReminder.notice(Needs(accessibility: true, automation: false))?.action == .openAccessibilitySettings)
        expect("권한 안내: 자동화만이면 자동화 설정",
               PermissionReminder.notice(Needs(accessibility: false, automation: true))?.action == .openAutomationSettings)
        expect("권한 안내: 둘 다면 손쉬운 사용 설정",
               PermissionReminder.notice(Needs(accessibility: true, automation: true))?.action == .openAccessibilitySettings)
    }

    private static func checkLabel(root: String, _ expect: (String, Bool) -> Void) {
        let fm = FileManager.default
        let agents = root + "/Library/LaunchAgents"
        try? fm.createDirectory(atPath: agents, withIntermediateDirectories: true)
        expect("라벨: 등록 파일이 없으면 새 라벨", AppIdentity.activeLaunchAgentLabel(home: root) == newId)
        BridgeUpdateCheck.writePlist(["Label": oldId], to: "\(agents)/\(oldId).plist")
        expect("라벨: 옛 파일만 있으면 옛 라벨", AppIdentity.activeLaunchAgentLabel(home: root) == oldId)
        BridgeUpdateCheck.writePlist(["Label": newId], to: "\(agents)/\(newId).plist")
        expect("라벨: 둘 다 있으면 새 라벨", AppIdentity.activeLaunchAgentLabel(home: root) == newId)

        let suite = tempDomain("agent")
        defer { erase([suite]) }
        guard let d = UserDefaults(suiteName: suite) else {
            expect("라벨 정리 시도: 임시 도메인 준비", false)
            return
        }
        let bare = root + "/bare"
        try? fm.createDirectory(atPath: bare + "/Library/LaunchAgents", withIntermediateDirectories: true)
        expect("라벨 정리 시도: 옛 파일이 없으면 안 함", !LegacyAgent.markAttempt(home: bare, defaults: d))
        expect("라벨 정리 시도: 옛 파일이 있으면 함", LegacyAgent.markAttempt(home: root, defaults: d))
        expect("라벨 정리 시도: 한 번만", !LegacyAgent.markAttempt(home: root, defaults: d))
    }

    /// 교체 스크립트 한 번의 결과.
    private struct AgentRun {
        let home: String
        let state: String
        let status: Int32
        func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: "\(home)/\(rel)") }
        func loaded(_ label: String) -> Bool { FileManager.default.fileExists(atPath: "\(state)/loaded-\(label)") }
        func plist(_ rel: String) -> NSDictionary? { NSDictionary(contentsOfFile: "\(home)/\(rel)") }
        var log: String { (try? String(contentsOfFile: "\(home)/Library/Logs/SessionPet-update.log", encoding: .utf8)) ?? "" }
        var calls: String { (try? String(contentsOfFile: "\(state)/calls.log", encoding: .utf8)) ?? "" }
    }

    /// 임시 HOME에 등록 파일을 만들고 교체 스크립트를 돌린다. 가짜 `launchctl`은 로드된 라벨마다 pid 4242를 돌려준다.
    private static func runAgent(_ dir: String, legacy: Bool, current: Bool, loaded: [String], appPid: String, deadLabel: String?) -> AgentRun {
        let fm = FileManager.default
        let home = "\(dir)/home"
        let stub = "\(dir)/bin"
        let state = "\(dir)/state"
        for d in [home + "/Library/LaunchAgents", stub, state] {
            try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
        }
        let program = ["\(home)/Applications/SessionPet.app/Contents/MacOS/SessionPet"]
        if legacy {
            BridgeUpdateCheck.writePlist(["Label": oldId, "ProgramArguments": program, "RunAtLoad": true],
                                         to: "\(home)/Library/LaunchAgents/\(oldId).plist")
        }
        if current {
            BridgeUpdateCheck.writePlist(["Label": newId, "ProgramArguments": program, "RunAtLoad": true, "SPCheckMark": "kept"],
                                         to: "\(home)/Library/LaunchAgents/\(newId).plist")
        }
        for l in loaded { fm.createFile(atPath: "\(state)/loaded-\(l)", contents: Data()) }
        fm.createFile(atPath: "\(stub)/launchctl", contents: Data(BridgeUpdateCheck.launchctlStub.utf8), attributes: [.posixPermissions: 0o755])
        var env = ["HOME": home, "PATH": "\(stub):/usr/bin:/bin:/usr/sbin:/sbin", "STUB_STATE": state]
        if let deadLabel { env["STUB_DEAD_LABEL"] = deadLabel }
        let status = BridgeUpdateCheck.run("/bin/bash", ["-c", LegacyAgent.script, "sessionpet-agent", oldId, newId, appPid], env: env)
        return AgentRun(home: home, state: state, status: status)
    }

    private static func checkAgentScript(root: String, _ expect: (String, Bool) -> Void) {
        let oldPlist = "Library/LaunchAgents/\(oldId).plist"
        let newPlist = "Library/LaunchAgents/\(newId).plist"
        let saved = "Library/Application Support/SessionPet/backup/\(oldId).plist"

        let none = runAgent("\(root)/none", legacy: false, current: true, loaded: [newId], appPid: "4242", deadLabel: nil)
        expect("옛 파일 없음: 성공 종료", none.status == 0)
        expect("옛 파일 없음: launchctl 안 부름", none.calls.isEmpty)
        expect("옛 파일 없음: 새 파일 그대로", none.plist(newPlist)?["SPCheckMark"] as? String == "kept")

        let sw = runAgent("\(root)/switch", legacy: true, current: false, loaded: [oldId], appPid: "4242", deadLabel: nil)
        expect("옛 라벨로 실행 중: 성공 종료", sw.status == 0)
        expect("옛 라벨로 실행 중: 새 라벨 파일 생성", sw.plist(newPlist)?["Label"] as? String == newId)
        expect("옛 라벨로 실행 중: 실행 경로 유지",
               (sw.plist(newPlist)?["ProgramArguments"] as? [String])?.first == "\(sw.home)/Applications/SessionPet.app/Contents/MacOS/SessionPet")
        expect("옛 라벨로 실행 중: 옛 파일은 백업으로", !sw.exists(oldPlist) && sw.exists(saved))
        expect("옛 라벨로 실행 중: 새 라벨만 로드", sw.loaded(newId) && !sw.loaded(oldId))
        expect("옛 라벨로 실행 중: 성공 기록", sw.log.contains("성공: \(oldId) -> \(newId) running (pid 4242)"))

        let clean = runAgent("\(root)/clean", legacy: true, current: true, loaded: [oldId, newId], appPid: "999", deadLabel: nil)
        expect("새 라벨로 실행 중: 성공 종료", clean.status == 0)
        expect("새 라벨로 실행 중: 새 파일은 손대지 않음", clean.plist(newPlist)?["SPCheckMark"] as? String == "kept")
        expect("새 라벨로 실행 중: 옛 파일은 백업으로", !clean.exists(oldPlist) && clean.exists(saved))
        expect("새 라벨로 실행 중: 옛 라벨만 내림", clean.loaded(newId) && !clean.loaded(oldId))
        expect("새 라벨로 실행 중: 새 라벨은 다시 띄우지 않음", !clean.calls.contains("bootstrap") && !clean.calls.contains("kickstart"))

        let back = runAgent("\(root)/rollback", legacy: true, current: false, loaded: [oldId], appPid: "4242", deadLabel: newId)
        expect("새 라벨 실패: 실패 종료", back.status == 1)
        expect("새 라벨 실패: 옛 파일 복원", back.plist(oldPlist)?["Label"] as? String == oldId && !back.exists(saved))
        expect("새 라벨 실패: 만든 새 파일 지움", !back.exists(newPlist))
        expect("새 라벨 실패: 옛 라벨만 로드", back.loaded(oldId) && !back.loaded(newId))
        expect("새 라벨 실패: 되돌림 기록", back.log.contains("되돌림 완료: \(oldId) running (pid 4242)"))
    }
}
