import AppKit
import CryptoKit
import SwiftUI

/// 이 설치의 키(커뮤니티와 같은 `X-Board-Key`)와 기기 이전용 복구 코드. 키 값은 로그·진단에 쓰지 않는다.
enum InstallKey {
    static let header = "X-Board-Key"
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    static let groupLength = 8
    static let checkLength = 4

    /// 지금 설치 키. 없으면 커뮤니티 규칙대로 새로 만든다.
    static func current() -> String { BoardSettings().installKey() }

    /// 설치 키를 바꾼다. 형식이 틀리면 false이고 아무것도 바꾸지 않는다. 좋아요 기록 캐시는 비운다.
    @discardableResult
    static func replace(with key: String, defaults: UserDefaults = .standard) -> Bool {
        guard BoardIdentity.isValid(key) else { return false }
        defaults.set(key, forKey: BoardSettings.installKeyKey)
        defaults.removeObject(forKey: SkinLikesModel.likedKey)
        return true
    }

    private static func bytes(of key: String) -> [UInt8]? {
        guard BoardIdentity.isValid(key) else { return nil }
        let b64 = key.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "="
        guard let data = Data(base64Encoded: b64), data.count == 32 else { return nil }
        return [UInt8](data)
    }

    private static func base32(_ bytes: [UInt8], length: Int) -> String {
        var out = ""
        var buffer = 0
        var bits = 0
        for b in bytes {
            buffer = (buffer << 8) | Int(b)
            bits += 8
            while bits >= 5, out.count < length {
                out.append(alphabet[(buffer >> (bits - 5)) & 31])
                bits -= 5
            }
            buffer &= (1 << bits) - 1
        }
        if bits > 0, out.count < length { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return out
    }

    private static func check(_ bytes: [UInt8]) -> String {
        base32(Array(SHA256.hash(data: Data(bytes))), length: checkLength)
    }

    /// 설치 키를 Crockford base32 52자와 확인 문자 4자로 바꿔 8자씩 대시로 나눈 코드. 키 형식이 틀리면 nil이다.
    static func recoveryCode(for key: String) -> String? {
        guard let bytes = bytes(of: key) else { return nil }
        let chars = Array(base32(bytes, length: 52) + check(bytes))
        return stride(from: 0, to: chars.count, by: groupLength)
            .map { String(chars[$0..<min($0 + groupLength, chars.count)]) }
            .joined(separator: "-")
    }

    /// 복구 코드를 설치 키로 되돌린다. 대시·공백·소문자는 무시하고 O는 0, I·L은 1로 읽는다. 확인 문자가 맞지 않으면 nil이다.
    static func key(fromRecoveryCode code: String) -> String? {
        var chars: [Character] = []
        for c in code.uppercased() where c != "-" && !c.isWhitespace {
            switch c {
            case "O": chars.append("0")
            case "I", "L": chars.append("1")
            default: chars.append(c)
            }
        }
        guard chars.count == 52 + checkLength else { return nil }
        var buffer = 0
        var bits = 0
        var bytes: [UInt8] = []
        for c in chars.prefix(52) {
            guard let v = alphabet.firstIndex(of: c) else { return nil }
            buffer = (buffer << 5) | v
            bits += 5
            if bits >= 8 {
                bytes.append(UInt8((buffer >> (bits - 8)) & 0xff))
                bits -= 8
                buffer &= (1 << bits) - 1
            }
        }
        guard bytes.count == 32, buffer == 0, String(chars.suffix(checkLength)) == check(bytes) else { return nil }
        let key = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return BoardIdentity.isValid(key) ? key : nil
    }
}

/// 서버의 좋아요 응답.
struct SkinLikeResult: Decodable, Equatable {
    var id: String
    var liked: Bool
    var likeCount: Int
}

/// `/me/creator` 응답. 좋아요 합계는 자기 스킨에 누른 좋아요를 뺀 값이다.
struct SkinCreatorSummary: Decodable, Equatable {
    struct Skin: Decodable, Equatable {
        var id: String
        var likes: Int
        var downloads: Int
        /// 이 스킨을 받은 서로 다른 설치 수. 이 키를 주지 않는 서버면 nil이다.
        var installs: Int? = nil
        var newLikes: Int? = nil
        var newInstalls: Int? = nil
    }

    var skins: [Skin]
    var likes: Int
    var downloads: Int
    /// 내 스킨을 받은 서로 다른 설치 수. 이 키를 주지 않는 서버면 nil이다.
    var installs: Int? = nil
    /// `recentSince` 이후 받은 새 좋아요(내 좋아요 제외). 이 키를 주지 않는 서버면 nil이다.
    var newLikes: Int? = nil
    /// `recentSince` 이후 새로 받은 설치 수. 이 키를 주지 않는 서버면 nil이다.
    var newInstalls: Int? = nil
    /// 최근 반응을 센 첫날(UTC, yyyy-MM-dd). 오늘을 포함한 7일이다.
    var recentSince: String? = nil

    /// 업로드 창 맨 위 첫 줄. 설치 수를 주는 서버면 "N개 설치에서 함께하는 중"을 덧붙인다.
    var lineText: String {
        let base = "내가 올린 스킨 \(skins.count)개 · 받은 좋아요 \(likes.formatted()) · 내려받기 \(downloads.formatted())"
        guard let installs else { return base }
        return base + " · \(installs.formatted())개 설치에서 함께하는 중"
    }

    /// 최근 7일 새 반응 줄. 새 좋아요와 새 설치가 모두 없거나 서버가 주지 않으면 nil이다.
    var recentText: String? {
        let (l, i) = (newLikes ?? 0, newInstalls ?? 0)
        guard l > 0 || i > 0 else { return nil }
        return "최근 7일 새 좋아요 \(l.formatted()) · 새 설치 \(i.formatted())"
    }
}

/// 좋아요 수와 내가 누른 좋아요. 화면과 시험이 같은 규칙을 쓴다. `liked`는 최근에 누른 것이 앞이다.
struct SkinLikeState: Equatable {
    var counts: [String: Int] = [:]
    var liked: [String] = []

    func isLiked(_ id: String) -> Bool { liked.contains(id) }
    func count(_ id: String) -> Int { counts[id] ?? 0 }

    /// 서버 응답 전에 바로 보일 상태. 누르면 맨 앞에 넣고 수를 1 올리며, 취소하면 빼고 1 내린다(0 아래로 내려가지 않음).
    func toggled(_ id: String) -> SkinLikeState {
        var next = self
        if isLiked(id) {
            next.liked.removeAll { $0 == id }
            next.counts[id] = max(0, count(id) - 1)
        } else {
            next.liked.insert(id, at: 0)
            next.counts[id] = count(id) + 1
        }
        return next
    }

    /// 서버가 돌려준 값으로 맞춘다.
    func confirmed(_ r: SkinLikeResult) -> SkinLikeState {
        var next = self
        next.counts[r.id] = r.likeCount
        if r.liked {
            if !next.liked.contains(r.id) { next.liked.insert(r.id, at: 0) }
        } else {
            next.liked.removeAll { $0 == r.id }
        }
        return next
    }

    /// 실패한 스킨 하나만 `before` 상태로 되돌린다. 다른 스킨의 변화는 그대로 둔다.
    func reverted(_ id: String, to before: SkinLikeState) -> SkinLikeState {
        var next = self
        next.counts[id] = before.counts[id]
        next.liked.removeAll { $0 == id }
        if let at = before.liked.firstIndex(of: id) { next.liked.insert(id, at: min(at, next.liked.count)) }
        return next
    }

    private func likes(_ item: SkinStoreListing) -> Int { count(item.entry.id) }

    /// 좋아요 많은 순. 같으면 받은 순서를 지킨다. 공식 스킨도 서버 좋아요 수로 센다.
    func ranked(_ items: [SkinStoreListing]) -> [SkinStoreListing] {
        items.enumerated()
            .sorted { a, b in
                let (x, y) = (likes(a.element), likes(b.element))
                return x != y ? x > y : a.offset < b.offset
            }
            .map(\.element)
    }

    /// 좋아요를 누른 공식·커뮤니티 스킨만, 최근에 누른 순서로.
    func likedOnly(_ items: [SkinStoreListing]) -> [SkinStoreListing] {
        let byId = Dictionary(items.map { ($0.entry.id, $0) }, uniquingKeysWith: { a, _ in a })
        return liked.compactMap { byId[$0] }
    }

    /// "사랑받는 스킨" 구역. 좋아요가 1개 이상인 스킨을 좋아요 많은 순으로 `limit`개까지.
    func loved(_ items: [SkinStoreListing], limit: Int = SkinLikesModel.lovedCount) -> [SkinStoreListing] {
        Array(ranked(items).prefix { likes($0) > 0 }.prefix(limit))
    }
}

/// 좋아요 서버 호출. 테스트에서는 가짜로 바꾼다.
struct SkinLikesTransport {
    var counts: () async throws -> [String: Int]
    var myLikes: () async throws -> [String]
    var setLike: (String, Bool) async throws -> SkinLikeResult
    var creator: () async throws -> SkinCreatorSummary
}

/// 커뮤니티 서버의 좋아요 주소를 부른다. 제한 시간 30초, 리다이렉트는 따르지 않는다. 응답은 1MB까지 읽는다.
enum SkinLikesHTTP {
    static let timeout: TimeInterval = 30
    static let maxBytes = 1024 * 1024
    static let pageSize = 200
    static let maxPages = 5

    private final class RedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func call(_ method: String, _ path: String, query: [URLQueryItem] = []) async throws -> Data {
        if CommunityStore.isPlaceholder { throw CommunityApiError(status: 0, code: "unavailable", text: "커뮤니티 서버 주소가 아직 정해지지 않았어요") }
        guard var components = URLComponents(url: CommunityStore.feedBase.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw CommunityApiError(status: 0, code: nil, text: "요청 주소를 만들지 못했어요")
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url, OnlineUpdate.isAllowed(url) else {
            throw CommunityApiError(status: 0, code: nil, text: "허용하지 않는 주소라 연결하지 않았어요")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("SessionPet/\(UpdateKit.runningVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(InstallKey.current(), forHTTPHeaderField: InstallKey.header)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 2
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: RedirectBlocker())
        } catch {
            throw CommunityApiError(status: 0, code: "offline", text: "서버에 연결하지 못했어요. 네트워크를 확인해 주세요")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            struct Reply: Decodable { var error: String?; var message: String? }
            let reply = try? JSONDecoder().decode(Reply.self, from: data.prefix(64 * 1024))
            let message = reply?.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw CommunityApiError(status: status, code: reply?.error,
                                    text: message.isEmpty ? "서버가 요청을 받지 않았어요 (HTTP \(status))" : String(message.prefix(200)))
        }
        guard data.count <= maxBytes else { throw CommunityApiError(status: status, code: nil, text: "서버 응답이 너무 커서 읽지 않았어요") }
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        guard let value = try? JSONDecoder().decode(type, from: data) else {
            throw CommunityApiError(status: 200, code: nil, text: "서버 응답을 읽지 못했어요")
        }
        return value
    }

    static let live = SkinLikesTransport(
        counts: {
            struct Reply: Decodable { var likes: [String: Int] }
            let likes = try decode(Reply.self, try await call("GET", "skins/likes")).likes
            return likes.filter { SkinStoreKit.isValidId($0.key) && $0.value >= 0 }
        },
        myLikes: {
            struct Item: Decodable { var id: String }
            struct Reply: Decodable { var likes: [Item]; var next: String? }
            var ids: [String] = []
            var before: String?
            for _ in 0..<maxPages {
                var query = [URLQueryItem(name: "limit", value: String(pageSize))]
                if let before { query.append(URLQueryItem(name: "before", value: before)) }
                let page = try decode(Reply.self, try await call("GET", "me/likes", query: query))
                ids += page.likes.map(\.id).filter(SkinStoreKit.isValidId)
                guard let next = page.next else { break }
                before = next
            }
            return ids
        },
        setLike: { id, liked in
            guard SkinStoreKit.isValidId(id) else { throw CommunityApiError(status: 0, code: nil, text: "스킨 id 형식이 맞지 않아요") }
            return try decode(SkinLikeResult.self, try await call(liked ? "POST" : "DELETE", "skins/\(id)/like"))
        },
        creator: { try decode(SkinCreatorSummary.self, try await call("GET", "me/creator")) }
    )
}

/// 상점의 좋아요 상태. 좋아요 수는 서버에서, 내가 누른 좋아요는 서버 목록과 기기 캐시(UserDefaults `skinLikedIds`)에서 읽는다.
/// 누르면 화면을 먼저 바꾸고 서버가 거절하면 그 스킨만 되돌린다.
@MainActor
final class SkinLikesModel: ObservableObject {
    nonisolated static let likedKey = "skinLikedIds"
    nonisolated static let lovedCount = 4
    static let reloadSeconds: TimeInterval = 60
    /// 상점 화면이 함께 쓰는 좋아요 상태. `SESSIONPET_TEST_HOOKS=1` 점검만 화면을 만들기 전에 바꾼다.
    static var shared = SkinLikesModel()

    @Published private(set) var state: SkinLikeState
    @Published private(set) var pending: Set<String> = []
    @Published var errorText: String?

    private let transport: SkinLikesTransport
    private let save: ([String]) -> Void
    private var loadedAt: Date?
    private var errorWork: DispatchWorkItem?

    init(transport: SkinLikesTransport = SkinLikesHTTP.live, cached: [String]? = nil, save: (([String]) -> Void)? = nil) {
        self.transport = transport
        let d = UserDefaults.standard
        state = SkinLikeState(counts: [:], liked: cached ?? d.stringArray(forKey: Self.likedKey) ?? [])
        self.save = save ?? { d.set($0, forKey: Self.likedKey) }
    }

    /// 좋아요 수와 내 좋아요 목록을 받는다. 1분 안에 받았으면 `force`가 아닌 한 다시 받지 않는다.
    func load(force: Bool = false) {
        if !force, let at = loadedAt, Date().timeIntervalSince(at) < Self.reloadSeconds { return }
        loadedAt = Date()
        Task { await reload() }
    }

    func reload() async {
        async let countsResult = transport.counts()
        async let mineResult = transport.myLikes()
        if let counts = try? await countsResult {
            state.counts = counts
        }
        do {
            let mine = try await mineResult
            state.liked = mine
            save(mine)
        } catch {
            UpdateKit.log("내 좋아요 목록 받기 실패: \((error as? CommunityApiError)?.text ?? error.localizedDescription)")
        }
    }

    /// 좋아요를 누르거나 취소한다. 같은 스킨의 요청이 끝나기 전에는 다시 받지 않는다.
    func toggle(_ id: String) async {
        guard !pending.contains(id) else { return }
        let before = state
        let want = !state.isLiked(id)
        state = state.toggled(id)
        pending.insert(id)
        defer { pending.remove(id) }
        do {
            let result = try await transport.setLike(id, want)
            state = state.confirmed(result)
        } catch {
            state = state.reverted(id, to: before)
            show((error as? CommunityApiError)?.text ?? "좋아요를 반영하지 못했어요")
        }
        save(state.liked)
    }

    private func show(_ text: String) {
        errorText = "좋아요를 반영하지 못했어요. \(text)"
        errorWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.errorText = nil }
        errorWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    func creator() async throws -> SkinCreatorSummary { try await transport.creator() }
}

/// 스킨 카드와 상세의 좋아요 버튼과 수.
struct SkinHeartButton: View {
    @ObservedObject var likes = SkinLikesModel.shared
    let id: String

    var body: some View {
        let on = likes.state.isLiked(id)
        Button {
            if !on { Telemetry.track("feature_used", feature: "store.like") }
            Task { await likes.toggle(id) }
        } label: {
            Label("\(likes.state.count(id))", systemImage: on ? "heart.fill" : "heart")
                .foregroundStyle(on ? Color.pink : Color.secondary)
                .monospacedDigit()
        }
        .buttonStyle(.plain)
        .disabled(likes.pending.contains(id))
        .help(on ? "좋아요 취소" : "좋아요 누르기")
        .accessibilityLabel(on ? "좋아요 취소, \(likes.state.count(id))개" : "좋아요 누르기, \(likes.state.count(id))개")
    }
}

/// 업로드 화면의 제작자 요약 한 줄. 올린 스킨이 없거나 받지 못하면 보이지 않는다.
struct SkinCreatorSummaryLine: View {
    @State private var summary: SkinCreatorSummary?

    var body: some View {
        Group {
            if let summary, !summary.skins.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Label(summary.lineText, systemImage: "heart.text.square")
                    if let recent = summary.recentText {
                        Label(recent, systemImage: "sparkles")
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }
        }
        .task { summary = try? await SkinLikesModel.shared.creator() }
    }
}

/// 설정 창 고급 탭의 설치 키 내보내기·가져오기.
struct InstallKeyControls: View {
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("설치 키 내보내기…") { exportKey() }
                Button("설치 키 가져오기…") { importKey() }
            }
            Text("다른 Mac으로 옮길 때 복구 코드를 내보내 새 기기에서 가져오면 좋아요, 커뮤니티 글, 올린 스킨의 제작자 기록이 이어져요.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let status {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func exportKey() {
        guard let code = InstallKey.recoveryCode(for: InstallKey.current()) else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "설치 키 복구 코드"
        alert.informativeText = "\(code)\n\n이 코드를 가진 사람은 이 기기 이름으로 좋아요를 누르고 글을 쓸 수 있어요. 남에게 보여 주지 마세요."
        alert.addButton(withTitle: "복사")
        alert.addButton(withTitle: "닫기")
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            status = "복구 코드를 복사했어요"
        }
    }

    private func importKey() {
        NSApp.activate(ignoringOtherApps: true)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = "XXXXXXXX-XXXXXXXX-…"
        let alert = NSAlert()
        alert.messageText = "설치 키를 가져올까요?"
        alert.informativeText = "가져오면 이 기기의 설치 키가 바뀌어요. 지금 키로 누른 좋아요, 쓴 글, 올린 스킨의 제작자 기록은 새 키를 따라가지 않아요. 바꾸기 전에 지금 키를 내보내 두세요."
        alert.accessoryView = field
        alert.addButton(withTitle: "가져오기")
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let key = InstallKey.key(fromRecoveryCode: field.stringValue), InstallKey.replace(with: key) else {
            status = "복구 코드가 맞지 않아요. 대시를 포함해 그대로 붙여 넣어 주세요"
            return
        }
        SkinLikesModel.shared.load(force: true)
        status = "설치 키를 바꿨어요. 열려 있는 커뮤니티 창은 다시 열면 반영돼요"
    }
}

/// 좋아요 점검(`--check-skin-likes`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다. 네트워크와 저장된 설정을 쓰지 않는다.
@MainActor
enum SkinLikesCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        func entry(_ id: String) -> SkinStoreEntry {
            SkinStoreEntry(id: id, name: id, author: "a", description: "", file: "\(id).sessionpet-skin", sha256: "", size: 1,
                           preview: "\(id).png", previewSha256: id, tags: [], minAppVersion: "2.2.0")
        }
        let a = "aaaaaaaaaa", b = "bbbbbbbbbb", c = "cccccccccc"
        let items = [SkinStoreListing(source: .official, entry: entry("official01")),
                     SkinStoreListing(source: .community, entry: entry(a)),
                     SkinStoreListing(source: .community, entry: entry(b)),
                     SkinStoreListing(source: .community, entry: entry(c))]

        let base = SkinLikeState(counts: [a: 2, b: 5, "official01": 3], liked: [b])
        let on = base.toggled(a)
        expect("누르면 채우고 수가 1 오름, 최근 좋아요가 맨 앞", on.isLiked(a) && on.count(a) == 3 && on.liked == [a, b])
        let off = on.toggled(a)
        expect("다시 누르면 취소되고 수가 되돌아감", !off.isLiked(a) && off.count(a) == 2)
        expect("수가 0이면 취소해도 0 아래로 내려가지 않음", SkinLikeState(counts: [:], liked: [c]).toggled(c).count(c) == 0)
        let reverted = on.toggled(b).reverted(a, to: base)
        expect("실패한 스킨만 되돌리고 다른 스킨 변화는 유지", !reverted.isLiked(a) && reverted.count(a) == 2 && !reverted.isLiked(b) && reverted.count(b) == 4)
        expect("서버 값으로 맞춤", on.confirmed(SkinLikeResult(id: a, liked: true, likeCount: 9)).count(a) == 9)
        expect("좋아요 많은 순은 공식 스킨도 서버 좋아요 수로 세고 같으면 받은 순서",
               SkinStoreOrder.sorted(items, by: .likes, stats: nil, likes: base).map(\.entry.id) == [b, "official01", a, c])
        expect("좋아요가 없는 공식 스킨은 0으로 뒤에",
               SkinStoreOrder.sorted(items, by: .likes, stats: nil, likes: SkinLikeState(counts: [a: 1])).map(\.entry.id) == [a, "official01", b, c])
        let official = base.toggled("official01")
        expect("공식 스킨도 눌러 채우고 수가 1 오르며 취소하면 되돌아감",
               official.isLiked("official01") && official.count("official01") == 4 && !official.toggled("official01").isLiked("official01")
                   && official.toggled("official01").count("official01") == 3)
        expect("서버가 돌려준 공식 스킨 좋아요 수로 맞춤",
               base.confirmed(SkinLikeResult(id: "official01", liked: true, likeCount: 7)).count("official01") == 7)
        expect("내 좋아요 구역은 공식 스킨도 최근 순으로 섞음", official.likedOnly(items).map(\.entry.id) == ["official01", b])
        expect("공식 id(소문자·하이픈)는 좋아요 id 규칙을 통과", SkinStoreKit.isValidId("kbo-lg") && SkinStoreKit.isValidId("chiikawa"))
        expect("좋아요 많은 순은 내려받기 집계 없이 고를 수 있음", !SkinStoreSort.likes.needsStats && SkinStoreSort.week.needsStats)
        expect("좋아요 구역은 누른 커뮤니티 스킨을 최근 순으로", on.likedOnly(items).map(\.entry.id) == [a, b])
        expect("사랑받는 스킨은 좋아요 1개 이상만, 공식 포함", base.loved(items).map(\.entry.id) == [b, "official01", a])

        var saved: [[String]] = []
        let fail = SkinLikesTransport(counts: { [a: 2] }, myLikes: { [] },
                                      setLike: { _, _ in throw CommunityApiError(status: 429, code: "ip_daily_limit", text: "한도") },
                                      creator: { SkinCreatorSummary(skins: [], likes: 0, downloads: 0) })
        let model = SkinLikesModel(transport: fail, cached: [], save: { saved.append($0) })
        var done = false
        Task {
            await model.reload()
            await model.toggle(a)
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        expect("서버가 거절하면 좋아요와 수를 되돌리고 오류 문구를 둠", !model.state.isLiked(a) && model.state.count(a) == 2 && model.errorText != nil)
        expect("되돌린 상태를 캐시에 저장", saved.last == [])

        let ok = SkinLikesTransport(counts: { [a: 2] }, myLikes: { [b] },
                                    setLike: { id, liked in SkinLikeResult(id: id, liked: liked, likeCount: liked ? 3 : 2) },
                                    creator: { SkinCreatorSummary(skins: [], likes: 0, downloads: 0) })
        let model2 = SkinLikesModel(transport: ok, cached: [c], save: { saved.append($0) })
        expect("서버 목록을 받기 전에는 기기 캐시를 씀", model2.state.liked == [c])
        done = false
        Task {
            await model2.reload()
            await model2.toggle(a)
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        expect("성공하면 서버 값으로 확정하고 좋아요 구역 맨 앞", model2.state.liked == [a, b] && model2.state.count(a) == 3 && model2.errorText == nil)

        let key = BoardIdentity.makeKey()
        let code = InstallKey.recoveryCode(for: key) ?? ""
        expect("복구 코드는 8자 7묶음을 대시로 연결",
               code.range(of: #"^([0-9A-HJKMNP-TV-Z]{8}-){6}[0-9A-HJKMNP-TV-Z]{8}$"#, options: .regularExpression) != nil)
        expect("복구 코드 왕복", InstallKey.key(fromRecoveryCode: code) == key)
        expect("소문자·공백도 읽음", InstallKey.key(fromRecoveryCode: " " + code.lowercased().replacingOccurrences(of: "-", with: " ") + "\n") == key)
        var typo = Array(code)
        typo[3] = typo[3] == "7" ? "8" : "7"
        expect("한 글자 틀리면 거절", InstallKey.key(fromRecoveryCode: String(typo)) == nil)
        expect("길이가 틀리면 거절", InstallKey.key(fromRecoveryCode: String(code.dropLast())) == nil)
        expect("형식이 틀린 키는 코드를 만들지 않음", InstallKey.recoveryCode(for: "short") == nil)

        print(failures == 0 ? "스킨 좋아요 점검 통과" : "스킨 좋아요 점검 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
