import Foundation

/// 스킨 하나의 내려받기 수. `week`는 최근 7일, `total`은 전체다.
struct SkinDownloadCount: Equatable, Decodable {
    var total: Int
    var week: Int
}

/// 커뮤니티 서버가 주는 내려받기 집계. 표시용 숫자라 서명 대상이 아니다.
struct SkinStoreStats: Equatable {
    var generatedAt: String
    var official: [String: SkinDownloadCount]
    var community: [String: SkinDownloadCount]

    func count(source: SkinStoreSource, id: String) -> SkinDownloadCount? {
        switch source {
        case .official: return official[id]
        case .community: return community[id]
        }
    }
}

/// 집계를 받아 읽는다. 주소는 커뮤니티 상점 기준 주소 뒤에 `stats`를 붙인 것이다.
enum SkinStoreStatsKit {
    static let maxBytes = 256 * 1024
    /// 받은 집계를 다시 쓰는 시간(초).
    static let cacheSeconds: TimeInterval = 600
    /// 받기에 실패했을 때 다시 시도하기까지 기다리는 시간(초).
    static let retrySeconds: TimeInterval = 60

    private struct Wire: Decodable {
        var generatedAt: String
        var official: [String: SkinDownloadCount]?
        var community: [String: SkinDownloadCount]?
    }

    private struct Cache {
        var at: Date
        var stats: SkinStoreStats?
        var ok: Bool
    }

    private static let lock = NSLock()
    private static var cache: Cache?

    /// 집계 주소. 기준 주소가 서버 배포 전 자리표시 값이면 nil이다.
    /// `SESSIONPET_TEST_HOOKS=1`이면 `SESSIONPET_STATS_URL`로 바꿀 수 있다.
    static var url: URL? {
        if UpdateKit.testHooksEnabled, let s = ProcessInfo.processInfo.environment["SESSIONPET_STATS_URL"], !s.isEmpty {
            return URL(string: s)
        }
        guard !CommunityStore.isPlaceholder else { return nil }
        return CommunityStore.feedBase.appendingPathComponent("stats")
    }

    private static func isISO8601(_ text: String) -> Bool {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return plain.date(from: text) != nil || fractional.date(from: text) != nil
    }

    /// 응답을 읽는다. 크기 상한을 넘거나 형식이 맞지 않거나 수가 음수이면 nil이다. 규칙에 맞지 않는 id 항목은 뺀다.
    static func parse(_ data: Data) -> SkinStoreStats? {
        guard data.count <= maxBytes, let wire = try? JSONDecoder().decode(Wire.self, from: data),
              isISO8601(wire.generatedAt), wire.official != nil || wire.community != nil else { return nil }
        func clean(_ map: [String: SkinDownloadCount]?) -> [String: SkinDownloadCount]? {
            var out: [String: SkinDownloadCount] = [:]
            for (id, count) in map ?? [:] {
                guard count.total >= 0, count.week >= 0 else { return nil }
                if SkinStoreKit.isValidId(id) { out[id] = count }
            }
            return out
        }
        guard let official = clean(wire.official), let community = clean(wire.community) else { return nil }
        return SkinStoreStats(generatedAt: wire.generatedAt, official: official, community: community)
    }

    /// 집계를 받는다. 10분 안에 받은 값이 있으면 다시 받지 않는다. 실패하면 1분 뒤에 다시 시도하고, 그동안은 이전에 받은 값이 있으면 그것을 돌려준다.
    /// completion은 임의의 큐에서 불린다.
    static func fetch(completion: @escaping (SkinStoreStats?) -> Void) {
        lock.lock()
        if let c = cache, Date().timeIntervalSince(c.at) < (c.ok ? cacheSeconds : retrySeconds) {
            lock.unlock()
            completion(c.stats)
            return
        }
        let previous = cache?.stats
        lock.unlock()
        guard let url else {
            completion(nil)
            return
        }
        FeedFetcher.fetch(url, limit: maxBytes) { result in
            var stats: SkinStoreStats?
            if case .success(let data) = result { stats = parse(data) }
            switch result {
            case .failure(let error): UpdateKit.log("내려받기 집계 받기 실패: \(error.localizedDescription)")
            case .success: if stats == nil { UpdateKit.log("내려받기 집계 형식이 맞지 않아 쓰지 않음") }
            }
            lock.lock()
            cache = Cache(at: Date(), stats: stats ?? previous, ok: stats != nil)
            lock.unlock()
            completion(stats ?? previous)
        }
    }
}
