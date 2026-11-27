import Foundation

/// 다른 도구 세션 표를 목록 행으로 바꾼다. 설정에서 켠 도구만 내보낸다.
/// 생존 판정은 훅을 실행한 도구 프로세스(pid)가 살아 있는지로 하고, pid가 없으면 마지막 이벤트 뒤 12시간까지 남긴다.
enum AgentSessionSource {
    static let staleAfter: TimeInterval = 12 * 3600

    /// 설정 화면에서 켠 도구.
    static func enabledAgents(defaults: UserDefaults = .standard) -> Set<AgentKind> {
        Set(AgentKind.others.filter { defaults.bool(forKey: $0.enabledKey) })
    }

    static func isAlive(_ r: AgentSessionRecord, now: TimeInterval, alive: (Int32) -> Bool = AgentProcess.isAlive) -> Bool {
        r.pid > 0 ? alive(r.pid) : now - r.lastTs < staleAfter
    }

    static func rows(from table: AgentSessionTable, enabled: Set<AgentKind>, now: Date,
                     alive: (Int32) -> Bool = AgentProcess.isAlive) -> [SessionInfo] {
        let t = now.timeIntervalSince1970
        return table.records.values
            .filter { enabled.contains($0.agent) && isAlive($0, now: t, alive: alive) }
            .map(info)
    }

    static func info(_ r: AgentSessionRecord) -> SessionInfo {
        let cwd = r.cwd ?? ""
        let folder = (cwd as NSString).lastPathComponent
        let waiting: WaitingKind? = r.state == .waiting ? (r.ntype == "permission_prompt" ? .permission : .input) : nil
        var info = SessionInfo(
            id: r.key, pid: r.pid, relatedPids: [], isBackground: false, cwd: cwd,
            title: folder.isEmpty ? r.agent.displayName : folder, titleCandidates: [],
            activity: activity(r), state: r.state, waitingKind: waiting,
            since: Date(timeIntervalSince1970: r.since), warning: nil)
        info.subagents = r.subagents
        info.agent = r.agent
        info.agentSid = r.sid
        return info
    }

    private static func activity(_ r: AgentSessionRecord) -> String {
        switch r.state {
        case .waiting: return r.ntype == "permission_prompt" ? "\(r.agent.displayName) 권한 확인을 기다려요" : "\(r.agent.displayName) 입력을 기다려요"
        case .working: return r.subagents > 0 ? "\(r.agent.displayName) 작업 중, 서브에이전트 \(r.subagents)개" : "\(r.agent.displayName) 작업 중"
        case .idle: return "\(r.agent.displayName) 응답 완료"
        }
    }
}
