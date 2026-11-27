import AppKit
import Foundation

/// 사용량 표시를 끄면 키체인 접근이 한 번도 없는지 점검(`--check-usage-off`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 키체인 접근은 호출 횟수만 세는 가짜로 바꾸고, 설정은 임시 UserDefaults 도메인에만 쓴다. 실제 키체인과 `security`는 부르지 않는다.
@MainActor
enum UsageOffCheck {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var exists = 0
        private var reads = 0

        func addExists() { lock.lock(); exists += 1; lock.unlock() }
        func addRead() { lock.lock(); reads += 1; lock.unlock() }
        var total: Int { lock.lock(); defer { lock.unlock() }; return exists + reads }
    }

    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        _ = NSApplication.shared

        let suite = "io.github.week-ends.sessionpet.check-usage-off.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            print("실패: 임시 설정 도메인을 만들 수 없음")
            return 1
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let counter = Counter()
        UsageKeychain.install(UsageKeychain.Backend(
            isEnabled: { (UserDefaults(suiteName: suite)?.object(forKey: UsageMonitor.enabledKey) as? Bool) ?? true },
            exists: { counter.addExists(); return false },
            read: { counter.addRead(); return .missing }))
        defer { UsageKeychain.restoreLive() }

        let home = NSTemporaryDirectory() + "sessionpet-usage-off-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }

        func settle(_ seconds: TimeInterval = 0.4) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }

        defaults.set(false, forKey: UsageMonitor.enabledKey)
        let off = UsageMonitor(defaults: defaults)
        expect("저장값이 끔이면 꺼진 채 시작", !off.enabled)
        off.start()
        off.startIfNeeded()
        expect("끔이면 타이머가 없음", !off.isTimerRunning)
        off.tick()
        off.refreshIfStale()
        off.retryPermission()
        let menu = PetMenuInfo.items(counts: "확인 필요 0", usage: off.state, usageEnabled: off.enabled)
        expect("끔이면 메뉴에 사용량 줄이 없음", menu.count == 1 && !menu.contains { $0.title.hasPrefix(PetMenuInfo.usagePrefix) })
        let probe = EnvironmentProbe.scan(home: home)
        expect("끔이면 진단용 환경 확인이 로그인 항목을 확인하지 않음", probe.claudeCodeLogin == nil)
        expect("끔이면 명령줄 --usage가 키체인을 읽지 않음", UsageCli.run() == 1)
        settle()
        expect("끔이면 키체인 접근 0회", counter.total == 0)
        expect("끔이면 입구 통과 0회", UsageKeychain.callCount == 0)
        expect("끔이면 항목 확인이 nil", UsageKeychain.exists() == nil)
        expect("끔이면 읽기가 disabled", { if case .disabled = UsageKeychain.read() { return true } else { return false } }())
        expect("끔 상태 직접 호출도 0회", counter.total == 0 && UsageKeychain.callCount == 0)

        off.enabled = true
        expect("켜면 바로 타이머가 돎", off.isTimerRunning)
        var waited = 0.0
        while counter.total == 0 && waited < 3 {
            settle(0.1)
            waited += 0.1
        }
        expect("켬이면 키체인 접근 1회 이상", counter.total >= 1)
        expect("켬이면 입구 통과 1회 이상", UsageKeychain.callCount >= 1)
        expect("켠 뒤 진단용 환경 확인이 로그인 항목을 확인함", EnvironmentProbe.scan(home: home).claudeCodeLogin != nil)

        off.enabled = false
        expect("끄면 바로 타이머가 멈춤", !off.isTimerRunning)
        let before = counter.total
        let beforeGate = UsageKeychain.callCount
        off.tick()
        off.refreshIfStale()
        off.retryPermission()
        _ = EnvironmentProbe.scan(home: home)
        settle()
        expect("다시 끄면 더 늘지 않음", counter.total == before && UsageKeychain.callCount == beforeGate)

        print(failures == 0 ? "통과: 사용량 표시 끔이면 키체인 접근 0회, 켬이면 1회 이상" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
