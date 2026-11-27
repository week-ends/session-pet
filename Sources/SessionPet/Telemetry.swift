import Foundation

/// 익명 사용 통계. 설정의 `telemetryEnabled`가 켜져 있을 때만 이벤트를 모아 커뮤니티 서버 `event` 주소로 보낸다. 기본값은 꺼짐이다.
/// 보내는 것은 설치 ID(무작위 UUID), 앱·macOS 버전, 이벤트 이름, 기능 이름, 시각, 세션 초다. 설정 값, 경로, 세션 내용, 사번, 이메일, 기기 이름은 보내지 않는다.
enum Telemetry {
    static let enabledKey = "telemetryEnabled"
    static let installIdKey = "telemetryInstallId"

    /// 값이 바뀌면 `setting_changed`로 보고하는 설정 키. 키 이름만 보내고 값은 보내지 않는다.
    static let settingKeys = [
        "petSize", "reduceMotion", "skin", "hideIdle", "showDesktopSessions", "showClaudeAppChats",
        "usageEnabled", "usageAlertThreshold", "notificationsEnabled", "notificationThumbnail", "updateAutoCheck", "petName", "bubbleStyle",
    ]

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// 이벤트 한 건을 큐에 넣는다. 수집이 꺼져 있으면 아무것도 하지 않는다. 어느 스레드에서든 부를 수 있다.
    static func track(_ name: String, feature: String = "", value: Double = 0) {
        guard isEnabled else { return }
        TelemetryEngine.shared.enqueue(name: name, feature: feature, value: value)
    }

    /// 앱 시작 때 한 번 부른다. 저장된 큐를 읽고 설정 감시와 전송 타이머를 시작한다.
    static func start() {
        TelemetryEngine.shared.start()
    }

    /// 앱 종료 때 부른다. 켜져 있던 초를 `session`으로 남기고 큐를 파일에 저장한다. 전송은 다음 실행 때 한다.
    static func shutdown() {
        TelemetryEngine.shared.shutdown()
    }

    /// 설정 키 이름을 서버가 받는 `[a-z0-9._-]` 형식으로 바꾼다. 예: `petSize` → `pet-size`.
    static func featureName(forSetting key: String) -> String {
        var out = ""
        for ch in key {
            if ch.isUppercase {
                out.append("-")
                out.append(contentsOf: ch.lowercased())
            } else {
                out.append(ch)
            }
        }
        return out
    }

    /// 설정 값이 바뀐 키마다 `setting_changed` 이벤트 한 건을 만든다. 이벤트에는 키 이름만 담고 값은 담지 않는다.
    static func settingChangeEvents(old: [String: String], new: [String: String], ts: Int) -> [TelemetryWireEvent] {
        settingKeys.filter { new[$0] != old[$0] }.map {
            TelemetryWireEvent(name: "setting_changed", feature: featureName(forSetting: $0), value: nil, ts: ts)
        }
    }

    /// 설정이 바뀌었을 때 서버로 나가는 본문. 설치 ID는 고정된 시험값이다. 점검용이고 전송하지 않는다.
    static func settingChangeBody(old: [String: String], new: [String: String], ts: Int) -> Data? {
        TelemetryEngine.body(installId: "00000000-0000-0000-0000-000000000000", events: settingChangeEvents(old: old, new: new, ts: ts))
    }

    /// 시험 진입점 `--test-telemetry <서버 주소>`. 이벤트 3건을 만들어 보내고 응답 코드를 출력한다. 큐와 설치 ID는 건드리지 않는다.
    static func runTest(server: String) -> Int32 {
        let trimmed = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let base = URL(string: trimmed.hasSuffix("/") ? trimmed : trimmed + "/") else {
            print("사용법: SESSIONPET_TEST_HOOKS=1 SessionPet --test-telemetry <서버 주소>")
            return 2
        }
        let url = base.appendingPathComponent("event")
        guard OnlineUpdate.isAllowed(url) else {
            print("허용하지 않는 주소라 보내지 않았어요: \(url.absoluteString)")
            return 2
        }
        let now = Int(Date().timeIntervalSince1970)
        let events = [
            TelemetryWireEvent(name: "app_launch", feature: nil, value: nil, ts: now),
            TelemetryWireEvent(name: "feature_used", feature: "test.ping", value: nil, ts: now),
            TelemetryWireEvent(name: "session", feature: nil, value: 1, ts: now),
        ]
        guard let body = TelemetryEngine.body(installId: UUID().uuidString.lowercased(), events: events) else {
            print("보낼 내용을 만들지 못했어요")
            return 1
        }
        let done = DispatchSemaphore(value: 0)
        let box = TelemetryStatusBox()
        TelemetryTransport.post(body: body, to: url) { status in
            box.status = status
            done.signal()
        }
        done.wait()
        print("서버: \(url.absoluteString)")
        print("보낸 이벤트 \(events.count)건")
        print("응답 코드: \(box.status)")
        return (200..<300).contains(box.status) ? 0 : 1
    }
}

private final class TelemetryStatusBox: @unchecked Sendable {
    var status = 0
}

/// 서버로 나가는 이벤트 한 건. 비어 있는 `feature`와 0인 `value`는 키 자체를 보내지 않는다.
struct TelemetryWireEvent: Codable {
    var name: String
    var feature: String?
    var value: Double?
    var ts: Int
}

/// 큐 파일에 저장하는 이벤트. 전송 성공 때 보낸 것만 지우려고 `id`를 둔다. `id`는 서버로 보내지 않는다.
private struct TelemetryStoredEvent: Codable {
    var id: String
    var event: TelemetryWireEvent
}

private struct TelemetryBatch: Encodable {
    var installId: String
    var appVersion: String
    var osVersion: String
    var events: [TelemetryWireEvent]
}

/// 리다이렉트를 따르지 않고 쿠키를 쓰지 않는 POST 한 번.
enum TelemetryTransport {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// HTTP 상태 코드로 `completion`을 부른다. 연결하지 못하면 0이다. `completion`은 임의의 큐에서 불린다.
    static func post(body: Data, to url: URL, completion: @escaping @Sendable (Int) -> Void) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        session.uploadTask(with: request, from: body) { _, response, _ in
            completion((response as? HTTPURLResponse)?.statusCode ?? 0)
        }.resume()
        session.finishTasksAndInvalidate()
    }
}

/// 큐, 파일 저장, 타이머, 전송을 한 직렬 큐에서 처리한다.
private final class TelemetryEngine: @unchecked Sendable {
    static let shared = TelemetryEngine()

    static let maxQueued = 500
    static let batchLimit = 50
    static let flushCount = 20
    static let tick: TimeInterval = 300
    static let sessionInterval: TimeInterval = 3600

    private let queue = DispatchQueue(label: "io.github.week-ends.sessionpet.telemetry", qos: .utility)
    private var events: [TelemetryStoredEvent] = []
    private var started = false
    private var sending = false
    private var timer: DispatchSourceTimer?
    private var observer: NSObjectProtocol?
    private var lastSessionAt = Date()
    private var snapshot: [String: String] = [:]

    private static var fileURL: URL {
        UpdateKit.supportDir.appendingPathComponent("telemetry-queue.json")
    }

    static func body(installId: String, events: [TelemetryWireEvent]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try? encoder.encode(TelemetryBatch(installId: installId, appVersion: appVersion(), osVersion: osVersion(), events: events))
    }

    private static func appVersion() -> String {
        let v = UpdateKit.runningVersion
        return v.range(of: #"^[0-9]+(\.[0-9]+){0,3}$"#, options: .regularExpression) != nil ? v : "0"
    }

    private static func osVersion() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion)"
    }

    private static func installId() -> String {
        let d = UserDefaults.standard
        if let saved = d.string(forKey: Telemetry.installIdKey), UUID(uuidString: saved) != nil { return saved.lowercased() }
        let fresh = UUID().uuidString.lowercased()
        d.set(fresh, forKey: Telemetry.installIdKey)
        return fresh
    }

    private static func settingValues() -> [String: String] {
        var out: [String: String] = [:]
        for key in Telemetry.settingKeys {
            out[key] = UserDefaults.standard.object(forKey: key).map { "\($0)" } ?? ""
        }
        return out
    }

    func start() {
        queue.async {
            guard !self.started else { return }
            self.started = true
            self.lastSessionAt = Date()
            self.snapshot = Self.settingValues()
            if Telemetry.isEnabled { self.events = Self.load() } else { self.discard() }
            self.observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { _ in
                self.queue.async { self.defaultsChanged() }
            }
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + Self.tick, repeating: Self.tick, leeway: .seconds(10))
            t.setEventHandler { self.onTick() }
            t.resume()
            self.timer = t
            self.flush()
        }
    }

    func shutdown() {
        queue.sync {
            guard Telemetry.isEnabled else { return }
            self.appendSession()
            self.persist()
        }
    }

    func enqueue(name: String, feature: String, value: Double) {
        let ts = Int(Date().timeIntervalSince1970)
        queue.async {
            self.append(name: name, feature: feature, value: value, ts: ts)
        }
    }

    private func append(name: String, feature: String, value: Double, ts: Int) {
        guard Telemetry.isEnabled else { return }
        let wire = TelemetryWireEvent(name: name, feature: feature.isEmpty ? nil : feature, value: value > 0 ? value : nil, ts: ts)
        events.append(TelemetryStoredEvent(id: UUID().uuidString, event: wire))
        if events.count > Self.maxQueued { events.removeFirst(events.count - Self.maxQueued) }
        persist()
        if events.count >= Self.flushCount { flush() }
    }

    private func appendSession() {
        let now = Date()
        let seconds = max(1, now.timeIntervalSince(lastSessionAt).rounded())
        lastSessionAt = now
        append(name: "session", feature: "", value: seconds, ts: Int(now.timeIntervalSince1970))
    }

    private func onTick() {
        guard Telemetry.isEnabled else {
            discard()
            return
        }
        if Date().timeIntervalSince(lastSessionAt) >= Self.sessionInterval { appendSession() }
        flush()
    }

    private func defaultsChanged() {
        let current = Self.settingValues()
        let previous = snapshot
        snapshot = current
        guard Telemetry.isEnabled else {
            discard()
            return
        }
        let ts = Int(Date().timeIntervalSince1970)
        for event in Telemetry.settingChangeEvents(old: previous, new: current, ts: ts) {
            append(name: event.name, feature: event.feature ?? "", value: 0, ts: ts)
        }
    }

    private func discard() {
        if !events.isEmpty { events.removeAll() }
        try? FileManager.default.removeItem(at: Self.fileURL)
    }

    private func flush() {
        guard Telemetry.isEnabled else {
            discard()
            return
        }
        guard !sending, !events.isEmpty, !CommunityStore.isPlaceholder else { return }
        let url = CommunityStore.feedBase.appendingPathComponent("event")
        guard OnlineUpdate.isAllowed(url) else { return }
        let batch = Array(events.prefix(Self.batchLimit))
        guard let body = Self.body(installId: Self.installId(), events: batch.map(\.event)) else { return }
        sending = true
        let ids = Set(batch.map(\.id))
        TelemetryTransport.post(body: body, to: url) { [weak self] status in
            guard let self else { return }
            self.queue.async {
                self.sending = false
                guard (200..<300).contains(status) || status == 400 else { return }
                self.events.removeAll { ids.contains($0.id) }
                self.persist()
                if self.events.count >= Self.flushCount { self.flush() }
            }
        }
    }

    private func persist() {
        guard Telemetry.isEnabled else { return }
        let url = Self.fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(events) { try? data.write(to: url, options: .atomic) }
    }

    private static func load() -> [TelemetryStoredEvent] {
        guard let data = try? Data(contentsOf: fileURL), let list = try? JSONDecoder().decode([TelemetryStoredEvent].self, from: data) else { return [] }
        return Array(list.suffix(maxQueued))
    }
}
