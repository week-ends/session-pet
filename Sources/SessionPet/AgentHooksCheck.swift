import Foundation

/// 다른 에이전트 지원 점검(`--check-agent-hooks`, `--check-agent-events`, `--check-codex-usage`, `--check-usage-slot`).
/// `SESSIONPET_TEST_HOOKS=1`이 있어야 한다. `samples/agent-hooks` fixture를 임시 폴더에 복사해서만 쓰고,
/// 실제 도구 설정 파일과 도구 실행 파일은 건드리지 않는다. fixture 폴더는 `SESSIONPET_AGENT_SAMPLES`로 바꿀 수 있다.
enum AgentHooksCheck {
    private final class Tally {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        func finish(_ title: String) -> Int32 {
            print(failures == 0 ? "\(title) 통과" : "\(title) 실패 \(failures)건")
            return failures == 0 ? 0 : 1
        }
    }

    private static let fixtures: [(agent: AgentKind, config: String)] = [
        (.codex, "codex/hooks.json"), (.gemini, "gemini/settings.json"), (.cursor, "cursor/hooks.json")
    ]
    private static let decisionEvents = ["PreToolUse", "BeforeTool", "beforeShellExecution", "subagentStart", "preToolUse"]

    /// fixture 폴더. 환경변수, 현재 폴더, 실행 파일 위쪽 폴더 순으로 찾는다.
    private static func samplesDir() -> String? {
        if let p = ProcessInfo.processInfo.environment["SESSIONPET_AGENT_SAMPLES"], !p.isEmpty { return p }
        var starts = [FileManager.default.currentDirectoryPath]
        if let exe = Bundle.main.executablePath { starts.append((exe as NSString).deletingLastPathComponent) }
        for start in starts {
            var dir = start
            for _ in 0..<8 {
                let candidate = "\(dir)/samples/agent-hooks"
                if FileManager.default.fileExists(atPath: "\(candidate)/README.md") { return candidate }
                dir = (dir as NSString).deletingLastPathComponent
            }
        }
        return nil
    }

    private static func tempDir(_ tag: String) -> String {
        let p = NSTemporaryDirectory() + "sessionpet-\(tag)-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
        return p
    }

    private static func json(_ path: String) -> NSDictionary? {
        FileManager.default.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
    }

    private static func mode(_ path: String) -> mode_t {
        var st = stat()
        return stat(path, &st) == 0 ? st.st_mode & 0o7777 : 0
    }

    private static func backups(in dir: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.contains(".bak-sessionpet-") }.map { "\(dir)/\($0)" }
    }

    private static func commands(_ value: Any?, format: HookTarget.Format) -> [String] {
        guard let arr = value as? [Any] else { return [] }
        return arr.flatMap { entry -> [String] in
            guard let e = entry as? [String: Any] else { return [] }
            if format == .cursor { return (e["command"] as? String).map { [$0] } ?? [] }
            return ((e["hooks"] as? [Any]) ?? []).compactMap { ($0 as? [String: Any])?["command"] as? String }
        }
    }

    // MARK: --check-agent-hooks

    static func runHooks() -> Int32 {
        let t = Tally()
        guard let samples = samplesDir() else {
            print("실패: samples/agent-hooks를 찾지 못함")
            return 1
        }
        let fm = FileManager.default
        for (agent, config) in fixtures {
            let dir = tempDir("hooks-\(agent.rawValue)")
            let path = "\(dir)/\((config as NSString).lastPathComponent)"
            try? fm.copyItem(atPath: "\(samples)/\(config)", toPath: path)
            let origMode: mode_t = agent == .gemini ? 0o600 : 0o644
            chmod(path, origMode)
            let original = fm.contents(atPath: path) ?? Data()
            let origJSON = json(path)
            let target = AgentHookTargets.target(agent, path: path)
            let name = agent.displayName

            t.expect("\(name) 설치 rc=0", HookInstaller.install(target: target) == 0)
            guard let root = json(path) as? [String: Any], let hooks = root["hooks"] as? [String: Any],
                  let origRoot = origJSON as? [String: Any], let origHooks = origRoot["hooks"] as? [String: Any] else {
                t.expect("\(name) 설치 뒤 JSON 읽기", false)
                continue
            }
            for (event, _) in target.events {
                let ours = commands(hooks[event], format: target.format).filter(HookInstaller.isOurs)
                t.expect("\(name) \(event) 우리 항목 1개", ours.count == 1)
                t.expect("\(name) \(event) 명령에 --agent \(agent.rawValue)", ours.first?.contains("--agent \(agent.rawValue)") == true)
            }
            for (event, value) in origHooks {
                let before = (value as? [Any]) ?? []
                let after = (hooks[event] as? [Any]) ?? []
                t.expect("\(name) 기존 \(event) 항목 보존", before.allSatisfy { b in after.contains { ($0 as AnyObject).isEqual(b) } })
            }
            for (key, value) in origRoot where key != "hooks" {
                t.expect("\(name) 기존 키 \(key) 보존", (root[key] as AnyObject?)?.isEqual(value) == true)
            }
            for event in decisionEvents {
                t.expect("\(name) 결정 이벤트 \(event)에 우리 항목 없음",
                         !commands(hooks[event], format: target.format).contains(where: HookInstaller.isOurs))
            }
            if agent == .cursor { t.expect("Cursor version 유지", (root["version"] as? NSNumber)?.intValue == 1) }
            t.expect("\(name) 권한 유지", mode(path) == origMode)
            let baks = backups(in: dir)
            t.expect("\(name) 백업 1개", baks.count == 1)
            if let bak = baks.first {
                t.expect("\(name) 백업 내용이 원본과 같음", fm.contents(atPath: bak) == original)
                t.expect("\(name) 백업 권한이 원본과 같음", mode(bak) == origMode)
            }
            t.expect("\(name) 설치 여부 판정", HookInstaller.isInstalled(target: target))

            let installed = fm.contents(atPath: path)
            t.expect("\(name) 재설치 rc=0", HookInstaller.install(target: target) == 0)
            t.expect("\(name) 재설치 변경 0", fm.contents(atPath: path) == installed && backups(in: dir).count == 1)

            t.expect("\(name) 제거 rc=0", HookInstaller.uninstall(target: target) == 0)
            t.expect("\(name) 제거 뒤 원본과 같음", json(path)?.isEqual(origJSON) == true)
            t.expect("\(name) 제거 뒤 권한 유지", mode(path) == origMode)
            t.expect("\(name) 제거 뒤 설치 아님", !HookInstaller.isInstalled(target: target))
            t.expect("\(name) 다시 제거해도 변경 0", HookInstaller.uninstall(target: target) == 0 && json(path)?.isEqual(origJSON) == true)

            let broken = "\(dir)/broken.json"
            let brokenData = Data("{\"hooks\": {".utf8)
            fm.createFile(atPath: broken, contents: brokenData)
            let brokenTarget = AgentHookTargets.target(agent, path: broken)
            t.expect("\(name) 깨진 JSON 설치 거부", HookInstaller.install(target: brokenTarget) != 0)
            t.expect("\(name) 깨진 JSON 제거 거부", HookInstaller.uninstall(target: brokenTarget) != 0)
            t.expect("\(name) 깨진 JSON 그대로", fm.contents(atPath: broken) == brokenData)
            t.expect("\(name) 깨진 JSON 백업 없음", !backups(in: dir).contains { $0.contains("broken.json") })

            let fresh = "\(dir)/new/\((config as NSString).lastPathComponent)"
            let freshTarget = AgentHookTargets.target(agent, path: fresh)
            t.expect("\(name) 새 파일 설치", HookInstaller.install(target: freshTarget) == 0 && HookInstaller.isInstalled(target: freshTarget))
            t.expect("\(name) 새 파일 제거", HookInstaller.uninstall(target: freshTarget) == 0 && !HookInstaller.isInstalled(target: freshTarget))
            try? fm.removeItem(atPath: dir)
        }

        let dir = tempDir("hooks-claude")
        let path = "\(dir)/settings.json"
        let claudeOriginal: [String: Any] = [
            "permissions": ["allow": ["Bash(ls)"]],
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "echo done"]]]]]
        ]
        fm.createFile(atPath: path, contents: try? JSONSerialization.data(withJSONObject: claudeOriginal))
        t.expect("Claude 설치 rc=0", HookInstaller.install(path: path) == 0)
        let claudeHooks = (json(path) as? [String: Any])?["hooks"] as? [String: Any] ?? [:]
        for (event, ev) in HookInstaller.hookEvents {
            let ours = commands(claudeHooks[event], format: .claudeLike).filter(HookInstaller.isOurs)
            t.expect("Claude \(event) 명령이 기존과 같음", ours == [HookInstaller.command(for: ev)])
            t.expect("Claude \(event) 명령에 --agent 없음", ours.allSatisfy { !$0.contains("--agent") })
        }
        t.expect("Claude 설치 여부 판정", HookInstaller.isInstalled(path: path))
        t.expect("Claude 제거 뒤 원본과 같음", HookInstaller.uninstall(path: path) == 0 && json(path)?.isEqual(claudeOriginal as NSDictionary) == true)
        try? fm.removeItem(atPath: dir)
        return t.finish("agent-hooks")
    }

    // MARK: --check-agent-events

    private struct Step {
        var state: SessionState?
        var subagents: Int
        var ntype: String?
    }

    static func runEvents() -> Int32 {
        let t = Tally()
        guard let samples = samplesDir(), let exe = Bundle.main.executablePath else {
            print("실패: samples/agent-hooks 또는 실행 파일을 찾지 못함")
            return 1
        }
        let fm = FileManager.default
        let sids: [AgentKind: String] = [.codex: "thr_fake_0001", .gemini: "gem-fake-0001", .cursor: "conv-fake-0001"]
        let expected: [AgentKind: [Step]] = [
            .codex: [Step(state: .idle, subagents: 0), Step(state: .working, subagents: 0),
                     Step(state: .waiting, subagents: 0, ntype: "permission_prompt"), Step(state: .working, subagents: 0),
                     Step(state: .working, subagents: 1), Step(state: .working, subagents: 0),
                     Step(state: .idle, subagents: 0), Step(state: nil, subagents: 0)],
            .gemini: [Step(state: .idle, subagents: 0), Step(state: .working, subagents: 0),
                      Step(state: .waiting, subagents: 0, ntype: "permission_prompt"), Step(state: .working, subagents: 0),
                      Step(state: .idle, subagents: 0), Step(state: nil, subagents: 0)],
            .cursor: [Step(state: .idle, subagents: 0), Step(state: .working, subagents: 0), Step(state: .working, subagents: 0),
                      Step(state: .idle, subagents: 0), Step(state: nil, subagents: 0)]
        ]
        let dir = tempDir("events")
        let events = "\(dir)/events.ndjson"
        let tail = EventsTail(path: events)

        func runHook(ev: String, agent: AgentKind?, stdin: String) -> (rc: Int32, stdout: Int) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = ["--hook-event", ev] + (agent.map { ["--agent", $0.rawValue] } ?? [])
            var env = ProcessInfo.processInfo.environment
            env["SESSIONPET_APP_EVENTS_PATH"] = events
            p.environment = env
            p.standardInput = FileHandle(forReadingAtPath: stdin)
            let out = Pipe()
            p.standardOutput = out
            do { try p.run() } catch { return (-1, 0) }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, data.count)
        }

        for agent in AgentKind.others {
            let stdinDir = "\(samples)/\(agent.rawValue)/stdin"
            let files = ((try? fm.contentsOfDirectory(atPath: stdinDir)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
            let map = Dictionary(AgentHookTargets.events(agent).map { ($0.name, $0.ev) }, uniquingKeysWith: { a, _ in a })
            let steps = expected[agent] ?? []
            t.expect("\(agent.displayName) fixture 수 \(steps.count)", files.count == steps.count)
            for (i, file) in files.enumerated() where i < steps.count {
                let hookName = String(file.dropFirst(3).dropLast(5))
                guard let ev = map[hookName] else {
                    t.expect("\(agent.displayName) \(hookName) 대응 이벤트", false)
                    continue
                }
                let r = runHook(ev: ev, agent: agent, stdin: "\(stdinDir)/\(file)")
                t.expect("\(agent.displayName) \(hookName) 종료 0", r.rc == 0)
                t.expect("\(agent.displayName) \(hookName) stdout 0바이트", r.stdout == 0)
                tail.poll()
                let rec = tail.agents.records[AgentSessionTable.key(agent, sids[agent] ?? "")]
                let want = steps[i]
                t.expect("\(agent.displayName) \(hookName) 상태 \(want.state.map { "\($0)" } ?? "행 없음")", rec?.state == want.state)
                if let rec {
                    t.expect("\(agent.displayName) \(hookName) 서브에이전트 \(want.subagents)", rec.subagents == want.subagents)
                    t.expect("\(agent.displayName) \(hookName) 알림 종류", rec.ntype == want.ntype)
                    t.expect("\(agent.displayName) \(hookName) 작업 폴더", rec.cwd == "/tmp/fake-proj")
                    t.expect("\(agent.displayName) \(hookName) pid 기록", rec.pid > 0)
                }
            }
        }
        t.expect("Claude 세션 표에 다른 도구 줄이 섞이지 않음", tail.last.isEmpty)

        let text = (fm.contents(atPath: events)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        for secret in ["SECRET", "someone@example.com", "\"prompt\"", "user_email", "tool_input", "transcript"] {
            t.expect("기록에 \(secret) 없음", !text.contains(secret))
        }
        let allowed: Set<String> = ["ev", "agent", "sid", "cwd", "ts", "ntype", "pid"]
        let lines = text.split(separator: "\n")
        t.expect("기록 줄 수 19", lines.count == 19)
        for line in lines {
            let keys = ((try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]).map { Set($0.keys) }
            t.expect("기록 키가 허용 목록 안", keys.map { $0.isSubset(of: allowed) } ?? false)
        }
        t.expect("events 파일 권한 0600", mode(events) == 0o600)

        let before = (try? fm.attributesOfItem(atPath: events))?[.size] as? NSNumber
        let codexPrompt = "\(samples)/codex/stdin/02-UserPromptSubmit.json"
        let busy = runHook(ev: "busy", agent: nil, stdin: codexPrompt)
        t.expect("--agent 없는 busy는 기록 안 함", busy.rc == 0 && (try? fm.attributesOfItem(atPath: events))?[.size] as? NSNumber == before)
        let claudeStop = runHook(ev: "stop", agent: nil, stdin: codexPrompt)
        tail.poll()
        t.expect("Claude 훅 기록은 그대로", claudeStop.rc == 0 && tail.last["thr_fake_0001"]?.ev == "stop")
        t.expect("Claude 줄은 다른 도구 표에 안 들어감", tail.agents.records.isEmpty)

        var table = AgentSessionTable()
        table.apply(agent: .codex, ev: "busy", sid: "s1", ts: 100, cwd: "/tmp/a", ntype: nil, pid: 0)
        table.apply(agent: .codex, ev: "session_start", sid: "s1", ts: 101, cwd: nil, ntype: nil, pid: 0)
        t.expect("턴 도중 session_start는 상태 유지", table.records["codex:s1"]?.state == .working)
        table.apply(agent: .gemini, ev: "stop", sid: "s2", ts: 100, cwd: "/tmp/b", ntype: nil, pid: 4242)
        table.apply(agent: .cursor, ev: "busy", sid: "s3", ts: 100, cwd: "/tmp/c", ntype: nil, pid: 0)
        let now = Date(timeIntervalSince1970: 100 + 11 * 3600)
        let all: Set<AgentKind> = [.codex, .gemini, .cursor]
        let rows = AgentSessionSource.rows(from: table, enabled: all, now: now, alive: { $0 == 4242 })
        t.expect("pid 살아 있으면 보임", rows.contains { $0.id == "gemini:s2" })
        t.expect("pid 없고 12시간 안이면 보임", rows.contains { $0.id == "codex:s1" })
        let dead = AgentSessionSource.rows(from: table, enabled: all, now: now, alive: { _ in false })
        t.expect("pid 죽으면 숨김", !dead.contains { $0.id == "gemini:s2" })
        let late = AgentSessionSource.rows(from: table, enabled: all, now: Date(timeIntervalSince1970: 100 + 13 * 3600), alive: { _ in true })
        t.expect("pid 없고 12시간 지나면 숨김", !late.contains { $0.id == "codex:s1" } && late.contains { $0.id == "gemini:s2" })
        let off = AgentSessionSource.rows(from: table, enabled: [.gemini], now: now, alive: { _ in true })
        t.expect("꺼진 도구 행 숨김", off.map(\.id) == ["gemini:s2"])
        if let codex = rows.first(where: { $0.id == "codex:s1" }) {
            t.expect("Codex 배지", codex.badge == "Codex" && codex.agent == .codex)
            t.expect("Codex 재개 명령", codex.resumeCommand == "codex resume s1")
            t.expect("제목은 작업 폴더 이름", codex.title == "a")
        } else {
            t.expect("Codex 행", false)
        }
        if let cursor = rows.first(where: { $0.id == "cursor:s3" }) {
            t.expect("Cursor 배지와 번들", cursor.badge == "Cursor" && cursor.agent.bundleId != nil)
            t.expect("Cursor 재개 명령은 cd", cursor.resumeCommand == "cd /tmp/c")
        } else {
            t.expect("Cursor 행", false)
        }
        try? fm.removeItem(atPath: dir)
        return t.finish("agent-events")
    }

    // MARK: --check-codex-usage

    private static func tokenLine(primary: Double, secondary: Double, resetsIn: TimeInterval, now: Date) -> String {
        let p = Int(now.timeIntervalSince1970 + resetsIn)
        let s = Int(now.timeIntervalSince1970 + resetsIn * 24)
        return "{\"timestamp\":\"2026-11-23T00:00:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":null,"
            + "\"rate_limits\":{\"limit_id\":\"fake\",\"primary\":{\"used_percent\":\(primary),\"window_minutes\":300,\"resets_at\":\(p)},"
            + "\"secondary\":{\"used_percent\":\(secondary),\"window_minutes\":10080,\"resets_at\":\(s)},\"credits\":null}}}"
    }

    static func runCodexUsage() -> Int32 {
        let t = Tally()
        let fm = FileManager.default
        let now = Date()
        let home = tempDir("codex-usage")
        let day1 = "\(home)/.codex/sessions/2026/11/22"
        let day2 = "\(home)/.codex/sessions/2026/11/23"
        try? fm.createDirectory(atPath: day1, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: day2, withIntermediateDirectories: true)

        t.expect("rollout이 없으면 nil", CodexUsageSource.read(home: home) == nil)

        let other = "{\"type\":\"response_item\",\"payload\":{\"type\":\"message\",\"content\":\"SECRET\"}}"
        let nullLimits = "{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":null,\"rate_limits\":null}}"
        let old = "\(day1)/rollout-old.jsonl"
        fm.createFile(atPath: old, contents: Data((tokenLine(primary: 99, secondary: 99, resetsIn: 3600, now: now) + "\n").utf8))
        try? fm.setAttributes([.modificationDate: now.addingTimeInterval(-600)], ofItemAtPath: old)
        let newest = "\(day2)/rollout-new.jsonl"
        let body = [other, tokenLine(primary: 42, secondary: 13, resetsIn: 3600, now: now), other, nullLimits, "{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_co"]
            .joined(separator: "\n")
        fm.createFile(atPath: newest, contents: Data(body.utf8))
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: newest)

        t.expect("가장 최근 rollout 선택", CodexUsageSource.newestRollout(home: home) == newest)
        let u = CodexUsageSource.read(home: home)
        t.expect("rate_limits 있음: 구간 2개", u?.windows.count == 2)
        t.expect("rate_limits 있음: 5시간 42", u?.windows.first { $0.minutes == 300 }?.percent == 42)
        t.expect("rate_limits 있음: 주간 13", u?.windows.first { $0.minutes == 10080 }?.percent == 13)
        t.expect("null rate_limits와 잘린 줄은 건너뜀", u != nil)
        t.expect("목록 한 줄", u?.line(now: now) == "Codex 5시간 42% · 주간 13%")
        t.expect("사용량 칸 값은 구간 중 최대", u?.slotPercent(now: now) == 42)
        if let u {
            let later = now.addingTimeInterval(AgentUsage.staleAfter + 60)
            t.expect("30분 넘은 값은 기준 시각 표시", u.line(now: later)?.hasSuffix("기준") == true)
            let afterReset = now.addingTimeInterval(7200)
            t.expect("초기화 지난 5시간 구간은 빠짐", u.current(now: afterReset).map(\.minutes) == [10080])
            t.expect("초기화 지난 구간은 칸 판정에서 빠지고 남은 구간 사용", u.slotPercent(now: afterReset) == 13)
        }

        fm.createFile(atPath: newest, contents: Data([other, nullLimits, other].joined(separator: "\n").utf8))
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: newest)
        t.expect("rate_limits 없음: nil", CodexUsageSource.read(home: home) == nil)

        let filler = String(repeating: other + "\n", count: CodexUsageSource.tailBytes / other.count + 64)
        fm.createFile(atPath: newest, contents: Data((tokenLine(primary: 77, secondary: 1, resetsIn: 3600, now: now) + "\n" + filler).utf8))
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: newest)
        t.expect("끝 256KB 밖의 값은 읽지 않음", CodexUsageSource.read(home: home) == nil)
        fm.createFile(atPath: newest, contents: Data((filler + tokenLine(primary: 55, secondary: 2, resetsIn: 3600, now: now) + "\n").utf8))
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: newest)
        t.expect("큰 파일 끝의 값은 읽음", CodexUsageSource.read(home: home)?.slotPercent(now: now) == 55)

        let truncated = Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"rate_limits\":{\"primary\":{\"used_pe".utf8)
        t.expect("잘린 줄만 있으면 nil", CodexUsageSource.parse(tail: truncated, asOf: now) == nil)
        let relative = Data(("{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"rate_limits\":{\"primary\":"
            + "{\"used_percent\":120,\"window_minutes\":300,\"resets_in_seconds\":60}}}}").utf8)
        let rel = CodexUsageSource.parse(tail: relative, asOf: now)
        t.expect("resets_in_seconds 형식과 100% 상한", rel?.first?.percent == 100 && rel?.first?.resetsAt == now.addingTimeInterval(60))
        try? fm.removeItem(atPath: home)
        return t.finish("codex-usage")
    }

    // MARK: --check-usage-slot

    static func runUsageSlot() -> Int32 {
        let t = Tally()
        let now = Date()
        func codex(_ five: Double, _ week: Double, resetIn: TimeInterval = 3600) -> AgentUsage {
            AgentUsage(agent: .codex, windows: [
                AgentUsageWindow(minutes: 300, percent: five, resetsAt: now.addingTimeInterval(resetIn)),
                AgentUsageWindow(minutes: 10080, percent: week, resetsAt: now.addingTimeInterval(86400))
            ], asOf: now)
        }
        t.expect("Claude만 95면 켬", UsageSlot.isHigh(claude: 95, agents: [], now: now))
        t.expect("Claude만 89.9면 끔", !UsageSlot.isHigh(claude: 89.9, agents: [], now: now))
        t.expect("경계 90은 켬", UsageSlot.isHigh(claude: 90, agents: [], now: now))
        t.expect("Claude 없음, 도구 없음이면 끔", !UsageSlot.isHigh(claude: nil, agents: [], now: now))
        t.expect("Claude 낮고 Codex 91이면 켬", UsageSlot.isHigh(claude: 30, agents: [codex(91, 10)], now: now))
        t.expect("Claude 92, Codex 낮아도 켬", UsageSlot.isHigh(claude: 92, agents: [codex(10, 10)], now: now))
        t.expect("둘 다 낮으면 끔", !UsageSlot.isHigh(claude: 50, agents: [codex(60, 70)], now: now))
        t.expect("Codex 주간만 높아도 켬", UsageSlot.isHigh(claude: nil, agents: [codex(20, 95)], now: now))
        t.expect("초기화 지난 Codex 5시간 99는 빼고 주간으로 판정", !UsageSlot.isHigh(claude: nil, agents: [codex(99, 40, resetIn: -60)], now: now))
        t.expect("Codex 꺼짐(목록 비어 있음)은 Claude만 봄", UsageSlot.isHigh(claude: 95, agents: [], now: now) && !UsageSlot.isHigh(claude: 10, agents: [], now: now))
        return t.finish("usage-slot")
    }

    // MARK: --check-events-tail

    /// 대시보드 이벤트와 다른 도구 이벤트가 한 파일에 섞여도 갈라 읽는지 점검한다.
    static func runEventsTail() -> Int32 {
        let t = Tally()
        let dir = tempDir("events-tail")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = "\(dir)/events.ndjson"
        let base = Date().timeIntervalSince1970
        let lines = [
            #"{"ev":"subagent_invoke","sid":"s-claude","cwd":"/tmp","ts":\#(base),"agent":"Explore","agent_desc":"조사","tool":"Agent"}"#,
            #"{"ev":"subagent_invoke","sid":"s-claude","cwd":"/tmp","ts":\#(base + 1),"agent":"general-purpose","agent_desc":null,"tool":"Agent"}"#,
            #"{"ev":"subagent_invoke","sid":"s-named","cwd":"/tmp","ts":\#(base + 2),"agent":"codex","agent_desc":"이름이 도구와 같은 서브에이전트","tool":"Agent"}"#,
            #"{"ev":"subagent_stop","sid":"s-claude","cwd":"/tmp","ts":\#(base + 3),"agent":null,"agent_desc":null,"tool":null}"#,
            #"{"ev":"stop","sid":"s-claude","cwd":"/tmp","ts":\#(base + 4),"ntype":null}"#,
            #"{"ev":"busy","agent":"codex","sid":"c-1","cwd":"/tmp","ts":\#(base + 5),"ntype":null,"pid":4242}"#,
            #"{"ev":"stop","agent":"gemini","sid":"g-1","cwd":"/tmp","ts":\#(base + 6),"ntype":null,"pid":4343}"#,
            #"{"ev":"stop","agent":"claude","sid":"x-1","cwd":"/tmp","ts":\#(base + 7),"ntype":null,"pid":1}"#,
            #"{"ev":"stop","agent":"future-tool","sid":"f-1","cwd":"/tmp","ts":\#(base + 8),"ntype":null,"pid":2}"#
        ]
        try? (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        let tail = EventsTail(path: path)
        tail.poll()
        t.expect("서브에이전트 이름이 든 subagent_invoke를 Claude 이벤트로 읽음", tail.subagentInvokes["s-claude"]?.count == 2)
        t.expect("도구 이름과 같은 서브에이전트 이름도 pid가 없으면 Claude 이벤트", tail.subagentInvokes["s-named"]?.count == 1)
        t.expect("agent가 null인 subagent_stop을 읽음", tail.subagentStops["s-claude"]?.count == 1)
        t.expect("Claude stop 이벤트를 읽음", tail.last["s-claude"]?.ev == "stop")
        t.expect("Codex 이벤트는 도구 표에 들어감", tail.agents.records[AgentSessionTable.key(.codex, "c-1")]?.state == .working)
        t.expect("Gemini 이벤트는 도구 표에 들어감", tail.agents.records[AgentSessionTable.key(.gemini, "g-1")]?.state == .idle)
        t.expect("도구 이벤트는 Claude 표에 섞이지 않음", tail.last["c-1"] == nil && tail.last["g-1"] == nil)
        t.expect("agent가 claude인 pid 줄은 어느 표에도 넣지 않음", tail.last["x-1"] == nil && tail.agents.records[AgentSessionTable.key(.claude, "x-1")] == nil)
        t.expect("모르는 도구의 pid 줄은 어느 표에도 넣지 않음", tail.last["f-1"] == nil && tail.agents.records.count == 2)
        return t.finish("events-tail")
    }
}
