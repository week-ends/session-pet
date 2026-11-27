import AppKit
import Foundation

/// 사용량 저장값 점검(`--check-usage-cache`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 키체인과 사용량 서버 응답은 모두 가짜로 바꾸고, 설정은 임시 UserDefaults 도메인에만 쓴다. 실제 키체인과 사용량 서버는 부르지 않는다.
@MainActor
enum UsageCacheCheck {
    nonisolated private static let fakeToken = "FAKE-TOKEN-DO-NOT-STORE-0123456789"

    private final class FakeServer: @unchecked Sendable {
        private let lock = NSLock()
        private var queue: [UsageClient.FetchResult] = []
        private var count = 0

        func enqueue(_ result: UsageClient.FetchResult) { lock.lock(); queue.append(result); lock.unlock() }
        func clearQueue() { lock.lock(); queue.removeAll(); lock.unlock() }
        var calls: Int { lock.lock(); defer { lock.unlock() }; return count }

        func respond(token: String) -> UsageClient.FetchResult {
            lock.lock()
            defer { lock.unlock() }
            count += 1
            return queue.isEmpty ? .failed : queue.removeFirst()
        }
    }

    private final class Clock: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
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

        let suite = "io.github.week-ends.sessionpet.check-usage-cache.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            print("실패: 임시 설정 도메인을 만들 수 없음")
            return 1
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: UsageMonitor.guidedKey)
        defaults.set(true, forKey: UsageMonitor.enabledKey)

        UsageKeychain.install(UsageKeychain.Backend(
            isEnabled: { (UserDefaults(suiteName: suite)?.object(forKey: UsageMonitor.enabledKey) as? Bool) ?? false },
            exists: { true },
            read: { .found(UsageKeychain.Token(accessToken: fakeToken, expiresAt: nil)) }))
        defer { UsageKeychain.restoreLive() }

        func settle(_ seconds: TimeInterval = 0.3) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        func waitUntil(_ limit: TimeInterval = 3, _ condition: () -> Bool) {
            var waited = 0.0
            while !condition() && waited < limit {
                settle(0.05)
                waited += 0.05
            }
        }
        func snapshotOf(_ monitor: UsageMonitor) -> UsageSnapshot? {
            if case .ready(let s) = monitor.state { return s }
            return nil
        }

        let server = FakeServer()
        /// 저장값은 1970년 기준 초(Double)로 오가며 소수부 하위 비트가 깎인다. 기준 시각이 정확히 60초 차이일 때 59.99999초로 읽혀 "방금 전"이 되지 않도록 정수 초로 맞춘다.
        let base = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let clock = Clock(base)
        func makeMonitor() -> UsageMonitor {
            UsageMonitor(defaults: defaults, clock: { clock.now }, fetcher: { server.respond(token: $0) })
        }

        let fiveReset = base.addingTimeInterval(3 * 3600)
        let weekReset = base.addingTimeInterval(3 * 86400)
        let fresh = UsageSnapshot(
            fiveHour: UsageWindow(percent: 42, resetsAt: fiveReset),
            sevenDay: UsageWindow(percent: 54, resetsAt: weekReset),
            models: [ModelUsage(label: "Fable", window: UsageWindow(percent: 0, resetsAt: weekReset))])

        let first = makeMonitor()
        expect("저장값이 없으면 시작 상태가 숨김", first.state == .hidden)
        server.enqueue(.ok(fresh))
        first.start()
        waitUntil { server.calls >= 1 && snapshotOf(first) != nil }
        expect("첫 실행은 바로 조회", server.calls == 1)
        expect("성공 값이 표시됨", snapshotOf(first)?.fiveHour.percent == 42 && snapshotOf(first)?.asOf == nil)
        first.stop()

        let stored = defaults.dictionaryRepresentation().filter { UsageCache.allKeys.contains($0.key) }
        expect("저장 키가 조회 성공 값, 조회 시각, 대기 시각 범위 안", Set(stored.keys).isSubset(of: Set(UsageCache.allKeys)) && stored[UsageCache.snapshotKey] != nil && stored[UsageCache.attemptKey] != nil)
        let saved = defaults.data(forKey: UsageCache.snapshotKey).map { String(decoding: $0, as: UTF8.self) } ?? ""
        expect("저장 항목에 토큰 값이 없음", !saved.isEmpty && !saved.contains(fakeToken) && !saved.contains("FAKE-TOKEN"))
        let allStored = defaults.dictionaryRepresentation().map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        expect("설정 도메인 전체에 토큰 값이 없음", !allStored.contains("FAKE-TOKEN"))
        expect("저장 내용에 토큰 관련 키가 없음", !saved.lowercased().contains("token") && !saved.lowercased().contains("secret") && !saved.lowercased().contains("email"))
        expect("저장 내용에 표시용 값만 있음", saved.contains("\"percent\":42") && saved.contains("\"label\":\"Fable\"") && saved.contains("fetchedAt"))

        clock.now = base.addingTimeInterval(60)
        let second = makeMonitor()
        expect("재시작 직후 저장값을 바로 표시", snapshotOf(second)?.fiveHour.percent == 42 && snapshotOf(second)?.sevenDay.percent == 54)
        expect("저장값에 조회 시각이 달림", snapshotOf(second)?.asOf != nil)
        expect("안내 문구가 \"1분 전 기준\"", snapshotOf(second)?.notice(now: clock.now) == "1분 전 기준")
        expect("메뉴 문구에 기준 시각이 붙음", PetMenuInfo.usageTitle(second.state, enabled: true)?.hasPrefix("사용량 5시간 42% · 주간 54% · Fable 0% (") == true)
        server.enqueue(.ok(fresh))
        second.start()
        second.tick()
        second.refreshIfStale()
        settle(0.5)
        expect("재시작 후 5분 안에는 다시 조회하지 않음", server.calls == 1)
        expect("조회하지 않는 동안 저장값 유지", snapshotOf(second)?.fiveHour.percent == 42)
        server.clearQueue()
        second.stop()
        expect("끄면 숨김", second.state == .hidden)

        clock.now = base.addingTimeInterval(6 * 60)
        let third = makeMonitor()
        server.enqueue(.throttled(429, nil))
        third.start()
        waitUntil { server.calls >= 2 }
        settle()
        expect("최소 간격이 지나면 조회", server.calls == 2)
        let limited = snapshotOf(third)
        expect("429 동안 저장값 유지", limited?.fiveHour.percent == 42 && limited?.throttled == true)
        expect("429 안내에 제한 문구와 기준 시각", limited?.notice(now: clock.now)?.contains("사용량 잠시 조회 제한, 마지막 값 표시 중") == true && limited?.notice(now: clock.now)?.contains("전 기준") == true)
        expect("목록 줄 끝 안내", limited?.listNotice(now: clock.now)?.hasPrefix("조회 제한 · ") == true)
        expect("메뉴 줄에도 제한 안내", PetMenuInfo.usageTitle(third.state, enabled: true)?.contains("사용량 잠시 조회 제한, 마지막 값 표시 중") == true)
        let waitUntilDate = defaults.object(forKey: UsageCache.nextAllowedKey) as? Double
        expect("Retry-After가 없으면 600초 대기를 저장", waitUntilDate.map { abs($0 - clock.now.addingTimeInterval(600).timeIntervalSince1970) < 1 } == true)
        third.stop()

        clock.now = base.addingTimeInterval(6 * 60 + 300)
        let fourth = makeMonitor()
        fourth.start()
        fourth.tick()
        settle(0.5)
        expect("대기 600초 안에는 재시작해도 조회하지 않음", server.calls == 2)
        expect("대기 중 저장값 표시", snapshotOf(fourth)?.fiveHour.percent == 42)
        fourth.stop()

        clock.now = base.addingTimeInterval(6 * 60 + 601)
        let fifth = makeMonitor()
        server.enqueue(.throttled(429, 1200))
        fifth.start()
        waitUntil { server.calls >= 3 }
        settle()
        expect("대기가 끝나면 조회", server.calls == 3)
        let retryStored = defaults.object(forKey: UsageCache.nextAllowedKey) as? Double
        expect("Retry-After 값을 그대로 대기에 씀", retryStored.map { abs($0 - clock.now.addingTimeInterval(1200).timeIntervalSince1970) < 1 } == true)
        fifth.stop()

        clock.now = base.addingTimeInterval(6 * 60 + 601 + 1201 + 10)
        let sixth = makeMonitor()
        server.enqueue(.failed)
        sixth.start()
        waitUntil { server.calls >= 4 }
        settle()
        expect("네트워크 오류 동안에도 저장값 유지", server.calls == 4 && snapshotOf(sixth)?.fiveHour.percent == 42 && snapshotOf(sixth)?.throttled == true)
        sixth.stop()

        let afterFive = base.addingTimeInterval(4 * 3600)
        clock.now = afterFive
        let seventh = makeMonitor()
        let pending = snapshotOf(seventh)
        expect("5시간 초기화가 지난 저장값은 갱신 대기", pending?.entries(now: afterFive).first?.pending == true)
        expect("지난 항목은 퍼센트를 보이지 않음", pending?.lineText(now: afterFive) == "5시간 갱신 대기 · 주간 54% · Fable 0%")
        expect("지난 항목은 알림 판정에서 제외", pending?.currentFiveHourPercent(now: afterFive) == nil)
        expect("머리 줄 항목에 갱신 대기 문구", pending?.headerItems(now: afterFive).first?.suffix == "갱신 대기" && pending?.headerItems(now: afterFive).first?.value == nil)
        expect("남은 항목은 퍼센트 유지", pending?.headerItems(now: afterFive).dropFirst().first?.value == 54)
        expect("방금 조회한 값은 초기화 시각이 지나도 그대로", fresh.entries(now: afterFive).allSatisfy { !$0.pending })

        let weekLater = base.addingTimeInterval(4 * 86400)
        expect("모든 항목이 지나면 전부 갱신 대기", pending?.entries(now: weekLater).allSatisfy { $0.pending } == true)

        clock.now = base.addingTimeInterval(8 * 86400)
        expect("7일보다 오래된 저장값은 쓰지 않음", makeMonitor().state == .hidden)

        defaults.removeObject(forKey: UsageCache.snapshotKey)
        defaults.removeObject(forKey: UsageCache.attemptKey)
        defaults.removeObject(forKey: UsageCache.nextAllowedKey)
        clock.now = base.addingTimeInterval(9 * 86400)
        let bare = makeMonitor()
        server.enqueue(.throttled(429, nil))
        let before = server.calls
        bare.start()
        waitUntil { server.calls > before }
        settle()
        expect("저장값이 없고 429면 안내 문구만", bare.state == .limited)
        expect("안내 문구만 있을 때 메뉴 줄", PetMenuInfo.usageTitle(bare.state, enabled: true) == UsageState.limitedMessage)
        expect("안내 문구만 있을 때 표시 한 줄", bare.state.line == UsageState.limitedMessage)
        expect("사용량 표시 끔이면 안내 없음", PetMenuInfo.usageTitle(bare.state, enabled: false) == nil)
        bare.stop()

        let offSuite = "io.github.week-ends.sessionpet.check-usage-cache-off.\(UUID().uuidString)"
        if let off = UserDefaults(suiteName: offSuite) {
            defer { off.removePersistentDomain(forName: offSuite) }
            expect("저장값이 없으면 사용량 표시 끔", !UsageMonitor(defaults: off, clock: { clock.now }, fetcher: { server.respond(token: $0) }).enabled)
            UsageCache.save(fresh, fetchedAt: base, to: off)
            off.set(false, forKey: UsageMonitor.enabledKey)
            clock.now = base.addingTimeInterval(60)
            let monitor = UsageMonitor(defaults: off, clock: { clock.now }, fetcher: { server.respond(token: $0) })
            expect("표시 끔이면 저장값도 숨김", monitor.state == .hidden)
        }

        expect("가짜 키체인만 사용", UsageKeychain.callCount >= 1)

        print(failures == 0 ? "통과: 사용량 저장값 표시, 재시작 직후 재조회 없음, 429 동안 저장값 유지, 초기화 지난 항목 처리, 저장 항목에 토큰 없음" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
