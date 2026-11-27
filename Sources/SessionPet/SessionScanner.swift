import Foundation
import Darwin

private struct RawSession: Decodable {
    var pid: Int32
    var sessionId: String
    var cwd: String
    var name: String?
    var nameSource: String?
    var kind: String?
    var status: String?
    var statusUpdatedAt: Double?
    var startedAt: Double?
    var parkedJobId: String?
    var jobId: String?
    var entrypoint: String?
}

private struct Evaluated {
    var raw: RawSession
    var transcript: TranscriptResult
    var state: SessionState
    var waitingKind: WaitingKind?
    var since: Date
    var subagents = 0
    var turnEnded = false
}

/// 세션 파일, 프로세스, 훅 이벤트, 대화 기록을 합쳐 화면용 목록을 만든다.
///
/// 상태 판정 순서는 아래와 같다.
/// 1. 프로세스 생존: 죽었거나 claude/node 프로세스가 아니면 숨긴다.
///    bg 세션은 job 상태가 `done`이거나 대화 기록이 없으면(spare) 살아 있어도 숨긴다(`BgJobFilter`).
/// 2. 마지막 훅 이벤트: `waiting`이고 이후 jsonl이 그대로면 입력 대기. `stop`이고 이후 jsonl이 그대로면 유휴.
/// 3. jsonl 수정 시각: 최근에 쓰였으면 작업 중, 오래됐으면 유휴로 본다.
/// 4. `status` 필드: 위에서 정해지지 않을 때만 쓰고, 갱신이 jsonl보다 한참 뒤처졌으면 믿지 않는다.
///    `waiting`은 훅 이벤트보다 새로울 때 입력 대기로 본다. 훅 이벤트 파일이 없는 환경에서도 대기를 잡는다.
final class SessionScanner: @unchecked Sendable {
    private let lock = NSLock()
    private let sessionsDir: String
    private let events: EventsTail
    private let appEvents: EventsTail
    private let transcripts: TranscriptCache

    private let summaries: SummaryService
    private let desktop: DesktopSessionScanner
    private var desktopEnabled: Bool
    private let launchJudge = LaunchJudge()
    private let bgJobs: BgJobFilter

    /// Claude Desktop 세션을 목록에 넣을지. 기본값은 저장된 설정이다.
    var includeDesktop: Bool {
        get { lock.lock(); defer { lock.unlock() }; return desktopEnabled }
        set { lock.lock(); desktopEnabled = newValue; lock.unlock() }
    }

    var onSummaryUpdate: (@Sendable () -> Void)? {
        didSet { summaries.onUpdate = onSummaryUpdate }
    }

    init(home: String = NSHomeDirectory(), summarize: Bool = true, desktopIncludeAll: Bool = false) {
        summaries = SummaryService(home: home, enabled: summarize)
        sessionsDir = Self.sessionsDirectory(home: home)
        let env = ProcessInfo.processInfo.environment["SESSIONPET_EVENTS_PATH"]
        events = EventsTail(path: env ?? "\(home)/.claude/dashboard/events.ndjson")
        appEvents = EventsTail(path: HookPaths.appEvents(home: home))
        transcripts = TranscriptCache(projectsDir: "\(home)/.claude/projects")
        desktop = DesktopSessionScanner(home: home, includeAll: desktopIncludeAll)
        desktopEnabled = DesktopSessionScanner.enabledSetting()
        bgJobs = BgJobFilter(home: home)
    }

    /// 세션 파일 폴더. 시험용 환경변수 `SESSIONPET_SESSIONS_DIR`가 있으면 그 경로를 쓴다.
    static func sessionsDirectory(home: String = NSHomeDirectory()) -> String {
        if let env = ProcessInfo.processInfo.environment["SESSIONPET_SESSIONS_DIR"], !env.isEmpty { return env }
        return "\(home)/.claude/sessions"
    }

    /// Claude Desktop 메타데이터 폴더 중 감시할 경로.
    func desktopWatchPaths() -> [String] { desktop.watchPaths() }

    /// Desktop 폴더가 바뀌었다는 감시 이벤트를 받는다.
    func noteDesktopChange() { desktop.markDirty() }

    /// 검증용 CLI. Desktop 메타데이터만으로 만든 행을 판정 근거와 함께 돌려준다.
    func desktopRowsForDump(now: Date = Date()) -> [(meta: DesktopSessionMeta, info: SessionInfo)] {
        lock.lock()
        defer { lock.unlock() }
        return desktop.scan(now: now).map { ($0, desktopInfo($0, now: now)) }
    }

    /// 조건 검사 없이 지금 요약을 만든다. 검증용 CLI에서만 쓴다.
    func forceSummarize(_ info: SessionInfo) -> (SessionSummary?, String) {
        lock.lock()
        defer { lock.unlock() }
        let t = transcripts.result(sessionId: info.id, cwd: info.cwd)
        guard let path = t.path, let m = t.modified else { return (nil, "대화 기록 없음") }
        let r = summaries.generateNow(SummaryInput(sessionId: info.id, title: info.title, path: path, size: t.size, mtime: m.timeIntervalSince1970))
        return (r.summary, r.usage)
    }

    func scan(now: Date = Date()) -> [SessionInfo] {
        lock.lock()
        defer { lock.unlock() }
        events.poll()
        appEvents.poll()
        let agentRows = AgentSessionSource.rows(from: appEvents.agents, enabled: AgentSessionSource.enabledAgents(), now: now)

        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: sessionsDir) else {
            petLog("sessions 폴더를 읽지 못함: \(sessionsDir)")
            return agentRows.sorted { $0.state != $1.state ? $0.state < $1.state : $0.since > $1.since }
        }

        var alive: [Evaluated] = []
        var bgJobsSeen = Set<String>()
        var broken: [SessionInfo] = []
        for name in names where name.hasSuffix(".json") {
            let path = "\(sessionsDir)/\(name)"
            let pidFromName = Int32(name.dropLast(5).split(separator: ".").first ?? "") ?? 0
            let raw: RawSession
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                raw = try JSONDecoder().decode(RawSession.self, from: data)
            } catch {
                petLog("세션 파일 해석 실패 \(name): \(error.localizedDescription)")
                if pidFromName > 0, Self.isClaudeProcess(pidFromName) {
                    broken.append(SessionInfo(
                        id: "pid-\(pidFromName)", pid: pidFromName, relatedPids: [], isBackground: false, cwd: "",
                        title: "세션 \(pidFromName)", titleCandidates: [], activity: "세션 파일을 읽지 못했어요",
                        state: .idle, waitingKind: nil, since: now, warning: "세션 파일을 읽지 못했어요"))
                }
                continue
            }
            if raw.cwd == summaries.workDir || raw.cwd.hasPrefix(summaries.workDir + "/") { continue }
            guard Self.isClaudeProcess(raw.pid) else { continue }
            if let job = raw.jobId { bgJobsSeen.insert(job) }
            let evaluated = evaluate(raw, now: now)
            if bgJobs.shouldHide(kind: raw.kind, jobId: raw.jobId, hasSnapshot: evaluated.transcript.snapshot != nil) { continue }
            alive.append(evaluated)
        }
        bgJobs.prune(keeping: bgJobsSeen)
        launchJudge.prune(keeping: Set(alive.map { $0.raw.pid }))

        let titles = TerminalAccess.shared.titles(now: now)
        var rows = assemble(alive, now: now).map { info -> SessionInfo in
            guard let titles else { return info }
            var out = info
            let wanted = Set(info.titleCandidates.map(TerminalNavigator.normalize))
            out.terminal = titles.contains(where: { wanted.contains($0) }) ? .attached : .detached
            return out
        }
        if desktopEnabled {
            rows = mergeDesktop(into: rows, now: now)
            rows = mergeClaudeApp(into: rows, items: ClaudeAppAccess.shared.items(now: now))
        }
        return (rows + broken + agentRows).sorted {
            if $0.state != $1.state { return $0.state < $1.state }
            return $0.since > $1.since
        }
    }

    /// Desktop 세션을 목록에 합친다. 같은 CLI 세션 ID가 이미 있으면 새 행을 만들지 않고 그 행에 배지와 Desktop 세션 ID만 붙인다.
    /// 누르면 어디로 가는지는 프로세스 판정(`launch`)이 정하므로 합쳐도 바뀌지 않는다.
    private func mergeDesktop(into rows: [SessionInfo], now: Date) -> [SessionInfo] {
        var out = rows
        for meta in desktop.scan(now: now) {
            if meta.origin == .desktop, let cli = meta.cliSessionId, let i = out.firstIndex(where: { $0.id == cli }) {
                out[i].origin = .desktop
                out[i].desktopSessionId = meta.sessionId
                out[i].model = meta.model
                continue
            }
            guard !out.contains(where: { $0.id == meta.rowId }) else { continue }
            out.append(desktopInfo(meta, now: now))
        }
        return out
    }

    /// Claude 앱 화면에서 읽은 Chat·Cowork 대화를 목록에 합친다. 같은 ID의 행(파일로 읽은 Cowork 세션 등)이 이미 있으면 넣지 않는다.
    /// Claude 앱 화면 항목을 행 목록에 더한다. 같은 대화 ID가 있으면 더하지 않는다.
    /// 자리표시 링크 항목은 Claude 앱 행 중 제목이 같은 행이 있으면 더하지 않는다.
    private func mergeClaudeApp(into rows: [SessionInfo], items: [ClaudeAppItem]) -> [SessionInfo] {
        var out = rows
        for item in items {
            let duplicate = out.contains { info in
                if info.id == item.link.id || info.desktopSessionId == item.link.id { return true }
                guard item.link.isPlaceholder, info.origin != .cli, let title = item.title else { return false }
                return info.titleCandidates.contains(title)
            }
            if !duplicate { out.append(Self.claudeAppInfo(item)) }
        }
        return out
    }

    /// Claude 앱 화면에서 읽은 대화 한 건을 행으로 만든다. 제목이 없으면 "제목 없는 대화"다.
    static func claudeAppInfo(_ item: ClaudeAppItem) -> SessionInfo {
        let origin: SessionOrigin = item.link.kind == .chat ? .chat : .cowork
        let kind = item.state == .waiting ? (item.waitingKind ?? .answer) : nil
        let full = item.title.flatMap { $0.isEmpty ? nil : $0 } ?? "제목 없는 대화"
        let title = full.count > 40 ? String(full.prefix(40)) + "…" : full
        var info = SessionInfo(
            id: item.link.id, pid: 0, relatedPids: [], isBackground: false, cwd: "",
            title: title, titleCandidates: [full],
            activity: desktopActivity(origin: origin, state: item.state, kind: kind, unread: item.unread),
            state: item.state, waitingKind: kind, since: item.since, warning: nil)
        info.origin = origin
        info.appLink = item.link
        return info
    }

    /// 검증용 CLI. Claude 앱 화면에서 지금 한 번 읽은 대화를 행과 함께 돌려준다. 메인 스레드에서 부르지 않는다.
    func claudeAppRowsForDump(waitUpTo seconds: TimeInterval) -> [(item: ClaudeAppItem, info: SessionInfo)] {
        ClaudeAppAccess.shared.readNow(waitUpTo: seconds).map { ($0, Self.claudeAppInfo($0)) }
    }

    /// Desktop 세션 한 건을 행으로 만든다.
    ///
    /// Cowork는 `audit.jsonl` 끝부분의 이벤트로 정한 상태(`meta.live`)를 쓴다. 기록이 없으면 마지막 활동이 20초 이내일 때 작업 중이다.
    /// Code 탭이고 CLI 대화 기록(jsonl)이 있으면 터미널 세션과 같은 판정을 쓴다.
    /// 기록이 없으면 마지막 활동이 20초 이내일 때 작업 중, 아니면 완료다. 확인 필요는 근거가 있을 때만 나온다.
    private func desktopInfo(_ meta: DesktopSessionMeta, now: Date) -> SessionInfo {
        var state = SessionState.idle
        var waitingKind: WaitingKind?
        var since = meta.latestActivity
        var subagents = 0
        if let live = meta.live {
            switch live {
            case .waitingPermission:
                state = .waiting
                waitingKind = .permission
                since = meta.liveSince ?? since
            case .working:
                state = .working
            case .done:
                state = .idle
            }
        } else if meta.origin == .desktop, let cli = meta.cliSessionId, !cli.isEmpty {
            let probe = transcripts.result(sessionId: cli, cwd: meta.cwd)
            if probe.path != nil {
                let raw = RawSession(pid: 0, sessionId: cli, cwd: meta.cwd, name: meta.title)
                let e = evaluate(raw, now: now)
                state = e.state
                waitingKind = e.waitingKind
                since = max(e.since, meta.lastActivity)
                subagents = e.subagents
            } else {
                state = now.timeIntervalSince(meta.latestActivity) < 20 ? .working : .idle
            }
        } else {
            state = now.timeIntervalSince(meta.latestActivity) < 20 ? .working : .idle
        }
        let kind = state == .waiting ? (waitingKind ?? .answer) : nil
        let full = meta.title.flatMap { $0.isEmpty ? nil : $0 } ?? "제목 없는 대화"
        let title = full.count > 40 ? String(full.prefix(40)) + "…" : full
        var info = SessionInfo(
            id: meta.rowId, pid: 0, relatedPids: [], isBackground: false, cwd: meta.cwd,
            title: title, titleCandidates: [full], activity: Self.desktopActivity(origin: meta.origin, state: state, kind: kind),
            state: state, waitingKind: kind,
            since: since, warning: nil, subagents: subagents)
        info.origin = meta.origin
        info.desktopSessionId = meta.sessionId
        info.model = meta.model
        info.terminal = .unknown
        return info
    }

    /// Desktop 행 둘째 줄. 어느 탭인지와 지금 상태를 쉬운 말로 쓴다. 경로와 모델 이름은 쓰지 않는다.
    static func desktopActivity(origin: SessionOrigin, state: SessionState, kind: WaitingKind?, unread: Bool = false) -> String {
        let place: String
        switch origin {
        case .cowork: place = "Cowork"
        case .chat: place = "Chat"
        case .cli, .desktop: place = "Code 탭"
        }
        let status: String
        switch state {
        case .waiting: status = kind == .permission ? "권한 허락을 기다려요" : "답을 기다려요"
        case .working: status = "작업하고 있어요"
        case .idle: status = unread ? "새 답이 있어요" : "작업을 마쳤어요"
        }
        return "\(place) · \(status)"
    }

    private func evaluate(_ raw: RawSession, now: Date) -> Evaluated {
        let transcript = transcripts.result(sessionId: raw.sessionId, cwd: raw.cwd)
        let jsonl = transcript.modified?.timeIntervalSince1970 ?? 0
        let statusAt = (raw.statusUpdatedAt ?? 0) / 1000
        let nowTs = now.timeIntervalSince1970
        let hook = lastHook(raw.sessionId)
        let busyField = raw.status == "busy"
        let fallbackSince = Date(timeIntervalSince1970: max(jsonl, statusAt))
        let subagents = runningSubagents(raw, nowTs: nowTs)
        var result = judge(raw, transcript, hook: hook, jsonl: jsonl, statusAt: statusAt, nowTs: nowTs, busyField: busyField, fallbackSince: fallbackSince)
        result.subagents = subagents
        result.turnEnded = Self.turnEnded(hook, jsonl: jsonl)
        if subagents > 0 && result.state == .idle {
            result.state = .working
        }
        return result
    }

    /// 두 이벤트 파일 중 세션의 마지막 이벤트(ts가 더 늦은 쪽).
    private func lastHook(_ sessionId: String) -> HookEvent? {
        switch (events.last[sessionId], appEvents.last[sessionId]) {
        case let (a?, b?): return b.ts > a.ts ? b : a
        case let (a?, nil): return a
        case let (nil, b?): return b
        default: return nil
        }
    }

    private static func turnEnded(_ hook: HookEvent?, jsonl: TimeInterval) -> Bool {
        guard let h = hook, h.ts >= jsonl - 10 else { return false }
        switch h.ev {
        case "stop", "session_start", "session_end": return true
        case "waiting": return waitingKind(h.ntype) == .answer
        default: return false
        }
    }

    /// 서브에이전트 기록이 최근에 쓰였고 뒤따르는 종료 이벤트가 없으면 실행 중으로 센다.
    /// 시작 이벤트 뒤 종료 이벤트가 아직 없는 경우도 함께 센다.
    private func runningSubagents(_ raw: RawSession, nowTs: TimeInterval) -> Int {
        let stops = events.subagentStops[raw.sessionId] ?? []
        var count = 0
        if let dir = transcripts.subagentsDir(sessionId: raw.sessionId, cwd: raw.cwd),
           let files = try? FileManager.default.contentsOfDirectory(
               at: URL(fileURLWithPath: dir), includingPropertiesForKeys: [.contentModificationDateKey]) {
            for f in files where f.pathExtension == "jsonl" {
                guard let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970,
                      nowTs - m < 120 else { continue }
                if stops.contains(where: { $0 >= m - 2 && $0 <= m + 15 }) { continue }
                count += 1
            }
        }
        var open = 0
        for e in (events.subagentInvokes[raw.sessionId] ?? []).filter({ nowTs - $0 < 1800 }) {
            if stops.contains(where: { $0 >= e }) { continue }
            open += 1
        }
        return max(count, open)
    }

    private func judge(_ raw: RawSession, _ transcript: TranscriptResult, hook: HookEvent?, jsonl: TimeInterval, statusAt: TimeInterval, nowTs: TimeInterval, busyField: Bool, fallbackSince: Date) -> Evaluated {

        if let h = hook, h.ev == "waiting", let kind = Self.waitingKind(h.ntype),
           jsonl <= h.ts + 3, statusAt <= h.ts + 3 {
            return Evaluated(raw: raw, transcript: transcript, state: .waiting, waitingKind: kind, since: Date(timeIntervalSince1970: h.ts))
        }
        if let h = hook, h.ev == "stop", jsonl <= h.ts + 5, statusAt <= h.ts + 5 {
            return Evaluated(raw: raw, transcript: transcript, state: .idle, waitingKind: nil, since: Date(timeIntervalSince1970: max(h.ts, jsonl)))
        }

        if raw.status == "waiting", statusAt > 0, jsonl <= statusAt + 3, statusAt > (hook?.ts ?? 0) + 3 {
            return Evaluated(raw: raw, transcript: transcript, state: .waiting,
                             waitingKind: Self.waitingKind(lastEntry: transcript.snapshot?.lastEntry),
                             since: Date(timeIntervalSince1970: statusAt))
        }

        let jsonlAge = nowTs - jsonl
        let statusTrusted = statusAt + 60 >= jsonl
        if jsonl > 0, jsonlAge < 20, hook?.ev != "stop" || jsonl > (hook?.ts ?? 0) + 5 {
            return Evaluated(raw: raw, transcript: transcript, state: .working, waitingKind: nil, since: fallbackSince)
        }
        if busyField && statusTrusted && (jsonl == 0 || jsonlAge < 1800) {
            return Evaluated(raw: raw, transcript: transcript, state: .working, waitingKind: nil, since: fallbackSince)
        }
        return Evaluated(raw: raw, transcript: transcript, state: .idle, waitingKind: nil, since: fallbackSince)
    }

    private func assemble(_ list: [Evaluated], now: Date) -> [SessionInfo] {
        var jobAlive: [String: Evaluated] = [:]
        for e in list where e.raw.jobId != nil { jobAlive[e.raw.jobId!] = e }

        var parkedByJob: [String: [Evaluated]] = [:]
        var rows: [Evaluated] = []
        for e in list {
            if let job = e.raw.parkedJobId, jobAlive[job] != nil {
                parkedByJob[job, default: []].append(e)
            } else if e.raw.parkedJobId != nil && e.transcript.snapshot == nil {
                continue
            } else {
                rows.append(e)
            }
        }

        return rows.map { e in
            var related: [Int32] = []
            var candidates: [String] = []
            var chosen = e
            if let job = e.raw.jobId, let parked = parkedByJob[job] {
                for p in parked {
                    related.append(p.raw.pid)
                    candidates.append(contentsOf: Self.candidates(for: p))
                    if p.state == .waiting && chosen.state != .waiting {
                        chosen.state = .waiting
                        chosen.waitingKind = p.waitingKind
                        chosen.since = p.since
                    }
                }
            }
            return makeInfo(chosen, related: related, extraCandidates: candidates, now: now)
        }
    }

    private static func candidates(for e: Evaluated) -> [String] {
        var out: [String] = []
        if let t = e.transcript.snapshot {
            if let c = t.customTitle { out.append(c) }
            if let a = t.aiTitle { out.append(a) }
        }
        if let n = e.raw.name { out.append(n) }
        return out
    }

    private func makeInfo(_ e: Evaluated, related: [Int32], extraCandidates: [String], now: Date) -> SessionInfo {
        let raw = e.raw
        let name = raw.name ?? ""
        let isBg = raw.kind == "bg"
        let last = (raw.cwd as NSString).lastPathComponent
        let derivedName = raw.nameSource == "derived" || Self.isHexDerived(name: name, folder: last) || name.isEmpty
        let snap = e.transcript.snapshot

        var full = name
        if derivedName || (!isBg && name.isEmpty) {
            full = snap?.customTitle ?? snap?.aiTitle ?? snap?.firstPrompt.map { TranscriptCache.flatten($0) } ?? ""
        }
        if full.isEmpty { full = "새 세션" }
        let title = full.count > 40 ? String(full.prefix(40)) + "…" : full

        var cand = Self.candidates(for: e) + extraCandidates
        cand.append(full)
        var seen = Set<String>()
        cand = cand.filter { !$0.isEmpty && seen.insert($0).inserted }

        var activity = snap?.activity ?? ""
        if activity.isEmpty { activity = e.transcript.snapshot == nil ? "대화 기록 없음" : "—" }
        let warning = e.transcript.warning
        if let w = warning { activity = w }

        var summary: SessionSummary?
        var summaryStatus = SummaryStatus.none
        if let path = e.transcript.path, let modified = e.transcript.modified {
            let mtime = modified.timeIntervalSince1970
            let quiet = now.timeIntervalSince1970 - mtime
            let eligible = e.state != .working && e.subagents == 0 && ((e.turnEnded && quiet >= 30) || (e.state == .idle && quiet >= 300))
            if eligible {
                summaries.consider(SummaryInput(sessionId: raw.sessionId, title: full, path: path, size: e.transcript.size, mtime: mtime))
            }
            (summary, summaryStatus) = summaries.status(sessionId: raw.sessionId, size: e.transcript.size, mtime: mtime)
        }

        var info = SessionInfo(
            id: raw.sessionId, pid: raw.pid, relatedPids: related, isBackground: isBg, cwd: raw.cwd,
            title: title, titleCandidates: cand, activity: activity, state: e.state, waitingKind: e.waitingKind,
            since: e.since, warning: warning, subagents: e.subagents)
        info.summary = summary
        info.summaryStatus = summaryStatus
        let launch = launchJudge.judge(pid: raw.pid, sessionId: raw.sessionId, entrypoint: raw.entrypoint)
        info.launch = launch
        if launch.origin != .cli { info.origin = launch.origin }
        return info
    }

    private static func isHexDerived(name: String, folder: String) -> Bool {
        guard name.hasPrefix(folder + "-") else { return false }
        let rest = name.dropFirst(folder.count + 1)
        return !rest.isEmpty && rest.allSatisfy { $0.isHexDigit }
    }

    /// 훅 없이 `status`만으로 대기를 판정할 때 마지막 대화 기록으로 대기 종류를 추정한다.
    private static func waitingKind(lastEntry: String?) -> WaitingKind {
        guard let e = lastEntry else { return .input }
        if e == "tool_use:AskUserQuestion" { return .answer }
        if e.hasPrefix("tool_use:") { return .permission }
        return .answer
    }

    private static func waitingKind(_ ntype: String?) -> WaitingKind? {
        switch ntype {
        case "permission_prompt": return .permission
        case "idle_prompt", nil: return .answer
        case "agent_needs_input", "elicitation_dialog": return .input
        default: return nil
        }
    }

    /// PID가 살아 있고 claude 또는 node 프로세스인지 확인한다. PID 재사용을 걸러낸다.
    static func isClaudeProcess(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) != 0 && errno != EPERM { return false }
        var nameBuf = [CChar](repeating: 0, count: 256)
        let n = proc_name(pid, &nameBuf, UInt32(nameBuf.count))
        let name = n > 0 ? String(cString: nameBuf).lowercased() : ""
        if name.contains("claude") || name.contains("node") { return true }
        var pathBuf = [CChar](repeating: 0, count: 4096)
        let p = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        if p > 0 {
            let path = String(cString: pathBuf).lowercased()
            return path.contains("claude") || path.contains("/node")
        }
        return false
    }
}
