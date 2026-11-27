import AppKit
import CryptoKit
import Foundation

/// GitHub Release에 함께 올리는 피드 파일(`latest.json`, `latest-v2.json`) 형식. 바이트 그대로 Ed25519 서명한 `.sig`(base64)가 짝이다.
struct OnlineRelease: Codable {
    var version: String
    var minVersion: String?
    var zipName: String
    var zipSha256: String
    var zipSize: Int
    var notes: String
    var publishedAt: String
}

/// 온라인 확인 실패 사유.
enum OnlineCheckError: LocalizedError {
    case disallowedURL(String)
    case notFound(String)
    case http(Int, String)
    case tooLarge(String, Int)
    case hashMismatch(String)
    case network(String)
    case noPublicKey
    case badSignature
    case badFormat(String)

    var errorDescription: String? {
        switch self {
        case .disallowedURL(let u): return "허용하지 않는 주소 \(u)"
        case .notFound(let u): return "404 \(u)"
        case .http(let code, let u): return "HTTP \(code) \(u)"
        case .tooLarge(let u, let limit): return "\(OnlineCheckError.limitText(limit)) 초과 \(u)"
        case .hashMismatch(let u): return "sha256 불일치 \(u)"
        case .network(let m): return "네트워크 오류 \(m)"
        case .noPublicKey: return "공개키 없음"
        case .badSignature: return "서명 불일치"
        case .badFormat(let m): return "형식 오류 \(m)"
        }
    }

    static func limitText(_ bytes: Int) -> String {
        bytes >= 1024 * 1024 ? "\(bytes / 1024 / 1024)MB" : "\(bytes / 1024)KB"
    }

    /// 확인 주소에 아직 Release가 없거나 네트워크가 끊긴 경우처럼 사용자에게 알리지 않을 실패.
    var isQuiet: Bool {
        switch self {
        case .notFound, .network: return true
        default: return false
        }
    }
}

/// 온라인 확인 한 번의 결과.
struct OnlineCheckReport {
    var feed: URL
    var current: String
    /// 서명 검증 결과. 서명을 확인하기 전에 실패했으면 nil이다.
    var signatureValid: Bool?
    var release: OnlineRelease?
    var error: OnlineCheckError?
    /// 서명 파일을 받은 주소. 서명 파일을 요청하기 전에 실패했으면 nil이다.
    var sigURL: URL?

    /// 원격 버전이 높으면 1, 같으면 0, 낮으면 -1. 결과가 없으면 0.
    var relation: Int { release.map { UpdateKit.compare($0.version, current) } ?? 0 }

    /// 말풍선을 띄울지와 그 판정 문구. 취소한 버전은 띄우지 않는다.
    func judge(declined: Set<String>) -> (notify: Bool, text: String) {
        if let error { return (false, "무시 (\(error.localizedDescription))") }
        guard let r = release else { return (false, "무시 (결과 없음)") }
        if relation == 0 { return (false, "최신 (\(r.version))") }
        if relation < 0 { return (false, "무시 (\(r.version), 현재 \(current)보다 낮음)") }
        if declined.contains(r.version) { return (false, "무시 (\(r.version), 사용자가 취소한 버전)") }
        return (true, "알림 (새 버전 \(r.version))")
    }
}

/// GitHub Release의 피드 파일을 받아 서명을 확인한다. 펫 프로세스는 zip을 받지 않는다. 받기는 브라우저가 한다.
enum OnlineUpdate {
    /// 이 버전이 읽는 피드 파일 이름. 2.4.4 이하 앱은 `latest.json`을 읽고, 그 파일은 마지막 2.4.x를 가리킨다.
    static let feedName = "latest-v2.json"
    static let bubbleKey = "updateBubble"

    /// 자동 온라인 확인에서 새 버전을 찾았을 때 말풍선으로도 알릴지. 값이 없으면 끔이고, 끔이어도 우클릭 메뉴의 새 버전 설치 줄은 생긴다.
    static func bubbleEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: bubbleKey) as? Bool ?? false
    }

    static let defaultFeed = "https://github.com/week-ends/session-pet-releases/releases/latest/download/"
    static let maxBytes = 64 * 1024
    static let timeout: TimeInterval = 15
    static let firstDelay: TimeInterval = 60
    static let interval: TimeInterval = 6 * 3600

    /// 확인 주소의 기준 폴더. 환경변수 `SESSIONPET_UPDATE_FEED`가 있으면 그 주소를 쓴다.
    static var feedBase: URL {
        if let s = ProcessInfo.processInfo.environment["SESSIONPET_UPDATE_FEED"], !s.isEmpty,
           let u = URL(string: s.hasSuffix("/") ? s : s + "/") {
            return u
        }
        return URL(string: defaultFeed)!
    }

    /// https면서 GitHub 도메인이거나 커뮤니티 상점 기준 주소의 호스트인 주소만 허용한다. `SESSIONPET_TEST_HOOKS=1`이면 http://127.0.0.1 도 허용한다.
    static func isAllowed(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return false }
        if scheme == "https" {
            return host == "github.com" || host.hasSuffix(".githubusercontent.com") || host == CommunityStore.allowedHost
        }
        if scheme == "http" { return UpdateKit.testHooksEnabled && host == "127.0.0.1" }
        return false
    }

    /// 설치 zip 이름 형식. 다른 경로를 가리키지 못하게 막는다.
    static func isValidZipName(_ name: String, version: String) -> Bool {
        guard name == "SessionPet-\(version).zip" else { return false }
        return version.range(of: #"^[0-9]+(\.[0-9]+){0,3}$"#, options: .regularExpression) != nil
    }

    static let latestPathSuffix = "releases/latest/download/"

    /// 태그 주소 방식에서 허용하는 version 형식.
    static func isStrictVersion(_ version: String) -> Bool {
        version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil
    }

    /// 기준 주소가 `.../releases/latest/download/`로 끝나면 파일별 리다이렉트가 어긋날 수 있어 태그 주소로 받는다.
    static func usesTaggedAssets(_ base: URL) -> Bool {
        base.absoluteString.hasSuffix("/" + latestPathSuffix)
    }

    /// 기준 주소의 저장소 루트에서 만든 `releases/download/v<version>/` 폴더. 태그 주소 방식이 아니면 nil.
    static func taggedBase(_ base: URL, version: String) -> URL? {
        guard usesTaggedAssets(base), isStrictVersion(version) else { return nil }
        let text = base.absoluteString
        let root = String(text.dropLast(latestPathSuffix.count))
        return URL(string: root + "releases/download/v\(version)/")
    }

    /// 피드 파일 주소.
    static func feedURL(_ base: URL) -> URL {
        base.appendingPathComponent(feedName)
    }

    /// 피드 서명 파일 주소. 태그 주소 방식이면 `version` 태그 폴더, 아니면 기준 주소 폴더다. 태그 주소 방식에서 version 형식이 맞지 않으면 nil.
    static func sigURL(_ base: URL, version: String?) -> URL? {
        guard usesTaggedAssets(base) else { return base.appendingPathComponent(feedName + ".sig") }
        guard let version, let tagged = taggedBase(base, version: version) else { return nil }
        return tagged.appendingPathComponent(feedName + ".sig")
    }

    /// 브라우저로 열 설치 zip 주소.
    static func downloadURL(_ r: OnlineRelease) -> URL? {
        guard isValidZipName(r.zipName, version: r.version) else { return nil }
        let base = feedBase
        let folder = usesTaggedAssets(base) ? taggedBase(base, version: r.version) : base
        guard let url = folder?.appendingPathComponent(r.zipName) else { return nil }
        return isAllowed(url) ? url : nil
    }

    /// 피드 파일(`feedName`)과 그 서명 파일을 받아 검증한다. completion은 임의의 큐에서 불린다.
    static func check(completion: @escaping (OnlineCheckReport) -> Void) {
        let base = feedBase
        let current = UpdateKit.currentVersion()
        var report = OnlineCheckReport(feed: base, current: current)
        FeedFetcher.fetch(feedURL(base)) { jsonResult in
            switch jsonResult {
            case .failure(let e):
                report.error = e
                completion(report)
            case .success(let json):
                let expected = usesTaggedAssets(base) ? peekVersion(json) : nil
                guard let sigURL = sigURL(base, version: expected) else {
                    report.error = .badFormat("version 형식")
                    completion(report)
                    return
                }
                report.sigURL = sigURL
                FeedFetcher.fetch(sigURL) { sigResult in
                    switch sigResult {
                    case .failure(let e):
                        report.error = e
                    case .success(let sig):
                        evaluate(json: json, sig: sig, expectedVersion: expected, into: &report)
                    }
                    completion(report)
                }
            }
        }
    }

    private struct VersionOnly: Decodable {
        var version: String
    }

    /// 서명을 확인하기 전에 version 필드만 읽는다. 형식이 엄격한 `x.y.z`가 아니면 nil이다.
    private static func peekVersion(_ json: Data) -> String? {
        guard let v = try? JSONDecoder().decode(VersionOnly.self, from: json).version, isStrictVersion(v) else { return nil }
        return v
    }

    /// 피드 파일 바이트와 서명을 확인하고 내용을 `report`에 채운다.
    static func evaluate(json: Data, sig: Data, expectedVersion: String?, into report: inout OnlineCheckReport) {
        guard let key = try? UpdateKit.publicKey() else {
            report.error = .noPublicKey
            return
        }
        guard let text = String(data: sig, encoding: .utf8),
              let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              key.isValidSignature(raw, for: json) else {
            report.signatureValid = false
            report.error = .badSignature
            return
        }
        report.signatureValid = true
        guard let r = try? JSONDecoder().decode(OnlineRelease.self, from: json) else {
            report.error = .badFormat("\(feedName)을 읽지 못함")
            return
        }
        if let expectedVersion, r.version != expectedVersion {
            report.error = .badFormat("version 불일치 \(expectedVersion) / \(r.version)")
            return
        }
        if let expectedVersion, r.version != expectedVersion {
            report.error = .badFormat("version 불일치 \(expectedVersion) / \(r.version)")
            return
        }
        guard isValidZipName(r.zipName, version: r.version) else {
            report.error = .badFormat("zipName \(r.zipName)")
            return
        }
        report.release = r
    }

    /// 확인 결과를 업데이트 로그에 한 줄로 남긴다.
    static func log(_ report: OnlineCheckReport, trigger: String, declined: Set<String>) {
        let sig = report.signatureValid.map { $0 ? "통과" : "실패" } ?? "확인 못 함"
        let remote = report.release?.version ?? "-"
        let sigFrom = report.sigURL?.absoluteString ?? "-"
        UpdateKit.log("온라인 확인(\(trigger)): 서명 \(sig)(\(sigFrom)), 원격 \(remote), 현재 \(report.current) -> \(report.judge(declined: declined).text)")
    }
}

/// 파일 하나를 받는다. ephemeral 세션, 허용 주소로만 리다이렉트한다. 기본은 타임아웃 15초, 64KB 상한이다.
final class FeedFetcher: NSObject, URLSessionDataDelegate {
    /// 응답 헤더 값으로 읽는 최대 글자 수. 넘으면 헤더가 없는 것으로 본다.
    static let maxHeaderLength = 256

    private let url: URL
    private let limit: Int
    private let headerName: String?
    private let completion: (Result<Data, OnlineCheckError>, String?) -> Void
    private var data = Data()
    private var failure: OnlineCheckError?
    private var headerValue: String?

    private init(url: URL, limit: Int, headerName: String?,
                 completion: @escaping (Result<Data, OnlineCheckError>, String?) -> Void) {
        self.url = url
        self.limit = limit
        self.headerName = headerName
        self.completion = completion
    }

    static func fetch(_ url: URL, limit: Int = OnlineUpdate.maxBytes, resourceTimeout: TimeInterval = OnlineUpdate.timeout,
                      requestHeaders: [String: String] = [:],
                      completion: @escaping (Result<Data, OnlineCheckError>) -> Void) {
        fetch(url, limit: limit, resourceTimeout: resourceTimeout, header: nil, requestHeaders: requestHeaders) { result, _ in completion(result) }
    }

    /// 파일을 받으면서 응답 헤더 `header`의 값도 함께 돌려준다. 헤더가 없거나 너무 길면 nil이다. `requestHeaders`는 요청에 더 싣는 헤더다.
    static func fetch(_ url: URL, limit: Int = OnlineUpdate.maxBytes, resourceTimeout: TimeInterval = OnlineUpdate.timeout,
                      header: String?, requestHeaders: [String: String] = [:], completion: @escaping (Result<Data, OnlineCheckError>, String?) -> Void) {
        guard OnlineUpdate.isAllowed(url) else {
            completion(.failure(.disallowedURL(url.absoluteString)), nil)
            return
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = OnlineUpdate.timeout
        config.timeoutIntervalForResource = resourceTimeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let fetcher = FeedFetcher(url: url, limit: limit, headerName: header, completion: completion)
        let session = URLSession(configuration: config, delegate: fetcher, delegateQueue: queue)
        var request = URLRequest(url: url)
        request.setValue("SessionPet/\(UpdateKit.runningVersion)", forHTTPHeaderField: "User-Agent")
        requestHeaders.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        session.dataTask(with: request).resume()
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if OnlineUpdate.isAllowed(request.url) {
            completionHandler(request)
        } else {
            failure = .disallowedURL(request.url?.absoluteString ?? "-")
            completionHandler(nil)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if failure != nil {
            completionHandler(.cancel)
            return
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 {
            failure = code == 404 ? .notFound(url.absoluteString) : .http(code, url.absoluteString)
            completionHandler(.cancel)
        } else if response.expectedContentLength > Int64(limit) {
            failure = .tooLarge(url.absoluteString, limit)
            completionHandler(.cancel)
        } else {
            if let headerName, let value = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: headerName)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty, value.count <= FeedFetcher.maxHeaderLength {
                headerValue = value
            }
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard failure == nil else { return }
        data.append(chunk)
        if data.count > limit {
            failure = .tooLarge(url.absoluteString, limit)
            data = Data()
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let failure {
            completion(.failure(failure), nil)
        } else if let error {
            completion(.failure(.network(error.localizedDescription)), nil)
        } else {
            completion(.success(data), headerValue)
        }
    }
}

/// 실행 직후 60초 뒤, 그 뒤 6시간마다 온라인 확인을 한다. 새 버전이면 메인 큐에서 `onNewer`를 부른다.
final class OnlineUpdateChecker {
    var onNewer: ((OnlineRelease) -> Void)?

    private let queue = DispatchQueue(label: "io.github.week-ends.sessionpet.online", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var notified: Set<String> = []

    func start() {
        queue.async {
            guard self.timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + OnlineUpdate.firstDelay, repeating: OnlineUpdate.interval, leeway: .seconds(60))
            t.setEventHandler { [weak self] in self?.runScheduled() }
            t.resume()
            self.timer = t
        }
    }

    func stop() {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
        }
    }

    private func runScheduled() {
        OnlineUpdate.check { [weak self] report in
            DispatchQueue.main.async {
                guard let self, DownloadsWatcher.enabled else { return }
                let declined = DownloadsWatcher.declined()
                OnlineUpdate.log(report, trigger: "자동", declined: declined)
                guard report.judge(declined: declined).notify, let r = report.release else { return }
                guard self.notified.insert(r.version).inserted else {
                    UpdateKit.log("온라인 확인(자동): \(r.version) 이미 알린 버전")
                    return
                }
                self.onNewer?(r)
            }
        }
    }
}
