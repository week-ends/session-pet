import Foundation

/// 펫과 목록이 공유하는 세션 상태. 선언 순서가 목록 정렬 순서다.
enum SessionState: Int, Comparable, Sendable {
    case waiting
    case working
    case idle

    static func < (lhs: SessionState, rhs: SessionState) -> Bool { lhs.rawValue < rhs.rawValue }

    var groupTitle: String {
        switch self {
        case .waiting: return "확인 필요"
        case .working: return "작업 중"
        case .idle: return "완료"
        }
    }
}

/// 입력 대기의 세부 종류.
enum WaitingKind: Sendable {
    case permission
    case answer
    case input

    var chip: String {
        switch self {
        case .permission: return "권한 요청"
        case .answer: return "답 기다림"
        case .input: return "입력 필요"
        }
    }

    var bubblePhrase: String {
        switch self {
        case .permission: return "권한이 필요해요"
        case .answer: return "답 기다려요"
        case .input: return "입력이 필요해요"
        }
    }
}

/// 세션 상황 요약 3줄.
struct SessionSummary: Codable, Equatable, Sendable {
    var situation: String
    var blocker: String
    var next: String

    var hasBlocker: Bool {
        let b = blocker.trimmingCharacters(in: .whitespaces)
        return !b.isEmpty && b != "없음"
    }
}

/// 요약 생성 진행 상태.
enum SummaryStatus: Sendable {
    case none
    case pending
    case ready
    case failed
}

/// 세션에 붙어 있는 터미널을 찾았는지에 대한 상태.
enum TerminalLink: Sendable {
    case unknown
    case attached
    case detached
}

/// 세션이 어느 앱에서 왔는지. 터미널 CLI, Claude Desktop의 Code 탭, Cowork, Chat이다.
enum SessionOrigin: String, Sendable {
    case cli
    case desktop
    case cowork
    case chat

    /// 목록 행에 붙이는 출처 배지 문구. 터미널 세션은 nil이다.
    var badge: String? {
        switch self {
        case .cli: return nil
        case .desktop, .cowork: return "Claude 앱"
        case .chat: return "Chat"
        }
    }
}

/// 화면에 그리는 세션 한 줄의 값.
struct SessionInfo: Identifiable, Equatable, Sendable {
    let id: String
    var pid: Int32
    var relatedPids: [Int32]
    var isBackground: Bool
    var cwd: String
    var title: String
    var titleCandidates: [String]
    var activity: String
    var state: SessionState
    var waitingKind: WaitingKind?
    var since: Date
    var warning: String?
    var terminal: TerminalLink = .unknown
    var subagents: Int = 0
    var summary: SessionSummary?
    var summaryStatus: SummaryStatus = .none
    var origin: SessionOrigin = .cli
    /// Claude Desktop이 붙인 세션 ID(`local_` 접두어). Desktop 세션일 때만 값이 있다.
    var desktopSessionId: String?
    var model: String?
    /// 세션 프로세스를 띄운 쪽의 판정. 프로세스 없이 Desktop 메타데이터로만 만든 행은 nil이다.
    var launch: LaunchJudgment?
    /// Claude 앱 화면(손쉬운 사용 API)에서 읽은 Chat·Cowork 대화의 링크. 그 밖의 행은 nil이다.
    var appLink: ClaudeAppLink?
    /// 세션을 만든 도구. 다른 도구 행의 `id`는 `<agent>:<sid>`이고 도구가 붙인 세션 ID는 `agentSid`에 둔다.
    var agent: AgentKind = .claude
    var agentSid: String?

    /// 제목 옆 출처 배지. 다른 도구 행은 도구 이름, 화면에서 읽은 대화는 "Chat" 또는 "Cowork"다.
    var badge: String? {
        if agent != .claude { return agent.badge }
        guard let appLink else { return origin.badge }
        return appLink.kind == .chat ? "Chat" : "Cowork"
    }

    /// 행을 누르면 Claude Desktop으로 가는지. 프로세스 판정이 있으면 그것을 따르고, 없으면 메타데이터 출처를 따른다.
    var opensInDesktop: Bool { (launch?.origin ?? origin) != .cli }

    /// 터미널로 가는 행이지만 Desktop 메타데이터와 합쳐져 Desktop에서도 열 수 있는지.
    var alsoOpensInDesktop: Bool { !opensInDesktop && origin != .cli }

    /// 우클릭 메뉴 "Claude Desktop에서 열기"용 복사본. 판정만 Desktop으로 바꾼다.
    var openingInDesktop: SessionInfo {
        var copy = self
        copy.launch = LaunchJudgment(origin: origin == .cli ? .desktop : origin, reason: "menu")
        return copy
    }

    /// `--dump` 출처 열. 프로세스 판정 근거를 붙이고, Desktop 메타데이터와 합쳐진 행은 `+meta`를 붙인다.
    var originLabel: String {
        if appLink != nil { return "\(origin.rawValue)(ax)" }
        guard let launch else { return "\(origin.rawValue)(meta)" }
        return desktopSessionId == nil ? launch.label : launch.label + "+meta"
    }

    /// 클립보드로 복사하는 재개 명령. 도구가 재개 명령을 제공하지 않으면 작업 폴더로 가는 `cd` 명령이다.
    var resumeCommand: String {
        if agent == .claude { return "claude -r \(id)" }
        return agent.resumeCommand(sid: agentSid ?? id) ?? "cd \(cwd)"
    }
}

/// 바탕화면 펫 크기. 40~640 사이 정수(pt)이고 `UserDefaults`의 `petSize` 키에 정수로 저장한다.
enum PetSize {
    static let minimum = 40
    static let maximum = 640
    static let fallback = 80
    /// 기본 캐릭터 좌표와 배지 크기의 기준 한 변.
    static let reference: CGFloat = 80
    /// Option 스크롤과 스킨 관리 슬라이더가 한 번에 바꾸는 크기.
    static let step = 8
    /// 이 크기를 넘으면 Option 스크롤이 한 눈금에 `largeStep`씩 움직인다.
    static let largeThreshold = 200
    static let largeStep = 32
    static let defaultsKey = "petSize"
    /// 실행 중인 펫에 저장된 크기를 다시 읽게 하는 알림 이름.
    static let changedNotification = AppIdentity.notificationName("sizeChanged")

    /// 우클릭 메뉴의 단계.
    static let menuSteps: [(side: Int, title: String)] = [
        (48, "아주 작게"),
        (64, "작게"),
        (80, "보통"),
        (104, "조금 크게"),
        (128, "크게"),
        (160, "아주 크게"),
        (200, "특대"),
        (320, "4배"),
        (640, "8배")
    ]

    static func clamped(_ value: Int) -> Int {
        min(max(value, minimum), maximum)
    }

    /// 저장값을 크기로 바꾼다. 예전 문자열(small, medium, large)과 정수를 모두 읽고, 범위 밖은 범위 안으로 자른다.
    static func parse(_ raw: Any?) -> Int {
        if let text = raw as? String {
            switch text.trimmingCharacters(in: .whitespaces).lowercased() {
            case "small": return 64
            case "medium": return 80
            case "large": return 104
            case let other: return Int(other).map(clamped) ?? fallback
            }
        }
        if let number = raw as? NSNumber {
            let value = number.doubleValue
            guard value.isFinite else { return fallback }
            return clamped(Int(max(-1000, min(1000, value)).rounded()))
        }
        return fallback
    }

    static func load(from defaults: UserDefaults = .standard) -> Int {
        parse(defaults.object(forKey: defaultsKey))
    }

    static func save(_ side: Int, to defaults: UserDefaults = .standard) {
        defaults.set(clamped(side), forKey: defaultsKey)
    }

    /// 번들 식별자로 지정한 설정 영역에 저장하고 다시 읽어 확인한다. 실행 파일 위치와 상관없이 앱의 설정에 쓴다.
    static func saveVerified(_ side: Int, domain: String = AppIdentity.defaultsDomain) -> Bool {
        let value = clamped(side)
        for _ in 0..<5 {
            CFPreferencesSetAppValue(defaultsKey as CFString, value as CFNumber, domain as CFString)
            CFPreferencesAppSynchronize(domain as CFString)
            if (CFPreferencesCopyAppValue(defaultsKey as CFString, domain as CFString) as? NSNumber)?.intValue == value { return true }
            usleep(100_000)
        }
        return false
    }

    /// 메뉴 단계 이름. 단계 사이 값이면 nil.
    static func title(for side: Int) -> String? {
        menuSteps.first { $0.side == side }?.title
    }

    /// 스크롤 눈금 수만큼 크기를 바꾼다. 범위 끝에서 멈춘다.
    static func scrolled(from side: Int, notches: Int) -> Int {
        var value = clamped(side)
        var left = notches
        while left != 0 {
            if left > 0 {
                value = clamped(value + (value >= largeThreshold ? largeStep : step))
                left -= 1
            } else {
                value = clamped(value - (value > largeThreshold ? min(largeStep, value - largeThreshold) : step))
                left += 1
            }
        }
        return value
    }

    /// 브로드캐스트로 실행 중인 펫에 크기 변경을 알린다.
    static func broadcastChange() {
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name(changedNotification), object: nil, userInfo: nil, deliverImmediately: true)
    }
}

/// 경과 시간 문구를 만든다.
enum Elapsed {
    static func long(from date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 10 { return "방금" }
        if s < 60 { return "\(s)초 전" }
        if s < 3600 { return "\(s / 60)분 전" }
        if s < 86400 { return "\(s / 3600)시간 전" }
        return "\(s / 86400)일 전"
    }

    static func short(from date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "방금" }
        if s < 3600 { return "\(s / 60)분" }
        if s < 86400 { return "\(s / 3600)시간" }
        return "\(s / 86400)일"
    }
}

/// 로그 한 줄 진입점.
func petLog(_ message: String) {
    NSLog("[SessionPet] %@", message)
}
