import Foundation

/// 훅 이벤트 파일 경로 규칙.
enum HookPaths {
    static let appEventsEnv = "SESSIONPET_APP_EVENTS_PATH"

    /// SessionPet이 직접 쓰는 이벤트 파일. 환경변수로 바꿀 수 있다.
    static func appEvents(home: String = NSHomeDirectory()) -> String {
        if let p = ProcessInfo.processInfo.environment[appEventsEnv], !p.isEmpty { return p }
        return "\(home)/Library/Application Support/SessionPet/events.ndjson"
    }
}

/// `--hook-event <ev>` 모드. Claude Code 훅이 stdin으로 넘긴 JSON에서 필요한 필드만 뽑아
/// 이벤트 파일에 한 줄을 덧붙인다. 대화 본문(prompt, message 등)은 읽어도 기록하지 않는다.
/// 어떤 오류가 나도 종료 코드는 0이고 stdout에는 아무것도 쓰지 않는다.
enum HookEventWriter {
    static let allowedEvents: Set<String> = ["waiting", "stop", "session_start", "session_end"]
    /// `--agent`가 붙었을 때 받는 이벤트. 다른 도구는 작업 시작을 알리는 훅이 있어 `busy`와 서브에이전트 이벤트를 더 받는다.
    static let agentEvents: Set<String> = allowedEvents.union(["busy", "subagent_invoke", "subagent_stop"])
    static let maxBytes = 5 * 1024 * 1024

    /// `agent`가 nil이거나 `.claude`면 Claude Code 훅 기록과 같다.
    static func run(ev: String, agent: AgentKind? = nil) -> Never {
        if let agent, agent != .claude {
            recordAgent(ev: ev, agent: agent)
        } else {
            record(ev: ev)
        }
        exit(0)
    }

    /// 다른 도구 훅 한 건을 기록한다. 셸을 건너뛴 조상 pid를 함께 남겨 세션 생존 판정에 쓴다.
    private static func recordAgent(ev: String, agent: AgentKind) {
        guard agentEvents.contains(ev), isatty(0) == 0 else { return }
        guard let data = try? FileHandle.standardInput.readToEnd(), !data.isEmpty,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let line = agentLine(ev: ev, agent: agent, payload: obj, ts: Date().timeIntervalSince1970,
                                   pid: AgentProcess.ownerPid()) else { return }
        append(line, to: HookPaths.appEvents())
    }

    /// 다른 도구 이벤트 한 줄. 기록하는 키는 ev, agent, sid, cwd, ts, ntype, pid뿐이다.
    static func agentLine(ev: String, agent: AgentKind, payload: [String: Any], ts: TimeInterval, pid: Int32) -> String? {
        guard agentEvents.contains(ev), let f = AgentHookFields(agent: agent, ev: ev, payload: payload) else { return nil }
        return "{\"ev\":\(json(ev)),\"agent\":\(json(agent.rawValue)),\"sid\":\(json(f.sid)),\"cwd\":\(json(f.cwd)),"
            + "\"ts\":\(String(format: "%.3f", ts)),\"ntype\":\(json(f.ntype)),\"pid\":\(pid)}\n"
    }

    private static func record(ev: String) {
        guard allowedEvents.contains(ev), isatty(0) == 0 else { return }
        guard let data = try? FileHandle.standardInput.readToEnd(), !data.isEmpty,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sid = obj["session_id"] as? String, !sid.isEmpty else { return }
        let cwd = (obj["cwd"] as? String).map { String($0.prefix(1024)) }
        let ntype = (obj["notification_type"] as? String).map { String($0.prefix(128)) }
        let line = "{\"ev\":\(json(ev)),\"sid\":\(json(String(sid.prefix(128)))),\"cwd\":\(json(cwd)),"
            + "\"ts\":\(String(format: "%.3f", Date().timeIntervalSince1970)),\"ntype\":\(json(ntype))}\n"
        append(line, to: HookPaths.appEvents())
    }

    private static func json(_ s: String?) -> String {
        guard let s else { return "null" }
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes]
        return (try? enc.encode(s)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }

    private static func append(_ line: String, to path: String) {
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let fd = open(path, O_RDWR | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var locked = false
        for _ in 0..<20 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { locked = true; break }
            usleep(10_000)
        }
        defer { if locked { flock(fd, LOCK_UN) } }
        var st = stat()
        if locked, fstat(fd, &st) == 0, Int(st.st_size) > maxBytes {
            trimToSecondHalf(fd: fd, size: Int(st.st_size))
        }
        writeAll(fd: fd, data: Data(line.utf8))
    }

    /// 앞쪽 절반을 버리고, 잘린 첫 줄도 버려 줄 경계에서 시작하게 한다.
    private static func trimToSecondHalf(fd: Int32, size: Int) {
        let start = size / 2
        let total = size - start
        var buf = [UInt8](repeating: 0, count: total)
        var got = 0
        while got < total {
            let n = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + got, total - got, off_t(start + got)) }
            if n <= 0 { break }
            got += n
        }
        guard got == total else { return }
        var kept = Data(buf)
        if let nl = kept.firstIndex(of: 0x0A) { kept = kept.subdata(in: (nl + 1)..<kept.endIndex) }
        guard ftruncate(fd, 0) == 0 else { return }
        writeAll(fd: fd, data: kept)
    }

    private static func writeAll(fd: Int32, data: Data) {
        data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = write(fd, raw.baseAddress! + off, raw.count - off)
                if n <= 0 { break }
                off += n
            }
        }
    }
}
