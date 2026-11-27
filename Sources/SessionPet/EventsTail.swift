import Foundation

/// 훅 이벤트 한 건.
struct HookEvent: Sendable {
    var ev: String
    var ts: TimeInterval
    var ntype: String?
    var msg: String?
}

/// `events.ndjson`의 끝부분만 읽고, 이후에는 늘어난 만큼만 이어서 읽는다.
/// 세션별로 `waiting`, `stop`, `session_start`, `session_end` 중 마지막 이벤트를 유지한다.
/// 스캔 스레드에서만 호출한다.
final class EventsTail: @unchecked Sendable {
    private let path: String
    private let initialBytes: UInt64 = 1_048_576
    private let resyncBytes: UInt64 = 262_144
    private let maxGap: UInt64 = 4 * 1_048_576
    private var offset: UInt64 = 0
    private var inode: UInt64 = 0
    private var started = false
    private var pending = Data()
    private var failures = 0
    private(set) var last: [String: HookEvent] = [:]
    private(set) var subagentStops: [String: [TimeInterval]] = [:]
    private(set) var subagentInvokes: [String: [TimeInterval]] = [:]
    /// `agent`와 `pid` 키가 함께 있는 줄(다른 도구 훅)로 만든 세션 표. Claude 세션 표(`last`)와 섞지 않는다.
    /// 대시보드의 `subagent_invoke`는 `agent`에 서브에이전트 이름이 들어 있고 `pid`가 없으므로 Claude 이벤트로 읽는다.
    private(set) var agents = AgentSessionTable()
    private(set) var decodeFailures = 0

    init(path: String) {
        self.path = path
    }

    func poll() {
        var st = stat()
        guard stat(path, &st) == 0 else { return }
        let size = UInt64(st.st_size)
        let ino = UInt64(st.st_ino)

        var dropPartial = false
        if !started {
            started = true
            inode = ino
            offset = size > initialBytes ? size - initialBytes : 0
            dropPartial = offset > 0
        } else if ino != inode || size < offset {
            petLog("events 파일 교체 또는 잘림 감지 size=\(size) offset=\(offset)")
            inode = ino
            offset = size > resyncBytes ? size - resyncBytes : 0
            pending.removeAll()
            dropPartial = offset > 0
        } else if size - offset > maxGap {
            offset = size - initialBytes
            pending.removeAll()
            dropPartial = true
        }
        guard size > offset else { return }

        do {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            var data = try handle.read(upToCount: Int(size - offset)) ?? Data()
            offset += UInt64(data.count)
            failures = 0
            if dropPartial, let nl = data.firstIndex(of: 0x0A) {
                data = data.subdata(in: (nl + 1)..<data.endIndex)
            } else if dropPartial {
                data = Data()
            }
            pending.append(data)
            consume()
        } catch {
            failures += 1
            petLog("events 읽기 실패 #\(failures) offset=\(offset): \(error.localizedDescription)")
            if failures >= 3 {
                petLog("events 읽기 3회 연속 실패, offset을 파일 끝(\(size))으로 옮기고 다시 붙음")
                offset = size
                pending.removeAll()
                failures = 0
            }
        }
    }

    private func consume() {
        if pending.count > 1_048_576 {
            pending.removeAll()
            return
        }
        var start = pending.startIndex
        for i in pending.indices where pending[i] == 0x0A {
            if i > start, i - start <= 65_536 {
                handle(line: pending.subdata(in: start..<i))
            }
            start = i + 1
        }
        if start > pending.startIndex {
            pending = pending.subdata(in: start..<pending.endIndex)
        }
    }

    private func handle(line: Data) {
        guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let ev = o["ev"] as? String, let sid = o["sid"] as? String, let ts = o["ts"] as? Double else {
            decodeFailures += 1
            if decodeFailures <= 5 || decodeFailures % 50 == 0 {
                petLog("events 해석 실패 #\(decodeFailures)")
            }
            return
        }
        if let raw = o["agent"] as? String, let pid = o["pid"] as? NSNumber {
            if let kind = AgentKind(rawValue: raw), kind != .claude {
                agents.apply(agent: kind, ev: ev, sid: sid, ts: ts, cwd: o["cwd"] as? String,
                             ntype: o["ntype"] as? String, pid: pid.int32Value)
            }
            return
        }
        if ev == "subagent_stop" || ev == "subagent_invoke" {
            if ev == "subagent_stop" {
                subagentStops[sid, default: []].append(ts)
                if subagentStops[sid]!.count > 64 { subagentStops[sid]!.removeFirst(32) }
            } else {
                subagentInvokes[sid, default: []].append(ts)
                if subagentInvokes[sid]!.count > 64 { subagentInvokes[sid]!.removeFirst(32) }
            }
            return
        }
        guard ["waiting", "stop", "session_start", "session_end"].contains(ev) else { return }
        last[sid] = HookEvent(ev: ev, ts: ts, ntype: o["ntype"] as? String, msg: o["msg"] as? String)
    }
}
