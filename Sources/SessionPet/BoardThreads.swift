import CryptoKit
import Foundation

/// 운영자가 지정한 커뮤니티의 표시. 글의 첫 태그가 지정 커뮤니티일 때 서버가 붙인다.
struct BoardCommunityBadge: Decodable, Equatable, Hashable {
    var name: String
    var emoji: String
}

/// 운영자 지정 커뮤니티 한 곳(`GET /board/communities`). `subscribers`는 3명 미만이면 서버가 뺀다.
struct BoardCommunity: Decodable, Equatable, Identifiable {
    var tag: String
    var name: String
    var emoji: String
    var description: String
    var posts30: Int
    var subscribers: Int?

    var id: String { tag }
}

struct BoardCommunityList: Decodable {
    var communities: [BoardCommunity]
}

/// 커뮤니티 페이지 머리(`GET /board/communities/<tag>`). 지정되지 않은 태그는 `official`이 false이고 이모지·설명이 없다.
struct BoardCommunityInfo: Decodable, Equatable {
    var tag: String
    var official: Bool
    var name: String
    var emoji: String?
    var description: String?
    var posts: Int
    var posts30: Int
    var subscribers: Int?
    var subscribed: Bool
}

/// 저장됨·좋아요한 글 목록 한 쪽. `next`가 있으면 그 값으로 다음 쪽을 받는다.
struct BoardSavedPage: Decodable {
    var posts: [BoardPost]
    var next: String?
}

struct BoardSaveResult: Decodable, Equatable {
    var kind: String
    var id: String
    var saved: Bool
}

struct BoardSubscription: Decodable, Equatable {
    var kind: String
    var target: String
    var createdAt: String
}

struct BoardSubscriptionList: Decodable {
    var subscriptions: [BoardSubscription]
}

struct BoardSubscribeResult: Decodable, Equatable {
    var kind: String
    var target: String
    var subscribed: Bool
}

/// 활동 한 줄. `reply`는 답글 하나, `post_like`·`skin_like`·`skin_install`은 대상과 UTC 날짜별 묶음이다.
struct BoardActivityItem: Decodable, Equatable, Identifiable {
    struct Target: Decodable, Equatable, Hashable {
        var type: String
        var id: String
    }

    var kind: String
    var at: String
    var target: Target
    var count: Int
    var actor: BoardAuthor?
    var preview: String?

    var id: String { "\(kind)-\(target.type)-\(target.id)-\(at)" }
    var isBoard: Bool { target.type == "post" }
    var postId: Int? { isBoard ? Int(target.id) : nil }
}

struct BoardActivityPage: Decodable {
    var items: [BoardActivityItem]
    var next: String?
}

/// 새 소식 확인(`GET /me/pulse`) 응답. 구독 태그별 새 글 수와 활동 수다.
struct BoardPulse: Decodable, Equatable {
    struct NewPosts: Decodable, Equatable {
        var count: Int
        var latestId: Int?
        var byTag: [String: Int]
    }

    var newPosts: NewPosts
    var activity: Int

    /// 메뉴 항목 옆 숫자. 활동과 구독 커뮤니티 새 글의 합이다.
    var total: Int { BoardNewPosts.capped(newPosts.count + activity) }
}

/// 커뮤니티 창 사이드 내비가 고르는 화면. 스레드는 이 화면 위에 겹쳐 열고 닫으면 이 화면으로 돌아온다.
enum BoardRoute: Hashable {
    case home
    case search
    case activity
    case saved
    case liked
    case mine
    case community(String)

    var navId: String {
        switch self {
        case .home: return "home"
        case .search: return "search"
        case .activity: return "activity"
        case .saved: return "saved"
        case .liked: return "liked"
        case .mine: return "mine"
        case .community(let tag): return "community:\(tag)"
        }
    }

    var title: String {
        switch self {
        case .home: return "홈"
        case .search: return "찾기"
        case .activity: return "활동"
        case .saved: return "저장됨"
        case .liked: return "좋아요"
        case .mine: return "내 글"
        case .community(let tag): return "#" + tag
        }
    }

    /// 개인 모음 화면(저장됨·좋아요·내 글)이면 true.
    var isPersonalList: Bool { self == .saved || self == .liked || self == .mine }
}

/// 커뮤니티 피드 정렬.
enum BoardSort: String, CaseIterable, Identifiable {
    case latest
    case popular

    var id: String { rawValue }
    var title: String { self == .latest ? "최신순" : "인기순" }
}

/// 활동 문구와 새 항목 판정.
enum BoardActivityText {
    /// 줄 문구. 스킨은 이름을 모르므로 id를 쓴다.
    static func line(_ item: BoardActivityItem) -> String {
        switch item.kind {
        case "reply":
            let who = item.actor.map { "\($0.name) #\($0.tag)" } ?? "누군가"
            return "\(who)님이 답글을 남겼어요"
        case "post_like":
            return "내 글 \"\(item.preview ?? "")\"에 좋아요 \(item.count)개"
        case "skin_like":
            return "내 스킨 \(item.target.id)에 좋아요 \(item.count)개"
        case "skin_install":
            return "내 스킨 \(item.target.id)를 \(item.count)곳에서 받았어요"
        default:
            return "새 소식 \(item.count)개"
        }
    }

    static func icon(_ item: BoardActivityItem) -> String {
        switch item.kind {
        case "reply": return "bubble.left.fill"
        case "skin_install": return "arrow.down.circle.fill"
        default: return "heart.fill"
        }
    }

    /// 마지막으로 활동 화면을 연 시각보다 새 줄이면 true. 본 적이 없으면 모두 새 줄이다.
    static func isNew(_ item: BoardActivityItem, seenAt: String?) -> Bool {
        guard let seenAt else { return true }
        return item.at > seenAt
    }
}

/// 사이드 내비 배지 수 문구. 0이면 nil, 99를 넘으면 "99+".
enum BoardBadge {
    static func text(_ count: Int) -> String? {
        if count <= 0 { return nil }
        return count > BoardLimits.countCap ? "\(BoardLimits.countCap)+" : String(count)
    }
}

extension BoardIdentity {
    /// 서버가 글에 붙이는 작성자 표시(`author.tag`)와 같은 값. 설치 키의 SHA-256 앞 6자다.
    static func authorTag(of key: String) -> String {
        let digest = SHA256.hash(data: Data("board-author\n\(key)".utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(6))
    }
}

extension BoardQuery {
    static func feed(tags: [String], cursor: String?, sort: BoardSort, limit: Int = BoardLimits.pageSize) -> [URLQueryItem] {
        var items = feed(tags: tags, cursor: cursor, limit: limit)
        if sort == .popular { items.append(URLQueryItem(name: "sort", value: sort.rawValue)) }
        return items
    }

    /// 새 소식 확인 질의. 태그마다 마지막으로 본 글 id를 같은 순서로 보낸다.
    static func pulse(tags: [String], afters: [Int], activitySince: String?) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if !tags.isEmpty {
            items.append(URLQueryItem(name: "tags", value: tags.joined(separator: ",")))
            items.append(URLQueryItem(name: "after", value: afters.map(String.init).joined(separator: ",")))
        }
        if let activitySince { items.append(URLQueryItem(name: "activitySince", value: activitySince)) }
        return items
    }

    static func before(_ cursor: String?, limit: Int = BoardLimits.pageSize) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let cursor { items.append(URLQueryItem(name: "before", value: cursor)) }
        items.append(URLQueryItem(name: "limit", value: String(limit)))
        return items
    }
}

extension BoardSettings {
    static let activitySeenKey = "activitySeenAt"
    static let tagSeenPrefix = "boardSeenPostId."
    static let subsSyncedKey = "boardSubsSynced"

    /// 활동 화면을 마지막으로 열었을 때 가장 새 줄의 시각(ISO). 한 번도 열지 않았으면 nil이다.
    var activitySeenAt: String? { defaults.string(forKey: Self.activitySeenKey) }

    func markActivitySeen(_ at: String) {
        if let stored = activitySeenAt, stored >= at { return }
        defaults.set(at, forKey: Self.activitySeenKey)
    }

    /// 활동 수를 셀 기준 시각. 활동 화면을 한 번도 열지 않았으면 지금 시각을 기준으로 저장해, 업데이트 직후 지난 활동이 한꺼번에 숫자로 잡히지 않게 한다.
    func activityBaseline(now: Date = Date()) -> String {
        if let stored = activitySeenAt { return stored }
        let at = ISO8601DateFormatter().string(from: now)
        defaults.set(at, forKey: Self.activitySeenKey)
        return at
    }

    /// 커뮤니티별 마지막으로 본 글 id. 처음이면 종전 하나짜리 기준(`boardSeenPostId`)을 복사해 쓴다.
    func seenId(tag: String, now: Date = Date()) -> Int {
        if let stored = defaults.object(forKey: Self.tagSeenPrefix + tag) as? Int { return stored }
        let base = seenId(now: now)
        defaults.set(base, forKey: Self.tagSeenPrefix + tag)
        return base
    }

    func markSeen(tag: String, id: Int) {
        if let stored = defaults.object(forKey: Self.tagSeenPrefix + tag) as? Int, stored >= id { return }
        defaults.set(id, forKey: Self.tagSeenPrefix + tag)
    }

    /// 기기 구독 목록을 서버에 한 번 올렸으면 true.
    var subscriptionsSynced: Bool {
        get { defaults.bool(forKey: Self.subsSyncedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.subsSyncedKey) }
    }

    /// 서버 구독 목록으로 기기 캐시를 바꾼다.
    func replaceSubscriptions(_ tags: [String]) {
        defaults.set(tags, forKey: Self.subscribedKey)
    }
}

/// 구독 동기화 규칙. 첫 동기화는 기기 목록을 서버 목록 뒤에 합치고, 이후에는 서버 목록이 기준이다.
enum BoardSubscriptionSync {
    static func merged(server: [String], device: [String], firstSync: Bool) -> [String] {
        guard firstSync else { return server }
        var list = server
        for tag in device where !list.contains(tag) { list.append(tag) }
        return list
    }

    /// 첫 동기화 때 서버에 올릴 기기 태그. 서버에 이미 있는 것은 뺀다.
    static func uploads(server: [String], device: [String]) -> [String] {
        device.filter { !server.contains($0) }
    }
}

extension BoardClient {
    static func feed(tags: [String], cursor: String?, sort: BoardSort, key: String) async throws -> BoardFeedPage {
        try await get(BoardFeedPage.self, path: "board/posts", query: BoardQuery.feed(tags: tags, cursor: cursor, sort: sort), key: key)
    }

    static func pulse(tags: [String], afters: [Int], activitySince: String?, key: String) async throws -> BoardPulse {
        try await get(BoardPulse.self, path: "me/pulse", query: BoardQuery.pulse(tags: tags, afters: afters, activitySince: activitySince), key: key)
    }

    static func savedPosts(before: String?, key: String) async throws -> BoardSavedPage {
        var query = BoardQuery.before(before)
        query.insert(URLQueryItem(name: "kind", value: "post"), at: 0)
        return try await get(BoardSavedPage.self, path: "me/saves", query: query, key: key)
    }

    static func likedPosts(before: String?, key: String) async throws -> BoardSavedPage {
        try await get(BoardSavedPage.self, path: "board/me/likes", query: BoardQuery.before(before), key: key)
    }

    static func myPosts(cursor: String?, key: String) async throws -> BoardFeedPage {
        try await get(BoardFeedPage.self, path: "board/me/posts", query: BoardQuery.feed(tags: [], cursor: cursor), key: key)
    }

    static func save(postId: Int, saved: Bool, key: String) async throws -> BoardSaveResult {
        let data = try await postJSON(path: "me/saves", object: ["kind": "post", "id": String(postId), "saved": saved], key: key)
        return try decode(BoardSaveResult.self, data)
    }

    static func activity(before: String?, key: String) async throws -> BoardActivityPage {
        try await get(BoardActivityPage.self, path: "me/activity", query: BoardQuery.before(before, limit: 50), key: key)
    }

    static func communities(key: String) async throws -> BoardCommunityList {
        try await get(BoardCommunityList.self, path: "board/communities", key: key)
    }

    static func community(tag: String, key: String) async throws -> BoardCommunityInfo {
        try await get(BoardCommunityInfo.self, path: "board/communities/\(tag)", key: key)
    }

    static func subscriptions(key: String) async throws -> BoardSubscriptionList {
        try await get(BoardSubscriptionList.self, path: "me/subscriptions", key: key)
    }

    static func subscribe(tag: String, subscribed: Bool, key: String) async throws -> BoardSubscribeResult {
        let data = try await postJSON(path: "me/subscriptions", object: ["kind": "tag", "target": tag, "subscribed": subscribed], key: key)
        return try decode(BoardSubscribeResult.self, data)
    }
}
