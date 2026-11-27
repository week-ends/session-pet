import Foundation
import ImageIO
import Security

/// 커뮤니티 서버가 돌려주는 작성자 표시. `tag`는 같은 설치가 쓴 글을 구분하는 6자 표시다.
struct BoardAuthor: Decodable, Equatable, Hashable {
    var name: String
    var tag: String
}

/// 글에 붙은 이미지 한 장. `path`는 서버 기준 주소 아래의 상대 경로(`board/images/<key>`)다.
struct BoardImage: Decodable, Equatable, Hashable {
    var path: String
    var type: String
    var width: Int
    var height: Int
    var size: Int

    var isGif: Bool { type == "image/gif" }
}

struct BoardPost: Decodable, Identifiable, Equatable {
    var id: Int
    var author: BoardAuthor
    var body: String
    var createdAt: String
    var tags: [String]
    var images: [BoardImage]
    var replyCount: Int
    var likeCount: Int
    var liked: Bool
    var saved: Bool?
    var mine: Bool?
    var community: BoardCommunityBadge?
    /// 운영자가 정한 진행 표시. 반영한 글은 "done"이다. 이 필드가 없는 구버전 서버 응답은 nil이다.
    var status: String?
}

struct BoardReply: Decodable, Identifiable, Equatable {
    var id: Int
    var author: BoardAuthor
    var body: String
    var createdAt: String
    /// 관리자 API로 단 운영자 답글이면 true. 이 필드가 없는 구버전 서버 응답은 nil이다.
    var official: Bool?
}

/// 글 머리의 진행 표시. 서버 `status`가 "done"일 때만 "반영됨"이고 모르는 값은 표시하지 않는다.
enum BoardStatusLabel {
    static let doneText = "반영됨"

    static func text(_ post: BoardPost) -> String? {
        post.status == "done" ? doneText : nil
    }
}

/// 답글 이름 옆 운영자 배지. 서버가 `official: true`를 준 답글에만 붙인다. 이름이 "운영자"여도 이 값이 없으면 붙이지 않는다.
enum BoardOfficialBadge {
    static let text = "운영자"

    static func show(_ reply: BoardReply) -> Bool {
        reply.official == true
    }
}

struct BoardFeedPage: Decodable {
    var posts: [BoardPost]
    var nextCursor: String?
}

struct BoardThreadPage: Decodable {
    var post: BoardPost
    var replies: [BoardReply]
    var nextCursor: String?
}

struct BoardCount: Decodable, Equatable {
    var count: Int
    var latestId: Int?
}

struct BoardTagCount: Decodable, Equatable {
    var tag: String
    var count: Int
}

struct BoardTagList: Decodable {
    var defaults: [String]
    var popular: [BoardTagCount]
}

struct BoardLikeResult: Decodable, Equatable {
    var liked: Bool
    var likeCount: Int
}

struct BoardReportResult: Decodable, Equatable {
    var counted: Bool
    var hidden: Bool
}

struct BoardPostEnvelope: Decodable { var post: BoardPost }
struct BoardReplyEnvelope: Decodable { var reply: BoardReply }

/// 서버와 같은 한도. 서버가 최종 판정하고 앱은 보내기 전에 같은 기준으로 먼저 거른다.
enum BoardLimits {
    static let bodyChars = 1000
    static let replyChars = 500
    static let nameChars = 20
    static let tagChars = 20
    static let tagsPerPost = 5
    static let filterTags = 10
    static let images = 4
    static let imageBytes = 5 * 1024 * 1024
    static let maxSide = 8192
    static let maxPixels = 40_000_000
    static let pageSize = 20
    static let defaultTags = ["스킨", "기능제안", "질문", "버그"]
    static let defaultSubscription = "스킨"
    static let checkInterval: TimeInterval = 5 * 60
    static let newPillInterval: TimeInterval = 60
    static let countCap = 99
}

/// 태그 정리와 입력 해석.
enum BoardTags {
    /// 태그 하나를 서버와 같은 방식으로 정리한다. NFC, 앞의 `#` 제거, 소문자. 비었거나 20자를 넘거나 글자·숫자·`_`·`-` 밖의 문자가 있으면 nil.
    static func normalize(_ raw: String) -> String? {
        var tag = raw.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        while tag.hasPrefix("#") { tag.removeFirst() }
        tag = tag.lowercased()
        guard !tag.isEmpty, tag.unicodeScalars.count <= BoardLimits.tagChars else { return nil }
        guard tag.range(of: #"^[\p{L}\p{N}_-]+$"#, options: .regularExpression) != nil else { return nil }
        return tag
    }

    /// 쉼표나 공백으로 나눈 입력을 태그 목록으로 바꾼다. 중복은 한 번만 남기고 순서를 지킨다. 형식이 틀린 조각은 `rejected`에 담는다.
    static func parse(_ text: String) -> (tags: [String], rejected: [String]) {
        var tags: [String] = []
        var rejected: [String] = []
        for part in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            let piece = String(part)
            if let tag = normalize(piece) {
                if !tags.contains(tag) { tags.append(tag) }
            } else if piece.trimmingCharacters(in: CharacterSet(charactersIn: "#")).isEmpty == false {
                rejected.append(piece)
            }
        }
        return (tags, rejected)
    }
}

/// 피드 전환 탭. Threads의 For you / Following에 해당한다.
enum BoardTab: String, CaseIterable, Identifiable {
    case recommended
    case subscribed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recommended: return "추천"
        case .subscribed: return "구독 중"
        }
    }
}

/// 어느 탭과 태그 페이지에서 어떤 태그로 목록을 요청하는지 정한다.
enum BoardScope {
    /// 요청에 넣을 태그. 태그 페이지면 그 태그 하나, 아니고 구독 중 탭이면 구독 태그 전체, 추천 탭이면 빈 목록(필터 없음).
    /// 구독 중 탭인데 구독 태그가 하나도 없으면 요청할 것이 없어 nil이다.
    static func tags(tab: BoardTab, filter: String?, subscribed: [String]) -> [String]? {
        if let filter { return [filter] }
        switch tab {
        case .recommended: return []
        case .subscribed:
            let list = Array(subscribed.prefix(BoardLimits.filterTags))
            return list.isEmpty ? nil : list
        }
    }
}

/// 화면에 보일 글을 고르는 규칙. 서버 응답이 오기 전에도 구독 변경이 바로 보이도록 앱에서 한 번 더 거른다.
enum BoardFeedRules {
    static let defaultTab: BoardTab = .recommended

    /// 신고한 글을 빼고, 태그 페이지면 그 태그, 구독 중 탭이면 구독 태그가 하나라도 붙은 글만 남긴다. 최신(id가 큰) 글이 앞이다.
    static func visible(posts: [BoardPost], tab: BoardTab, filter: String?, subscribed: [String], reported: Set<String>) -> [BoardPost] {
        let scope = BoardScope.tags(tab: tab, filter: filter, subscribed: subscribed)
        return posts
            .filter { !reported.contains("p\($0.id)") }
            .filter { post in
                guard let scope else { return false }
                return scope.isEmpty || !Set(scope).isDisjoint(with: post.tags)
            }
            .sorted { $0.id > $1.id }
    }
}

/// 구독 중 탭의 새 글 알림 표시 규칙.
enum BoardNewPosts {
    /// 새 글 알약의 위쪽 여백. 글쓰기 줄이 보이면 그 아래에, 스크롤해 사라지면 맨 위 10pt에 둔다.
    static func pillTop(composeBottom: CGFloat) -> CGFloat { max(10, composeBottom + 10) }

    static func capped(_ count: Int) -> Int { max(0, min(count, BoardLimits.countCap)) }

    /// 알약 문구. 새 글이 없으면 nil, 99개 이상이면 "새 글 99+개".
    static func pillText(_ count: Int) -> String? {
        let n = capped(count)
        if n == 0 { return nil }
        return n >= BoardLimits.countCap ? "새 글 \(BoardLimits.countCap)+개" : "새 글 \(n)개"
    }

    /// 알약은 구독 중 탭의 맨 위 목록(태그 페이지가 아님)을 보고 있고 새 글이 있을 때만 뜬다.
    static func showsPill(tab: BoardTab, filter: String?, count: Int) -> Bool {
        tab == .subscribed && filter == nil && capped(count) > 0
    }

    /// 구독 중 탭이 아닌 곳을 보고 있을 때 탭 이름 옆에 붙는 점.
    static func showsTabDot(tab: BoardTab, count: Int) -> Bool {
        tab != .subscribed && capped(count) > 0
    }
}

/// 태그 페이지 머리의 글 수 문구. 서버는 최근 30일 많이 쓴 태그 20개의 글 수만 주므로 그 밖의 태그는 받은 글로 센다.
enum BoardTagInfo {
    static func countText(tag: String, popular: [String: Int], loaded: Int, hasMore: Bool) -> String {
        if let count = popular[tag] { return "최근 30일 글 \(count)개" }
        if hasMore { return "글 \(loaded)개 이상" }
        return "글 \(loaded)개"
    }
}

/// 글 링크. 커뮤니티 웹 페이지가 없어 서버의 글 조회 주소를 쓴다.
enum BoardShare {
    static func postURL(id: Int, base: URL) -> String {
        base.appendingPathComponent("board/posts/\(id)").absoluteString
    }
}

/// 요청 주소의 질의 값.
enum BoardQuery {
    static func feed(tags: [String], cursor: String?, limit: Int = BoardLimits.pageSize) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if !tags.isEmpty { items.append(URLQueryItem(name: "tags", value: tags.joined(separator: ","))) }
        if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        items.append(URLQueryItem(name: "limit", value: String(limit)))
        return items
    }

    static func count(tags: [String], after: Int) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if !tags.isEmpty { items.append(URLQueryItem(name: "tags", value: tags.joined(separator: ","))) }
        items.append(URLQueryItem(name: "after", value: String(after)))
        return items
    }

    static func thread(after: String?) -> [URLQueryItem] {
        guard let after else { return [] }
        return [URLQueryItem(name: "after", value: after)]
    }
}

/// 글 id는 밀리초 시각 × 1000에 난수를 더한 값이라 시각에서 대략의 id를 만들 수 있다.
enum BoardIds {
    static func approximate(at date: Date) -> Int {
        Int(date.timeIntervalSince1970 * 1000) * 1000
    }
}

/// 이 기기에 저장하는 커뮤니티 값. 설치 키, 별칭, 구독 태그, 마지막으로 본 글, 새 글 확인 설정, 신고한 글.
struct BoardSettings {
    static let installKeyKey = "boardInstallKey"
    static let aliasKey = "boardAlias"
    static let subscribedKey = "boardSubscribedTags"
    static let seenKey = "boardSeenPostId"
    static let checkKey = "boardNewPostCheck"
    static let reportedKey = "boardReported"

    var defaults: UserDefaults = .standard

    var alias: String {
        get { defaults.string(forKey: Self.aliasKey) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Self.aliasKey) }
    }

    /// 새 글 확인 설정. 저장된 값이 없으면 켬이다.
    var checkEnabled: Bool {
        get { defaults.object(forKey: Self.checkKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.checkKey) }
    }

    /// 구독 중인 태그. 저장된 값이 한 번도 없으면 기본 구독 "기능제안" 하나다. 모두 해지해 빈 목록으로 저장했으면 빈 목록이다.
    var subscribedTags: [String] {
        defaults.stringArray(forKey: Self.subscribedKey) ?? [BoardLimits.defaultSubscription]
    }

    func isSubscribed(_ tag: String) -> Bool { subscribedTags.contains(tag) }

    /// 구독을 더한다. 새로 구독한 태그의 옛 글이 새 글 수에 잡히지 않도록 마지막으로 본 글 기준을 지금으로 올린다.
    @discardableResult
    func subscribe(_ tag: String, now: Date = Date()) -> [String] {
        var list = subscribedTags
        if !list.contains(tag) { list.append(tag) }
        defaults.set(list, forKey: Self.subscribedKey)
        markSeen(BoardIds.approximate(at: now))
        return list
    }

    @discardableResult
    func unsubscribe(_ tag: String) -> [String] {
        let list = subscribedTags.filter { $0 != tag }
        defaults.set(list, forKey: Self.subscribedKey)
        return list
    }

    /// 구독 목록에서 마지막으로 본 글 id. 저장된 값이 없으면 지금 시각 기준 id를 저장하고 돌려줘서 옛 글을 새 글로 세지 않는다.
    func seenId(now: Date = Date()) -> Int {
        if let stored = defaults.object(forKey: Self.seenKey) as? Int { return stored }
        let base = BoardIds.approximate(at: now)
        defaults.set(base, forKey: Self.seenKey)
        return base
    }

    func markSeen(_ id: Int) {
        if let stored = defaults.object(forKey: Self.seenKey) as? Int, stored >= id { return }
        defaults.set(id, forKey: Self.seenKey)
    }

    var reported: Set<String> {
        Set(defaults.stringArray(forKey: Self.reportedKey) ?? [])
    }

    func markReported(_ key: String) {
        defaults.set(Array(reported.union([key])).sorted(), forKey: Self.reportedKey)
    }

    /// 설치마다 만든 임의 32바이트의 base64url(43자). 서버는 이 값의 SHA-256만 저장한다. 없거나 형식이 틀리면 새로 만들어 저장한다.
    func installKey() -> String {
        if let stored = defaults.string(forKey: Self.installKeyKey), BoardIdentity.isValid(stored) { return stored }
        let key = BoardIdentity.makeKey()
        defaults.set(key, forKey: Self.installKeyKey)
        return key
    }
}

enum BoardIdentity {
    static func makeKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func isValid(_ key: String) -> Bool {
        key.range(of: #"^[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil
    }
}

/// 새 글 수를 보여 줄 메뉴 항목 문구.
enum BoardMenu {
    static let title = "스킨 상점"

    /// 새 글이 없으면 이름만, 있으면 옆에 `(3)`, 99건 이상이면 `(99+)`.
    static func title(unseen: Int) -> String {
        if unseen <= 0 { return title }
        return unseen >= BoardLimits.countCap ? "\(title) (\(BoardLimits.countCap)+)" : "\(title) (\(unseen))"
    }
}

enum BoardTime {
    private static let parser: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func date(_ iso: String) -> Date? { parser.date(from: iso) }

    /// "방금", "5분 전", "3시간 전", "2일 전". 7일이 넘으면 날짜(M월 d일)다. 시각을 읽지 못하면 빈 문자열이다.
    static func relative(_ iso: String, now: Date = Date()) -> String {
        guard let then = date(iso) else { return "" }
        let seconds = Int(now.timeIntervalSince(then))
        if seconds < 60 { return "방금" }
        if seconds < 3600 { return "\(seconds / 60)분 전" }
        if seconds < 86_400 { return "\(seconds / 3600)시간 전" }
        if seconds < 7 * 86_400 { return "\(seconds / 86_400)일 전" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let parts = calendar.dateComponents([.month, .day], from: then)
        return "\(parts.month ?? 1)월 \(parts.day ?? 1)일"
    }
}

/// 서버가 돌려준 이미지 경로가 `board/images/<key>` 형식인지 확인하고 주소로 바꾼다. 다른 경로는 nil이다.
enum BoardImagePath {
    static func url(_ path: String, base: URL) -> URL? {
        guard path.range(of: #"^board/images/[a-z0-9]{16}\.(png|jpg|gif|webp)$"#, options: .regularExpression) != nil else { return nil }
        return base.appendingPathComponent(path)
    }
}

enum BoardImageKind: String {
    case png
    case jpeg
    case gif
    case webp

    var mime: String {
        switch self {
        case .png: return "image/png"
        case .jpeg: return "image/jpeg"
        case .gif: return "image/gif"
        case .webp: return "image/webp"
        }
    }

    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .gif: return "gif"
        case .webp: return "webp"
        }
    }
}

/// 붙일 이미지를 올리기 전에 거르는 규칙. 형식은 확장자가 아니라 앞 바이트로 판정한다.
enum BoardImageRules {
    static func kind(of data: Data) -> BoardImageKind? {
        let head = [UInt8](data.prefix(12))
        if head.count >= 8, head[0] == 0x89, head[1] == 0x50, head[2] == 0x4E, head[3] == 0x47, head[4] == 0x0D, head[5] == 0x0A, head[6] == 0x1A, head[7] == 0x0A {
            return .png
        }
        if head.count >= 3, head[0] == 0xFF, head[1] == 0xD8, head[2] == 0xFF { return .jpeg }
        if head.count >= 6, Array(head[0..<4]) == Array("GIF8".utf8), head[4] == 0x37 || head[4] == 0x39, head[5] == 0x61 { return .gif }
        if head.count >= 12, Array(head[0..<4]) == Array("RIFF".utf8), Array(head[8..<12]) == Array("WEBP".utf8) { return .webp }
        return nil
    }

    /// 개수·크기·형식이 한도 안인지 확인하고, 어긋나는 곳의 문구를 돌려준다. 맞으면 nil.
    static func problem(existingCount: Int, byteCount: Int, kind: BoardImageKind?) -> String? {
        if existingCount >= BoardLimits.images { return "이미지는 한 글에 \(BoardLimits.images)장까지 붙일 수 있어요" }
        if byteCount > BoardLimits.imageBytes { return "이미지는 한 장에 5MB까지예요" }
        if kind == nil { return "PNG, JPEG, GIF, WebP 이미지만 붙일 수 있어요" }
        return nil
    }

    static func pixelProblem(width: Int, height: Int) -> String? {
        if width < 1 || height < 1 { return "이미지를 읽지 못했어요" }
        if width > BoardLimits.maxSide || height > BoardLimits.maxSide || width * height > BoardLimits.maxPixels {
            return "이미지가 너무 커요. 가로·세로 8,192픽셀, 4천만 화소 이하만 올릴 수 있어요"
        }
        return nil
    }

    static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (w, h)
    }
}

/// 올릴 준비를 마친 이미지.
struct BoardPreparedImage {
    var data: Data
    var kind: BoardImageKind
    var width: Int
    var height: Int
}

/// 올리기 전 이미지 처리. JPEG는 다시 인코딩해 EXIF(위치 포함)를 지우고, 나머지는 그대로 둔다. 서버도 한 번 더 지운다.
enum BoardImagePrep {
    static let jpegQuality = 0.92

    /// JPEG를 회전 값을 픽셀에 반영해 다시 인코딩한다. 메타데이터는 옮기지 않는다. 디코딩이나 인코딩에 실패하면 nil이다.
    static func stripJPEG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(w, h),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(dest), out.length > 0 else { return nil }
        return out as Data
    }

    /// 한 장을 검사하고 올릴 모양으로 만든다. 문제가 있으면 사용자에게 보일 문구를 돌려준다.
    static func prepare(_ data: Data, existingCount: Int) -> Result<BoardPreparedImage, CommunityApiError> {
        func fail(_ text: String) -> Result<BoardPreparedImage, CommunityApiError> {
            .failure(CommunityApiError(status: 0, code: nil, text: text))
        }
        let kind = BoardImageRules.kind(of: data)
        if let why = BoardImageRules.problem(existingCount: existingCount, byteCount: data.count, kind: kind) {
            return fail(why)
        }
        guard let kind, let size = BoardImageRules.pixelSize(of: data) else { return fail("이미지를 읽지 못했어요") }
        if let why = BoardImageRules.pixelProblem(width: size.width, height: size.height) { return fail(why) }
        guard kind == .jpeg else { return .success(BoardPreparedImage(data: data, kind: kind, width: size.width, height: size.height)) }
        guard let clean = stripJPEG(data) else { return fail("JPEG에서 위치 정보를 지우지 못해 붙이지 않았어요") }
        if clean.count > BoardLimits.imageBytes { return fail("JPEG를 다시 저장했더니 5MB를 넘어요. 더 작은 이미지를 붙여 주세요") }
        let cleanSize = BoardImageRules.pixelSize(of: clean) ?? size
        return .success(BoardPreparedImage(data: clean, kind: .jpeg, width: cleanSize.width, height: cleanSize.height))
    }
}
