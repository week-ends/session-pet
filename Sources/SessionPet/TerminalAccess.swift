import Foundation

/// 시험용 지연과 결과 주입. `SESSIONPET_TEST_HOOKS=1`일 때만 환경변수를 읽는다.
enum TestHooks {
    /// `key` 환경변수에 적힌 초만큼 멈춘다. 값이 없거나 시험 모드가 아니면 바로 돌아온다.
    static func pause(_ key: String) {
        guard UpdateKit.testHooksEnabled,
              let seconds = ProcessInfo.processInfo.environment[key].flatMap(Double.init), seconds > 0 else { return }
        Thread.sleep(forTimeInterval: seconds)
    }

    /// `key` 환경변수에 적힌 정수. 시험 모드가 아니면 nil.
    static func int(_ key: String) -> Int? {
        guard UpdateKit.testHooksEnabled else { return nil }
        return ProcessInfo.processInfo.environment[key].flatMap { Int($0) }
    }

    /// `key` 환경변수의 문자열. 시험 모드가 아니면 nil.
    static func string(_ key: String) -> String? {
        guard UpdateKit.testHooksEnabled else { return nil }
        return ProcessInfo.processInfo.environment[key]
    }
}

/// Ghostty 제어 권한과 터미널 창 제목 목록을 세션 스캔과 따로 확인해 보관한다.
///
/// 권한 확인(`AEDeterminePermissionToAutomateTarget`)과 창 목록 조회(AppleScript)는 응답이 오지 않으면 끝나지 않을 수 있다.
/// 둘을 각자의 큐에서 한 번에 한 건만 돌리고, 스캔은 보관된 값만 읽는다.
/// 확인이 끝나지 않거나 거부되면 스캔은 터미널 창 연결 표시만 빼고 계속한다.
/// 백그라운드 확인은 사용자에게 묻지 않는다(`askUserIfNeeded` false). 묻는 것은 세션을 눌러 터미널로 이동할 때만 한다.
final class TerminalAccess: @unchecked Sendable {
    /// 권한 확인 결과.
    enum State: Equatable, Sendable {
        case unchecked
        case checking
        case stalled(since: Date)
        case allowed
        case denied
        case notAsked
        case notRunning
        case failed(Int)
    }

    static let shared = TerminalAccess()
    /// 창 목록을 다시 읽는 간격(초).
    static let refreshInterval: TimeInterval = 8
    /// 허용되지 않은 상태에서 권한을 다시 확인하는 간격(초).
    static let recheckInterval: TimeInterval = 60
    /// 권한 확인을 기다리는 시간(초). 넘으면 확인 응답 없음으로 표시한다.
    static let checkTimeout: TimeInterval = 3
    /// 백그라운드 창 목록 조회에서 Apple Event 하나를 기다리는 시간(초).
    static let listEventTimeout = 3
    /// 펫 메뉴와 진단에 보이는 안내 문구.
    static let settingsHint = "터미널 창으로 이동하려면 시스템 설정 > 개인정보 보호 > 자동화에서 허용이 필요해요"
    /// 자동화 권한 설정 화면 주소.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")

    private let lock = NSLock()
    private let checkQueue = DispatchQueue(label: "io.github.week-ends.sessionpet.terminal-permission", qos: .utility)
    private let listQueue = DispatchQueue(label: "io.github.week-ends.sessionpet.terminal-list", qos: .utility)
    private var titleSet: Set<String>?
    private var current: State = .unchecked
    private var checking = false
    private var checkStarted = Date.distantPast
    private var listing = false
    private var lastRefresh = Date.distantPast
    private var lastListError: Int?

    var state: State {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    /// 펫 메뉴와 진단에 설정 안내를 보일지. 거부됐거나 확인이 제한 시간을 넘긴 경우다.
    var needsUserAction: Bool {
        switch state {
        case .denied, .stalled: return true
        default: return false
        }
    }

    /// 보관된 터미널 제목 목록. 다시 읽을 때가 됐으면 백그라운드 갱신만 걸고 기다리지 않는다. 목록을 모르면 nil.
    func titles(now: Date = Date()) -> Set<String>? {
        lock.lock()
        let due = now.timeIntervalSince(lastRefresh) >= Self.refreshInterval
        if due { lastRefresh = now }
        let out = titleSet
        lock.unlock()
        if due { refresh(now: now) }
        return out
    }

    /// 확인 전이면 확인을 걸고 `seconds`초까지 결과를 기다린다. 진단에서 쓴다. 메인 스레드에서 부르지 않는다.
    func settledState(waitUpTo seconds: TimeInterval) -> State {
        if state == .unchecked { _ = titles() }
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            switch state {
            case .unchecked, .checking: Thread.sleep(forTimeInterval: 0.1)
            default: return state
            }
        }
        return state
    }

    /// 터미널 이동에서 확인한 권한 결과를 반영한다. 허용이면 창 목록을 바로 다시 읽는다.
    func note(status: Int) {
        let next = Self.state(for: status)
        lock.lock()
        let changed = current != next
        current = next
        if next != .allowed { titleSet = nil }
        let startList = next == .allowed && !listing
        if startList { listing = true }
        lock.unlock()
        if changed { petLog("Ghostty 제어 권한 상태 \(status) (\(Self.label(next)), 터미널 이동에서 확인)") }
        if startList { listQueue.async { self.list() } }
    }

    static func state(for status: Int) -> State {
        switch status {
        case 0: return .allowed
        case -1743: return .denied
        case -1744: return .notAsked
        case -600: return .notRunning
        default: return .failed(status)
        }
    }

    /// 진단에 쓰는 상태 설명.
    static func label(_ state: State, now: Date = Date()) -> String {
        switch state {
        case .unchecked: return "확인 전"
        case .checking: return "확인 중"
        case .stalled(let since): return "확인 응답 없음(\(Int(now.timeIntervalSince(since)))초째)"
        case .allowed: return "허용됨"
        case .denied: return "거부됨"
        case .notAsked: return "아직 묻지 않음(세션을 눌러 터미널로 이동할 때 물어요)"
        case .notRunning: return "Ghostty 꺼짐"
        case .failed(let code): return "확인 실패(\(code))"
        }
    }

    private func refresh(now: Date) {
        lock.lock()
        let allowed = current == .allowed
        let startList = allowed && !listing
        if startList { listing = true }
        var startCheck = false
        if !allowed && !checking {
            let wait: TimeInterval
            switch current {
            case .unchecked, .notRunning: wait = 0
            default: wait = Self.recheckInterval
            }
            startCheck = now.timeIntervalSince(checkStarted) >= wait
        }
        if startCheck {
            checking = true
            checkStarted = now
            if current == .unchecked { current = .checking }
        }
        lock.unlock()
        if startList { listQueue.async { self.list() } }
        if startCheck { check(started: now) }
    }

    private func check(started: Date) {
        let watchdog = DispatchWorkItem { [self] in
            lock.lock()
            let late = checking && checkStarted == started
            if late {
                current = .stalled(since: started)
                titleSet = nil
            }
            lock.unlock()
            if late { petLog("Ghostty 제어 권한 확인이 \(Int(Self.checkTimeout))초 안에 끝나지 않음. 터미널 창 연결 표시 없이 계속") }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.checkTimeout, execute: watchdog)
        checkQueue.async { [self] in
            let status: Int? = TerminalNavigator.ghosttyRunning() ? TerminalNavigator.automationStatus(prompt: false) : nil
            watchdog.cancel()
            finishCheck(status, started: started)
        }
    }

    private func finishCheck(_ status: Int?, started: Date) {
        let next = status.map(Self.state(for:)) ?? .notRunning
        lock.lock()
        let previous = current
        checking = false
        current = next
        if next != .allowed { titleSet = nil }
        let startList = next == .allowed && !listing
        if startList { listing = true }
        lock.unlock()
        if case .stalled = previous {
            petLog("Ghostty 제어 권한 확인이 \(Int(Date().timeIntervalSince(started)))초 만에 끝남: \(Self.label(next))")
        } else if previous != next {
            petLog("Ghostty 제어 권한 상태 \(status.map(String.init) ?? "-") (\(Self.label(next)))")
        }
        if startList { listQueue.async { self.list() } }
    }

    private func list() {
        let result = TerminalNavigator.ghosttyRunning() ? TerminalNavigator.listTerminals(eventTimeout: Self.listEventTimeout) : nil
        var message: String?
        lock.lock()
        listing = false
        switch result {
        case nil:
            current = .notRunning
            titleSet = nil
        case .success(let list)?:
            titleSet = Set(list.map { TerminalNavigator.normalize(TerminalNavigator.terminalTitle($0.name)) })
            if lastListError != nil { message = "터미널 목록 조회 복구" }
            lastListError = nil
        case .failure(let e)?:
            titleSet = nil
            if e.isDenied { current = .denied }
            if lastListError != e.number { message = "터미널 목록 조회 실패(\(e.number)): \(e.message)" }
            lastListError = e.number
        }
        lock.unlock()
        if let message { petLog(message) }
    }
}
