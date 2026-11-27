import Combine
import Foundation
import Security

/// 사용량 한 항목. `percent`는 0~100 비율, `resetsAt`은 초기화 시각이다.
struct UsageWindow: Equatable {
    let percent: Double
    let resetsAt: Date?

    /// 초기화 시각이 지났는지. 시각 정보가 없으면 false다.
    func isExpired(now: Date) -> Bool {
        guard let resetsAt else { return false }
        return resetsAt <= now
    }
}

/// 모델별 주간 사용량 한 항목.
struct ModelUsage: Equatable {
    let label: String
    let window: UsageWindow
}

/// 목록 머리 한 줄에 놓을 항목. `value`가 nil이면 숫자 없이 라벨만 보이고, `suffix`가 있으면 라벨 뒤에 그 문구를 보인다.
struct UsageHeaderItem {
    let label: String
    let value: Double?
    let help: String
    var suffix: String?
}

/// 표시용 항목 한 개. `pending`이면 초기화 시각이 지나 새 값을 기다리는 중이라 퍼센트를 보이지 않는다.
struct UsageEntry {
    let label: String
    let window: UsageWindow
    let pending: Bool
}

/// 사용량 묶음. 5시간, 주간 전체, 그리고 응답에 있는 모델별 주간 값이다. `models`는 값이 큰 순이다.
/// `asOf`가 있으면 그 시각에 조회한 저장값이고, `throttled`는 그 값을 보이는 동안 새 조회가 막혀 있다는 뜻이다.
struct UsageSnapshot: Equatable {
    static let headerModelLimit = 2
    static let pendingText = "갱신 대기"
    static let pendingHelp = "초기화 시각이 지나 새 값을 기다려요"

    let fiveHour: UsageWindow
    let sevenDay: UsageWindow
    let models: [ModelUsage]
    var asOf: Date?
    var throttled = false

    /// 펫 툴팁, 메뉴, 로그에 쓰는 (라벨, 값) 전체 목록.
    var items: [(label: String, window: UsageWindow)] {
        var list: [(label: String, window: UsageWindow)] = [("5시간", fiveHour), ("주간", sevenDay)]
        list.append(contentsOf: models.map { ($0.label, $0.window) })
        return list
    }

    /// 저장값이면 초기화 시각이 지난 항목을 `pending`으로 표시한다. 방금 조회한 값은 그대로 둔다.
    func entries(now: Date = Date()) -> [UsageEntry] {
        items.map { UsageEntry(label: $0.label, window: $0.window, pending: asOf != nil && $0.window.isExpired(now: now)) }
    }

    /// 한 줄 표기. 예: "5시간 81% · 주간 53% · Opus 12% · Fable 8%". 초기화가 지난 저장값은 "5시간 갱신 대기"로 쓴다.
    func lineText(now: Date = Date()) -> String {
        entries(now: now).map { $0.pending ? "\($0.label) \(Self.pendingText)" : "\($0.label) \(UsageFormat.percent($0.window.percent))" }
            .joined(separator: " · ")
    }

    var line: String { lineText() }

    /// 5시간 사용량. 초기화가 지나 새 값을 기다리는 중이면 nil이다.
    func currentFiveHourPercent(now: Date = Date()) -> Double? {
        entries(now: now).first.flatMap { $0.pending ? nil : $0.window.percent }
    }

    /// 저장값에 붙이는 안내. 예: "12분 전 기준", "12분 전 기준, 사용량 잠시 조회 제한, 마지막 값 표시 중". 방금 조회한 값이면 nil이다.
    func notice(now: Date = Date()) -> String? {
        guard let asOf else { return nil }
        let basis = UsageFormat.basis(since: asOf, now: now)
        return throttled ? "\(basis), \(UsageState.limitedStaleMessage)" : basis
    }

    /// 목록 줄 끝에 놓는 짧은 안내. 예: "12분 전 기준", "조회 제한 · 12분 전 기준".
    func listNotice(now: Date = Date()) -> String? {
        guard let asOf else { return nil }
        let basis = UsageFormat.basis(since: asOf, now: now)
        return throttled ? "조회 제한 · \(basis)" : basis
    }

    /// 목록 머리 한 줄. 모델별 값은 상위 2개만 놓고, 나머지는 "외 N" 항목의 툴팁에 모은다.
    func headerItems(now: Date = Date()) -> [UsageHeaderItem] {
        let all = entries(now: now)
        func item(_ entry: UsageEntry) -> UsageHeaderItem {
            if entry.pending {
                return UsageHeaderItem(label: entry.label, value: nil, help: Self.pendingHelp, suffix: Self.pendingText)
            }
            return UsageHeaderItem(label: entry.label, value: entry.window.percent, help: UsageFormat.resetHint(entry.window, now: now))
        }
        var list = all.prefix(2 + Self.headerModelLimit).map(item)
        let rest = all.dropFirst(2 + Self.headerModelLimit)
        if !rest.isEmpty {
            let help = rest.map {
                $0.pending
                    ? "\($0.label) \(Self.pendingText) · \(Self.pendingHelp)"
                    : "\($0.label) \(UsageFormat.percent($0.window.percent)) · \(UsageFormat.resetHint($0.window, now: now))"
            }.joined(separator: "\n")
            list.append(UsageHeaderItem(label: "외 \(rest.count)", value: nil, help: help))
        }
        return list
    }
}

/// 사용량 표시 상태. `limited`는 조회가 막혔는데 보일 저장값이 하나도 없는 상태다.
enum UsageState: Equatable {
    case hidden
    case ready(UsageSnapshot)
    case limited
    case needsRelogin
    case needsPermission

    static let reloginMessage = "Claude Code를 한 번 실행하면 갱신돼요"
    static let permissionMessage = "사용량 표시 허용이 필요해요 · 다시 시도"
    static let guideMessage = "곧 macOS가 'Claude Code-credentials' 사용 허용을 물어요. '허용'을 누르면 사용량이 보여요"
    static let limitedStaleMessage = "사용량 잠시 조회 제한, 마지막 값 표시 중"
    static let limitedMessage = "사용량 잠시 조회 제한, 잠시 뒤 다시 조회해요"

    /// 목록 머리, 툴팁, 메뉴에 쓰는 한 줄. 숨김이면 nil. 저장값이면 뒤에 괄호로 안내가 붙는다.
    var line: String? {
        switch self {
        case .hidden: return nil
        case .ready(let s):
            let text = s.line
            return s.notice().map { "\(text) (\($0))" } ?? text
        case .limited: return Self.limitedMessage
        case .needsRelogin: return Self.reloginMessage
        case .needsPermission: return Self.permissionMessage
        }
    }
}

/// 사용량 숫자와 남은 시간 표기.
enum UsageFormat {
    static func percent(_ value: Double) -> String {
        "\(Int(value.rounded()))%"
    }

    /// 초기화까지 남은 시간. 예: "2시간 5분", "40분".
    static func remaining(until date: Date, now: Date = Date()) -> String {
        let minutes = max(0, Int((date.timeIntervalSince(now) / 60).rounded(.up)))
        if minutes >= 60 { return "\(minutes / 60)시간 \(minutes % 60)분" }
        return "\(minutes)분"
    }

    /// 툴팁 문구. 예: "2시간 5분 뒤 초기화".
    static func resetHint(_ window: UsageWindow, now: Date = Date()) -> String {
        guard let at = window.resetsAt else { return "초기화 시각 정보 없음" }
        return "\(remaining(until: at, now: now)) 뒤 초기화"
    }

    /// 조회 시각 기준 안내. 예: "방금 전 기준", "12분 전 기준", "2시간 5분 전 기준", "3일 전 기준".
    static func basis(since date: Date, now: Date = Date()) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 1 { return "방금 전 기준" }
        if minutes < 60 { return "\(minutes)분 전 기준" }
        if minutes < 48 * 60 {
            let rest = minutes % 60
            return rest == 0 ? "\(minutes / 60)시간 전 기준" : "\(minutes / 60)시간 \(rest)분 전 기준"
        }
        return "\(minutes / (24 * 60))일 전 기준"
    }

    /// 70% 이상 주황, 90% 이상 빨강.
    enum Level { case normal, warning, critical }

    static func level(_ value: Double) -> Level {
        if value >= 90 { return .critical }
        if value >= 70 { return .warning }
        return .normal
    }
}

/// 키체인에서 Claude Code 로그인 토큰을 읽는다. 토큰은 반환값으로만 넘기고 어디에도 남기지 않는다.
/// 키체인과 `/usr/bin/security`에 닿는 길은 `access` 하나뿐이고, 사용량 표시 설정이 꺼져 있으면 그 안에서 막는다.
enum UsageKeychain {
    static let service = "Claude Code-credentials"

    struct Token {
        let accessToken: String
        let expiresAt: Date?
    }

    enum ReadResult {
        case found(Token)
        case missing
        case denied
        case disabled
    }

    /// 키체인 접근 한 벌. 시험에서는 호출 횟수를 세는 가짜로 바꿔 끼운다.
    struct Backend: Sendable {
        var isEnabled: @Sendable () -> Bool
        var exists: @Sendable () -> Bool
        var read: @Sendable () -> ReadResult

        static let live = Backend(isEnabled: { storedEnabled() }, exists: { realExists() }, read: { realRead() })
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var backend = Backend.live
    private nonisolated(unsafe) static var calls = 0

    /// 앱 설정 도메인에 저장된 사용량 표시 설정. 저장값이 없으면 끔이다.
    private static func storedEnabled() -> Bool {
        (CFPreferencesCopyAppValue(UsageMonitor.enabledKey as CFString, AppIdentity.defaultsDomain as CFString) as? Bool) ?? false
    }

    /// 키체인 접근의 유일한 입구. 설정이 꺼져 있으면 아무것도 호출하지 않고 nil을 돌려준다.
    private static func access<T>(_ body: (Backend) -> T) -> T? {
        lock.lock()
        let current = backend
        lock.unlock()
        guard current.isEnabled() else { return nil }
        lock.lock()
        calls += 1
        lock.unlock()
        return body(current)
    }

    /// 시험에서 키체인 접근을 가짜로 바꾸고 호출 횟수를 0으로 되돌린다.
    static func install(_ replacement: Backend) {
        lock.lock()
        backend = replacement
        calls = 0
        lock.unlock()
    }

    static func restoreLive() {
        install(.live)
    }

    /// 입구를 통과해 실제 접근까지 간 횟수.
    static var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    /// `Claude Code-credentials` 항목이 있는지만 확인한다. 설정이 꺼져 있어 확인하지 않았으면 nil이다.
    static func exists() -> Bool? {
        access { $0.exists() }
    }

    /// 설정이 꺼져 있으면 키체인에 닿지 않고 `.disabled`를 돌려준다.
    static func read() -> ReadResult {
        access { $0.read() } ?? .disabled
    }

    /// 속성만 조회하므로 비밀 값을 읽지 않고 접근 허용 창도 뜨지 않는다.
    /// 확인할 수 없는 상태(잠금, 거부)는 있는 것으로 본다. 다른 서비스 이름의 항목은 조회하지 않는다.
    private static func realExists() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) != errSecItemNotFound
    }

    /// `/usr/bin/security`로 먼저 읽고, 실패하면 Security 프레임워크로 읽는다.
    private static func realRead() -> ReadResult {
        if let data = readWithSecurityTool(), let token = parse(data) {
            return .found(token)
        }
        return readWithSecItem()
    }

    private static func readWithSecurityTool() -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", service, "-w"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            petLog("사용량: security 실행 실패")
            return nil
        }
        var data = Data()
        let reader = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            reader.signal()
        }
        if done.wait(timeout: .now() + 5) == .timedOut {
            process.terminate()
            _ = reader.wait(timeout: .now() + 1)
            petLog("사용량: security 5초 초과로 중단")
            return nil
        }
        _ = reader.wait(timeout: .now() + 1)
        guard process.terminationStatus == 0, !data.isEmpty else {
            petLog("사용량: security 읽기 실패 status=\(process.terminationStatus)")
            return nil
        }
        return data
    }

    private static func readWithSecItem() -> ReadResult {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, let token = parse(data) else {
                petLog("사용량: 키체인 항목 형식이 달라 숨김")
                return .missing
            }
            return .found(token)
        case errSecItemNotFound:
            return .missing
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed:
            petLog("사용량: 키체인 접근 거부 status=\(status)")
            return .denied
        default:
            petLog("사용량: 키체인 읽기 실패 status=\(status)")
            return .missing
        }
    }

    private static func parse(_ data: Data) -> Token? {
        let trimmed = Data(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard let root = try? JSONSerialization.jsonObject(with: trimmed) as? [String: Any],
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let access = oauth["accessToken"] as? String, !access.isEmpty else { return nil }
        let expires = (oauth["expiresAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        return Token(accessToken: access, expiresAt: expires)
    }
}

/// `api.anthropic.com/api/oauth/usage` 조회. 리다이렉트를 따라가지 않아 토큰이 다른 호스트로 가지 않는다.
enum UsageClient {
    static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let allowedHost = "api.anthropic.com"

    enum FetchResult {
        case ok(UsageSnapshot)
        case unauthorized
        case throttled(Int, TimeInterval?)
        case badFormat
        case failed
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func fetch(token: String) async -> FetchResult {
        guard endpoint.host == allowedHost, endpoint.scheme == "https" else { return .failed }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed }
            switch http.statusCode {
            case 200:
                guard let snapshot = parse(data) else { return .badFormat }
                return .ok(snapshot)
            case 401, 403:
                return .unauthorized
            case 429, 500...599:
                let retry = (http.value(forHTTPHeaderField: "Retry-After")).flatMap { TimeInterval($0) }
                petLog("사용량: 응답 코드 \(http.statusCode) retry-after=\(retry.map { String(Int($0)) } ?? "-") \(errorSummary(data))")
                return .throttled(http.statusCode, retry)
            default:
                petLog("사용량: 응답 코드 \(http.statusCode)")
                return .failed
            }
        } catch {
            petLog("사용량: 요청 실패 \((error as NSError).code)")
            return .failed
        }
    }

    /// 오류 응답 본문에서 error.type과 error.message만 꺼낸다.
    private static func errorSummary(_ data: Data) -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = root["error"] as? [String: Any] else { return "" }
        let type = error["type"] as? String ?? "-"
        let message = (error["message"] as? String ?? "").prefix(160)
        return "type=\(type) message=\(message)"
    }

    static func parse(_ data: Data) -> UsageSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            petLog("사용량: 응답이 JSON 객체가 아니라 숨김")
            return nil
        }
        guard let five = window(root["five_hour"]), let seven = window(root["seven_day"]) else {
            petLog("사용량: 응답 형식이 달라 숨김 keys=\(root.keys.sorted().joined(separator: ","))")
            return nil
        }
        logStructure(root)
        return UsageSnapshot(fiveHour: five, sevenDay: seven, models: modelUsages(root))
    }

    private static let structureLock = NSLock()
    private nonisolated(unsafe) static var lastStructure: String?

    /// 응답의 키 경로와 값 종류만 한 줄로 남긴다. 처음 성공했을 때와 구성이 바뀌었을 때만 남기며 문자열 값은 남기지 않는다.
    private static func logStructure(_ root: [String: Any]) {
        let signature = String(structure(of: root, withValues: false).dropFirst().dropLast())
        structureLock.lock()
        let changed = lastStructure != signature
        lastStructure = signature
        structureLock.unlock()
        if changed {
            let text = String(structure(of: root, withValues: true).dropFirst().dropLast().prefix(3000))
            petLog("사용량: 응답 구조 \(text)")
        }
    }

    private static let valueKeys: Set<String> = ["utilization", "percent"]
    private static let maxStructureDepth = 6

    /// 값 하나의 구조 표기. 객체는 `{키...}`, 배열은 `[개수]`와 원소 구조, 나머지는 `:종류`다. `withValues`면 utilization·percent 숫자만 `:num=값`으로 덧붙인다.
    private static func structure(of value: Any, withValues: Bool, depth: Int = 0, key: String? = nil) -> String {
        if value is NSNull { return ":null" }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return ":bool" }
            if withValues, let key, valueKeys.contains(key) { return ":num=\(number)" }
            return ":num"
        }
        if value is String { return ":str" }
        if let dict = value as? [String: Any] {
            if depth >= maxStructureDepth { return "{...}" }
            let body = dict.keys.sorted().map { "\($0)\(structure(of: dict[$0] as Any, withValues: withValues, depth: depth + 1, key: $0))" }
            return "{" + body.joined(separator: depth == 0 ? " " : ",") + "}"
        }
        if let array = value as? [Any] {
            if depth >= maxStructureDepth { return "[\(array.count)]" }
            var shapes: [String] = []
            for element in array {
                let shape = structure(of: element, withValues: withValues, depth: depth + 1)
                if !shapes.contains(shape) { shapes.append(shape) }
                if shapes.count == 3 { break }
            }
            return "[\(array.count)]" + shapes.joined(separator: "|")
        }
        return ":object"
    }

    /// 사용 한도가 아닌 항목의 이름 표지. overage는 초과 사용 허용 여부, oauth_apps는 외부 앱 사용분이다.
    private static let nonLimitMarkers = ["overage", "oauth"]

    /// 최상위 값 중 5시간·주간 전체를 뺀 나머지에서 모델별 주간 한도를 모은다. 값이 큰 순이다.
    private static func modelUsages(_ root: [String: Any]) -> [ModelUsage] {
        var found: [ModelUsage] = []
        var seen = Set<String>()
        func add(_ usage: ModelUsage?) {
            guard let usage, seen.insert(usage.label.lowercased()).inserted else { return }
            found.append(usage)
        }
        for key in root.keys.sorted() where key != "five_hour" && key != "seven_day" {
            let isWeekly = key.hasPrefix("seven_day_")
            let name = isWeekly ? String(key.dropFirst("seven_day_".count)) : key
            if isWeekly {
                if isNonLimit(name) { continue }
                if let w = window(root[key]) {
                    add(ModelUsage(label: label(for: name), window: w))
                    continue
                }
            }
            guard let value = root[key] else { continue }
            if let array = value as? [Any] {
                for element in array { add(entry(element, fallbackName: nil)) }
            } else if let dict = value as? [String: Any], window(dict) == nil {
                for (child, element) in dict.sorted(by: { $0.key < $1.key }) { add(entry(element, fallbackName: child)) }
            }
        }
        return found.sorted {
            $0.window.percent != $1.window.percent ? $0.window.percent > $1.window.percent : $0.label < $1.label
        }
    }

    private static let identifierKeys = ["model", "model_name", "model_id", "name", "group", "scope", "key", "id", "display_name", "label"]
    private static let periodKeys = ["window", "period", "duration", "interval", "type", "kind", "group"]
    private static let shortPeriodMarkers = ["five", "hour", "5h", "session", "minute"]
    private static let totalNames: Set<String> = ["seven_day", "five_hour", "weekly", "overall", "all", "total"]

    /// 배열·객체 원소 하나를 모델별 한도로 읽는다. utilization이 숫자가 아니거나 이름이 없거나 5시간 계열이면 nil이다.
    private static func entry(_ element: Any, fallbackName: String?) -> ModelUsage? {
        guard let dict = element as? [String: Any], let w = window(dict) else { return nil }
        if dict["scope"] is NSNull { return nil }
        var scoped: [String] = []
        if let scope = dict["scope"] as? [String: Any] {
            for part in scope.keys.sorted() {
                if let text = scope[part] as? String { scoped.append(text) }
                if let nested = scope[part] as? [String: Any] { scoped += identifierKeys.compactMap { nested[$0] as? String } }
            }
        }
        let own = (scoped + identifierKeys.compactMap { dict[$0] as? String }).first { !$0.isEmpty }
        guard var name = own ?? fallbackName, !name.isEmpty else { return nil }
        if name.hasPrefix("seven_day_") { name = String(name.dropFirst("seven_day_".count)) }
        let lowered = name.lowercased()
        if totalNames.contains(lowered) || isNonLimit(lowered) { return nil }
        let period = periodKeys.compactMap { dict[$0] as? String }.joined(separator: " ").lowercased()
        if shortPeriodMarkers.contains(where: { period.contains($0) || lowered.contains($0) }) { return nil }
        return ModelUsage(label: label(for: name), window: w)
    }

    private static func isNonLimit(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return nonLimitMarkers.contains { lowered.contains($0) }
    }

    /// 알려진 이름은 사람이 읽는 이름으로, 모르는 이름은 접두어를 뗀 원문으로 쓴다.
    private static func label(for name: String) -> String {
        let lowered = name.lowercased()
        for (marker, text) in [("opus", "Opus"), ("sonnet", "Sonnet"), ("fable", "Fable"), ("cowork", "Cowork")] where lowered.contains(marker) {
            return text
        }
        return name
    }

    private static func window(_ value: Any?) -> UsageWindow? {
        guard let dict = value as? [String: Any],
              let number = (dict["utilization"] as? NSNumber) ?? (dict["percent"] as? NSNumber),
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let reset = (dict["resets_at"] as? String).flatMap(date(from:))
        return UsageWindow(percent: number.doubleValue, resetsAt: reset)
    }

    private static func date(from text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFraction.date(from: text) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: text) { return d }
        let stripped = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return plain.date(from: stripped)
    }
}

/// 사용량을 주기적으로 조회해 화면에 넘긴다. 토큰은 만료 시각까지 메모리에만 둔다.
@MainActor
final class UsageMonitor: ObservableObject {
    nonisolated static let enabledKey = "usageEnabled"
    private static let alertedKey = "usageAlertedReset"
    private static let alertedLevelKey = "usageAlertedLevel"
    nonisolated static let guidedKey = "usageKeychainGuided"
    nonisolated static let alertThresholdKey = "usageAlertThreshold"
    /// 사용량 알림 기준(%). 0은 끔이다.
    static let alertThresholds = [0, 70, 80, 90, 95]
    static let defaultAlertThreshold = 90
    static let guideSeconds: TimeInterval = 4
    static let interval: TimeInterval = 300
    static let staleAfter: TimeInterval = 60
    static let maxBackoff: TimeInterval = 1800

    @Published private(set) var state: UsageState = .hidden
    /// Claude Code 로그인 항목이 없어 사용량을 숨기고 있는지. 설정에서 안내 한 줄을 보여 줄 때 쓴다.
    @Published private(set) var loginMissing = false
    /// Claude Code 로그인 계정. 세션 목록에만 쓰고 로그나 툴팁에는 넣지 않는다.
    @Published private(set) var account: ClaudeAccount?
    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            defaults.set(enabled, forKey: Self.enabledKey)
            if enabled {
                keychainDenied = false
                start()
            } else {
                stop()
            }
        }
    }

    /// 키체인 허용 창이 뜨기 직전 안내를 보여 주는 동안 true.
    @Published private(set) var guiding = false
    /// 허용 안내를 이미 한 번 보여 줬는지.
    @Published private(set) var guided: Bool

    /// 5시간 사용량이 알림 기준을 넘었을 때 부른다.
    var onAlert: ((String) -> Void)?
    /// 키체인 허용 창이 뜨기 직전에 안내 문구와 함께 부른다.
    var onGuide: ((String) -> Void)?

    /// 토큰으로 사용량을 조회하는 함수. 시험에서는 가짜 응답을 돌려주는 함수로 바꾼다.
    typealias Fetcher = @Sendable (String) async -> UsageClient.FetchResult

    private var token: UsageKeychain.Token?
    private var keychainDenied = false
    private var fetching = false
    private var lastAttempt: Date
    private var nextAllowed: Date
    private var attemptedThisRun = false
    private var lastGood: (snapshot: UsageSnapshot, fetchedAt: Date)?
    private var failures = 0
    private var timer: Timer?
    private let accountCache = ClaudeAccountCache()
    private var loadingAccount = false

    private let defaults: UserDefaults
    private let clock: () -> Date
    private let fetcher: Fetcher

    init(defaults: UserDefaults = .standard,
         clock: @escaping () -> Date = { Date() },
         fetcher: @escaping Fetcher = { await UsageClient.fetch(token: $0) }) {
        self.defaults = defaults
        self.clock = clock
        self.fetcher = fetcher
        let now = clock()
        lastAttempt = UsageCache.loadAttempt(from: defaults, now: now) ?? .distantPast
        nextAllowed = UsageCache.loadNextAllowed(from: defaults, now: now) ?? .distantPast
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? false
        guided = defaults.bool(forKey: Self.guidedKey)
        if enabled { restoreCache() }
    }

    /// 저장된 마지막 성공 값을 바로 보여 준다. 조회 시각을 함께 달아 저장값임을 알린다.
    private func restoreCache() {
        guard let saved = UsageCache.load(from: defaults, now: clock()) else { return }
        lastGood = saved
        var snapshot = saved.snapshot
        snapshot.asOf = saved.fetchedAt
        state = .ready(snapshot)
    }

    /// 조회가 막혔을 때 보일 상태. 마지막 성공 값이 있으면 그 값에 제한 안내를 달고, 없으면 안내 문구만 보인다.
    private func showLimited() {
        guard let good = lastGood else {
            state = .limited
            return
        }
        var snapshot = good.snapshot
        snapshot.asOf = good.fetchedAt
        snapshot.throttled = true
        state = .ready(snapshot)
    }

    /// 사용량 알림 기준(%). 저장값이 목록에 없으면 기본값을 쓴다.
    static var alertThreshold: Int {
        get {
            let saved = UserDefaults.standard.object(forKey: alertThresholdKey) as? Int
            guard let saved, alertThresholds.contains(saved) else { return defaultAlertThreshold }
            return saved
        }
        set { UserDefaults.standard.set(newValue, forKey: alertThresholdKey) }
    }

    /// 화면 캡처용으로 상태와 안내 여부를 직접 정한다.
    func injectForSnapshot(state: UsageState? = nil, guided: Bool? = nil) {
        if let state { self.state = state }
        if let guided { self.guided = guided }
    }

    /// 오프스크린 캡처용으로 값을 넣는다.
    func inject(_ snapshot: UsageSnapshot) {
        state = .ready(snapshot)
    }

    func start() {
        guard enabled else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = 10
        if case .hidden = state { restoreCache() }
        refreshAccount()
        if attemptedThisRun || clock().timeIntervalSince(lastAttempt) >= Self.interval { refresh() }
    }

    /// 타이머가 아직 없을 때만 시작한다. 처음 설정 창을 닫은 뒤 첫 조회를 늦춰 둔 경우에 쓴다.
    func startIfNeeded() {
        guard timer == nil else { return }
        start()
    }

    /// 조회 타이머가 돌고 있는지. 시험에서 끄는 즉시 멈췄는지 볼 때 쓴다.
    var isTimerRunning: Bool { timer != nil }

    func stop() {
        timer?.invalidate()
        timer = nil
        token = nil
        guiding = false
        state = .hidden
        account = nil
    }

    /// 로그인 정보 파일의 수정 시각이 바뀌었을 때만 다시 읽는다. 읽기는 메인 스레드 밖에서 한다.
    private func refreshAccount() {
        guard enabled, !loadingAccount else { return }
        loadingAccount = true
        let cache = accountCache
        Task { @MainActor in
            let loaded = await Task.detached(priority: .utility) { cache.load() }.value
            loadingAccount = false
            guard enabled else { return }
            if loaded != account { account = loaded }
        }
    }

    /// 허용이 필요하다는 안내에서 "다시 시도"를 눌렀을 때 부른다. 키체인 허용 창이 다시 뜬다.
    func retryPermission() {
        guard enabled else { return }
        keychainDenied = false
        nextAllowed = .distantPast
        refresh()
    }

    /// 키체인 허용 창이 뜨기 직전에 쉬운 안내를 보여 주고 잠시 기다린다. 처음 한 번만 한다.
    private func guideBeforeKeychain() async {
        guard !guided else { return }
        guided = true
        defaults.set(true, forKey: Self.guidedKey)
        guiding = true
        onGuide?(UsageState.guideMessage)
        try? await Task.sleep(nanoseconds: UInt64(Self.guideSeconds * 1_000_000_000))
        guiding = false
    }

    /// 목록을 열 때 부른다. 마지막 조회가 60초보다 오래됐으면 다시 조회한다. 앱을 켠 뒤 첫 조회 전에는 기본 주기(5분)를 기준으로 한다.
    func refreshIfStale() {
        refreshAccount()
        let gate = attemptedThisRun ? Self.staleAfter : Self.interval
        guard enabled, clock().timeIntervalSince(lastAttempt) > gate else { return }
        refresh()
    }

    func tick() {
        refreshAccount()
        guard enabled, clock().timeIntervalSince(lastAttempt) >= Self.interval else { return }
        refresh()
    }

    private func refresh() {
        guard enabled, !fetching, !keychainDenied, clock() >= nextAllowed else { return }
        fetching = true
        attemptedThisRun = true
        lastAttempt = clock()
        Task { @MainActor in
            await self.run()
            self.fetching = false
        }
    }

    private func run() async {
        if let t = token, let exp = t.expiresAt, exp <= clock() { token = nil }
        if token == nil {
            guard let present = await Task.detached(priority: .utility, operation: { UsageKeychain.exists() }).value else {
                state = .hidden
                return
            }
            loginMissing = !present
            if !present {
                state = .hidden
                return
            }
            await guideBeforeKeychain()
            guard enabled else { return }
            let result = await Task.detached(priority: .utility) { UsageKeychain.read() }.value
            switch result {
            case .found(let t): token = t
            case .missing, .disabled:
                state = .hidden
                return
            case .denied:
                keychainDenied = true
                state = .needsPermission
                return
            }
        }
        guard let current = token else { return }
        if let exp = current.expiresAt, exp <= clock() {
            token = nil
            state = .needsRelogin
            petLog("사용량: 토큰 만료로 갱신 안내")
            return
        }
        let result = await fetcher(current.accessToken)
        guard enabled else { return }
        let now = clock()
        UsageCache.saveAttempt(now, to: defaults)
        switch result {
        case .ok(let snapshot):
            let recovered = failures > 0
            failures = 0
            nextAllowed = .distantPast
            UsageCache.saveNextAllowed(nil, to: defaults)
            lastGood = (snapshot, now)
            UsageCache.save(snapshot, fetchedAt: now, to: defaults)
            state = .ready(snapshot)
            logSuccess(snapshot)
            if recovered { petLog("사용량: 정상 주기 복귀") }
            checkAlert(snapshot)
        case .unauthorized:
            token = nil
            state = .needsRelogin
            petLog("사용량: 401로 갱신 안내")
        case .throttled(let code, let retryAfter):
            failures += 1
            let wait = retryAfter.map { min(UsageCache.maxWait, max(30, $0)) }
                ?? min(Self.maxBackoff, Self.interval * pow(2, Double(failures)))
            nextAllowed = now.addingTimeInterval(wait)
            UsageCache.saveNextAllowed(nextAllowed, to: defaults)
            showLimited()
            petLog("사용량: 응답 코드 \(code), \(Int(wait))초 뒤 다시 조회")
        case .badFormat:
            state = .hidden
        case .failed:
            showLimited()
        }
    }

    /// 조회 성공을 숫자와 다음 조회 시각만 로그에 남긴다.
    private func logSuccess(_ snapshot: UsageSnapshot) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "HH:mm"
        let next = formatter.string(from: lastAttempt.addingTimeInterval(Self.interval))
        petLog("사용량: 조회 성공 \(snapshot.line) · 다음 조회 \(next)")
    }

    private func checkAlert(_ snapshot: UsageSnapshot) {
        let threshold = Self.alertThreshold
        let w = snapshot.fiveHour
        guard threshold > 0, w.percent >= Double(threshold) else { return }
        let resetKey = (w.resetsAt?.timeIntervalSince1970 ?? 0).rounded()
        let saved = defaults.double(forKey: Self.alertedKey)
        let savedLevel = defaults.object(forKey: Self.alertedLevelKey) as? Int ?? Self.defaultAlertThreshold
        if saved != 0, abs(saved - resetKey) < 120, savedLevel == threshold { return }
        defaults.set(resetKey, forKey: Self.alertedKey)
        defaults.set(threshold, forKey: Self.alertedLevelKey)
        var text = "5시간 사용량 \(threshold)% 넘음"
        if let at = w.resetsAt { text += " · \(UsageFormat.remaining(until: at)) 뒤 초기화" }
        onAlert?(text)
    }
}

/// `--usage` 명령줄. 세 값의 %와 초기화 시각만 출력한다.
enum UsageCli {
    static func run() -> Int32 {
        var token: UsageKeychain.Token?
        switch UsageKeychain.read() {
        case .found(let t): token = t
        case .missing:
            print("Claude Code 로그인 토큰이 없어 사용량을 표시하지 않습니다")
            return 1
        case .denied:
            print("키체인 접근이 거부되어 사용량을 표시하지 않습니다")
            return 1
        case .disabled:
            print("사용량 표시가 꺼져 있어 키체인을 읽지 않습니다")
            return 1
        }
        guard let current = token else { return 1 }
        if let exp = current.expiresAt, exp <= Date() {
            print(UsageState.reloginMessage)
            return 2
        }
        let done = DispatchSemaphore(value: 0)
        var result: UsageClient.FetchResult = .failed
        Task.detached {
            result = await UsageClient.fetch(token: current.accessToken)
            done.signal()
        }
        done.wait()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        switch result {
        case .ok(let s):
            let now = Date()
            for item in s.items {
                let at = item.window.resetsAt.map { "\(formatter.string(from: $0)) (\(UsageFormat.resetHint(item.window, now: now)))" } ?? "-"
                print("\(item.label)\t\(UsageFormat.percent(item.window.percent))\t\(String(format: "%.1f", item.window.percent))\t\(at)")
            }
            return 0
        case .unauthorized:
            print(UsageState.reloginMessage)
            return 2
        case .throttled(let code, _):
            print("사용량 조회가 제한되었습니다 (응답 코드 \(code))")
            return 3
        case .badFormat:
            print("응답 형식이 달라 사용량을 표시하지 않습니다")
            return 3
        case .failed:
            print("사용량 조회에 실패했습니다")
            return 3
        }
    }
}
