import Foundation

/// 세션을 만든 AI 에이전트 도구. Claude Code 밖의 도구는 각 도구의 훅이 `--agent <rawValue>`로 이벤트를 남긴다.
enum AgentKind: String, CaseIterable, Sendable {
    case claude
    case codex
    case gemini
    case cursor

    /// 훅을 설정 화면에서 켜고 끄는 도구.
    static let others: [AgentKind] = [.codex, .gemini, .cursor]

    var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .gemini: return "Gemini CLI"
        case .cursor: return "Cursor"
        }
    }

    /// 목록 제목 옆 도구 배지. Claude 행은 기존 출처 배지를 쓴다.
    var badge: String? {
        switch self {
        case .claude: return nil
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        case .cursor: return "Cursor"
        }
    }

    /// 행을 눌렀을 때 활성화할 앱 번들 ID. 터미널에서 도는 도구는 nil이고 tty로 찾아간다.
    var bundleId: String? {
        switch self {
        case .cursor: return "com.todesktop.230313mzl4w4u92"
        default: return nil
        }
    }

    /// 설정 화면 토글 값을 저장하는 `UserDefaults` 키.
    var enabledKey: String { "agent.\(rawValue).enabled" }

    /// 세션을 다시 여는 명령. 도구가 세션 ID로 재개하는 명령을 제공하지 않으면 nil.
    func resumeCommand(sid: String) -> String? {
        switch self {
        case .claude: return "claude -r \(sid)"
        case .codex: return "codex resume \(sid)"
        case .gemini, .cursor: return nil
        }
    }
}

/// 도구 훅 stdin JSON에서 기록할 필드만 뽑은 결과. 프롬프트, 응답, 도구 입출력, 이메일은 읽지 않는다.
struct AgentHookFields: Equatable, Sendable {
    var sid: String
    var cwd: String?
    var ntype: String?

    /// Cursor는 `conversation_id`가 대화 전체에 붙고 `session_id`는 시작·종료 훅에만 있어 `conversation_id`를 먼저 본다.
    /// 작업 폴더는 `cwd`, 없으면 `workspace_roots`의 첫 항목이다.
    /// `waiting`의 알림 종류는 Gemini `ToolPermission`과 Codex 권한 요청을 `permission_prompt`로 맞춘다.
    init?(agent: AgentKind, ev: String, payload o: [String: Any]) {
        let sidKeys = agent == .cursor ? ["conversation_id", "session_id"] : ["session_id"]
        guard let raw = sidKeys.compactMap({ o[$0] as? String }).first(where: { !$0.isEmpty }) else { return nil }
        sid = String(raw.prefix(128))
        let direct = (o["cwd"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        cwd = (direct ?? (o["workspace_roots"] as? [String])?.first).map { String($0.prefix(1024)) }
        if ev == "waiting" {
            let kind = o["notification_type"] as? String
            ntype = (kind == nil || kind == "ToolPermission") ? "permission_prompt" : String(kind!.prefix(64))
        } else {
            ntype = nil
        }
    }
}

/// 훅을 실행한 도구 프로세스 찾기.
enum AgentProcess {
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "env", "login"]

    /// 셸과 `env`를 건너뛴 첫 조상 pid. 찾지 못하면 0.
    static func ownerPid(of pid: Int32 = getpid()) -> Int32 {
        for a in LaunchJudge.ancestors(of: pid) where !a.path.isEmpty {
            if !shells.contains((a.path as NSString).lastPathComponent) { return a.pid }
        }
        return 0
    }

    /// 프로세스가 살아 있는지. 권한이 없어 신호를 못 보내는 경우도 살아 있는 것으로 본다.
    static func isAlive(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }
}

/// 다른 도구 세션 한 건의 현재 상태.
struct AgentSessionRecord: Equatable, Sendable {
    var agent: AgentKind
    var sid: String
    var cwd: String?
    var pid: Int32
    var state: SessionState
    var ntype: String?
    var since: TimeInterval
    var lastTs: TimeInterval
    var subagents: Int

    var key: String { AgentSessionTable.key(agent, sid) }
}

/// `--agent`가 붙은 이벤트로 도구 세션 상태를 갱신하는 표. 키는 `<agent>:<sid>`다.
struct AgentSessionTable: Sendable {
    static let capacity = 200
    private(set) var records: [String: AgentSessionRecord] = [:]

    static func key(_ agent: AgentKind, _ sid: String) -> String { "\(agent.rawValue):\(sid)" }

    /// `busy`와 `subagent_invoke`는 작업 중, `waiting`은 확인 필요, `stop`은 완료로 두고 `session_end`는 행을 지운다.
    /// `session_start`는 새 행만 완료 상태로 만든다. Codex는 대화 압축 뒤 턴 도중에도 `SessionStart`를 보내므로 있는 행의 상태는 그대로 둔다.
    /// 시작 이벤트를 못 본 세션은 처음 받은 이벤트로 행을 만든다.
    mutating func apply(agent: AgentKind, ev: String, sid: String, ts: TimeInterval, cwd: String?, ntype: String?, pid: Int32) {
        let k = Self.key(agent, sid)
        if ev == "session_end" {
            records[k] = nil
            return
        }
        var r = records[k] ?? AgentSessionRecord(agent: agent, sid: sid, cwd: cwd, pid: pid, state: .idle,
                                                 ntype: nil, since: ts, lastTs: ts, subagents: 0)
        if let cwd, !cwd.isEmpty { r.cwd = cwd }
        if pid > 0 { r.pid = pid }
        r.lastTs = max(r.lastTs, ts)
        let next: SessionState
        switch ev {
        case "session_start":
            next = r.state
        case "busy":
            next = .working
        case "subagent_invoke":
            next = r.state == .waiting ? .waiting : .working
            r.subagents += 1
        case "subagent_stop":
            next = r.state
            r.subagents = max(0, r.subagents - 1)
        case "waiting":
            next = .waiting
        case "stop":
            next = .idle
            r.subagents = 0
        default:
            return
        }
        if next != r.state || ev == "waiting" { r.since = ts }
        r.state = next
        r.ntype = next == .waiting ? (ntype ?? r.ntype) : nil
        records[k] = r
        if records.count > Self.capacity, let oldest = records.values.min(by: { $0.lastTs < $1.lastTs }) {
            records[oldest.key] = nil
        }
    }
}
