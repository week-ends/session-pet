import Foundation

/// 대화 기록(jsonl)에서 뽑은 값.
struct TranscriptSnapshot: Sendable {
    var customTitle: String?
    var aiTitle: String?
    var firstPrompt: String?
    var activity: String?
    var lastEntry: String?
}

struct TranscriptResult: Sendable {
    var snapshot: TranscriptSnapshot?
    var modified: Date?
    var warning: String?
    var path: String?
    var size: UInt64 = 0
}

/// cwd를 대화 기록 폴더 이름으로 바꾼다. `/`와 `.`이 `-`가 된다.
func cwdToProjectDir(_ cwd: String) -> String {
    var out = ""
    for ch in cwd {
        if ch == "/" || ch == "." {
            out.append("-")
        } else {
            out.append(ch)
        }
    }
    return out
}

/// 세션별 jsonl 파싱 결과 캐시. mtime과 size가 같으면 이전 결과를 그대로 쓴다.
/// 파일은 끝부분과 앞부분 256KB만 읽는다. 호출은 백그라운드 스캔 스레드에서만 한다.
final class TranscriptCache: @unchecked Sendable {
    static let chunk: UInt64 = 256 * 1024

    private struct Key: Equatable {
        var mtime: TimeInterval
        var size: UInt64
    }

    private struct Entry {
        var key: Key
        var result: TranscriptResult
    }

    private struct Head {
        var customTitle: String?
        var aiTitle: String?
        var prompts: [String] = []
        var complete: Bool
    }

    private let projectsDir: String
    private var entries: [String: Entry] = [:]
    private var heads: [String: Head] = [:]
    private var tailTitles: [String: (custom: String?, ai: String?)] = [:]
    private var paths: [String: String] = [:]

    init(projectsDir: String) {
        self.projectsDir = projectsDir
    }

    func result(sessionId: String, cwd: String) -> TranscriptResult {
        guard let path = locate(sessionId: sessionId, cwd: cwd) else {
            return TranscriptResult(snapshot: nil, modified: nil, warning: nil)
        }
        var st = stat()
        guard stat(path, &st) == 0 else {
            return TranscriptResult(snapshot: nil, modified: nil, warning: nil)
        }
        let mtime = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9
        let key = Key(mtime: mtime, size: UInt64(st.st_size))
        if let e = entries[sessionId], e.key == key {
            return e.result
        }
        var result = parse(sessionId: sessionId, path: path, size: key.size, modified: Date(timeIntervalSince1970: mtime))
        result.path = path
        result.size = key.size
        entries[sessionId] = Entry(key: key, result: result)
        return result
    }

    /// 세션 대화 기록 옆의 서브에이전트 기록 폴더 경로.
    func subagentsDir(sessionId: String, cwd: String) -> String? {
        guard let path = locate(sessionId: sessionId, cwd: cwd), path.hasSuffix(".jsonl") else { return nil }
        return String(path.dropLast(".jsonl".count)) + "/subagents"
    }

    private func locate(sessionId: String, cwd: String) -> String? {
        let fm = FileManager.default
        let direct = "\(projectsDir)/\(cwdToProjectDir(cwd))/\(sessionId).jsonl"
        if fm.fileExists(atPath: direct) {
            paths[sessionId] = direct
            return direct
        }
        if let cached = paths[sessionId], fm.fileExists(atPath: cached) {
            return cached
        }
        guard let dirs = try? fm.contentsOfDirectory(atPath: projectsDir) else { return nil }
        for d in dirs {
            let p = "\(projectsDir)/\(d)/\(sessionId).jsonl"
            if fm.fileExists(atPath: p) {
                paths[sessionId] = p
                return p
            }
        }
        return nil
    }

    private func read(path: String, offset: UInt64, length: UInt64) throws -> Data {
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        return try handle.read(upToCount: Int(length)) ?? Data()
    }

    private func parse(sessionId: String, path: String, size: UInt64, modified: Date) -> TranscriptResult {
        var snap = TranscriptSnapshot()
        var warning: String?
        do {
            var head = heads[sessionId] ?? Head(complete: false)
            if !head.complete || head.prompts.isEmpty && size < Self.chunk {
                let data = try read(path: path, offset: 0, length: min(size, Self.chunk))
                head = scanHead(data: data, truncated: size > Self.chunk)
                head.complete = size >= Self.chunk
                heads[sessionId] = head
            }

            let start = size > Self.chunk ? size - Self.chunk : 0
            let data = try read(path: path, offset: start, length: Self.chunk)
            let tail = scanTail(data: data, dropFirstPartial: start > 0)
            if tail.attempts >= 3 && tail.failures == tail.attempts {
                warning = "대화 기록을 해석하지 못했어요"
                petLog("jsonl 해석 실패 sid=\(sessionId) attempts=\(tail.attempts)")
            }
            if tail.custom != nil || tail.ai != nil {
                tailTitles[sessionId] = (tail.custom ?? tailTitles[sessionId]?.custom, tail.ai ?? tailTitles[sessionId]?.ai)
            }
            let titles = tailTitles[sessionId]
            snap.customTitle = titles?.custom ?? head.customTitle
            snap.aiTitle = titles?.ai ?? head.aiTitle
            snap.firstPrompt = TranscriptCache.pickPrompt(head.prompts)
            snap.activity = tail.activity
            snap.lastEntry = tail.lastEntry
        } catch {
            warning = "대화 기록을 읽지 못했어요"
            petLog("jsonl 읽기 실패 sid=\(sessionId) path=\(path): \(error.localizedDescription)")
        }
        return TranscriptResult(snapshot: snap, modified: modified, warning: warning)
    }

    private func lines(of data: Data, dropFirstPartial: Bool, dropLastPartial: Bool) -> [Data] {
        var out: [Data] = []
        var start = data.startIndex
        var isFirst = true
        for i in data.indices where data[i] == 0x0A {
            if !(isFirst && dropFirstPartial) && i > start {
                out.append(data.subdata(in: start..<i))
            }
            isFirst = false
            start = i + 1
        }
        if isFirst && dropFirstPartial { return out }
        if !dropLastPartial && start < data.endIndex {
            out.append(data.subdata(in: start..<data.endIndex))
        }
        return out
    }

    private func json(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    private static let userMarker = Data("\"type\":\"user\"".utf8)
    private static let assistantMarker = Data("\"type\":\"assistant\"".utf8)
    private static let aiTitleMarker = Data("\"type\":\"ai-title\"".utf8)
    private static let customTitleMarker = Data("\"type\":\"custom-title\"".utf8)

    private func scanHead(data: Data, truncated: Bool) -> Head {
        var head = Head(complete: false)
        for line in lines(of: data, dropFirstPartial: false, dropLastPartial: truncated) {
            if line.range(of: Self.aiTitleMarker) != nil, let o = json(line), let t = o["aiTitle"] as? String {
                head.aiTitle = t
            } else if line.range(of: Self.customTitleMarker) != nil, let o = json(line), let t = o["customTitle"] as? String {
                head.customTitle = t
            } else if head.prompts.count < 12, line.range(of: Self.userMarker) != nil, let o = json(line),
                      let p = Self.humanPrompt(o) {
                head.prompts.append(p)
            }
        }
        return head
    }

    private struct Tail {
        var custom: String?
        var ai: String?
        var activity: String?
        var lastEntry: String?
        var attempts = 0
        var failures = 0
    }

    private func scanTail(data: Data, dropFirstPartial: Bool) -> Tail {
        var tail = Tail()
        let all = lines(of: data, dropFirstPartial: dropFirstPartial, dropLastPartial: true)
        for line in all.reversed() {
            let isAssistant = line.range(of: Self.assistantMarker) != nil
            let isAI = line.range(of: Self.aiTitleMarker) != nil
            let isCustom = line.range(of: Self.customTitleMarker) != nil
            let wantActivity = isAssistant && tail.activity == nil
            let wantAI = isAI && tail.ai == nil
            let wantCustom = isCustom && tail.custom == nil
            guard wantActivity || wantAI || wantCustom else { continue }
            tail.attempts += 1
            guard let o = json(line) else {
                tail.failures += 1
                continue
            }
            if wantAI { tail.ai = o["aiTitle"] as? String }
            if wantCustom { tail.custom = o["customTitle"] as? String }
            if wantActivity, (o["isSidechain"] as? Bool) != true, let a = Self.summarizeAssistant(o) {
                tail.activity = a.text
                tail.lastEntry = a.raw
            }
            if tail.activity != nil && tail.ai != nil && tail.custom != nil { break }
        }
        return tail
    }

    private static let noise = ["<system-reminder", "<command-", "<local-command", "<task-notification", "<bash-", "[Request interrupted", "Caveat:"]

    private static func humanPrompt(_ o: [String: Any]) -> String? {
        if (o["isMeta"] as? Bool) == true || (o["isSidechain"] as? Bool) == true { return nil }
        if let origin = o["origin"] as? [String: Any], let kind = origin["kind"] as? String, kind != "human" { return nil }
        guard let msg = o["message"] as? [String: Any] else { return nil }
        var text = ""
        if let s = msg["content"] as? String {
            text = s
        } else if let blocks = msg["content"] as? [[String: Any]] {
            for b in blocks {
                if (b["type"] as? String) == "tool_result" { return nil }
                if (b["type"] as? String) == "text", let t = b["text"] as? String { text += t + "\n" }
            }
        }
        text = stripPasteTags(text).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        for n in noise where text.hasPrefix(n) { return nil }
        if text.hasPrefix("<") { return nil }
        return text
    }

    private static func stripPasteTags(_ s: String) -> String {
        guard s.contains("<pasted_content") || s.contains("</pasted_content") else { return s }
        let pattern = "</?pasted_content[^>]*>"
        return s.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
    }

    private static let throwaway: Set<String> = [
        "ㅇㅇ", "ㅇㅋ", "ㄱㄱ", "ㅎㅇ", "응", "네", "넹", "예", "그래", "좋아", "진행", "진행해", "진행해줘", "계속", "계속해", "계속해줘",
        "해줘", "고고", "맞아", "확인", "ok", "okay", "go", "yes", "y", "continue", "proceed", "next", "다음", "ㅇ", "ㄱ", "해", "해봐"
    ]

    private static func meaningful(_ prompt: String) -> Bool {
        let flat = flatten(prompt)
        let trimmed = flat.trimmingCharacters(in: CharacterSet(charactersIn: " .!?~,"))
        if trimmed.count < 6 { return false }
        if throwaway.contains(trimmed.lowercased()) { return false }
        let letters = trimmed.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        return letters >= 4
    }

    /// 첫 번째로 의미 있는 프롬프트를 고른다. 모두 의미가 없으면 첫 프롬프트를 쓴다.
    static func pickPrompt(_ prompts: [String]) -> String? {
        if let good = prompts.first(where: meaningful) { return good }
        return prompts.first
    }

    static func flatten(_ s: String) -> String {
        s.split(whereSeparator: { $0.isNewline || $0 == "\t" }).joined(separator: " ")
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    private static func summarizeAssistant(_ o: [String: Any]) -> (text: String, raw: String)? {
        guard let msg = o["message"] as? [String: Any] else { return nil }
        if let s = msg["content"] as? String, let line = firstLine(s) { return (clip(line), "text") }
        guard let blocks = msg["content"] as? [[String: Any]] else { return nil }
        for b in blocks.reversed() {
            switch b["type"] as? String {
            case "tool_use":
                let name = b["name"] as? String ?? "tool"
                let input = b["input"] as? [String: Any] ?? [:]
                return (clip(describeTool(name: name, input: input)), "tool_use:\(name)")
            case "text":
                if let t = b["text"] as? String, let line = firstLine(t) { return (clip(line), "text") }
            default:
                continue
            }
        }
        return nil
    }

    private static func firstLine(_ s: String) -> String? {
        for raw in s.split(whereSeparator: { $0.isNewline }) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("```") || line.allSatisfy({ "-=*_|".contains($0) }) { continue }
            while let f = line.first, f == "#" || f == ">" || f == "-" || f == "*" { line.removeFirst() }
            line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { return line }
        }
        return nil
    }

    /// 활동 문구 최대 글자 수. 넘으면 잘라서 말줄임표를 붙인다.
    static let activityLimit = 80

    /// 공백을 정리하고 `limit`자를 넘으면 잘라 말줄임표를 붙인다.
    static func clip(_ s: String, limit: Int = activityLimit) -> String {
        let t = flatten(s)
        guard t.count > limit else { return t }
        return String(t.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// 알 수 없는 도구에서 활동 문구로 먼저 고르는 입력 키. 앞에 있을수록 우선한다.
    private static let readableKeys = ["query", "url", "path", "file_path", "name", "title", "pattern", "question", "jql", "cql", "searchText", "keywords", "element", "text"]

    /// 원시 코드가 들어 있어 활동 문구로 쓰지 않는 입력 키.
    private static let codeKeys: Set<String> = ["code", "script", "function", "source", "body", "content", "javascript", "js", "html", "css", "patch", "diff"]

    private static func isIdentifierKey(_ k: String) -> Bool {
        k == "id" || k.hasSuffix("Id") || k.hasSuffix("_id") || k.hasSuffix("ID")
    }

    private static func describeTool(name: String, input: [String: Any]) -> String {
        var display = name
        if name.hasPrefix("mcp__") {
            let parts = name.components(separatedBy: "__")
            if parts.count >= 3 { display = parts[2] }
        }
        func str(_ k: String) -> String? {
            guard let v = input[k] as? String else { return nil }
            let t = flatten(v)
            return t.isEmpty ? nil : t
        }
        func base(_ k: String) -> String? {
            str(k).map { ($0 as NSString).lastPathComponent }
        }
        func firstLineOf(_ k: String) -> String? {
            guard let v = input[k] as? String else { return nil }
            return v.split(whereSeparator: { $0.isNewline })
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }
        }
        var detail: String?
        if name == "AskUserQuestion" {
            let questions = input["questions"] as? [[String: Any]]
            let q = (questions?.first?["question"] as? String).map(flatten) ?? ""
            detail = q.isEmpty ? "질문 대기" : q
        } else if let d = str("description") {
            detail = d
        } else {
            switch name {
            case "Bash": detail = firstLineOf("command")
            case "Read", "Edit", "Write", "MultiEdit": detail = base("file_path")
            case "NotebookEdit": detail = base("notebook_path")
            case "Grep", "Glob": detail = str("pattern")
            case "WebFetch": detail = str("url")
            case "WebSearch": detail = str("query")
            case "Agent", "Task": detail = str("prompt")
            case "TodoWrite": detail = "할 일 갱신"
            default:
                detail = readableKeys.lazy.compactMap { k in
                    k == "path" || k == "file_path" ? base(k) : str(k)
                }.first
                if detail == nil {
                    detail = input.keys.sorted()
                        .filter { !codeKeys.contains($0) && !isIdentifierKey($0) }
                        .lazy.compactMap { firstLineOf($0) }.first
                }
            }
        }
        guard let d = detail, !d.isEmpty else { return display }
        return clip("\(display) · \(d)")
    }
}
