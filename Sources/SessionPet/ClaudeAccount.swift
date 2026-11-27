import Foundation

/// Claude Code에 로그인한 계정. 세션 목록 화면에만 쓰고 로그, 사용 통계, 진단 정보, 펫 툴팁에는 넣지 않는다.
struct ClaudeAccount: Equatable {
    let email: String
    let organization: String?

    /// 목록에 보이는 한 줄. 예: "계정 user@example.com · 조직명". 조직이 없으면 이메일만 보인다.
    var line: String {
        guard let organization else { return "계정 \(email)" }
        return "계정 \(email) · \(organization)"
    }

    /// 로그인 계정 유무만 알리는 진단 문구. 이메일과 조직 이름은 넣지 않는다.
    static func diagnosticsLine(_ account: ClaudeAccount?) -> String {
        account == nil ? "없음" : "확인됨"
    }
}

/// `~/.claude.json`의 `oauthAccount`에서 계정을 꺼낸다.
enum ClaudeAccountParser {
    static func parse(_ data: Data) -> ClaudeAccount? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let account = root["oauthAccount"] as? [String: Any],
              let email = clean(account["emailAddress"]) else { return nil }
        return ClaudeAccount(email: email, organization: clean(account["organizationName"]).flatMap { shownOrganization($0, email: email) })
    }

    /// 조직 이름에 이메일이 들어 있거나 "'s Organization"으로 끝나면 개인 계정 기본 이름이라 nil을 돌려 이메일이 두 번 보이지 않게 한다.
    static func shownOrganization(_ name: String, email: String) -> String? {
        if name.localizedCaseInsensitiveContains(email) { return nil }
        if name.hasSuffix("'s Organization") || name.hasSuffix("\u{2019}s Organization") { return nil }
        return name
    }

    static func parse(_ json: String) -> ClaudeAccount? {
        parse(Data(json.utf8))
    }

    private static func clean(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

/// 로그인 정보 파일을 읽는 캐시. 수정 시각과 크기가 그대로면 다시 읽지 않는다.
final class ClaudeAccountCache: @unchecked Sendable {
    static var defaultPath: String { NSHomeDirectory() + "/.claude.json" }

    private struct Stamp: Equatable {
        let modified: Date
        let size: Int
    }

    private let path: String
    private let lock = NSLock()
    private var stamp: Stamp?
    private var account: ClaudeAccount?
    private(set) var readCount = 0

    init(path: String = ClaudeAccountCache.defaultPath) {
        self.path = path
    }

    /// 파일이 없거나 계정 키가 없거나 읽을 수 없으면 nil.
    func load() -> ClaudeAccount? {
        lock.lock()
        defer { lock.unlock() }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date else {
            stamp = nil
            account = nil
            return nil
        }
        let current = Stamp(modified: modified, size: (attributes[.size] as? NSNumber)?.intValue ?? 0)
        if current == stamp { return account }
        readCount += 1
        stamp = current
        account = (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap(ClaudeAccountParser.parse)
        return account
    }
}

/// 세션 목록 안 구역과 사용량 블록의 자리.
enum ListSlot: Hashable {
    case usage
    case section(SessionState)
}

/// 사용량 블록을 "확인 필요" 구역 바로 아래에 두고, 그 구역이 없으면 맨 위에 둔다.
enum ListOrder {
    static func slots(states: [SessionState], usageVisible: Bool) -> [ListSlot] {
        var slots = states.map(ListSlot.section)
        guard usageVisible else { return slots }
        let index = states.firstIndex(of: .waiting).map { $0 + 1 } ?? 0
        slots.insert(.usage, at: index)
        return slots
    }
}

/// 계정 표시 점검(`--check-account`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 가짜 JSON 문자열과 임시 파일만 쓰고, 실제 `~/.claude.json`은 읽기 성공 여부만 출력한다.
enum ClaudeAccountCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }

        let both = ClaudeAccountParser.parse(#"{"numStartups": 3, "oauthAccount": {"emailAddress": "user@example.com", "organizationName": "예시 조직", "other": 1}}"#)
        expect("이메일과 조직", both == ClaudeAccount(email: "user@example.com", organization: "예시 조직"))
        expect("이메일과 조직 한 줄", both?.line == "계정 user@example.com · 예시 조직")

        let emailOnly = ClaudeAccountParser.parse(#"{"oauthAccount": {"emailAddress": "user@example.com"}}"#)
        expect("이메일만", emailOnly == ClaudeAccount(email: "user@example.com", organization: nil))
        expect("이메일만 한 줄", emailOnly?.line == "계정 user@example.com")

        expect("조직 이름에 이메일이 있으면 생략", ClaudeAccountParser.parse(#"{"oauthAccount": {"emailAddress": "user@example.com", "organizationName": "user@example.com's Organization"}}"#)?.organization == nil)
        expect("조직 이름에 이메일이 대소문자만 달라도 생략", ClaudeAccountParser.parse(#"{"oauthAccount": {"emailAddress": "User@Example.com", "organizationName": "user@example.com 팀"}}"#)?.organization == nil)
        expect("개인 계정 기본 조직 이름은 생략", ClaudeAccountParser.parse(#"{"oauthAccount": {"emailAddress": "user@example.com", "organizationName": "Jane Doe's Organization"}}"#)?.organization == nil)
        expect("개인 계정 기본 조직 이름은 생략하면 한 줄에 이메일만", ClaudeAccountParser.parse(#"{"oauthAccount": {"emailAddress": "user@example.com", "organizationName": "Jane Doe's Organization"}}"#)?.line == "계정 user@example.com")
        expect("곧은 따옴표가 아닌 아포스트로피도 생략", ClaudeAccountParser.parse("{\"oauthAccount\": {\"emailAddress\": \"user@example.com\", \"organizationName\": \"Jane\u{2019}s Organization\"}}")?.organization == nil)
        expect("Organization이 들어가도 개인 기본 이름이 아니면 유지", ClaudeAccountParser.parse(#"{"oauthAccount": {"emailAddress": "user@example.com", "organizationName": "Acme Organization"}}"#)?.organization == "Acme Organization")
        expect("조직이 공백이면 생략", ClaudeAccountParser.parse(#"{"oauthAccount": {"emailAddress": "user@example.com", "organizationName": "  "}}"#)?.organization == nil)
        expect("이메일 앞뒤 공백 제거", ClaudeAccountParser.parse(#"{"oauthAccount": {"emailAddress": " user@example.com "}}"#)?.email == "user@example.com")
        expect("oauthAccount 없음", ClaudeAccountParser.parse(#"{"numStartups": 3}"#) == nil)
        expect("이메일 없음", ClaudeAccountParser.parse(#"{"oauthAccount": {"organizationName": "예시 조직"}}"#) == nil)
        expect("이메일이 빈 문자열", ClaudeAccountParser.parse(#"{"oauthAccount": {"emailAddress": ""}}"#) == nil)
        expect("이메일이 문자열이 아님", ClaudeAccountParser.parse(#"{"oauthAccount": {"emailAddress": 7}}"#) == nil)
        expect("oauthAccount가 객체가 아님", ClaudeAccountParser.parse(#"{"oauthAccount": "user@example.com"}"#) == nil)
        expect("깨진 JSON", ClaudeAccountParser.parse(#"{"oauthAccount": {"emailAddress": "user@example.com""#) == nil)
        expect("빈 입력", ClaudeAccountParser.parse("") == nil)
        expect("배열 JSON", ClaudeAccountParser.parse("[1, 2]") == nil)

        let sample = ClaudeAccount(email: "user@example.com", organization: "예시 조직")
        expect("진단 문구 확인됨", ClaudeAccount.diagnosticsLine(sample) == "확인됨")
        expect("진단 문구 없음", ClaudeAccount.diagnosticsLine(nil) == "없음")
        expect("진단 문구에 이메일 없음", !ClaudeAccount.diagnosticsLine(sample).contains("@") && !ClaudeAccount.diagnosticsLine(sample).contains("example"))
        expect("진단 문구에 조직 없음", !ClaudeAccount.diagnosticsLine(sample).contains("예시 조직"))
        expect("문제 신고 가림에 이메일이 남지 않음", !ProblemReport.scrub("계정 user@example.com · 예시 조직").contains("user@example.com"))

        let waitingStates: [SessionState] = [.waiting, .working, .idle]
        expect("확인 필요가 있으면 그 바로 아래",
               ListOrder.slots(states: waitingStates, usageVisible: true) == [.section(.waiting), .usage, .section(.working), .section(.idle)])
        expect("확인 필요만 있어도 그 아래",
               ListOrder.slots(states: [.waiting], usageVisible: true) == [.section(.waiting), .usage])
        expect("확인 필요가 없으면 맨 위",
               ListOrder.slots(states: [.working, .idle], usageVisible: true) == [.usage, .section(.working), .section(.idle)])
        expect("완료만 있어도 맨 위",
               ListOrder.slots(states: [.idle], usageVisible: true) == [.usage, .section(.idle)])
        expect("세션이 없어도 사용량은 보임", ListOrder.slots(states: [], usageVisible: true) == [.usage])
        expect("사용량이 숨김이면 구역만",
               ListOrder.slots(states: waitingStates, usageVisible: false) == [.section(.waiting), .section(.working), .section(.idle)])

        let groups: [(SessionState, Int)] = [(.waiting, 1), (.working, 2)]
        let plain = ListMetrics.contentHeight(groups: groups, cap: 4000)
        let withUsage = ListMetrics.contentHeight(groups: groups, cap: 4000, usageLine: true)
        let withAccount = ListMetrics.contentHeight(groups: groups, cap: 4000, usageLine: true, accountLine: true)
        expect("사용량 줄 높이", withUsage - plain == ListMetrics.usage)
        expect("계정 줄 높이", withAccount - withUsage == ListMetrics.account)
        expect("사용량이 없으면 계정 줄도 높이를 더하지 않음",
               ListMetrics.contentHeight(groups: groups, cap: 4000, usageLine: false, accountLine: true) == plain)
        expect("빈 목록에도 사용량 줄 높이", ListMetrics.contentHeight(groups: [], usageLine: true) - ListMetrics.contentHeight(groups: []) == ListMetrics.usage)

        expect("계정 라벨 이메일과 조직", AccessibilityText.accountLabel(sample) == "Claude 계정 user@example.com, 예시 조직")
        expect("계정 라벨 이메일만", AccessibilityText.accountLabel(ClaudeAccount(email: "user@example.com", organization: nil)) == "Claude 계정 user@example.com")
        expect("사용량 라벨", AccessibilityText.usageLineLabel(items: ["5시간 81%", "주간 53%"]) == "Claude 사용량, 5시간 81%, 주간 53%")

        let dir = NSTemporaryDirectory() + "sessionpet-account-check-\(ProcessInfo.processInfo.processIdentifier)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/claude.json"
        let cache = ClaudeAccountCache(path: path)
        expect("파일이 없으면 nil", cache.load() == nil && cache.readCount == 0)
        func write(_ json: String, at date: Date) {
            try? Data(json.utf8).write(to: URL(fileURLWithPath: path))
            try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
        }
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        write(#"{"oauthAccount": {"emailAddress": "user@example.com", "organizationName": "예시 조직"}}"#, at: base)
        expect("처음 읽기", cache.load() == sample && cache.readCount == 1)
        expect("수정 시각이 같으면 다시 읽지 않음", cache.load() == sample && cache.readCount == 1)
        write(#"{"oauthAccount": {"emailAddress": "other@example.com"}}"#, at: base.addingTimeInterval(60))
        expect("수정 시각이 바뀌면 다시 읽음", cache.load()?.email == "other@example.com" && cache.readCount == 2)
        write("{깨짐", at: base.addingTimeInterval(120))
        expect("깨진 파일은 nil", cache.load() == nil && cache.readCount == 3)
        try? FileManager.default.removeItem(atPath: path)
        expect("지워진 파일은 nil", cache.load() == nil)

        let real = ClaudeAccountCache()
        print("실제 ~/.claude.json 계정 읽기: \(real.load() == nil ? "계정 정보 없음" : "성공")")

        print(failures == 0 ? "통과: 계정 표시" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
