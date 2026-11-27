import Foundation

/// 문제 신고. 진단 정보를 한 번 더 가려 커뮤니티 서버 `/problem-report`로 보낸다. 화면과 명령줄이 같이 쓴다.
enum ProblemReport {
    static let noteLimit = 2000
    static let contactLimit = 100
    static let diagnosticsLimit = 64 * 1024
    static let truncatedMark = "…(64KB를 넘어 뒷부분을 뺐어요)"

    /// 서버로 보내는 본문. 필드 이름은 서버 규격과 같다.
    struct Payload: Encodable {
        var appVersion: String
        var macOS: String
        var arch: String
        var diagnostics: String
        var note: String
        var contact: String
    }

    /// 서버 주소가 아직 자리표시 값이면 보낼 수 없는 이유를 돌려준다.
    static var placeholderProblem: String? {
        CommunityStore.isPlaceholder ? "문제 신고를 받을 서버 주소가 아직 정해지지 않았어요" : nil
    }

    /// 입력이 서버 규격에 맞는지 확인하고 틀린 곳의 문구를 돌려준다. 글자 수는 서버와 같이 유니코드 코드 포인트로 센다.
    static func problem(note: String, contact: String) -> String? {
        if trimmed(note).unicodeScalars.count > noteLimit { return "설명은 \(noteLimit)자까지 적을 수 있어요" }
        let c = trimmed(contact)
        if c.unicodeScalars.count > contactLimit { return "연락처는 \(contactLimit)자까지 적을 수 있어요" }
        if c.contains(where: \.isNewline) { return "연락처는 한 줄로 적어 주세요" }
        return nil
    }

    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 진단 정보를 모아 가리고 64KB 안으로 맞춘다. 몇 초 걸릴 수 있어 메인 스레드 밖에서 부른다.
    static func prepareDiagnostics(home: String = NSHomeDirectory()) -> String {
        fit(scrub(Diagnostics.report(home: home), home: home))
    }

    private static let extraRules: [(NSRegularExpression, String)] = {
        let patterns: [(String, String)] = [
            ("(?i)\\b(password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|client[_-]?secret)(\\s*[:=]\\s*)\"?[^\\s\"',;]+\"?", "$1$2<가림>"),
            ("\\bsk-[A-Za-z0-9_\\-]{8,}", "<가림>"),
            ("\\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})", "<가림>"),
            ("\\bxox[abprs]-[A-Za-z0-9\\-]{10,}", "<가림>"),
            ("\\bAKIA[0-9A-Z]{16}\\b", "<가림>"),
            ("(?<![0-9A-Za-z])[0-9A-Fa-f]{32,}(?![0-9A-Za-z])", "<가림>")
        ]
        return patterns.compactMap { p in (try? NSRegularExpression(pattern: p.0)).map { ($0, p.1) } }
    }()

    private static let base64Like = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9+/_\\-])[A-Za-z0-9+/_\\-]{32,}={0,2}")

    /// 보내기 직전의 두 번째 거르기. `Diagnostics.sanitize`에 더해 이 Mac의 사용자 이름, 키=값 형태의 비밀값,
    /// 알려진 토큰 접두어(sk-, ghp_, xox*-, AKIA), 32자 이상 hex, 숫자·대문자·소문자가 섞인 32자 이상 base64 형태를 가린다.
    /// 이미 가린 글에 다시 걸어도 결과가 같다.
    static func scrub(_ text: String, home: String = NSHomeDirectory(),
                      userNames: [String] = [NSUserName(), NSFullUserName()]) -> String {
        var out = Diagnostics.sanitize(text, home: home)
        for name in userNames.map(trimmed) where name.count >= 3 {
            let pattern = "(?<![A-Za-z0-9_\\-])" + NSRegularExpression.escapedPattern(for: name) + "(?![A-Za-z0-9_\\-])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "<사용자>")
        }
        for (regex, template) in extraRules {
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: template)
        }
        guard let base64Like else { return out }
        let ns = out as NSString
        let matches = base64Like.matches(in: out, range: NSRange(location: 0, length: ns.length))
        let masked = NSMutableString(string: out)
        for m in matches.reversed() {
            let word = ns.substring(with: m.range)
            let mixed = word.contains(where: \.isNumber) && word.contains(where: \.isUppercase) && word.contains(where: \.isLowercase)
            if mixed { masked.replaceCharacters(in: m.range, with: "<가림>") }
        }
        return masked as String
    }

    /// UTF-8 64KB를 넘으면 줄 단위로 뒤를 자르고 표시를 붙인다.
    static func fit(_ text: String) -> String {
        guard text.utf8.count > diagnosticsLimit else { return text }
        let budget = diagnosticsLimit - truncatedMark.utf8.count
        var out = ""
        var used = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let n = line.utf8.count + 1
            if used + n > budget { break }
            out += line + "\n"
            used += n
        }
        return out + truncatedMark
    }

    /// 복사로 대신할 때 클립보드에 넣는 글. 설명이 있으면 앞에 붙인다.
    static func clipboardText(note: String, diagnostics: String) -> String {
        let n = trimmed(note)
        return n.isEmpty ? diagnostics : "무슨 일이 있었나요:\n\(n)\n\n\(diagnostics)"
    }

    /// 서버가 돌려준 접수 번호 형식.
    static func isValidId(_ id: String) -> Bool {
        id.range(of: #"^\d{8}T\d{6}Z-[a-z0-9]{10}$"#, options: .regularExpression) != nil
    }

    /// 신고를 보낸다. 진단 정보는 보내기 직전에 한 번 더 가린다. 성공하면 접수 번호를 돌려준다. completion은 임의의 큐에서 불린다.
    static func send(note: String, contact: String, diagnostics: String,
                     completion: @escaping @Sendable (Result<String, CommunityApiError>) -> Void) {
        if let why = placeholderProblem {
            completion(.failure(CommunityApiError(status: 0, code: nil, text: why)))
            return
        }
        let payload = Payload(appVersion: UpdateKit.runningVersion, macOS: Diagnostics.osVersion(), arch: Diagnostics.hardwareArch(),
                              diagnostics: fit(scrub(diagnostics)), note: trimmed(note), contact: trimmed(contact))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let body = try? encoder.encode(payload) else {
            completion(.failure(CommunityApiError(status: 0, code: nil, text: "보낼 내용을 만들지 못했어요")))
            return
        }
        CommunityClient.send(path: "problem-report", body: body, contentType: "application/json", bearer: nil, progress: { _ in }) { result in
            switch result {
            case .failure(let error):
                UpdateKit.log("문제 신고 실패: \(error.code ?? "-") HTTP \(error.status)")
                completion(.failure(error))
            case .success(let data):
                struct Reply: Decodable { var id: String }
                guard let reply = try? JSONDecoder().decode(Reply.self, from: data), isValidId(reply.id) else {
                    completion(.failure(CommunityApiError(status: 200, code: nil, text: "서버 응답을 읽지 못했어요")))
                    return
                }
                UpdateKit.log("문제 신고 접수: \(reply.id)")
                completion(.success(reply.id))
            }
        }
    }
}

/// 문제 신고 명령줄 모드. `--report-problem [--note 설명] [--contact 연락처]`. 해당 인자가 없으면 nil을 돌려준다.
enum ProblemReportCli {
    static func run(_ args: [String]) -> Int32? {
        if UpdateKit.testHooksEnabled, args.contains("--test-scrub") {
            let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            print(ProblemReport.scrub(input), terminator: "")
            return 0
        }
        guard args.contains("--report-problem") else { return nil }
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), args.count > i + 1, !args[i + 1].hasPrefix("--") else { return nil }
            return args[i + 1]
        }
        if let why = ProblemReport.placeholderProblem {
            print("보내지 않음: \(why)")
            print("서버를 배포한 뒤 Info.plist의 SPCommunityStoreURL을 실제 주소로 넣어 다시 빌드하거나, 시험할 때는 환경변수 \(CommunityStore.envKey)로 주소를 지정해 주세요")
            print("진단 정보 내용은 --diagnostics 로 볼 수 있어요")
            return 1
        }
        let note = value("--note") ?? ""
        let contact = value("--contact") ?? ""
        if let why = ProblemReport.problem(note: note, contact: contact) {
            print("실패: \(why)")
            return 1
        }
        let diagnostics = ProblemReport.prepareDiagnostics()
        print("서버: \(CommunityStore.feedBase.absoluteString)")
        print("보낼 진단 정보 \(diagnostics.utf8.count)바이트. 경로의 사용자 이름, 이메일, 토큰 형태 문자열은 가렸어요")
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox<String>()
        ProblemReport.send(note: note, contact: contact, diagnostics: diagnostics) { result in
            box.set(result)
            done.signal()
        }
        done.wait()
        switch box.value {
        case .success(let id):
            print("접수 번호: \(id)")
            return 0
        case .failure(let error):
            print("실패: \(error.text)")
            return 1
        case nil:
            print("실패: 응답 없음")
            return 1
        }
    }
}
