import CryptoKit
import Foundation

/// 요약 대상 세션 한 건의 입력.
struct SummaryInput: Sendable {
    var sessionId: String
    var title: String
    var path: String
    var size: UInt64
    var mtime: TimeInterval
}

/// jsonl 끝부분에서 사람 요청과 assistant 텍스트만 뽑아 요약 입력 문자열을 만든다.
enum ConversationText {
    private static let tailBytes: UInt64 = 256 * 1024

    struct Item {
        var human: Bool
        var text: String
    }

    static func items(path: String) -> [Item] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > tailBytes ? size - tailBytes : 0
        try? handle.seek(toOffset: start)
        guard var data = try? handle.readToEnd() else { return [] }
        if start > 0, let nl = data.firstIndex(of: 0x0A) {
            data = data.subdata(in: (nl + 1)..<data.endIndex)
        }
        var out: [Item] = []
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let type = o["type"] as? String,
                  let message = o["message"] as? [String: Any] else { continue }
            if type == "user" {
                guard (o["origin"] as? [String: Any])?["kind"] as? String == "human" else { continue }
                var text = ""
                if let s = message["content"] as? String {
                    text = s
                } else if let blocks = message["content"] as? [[String: Any]] {
                    text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
                }
                text = clean(text)
                if text.isEmpty || text.hasPrefix("<command-") || text.hasPrefix("<local-command") { continue }
                out.append(Item(human: true, text: text))
            } else if type == "assistant" {
                guard let blocks = message["content"] as? [[String: Any]] else { continue }
                let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                    .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { continue }
                if let last = out.last, !last.human {
                    out[out.count - 1].text += "\n" + text
                } else {
                    out.append(Item(human: false, text: text))
                }
            }
        }
        return out
    }

    private static func clean(_ s: String) -> String {
        var t = s
        while let a = t.range(of: "<system-reminder>"), let b = t.range(of: "</system-reminder>", range: a.upperBound..<t.endIndex) {
            t.removeSubrange(a.lowerBound..<b.upperBound)
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func shorten(_ s: String, head: Int, tail: Int) -> String {
        if s.count <= head + tail { return s }
        return String(s.prefix(head)) + " … " + String(s.suffix(tail))
    }

    /// 최신 항목부터 거꾸로 채워 UTF-8 기준 `maxBytes` 안으로 맞춘다.
    static func build(path: String, maxBytes: Int = 8192) -> String {
        let all = items(path: path)
        var picked: [String] = []
        var used = 0
        for item in all.reversed() {
            let body = item.human ? shorten(item.text, head: 700, tail: 0) : shorten(item.text, head: 500, tail: 1000)
            let line = (item.human ? "사람: " : "Claude: ") + body
            let bytes = line.utf8.count + 2
            if used + bytes > maxBytes {
                if picked.isEmpty { picked.append(String(line.prefix(maxBytes / 3))) }
                break
            }
            picked.append(line)
            used += bytes
        }
        return picked.reversed().joined(separator: "\n\n")
    }
}

/// 세션별 상황 요약을 `claude -p`로 만들고 파일로 캐시한다. 동시에 한 건만 돌린다.
///
/// 재귀 방지: 요약 프로세스는 전용 폴더에서 `--no-session-persistence`, 설정 소스 없음으로 실행하므로
/// 세션 파일, 대화 기록, 훅 이벤트를 남기지 않는다. 스캐너는 그 폴더의 세션을 목록에서 뺀다.
final class SummaryService: @unchecked Sendable {
    private struct CacheEntry: Codable {
        var size: UInt64
        var mtime: Double
        var inputHash: String
        var summary: SessionSummary
        var generatedAt: Double
    }

    private struct Failure {
        var size: UInt64
        var mtime: Double
        var at: Date
    }

    static let timeout: TimeInterval = 20
    static let retryAfter: TimeInterval = 600

    let workDir: String
    private let cacheDir: String
    private let usagePath: String
    private let claudePath: String?
    private let enabled: Bool
    private let lock = NSLock()
    private var entries: [String: CacheEntry] = [:]
    private var loaded = Set<String>()
    private var queued: [SummaryInput] = []
    private var queuedIds = Set<String>()
    private var inFlight: String?
    private var failures: [String: Failure] = [:]
    private var draining = false
    private var dayKey = ""
    private var dayCalls = 0
    private let worker = DispatchQueue(label: "SessionPet.summary", qos: .utility)
    var onUpdate: (@Sendable () -> Void)?

    init(home: String = NSHomeDirectory(), enabled: Bool = true) {
        let base = "\(home)/.claude/session-pet"
        workDir = "\(base)/summarizer"
        cacheDir = "\(base)/cache"
        usagePath = "\(base)/cache/usage.log"
        self.enabled = enabled
        claudePath = Self.locateClaude(home: home)
        if enabled && claudePath == nil { petLog("claude CLI를 찾지 못해 요약 없이 동작") }
        try? FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)
        dayKey = Self.today()
        dayCalls = Self.countLines(path: usagePath, prefix: dayKey)
    }

    private static func today() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private static func countLines(path: String, prefix: String) -> Int {
        guard let s = try? String(contentsOfFile: path, encoding: .utf8) else { return 0 }
        return s.split(separator: "\n").filter { $0.hasPrefix(prefix) }.count
    }

    /// 요약에 쓸 claude CLI 경로. `SESSIONPET_CLAUDE_PATH`가 있으면 그 경로만 본다. 못 찾으면 요약 없이 동작한다.
    private static func locateClaude(home: String) -> String? {
        let fm = FileManager.default
        if let forced = ProcessInfo.processInfo.environment["SESSIONPET_CLAUDE_PATH"] {
            return fm.isExecutableFile(atPath: forced) ? forced : nil
        }
        return ClaudeCodeLocator.find(home: home)
    }

    private func cachePath(_ sid: String) -> String { "\(cacheDir)/\(sid).json" }

    private func entry(_ sid: String) -> CacheEntry? {
        if !loaded.contains(sid) {
            loaded.insert(sid)
            if let d = FileManager.default.contents(atPath: cachePath(sid)),
               let e = try? JSONDecoder().decode(CacheEntry.self, from: d) {
                entries[sid] = e
            }
        }
        return entries[sid]
    }

    private func matches(_ e: CacheEntry, size: UInt64, mtime: Double) -> Bool {
        e.size == size && abs(e.mtime - mtime) < 0.001
    }

    /// 현재 jsonl 상태에 맞는 요약과 진행 상태를 돌려 준다.
    func status(sessionId: String, size: UInt64, mtime: TimeInterval) -> (SessionSummary?, SummaryStatus) {
        lock.lock()
        defer { lock.unlock() }
        if let e = entry(sessionId), matches(e, size: size, mtime: mtime) { return (e.summary, .ready) }
        if queuedIds.contains(sessionId) || inFlight == sessionId { return (nil, .pending) }
        if let f = failures[sessionId], f.size == size, abs(f.mtime - mtime) < 0.001,
           Date().timeIntervalSince(f.at) < Self.retryAfter { return (nil, .failed) }
        return (nil, .none)
    }

    /// 요약이 필요하면 대기열에 넣는다.
    func consider(_ input: SummaryInput) {
        guard enabled, claudePath != nil else { return }
        lock.lock()
        if let e = entry(input.sessionId), matches(e, size: input.size, mtime: input.mtime) {
            lock.unlock()
            return
        }
        if queuedIds.contains(input.sessionId) || inFlight == input.sessionId {
            lock.unlock()
            return
        }
        if let f = failures[input.sessionId], f.size == input.size, abs(f.mtime - input.mtime) < 0.001,
           Date().timeIntervalSince(f.at) < Self.retryAfter {
            lock.unlock()
            return
        }
        queued.append(input)
        queuedIds.insert(input.sessionId)
        let start = !draining
        draining = true
        lock.unlock()
        if start { worker.async { [self] in drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            guard !queued.isEmpty else {
                draining = false
                lock.unlock()
                return
            }
            let input = queued.removeFirst()
            queuedIds.remove(input.sessionId)
            inFlight = input.sessionId
            lock.unlock()

            let ok = generate(input)

            lock.lock()
            inFlight = nil
            if !ok {
                failures[input.sessionId] = Failure(size: input.size, mtime: input.mtime, at: Date())
            } else {
                failures[input.sessionId] = nil
            }
            lock.unlock()
            onUpdate?()
        }
    }

    /// 동기 실행. 검증용 CLI에서 사용한다. 조건 검사 없이 강제로 만든다.
    func generateNow(_ input: SummaryInput) -> (summary: SessionSummary?, usage: String) {
        lock.lock()
        inFlight = input.sessionId
        lock.unlock()
        let ok = generate(input)
        lock.lock()
        inFlight = nil
        let e = entries[input.sessionId]
        lock.unlock()
        return (ok ? e?.summary : nil, lastUsage)
    }

    private(set) var lastUsage = ""

    private func generate(_ input: SummaryInput) -> Bool {
        var st = stat()
        guard stat(input.path, &st) == 0 else { return false }
        let size = UInt64(st.st_size)
        let mtime = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9

        let text = ConversationText.build(path: input.path)
        guard !text.isEmpty else {
            petLog("요약 입력이 비어 있음: \(input.sessionId.prefix(8))")
            return false
        }
        let hash = SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()

        lock.lock()
        let cached = entry(input.sessionId)
        lock.unlock()
        if let c = cached, c.inputHash == hash {
            save(input.sessionId, CacheEntry(size: size, mtime: mtime, inputHash: hash, summary: c.summary, generatedAt: c.generatedAt))
            return true
        }

        let started = Date()
        guard let run = runClaude(title: input.title, text: text) else {
            logUsage(sid: input.sessionId, ok: false, usage: nil, ms: Int(Date().timeIntervalSince(started) * 1000))
            return false
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        logUsage(sid: input.sessionId, ok: run.summary != nil, usage: run.usage, ms: ms)
        guard let summary = run.summary else { return false }
        save(input.sessionId, CacheEntry(size: size, mtime: mtime, inputHash: hash, summary: summary, generatedAt: Date().timeIntervalSince1970))
        return true
    }

    private func save(_ sid: String, _ e: CacheEntry) {
        lock.lock()
        entries[sid] = e
        loaded.insert(sid)
        lock.unlock()
        if let d = try? JSONEncoder().encode(e) {
            try? d.write(to: URL(fileURLWithPath: cachePath(sid)), options: .atomic)
        }
    }

    private struct Usage {
        var input = 0
        var cacheCreate = 0
        var cacheRead = 0
        var output = 0
        var cost = 0.0
    }

    private static let systemPrompt = """
    당신은 개발 세션 상태 요약기입니다. 대화 기록을 읽고 정확히 3줄만 출력합니다. 다른 말은 쓰지 않습니다.
    형식은 아래와 같습니다.
    상황: 무엇을 어디까지 했는지
    걸림: 기다리거나 막힌 것(없으면 '없음')
    다음: 사용자가 다음에 할 일
    규칙: 각 줄은 한국어로 공백 포함 25자 이내입니다. 넘으면 핵심만 남기고 줄입니다. 명사형이나 짧은 구로 끝내고 마침표를 붙이지 않습니다. 기록에 없는 사실은 쓰지 않습니다. 모르면 '불명'이라고 씁니다. 줄표(—)와 이모지를 쓰지 않습니다.
    판단 기준: 기록의 마지막 Claude 응답이 현재 상태입니다. 상황은 마지막 응답 시점까지 실제로 끝낸 일입니다. 초안, 제안, 계획, 질문은 끝낸 일로 쓰지 않습니다. 다음은 마지막 응답이 사용자에게 요청하거나 제안한 일(승인, 확인, 결정 등)을 우선하고, 없으면 마지막 응답이 말한 후속 작업을 씁니다. 숫자와 식별자는 기록에 나온 그대로 씁니다.
    예시: 상황: PR 리뷰 반영 커밋 완료 / 걸림: CI 결과 대기 / 다음: green이면 머지 승인 요청
    """

    private func runClaude(title: String, text: String) -> (summary: SessionSummary?, usage: Usage?)? {
        guard let claudePath else { return nil }
        let prompt = "세션 제목: \(title)\n\n[대화 기록, 오래된 순]\n\(text)\n\n위 기록 기준으로 3줄 요약을 출력하세요."

        let p = Process()
        p.executableURL = URL(fileURLWithPath: claudePath)
        p.currentDirectoryURL = URL(fileURLWithPath: workDir)
        p.arguments = [
            "-p", "--model", "haiku", "--effort", "low", "--no-session-persistence", "--tools", "", "--disable-slash-commands",
            "--setting-sources", "", "--strict-mcp-config", "--output-format", "json", "--system-prompt", Self.systemPrompt
        ]
        var env = ProcessInfo.processInfo.environment
        for k in env.keys where k.hasPrefix("CLAUDE_CODE") || k == "CLAUDECODE" { env[k] = nil }
        env["PATH"] = "\(NSHomeDirectory())/.local/bin:/usr/local/bin:/usr/bin:/bin"
        p.environment = env
        let inPipe = Pipe()
        let outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice

        let buf = LockedData()
        outPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { buf.append(d) }
        }
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do {
            try p.run()
        } catch {
            petLog("claude 실행 실패: \(error.localizedDescription)")
            return nil
        }
        inPipe.fileHandleForWriting.write(Data(prompt.utf8))
        try? inPipe.fileHandleForWriting.close()

        if done.wait(timeout: .now() + Self.timeout) == .timedOut {
            p.terminate()
            _ = done.wait(timeout: .now() + 2)
            outPipe.fileHandleForReading.readabilityHandler = nil
            petLog("요약 시간 초과(\(Int(Self.timeout))초)")
            return nil
        }
        usleep(50_000)
        outPipe.fileHandleForReading.readabilityHandler = nil
        buf.append(outPipe.fileHandleForReading.availableData)

        guard let o = (try? JSONSerialization.jsonObject(with: buf.data)) as? [String: Any] else {
            petLog("요약 응답 해석 실패")
            return nil
        }
        var usage = Usage()
        if let u = o["usage"] as? [String: Any] {
            usage.input = u["input_tokens"] as? Int ?? 0
            usage.cacheCreate = u["cache_creation_input_tokens"] as? Int ?? 0
            usage.cacheRead = u["cache_read_input_tokens"] as? Int ?? 0
            usage.output = u["output_tokens"] as? Int ?? 0
        }
        usage.cost = o["total_cost_usd"] as? Double ?? 0
        guard o["is_error"] as? Bool != true, let result = o["result"] as? String else {
            petLog("요약 응답 오류")
            return (nil, usage)
        }
        return (Self.parse(result), usage)
    }

    static func parse(_ result: String) -> SessionSummary? {
        var map: [String: String] = [:]
        for raw in result.split(separator: "\n") {
            let line = raw.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
            for key in ["상황", "걸림", "다음"] where line.hasPrefix(key) {
                var rest = line.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
                guard rest.hasPrefix(":") || rest.hasPrefix("：") else { continue }
                rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
                map[key] = limit(rest)
            }
        }
        guard let s = map["상황"], let b = map["걸림"], let n = map["다음"], !s.isEmpty, !b.isEmpty, !n.isEmpty else { return nil }
        return SessionSummary(situation: s, blocker: b, next: n)
    }

    private static func limit(_ s: String) -> String {
        s.count > 40 ? String(s.prefix(39)) + "…" : s
    }

    private func logUsage(sid: String, ok: Bool, usage: Usage?, ms: Int) {
        lock.lock()
        let day = Self.today()
        if day != dayKey {
            dayKey = day
            dayCalls = 0
        }
        dayCalls += 1
        let calls = dayCalls
        lock.unlock()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let u = usage ?? Usage()
        let line = "\(f.string(from: Date())) sid=\(sid.prefix(8)) ok=\(ok ? 1 : 0) in=\(u.input) cache_create=\(u.cacheCreate) cache_read=\(u.cacheRead) out=\(u.output) cost_usd=\(String(format: "%.5f", u.cost)) ms=\(ms) day_calls=\(calls)\n"
        lastUsage = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if let h = FileHandle(forWritingAtPath: usagePath) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        } else {
            try? line.write(toFile: usagePath, atomically: true, encoding: .utf8)
        }
    }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ d: Data) {
        lock.lock()
        buffer.append(d)
        lock.unlock()
    }

    var data: Data {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}
