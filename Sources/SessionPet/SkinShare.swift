import AppKit
import CryptoKit
import Foundation
import SwiftUI

/// 스킨·묶음 공유 링크. 웹 공유 페이지는 커뮤니티 서버의 `s/<id>`, `p/<id>`이고 앱 딥링크는 `sessionpet://skin/<id>`, `sessionpet://pack/<id>`다.
enum SkinShareLink: Equatable {
    case skin(String)
    case pack(String)

    static let scheme = "sessionpet"

    var id: String {
        switch self {
        case .skin(let id), .pack(let id): return id
        }
    }

    private var host: String {
        switch self {
        case .skin: return "skin"
        case .pack: return "pack"
        }
    }

    private var pagePrefix: String {
        switch self {
        case .skin: return "s"
        case .pack: return "p"
        }
    }

    /// 딥링크를 읽는다. 스킴·호스트·경로 한 칸·id 규칙(`SkinStoreKit.isValidId`) 중 하나라도 어긋나거나 질의·조각·계정·포트가 붙으면 nil이다.
    static func parse(_ url: URL) -> SkinShareLink? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme?.lowercased() == scheme,
              c.user == nil, c.password == nil, c.port == nil, c.query == nil, c.fragment == nil,
              let host = c.host?.lowercased(),
              c.percentEncodedPath.hasPrefix("/") else { return nil }
        let id = String(c.percentEncodedPath.dropFirst())
        guard SkinStoreKit.isValidId(id) else { return nil }
        switch host {
        case "skin": return .skin(id)
        case "pack": return .pack(id)
        default: return nil
        }
    }

    /// 앱 딥링크 주소.
    var appURL: URL { URL(string: "\(Self.scheme)://\(host)/\(id)")! }

    /// 웹 공유 페이지 주소. 기준 주소는 커뮤니티 서버 주소다.
    func pageURL(base: URL = CommunityStore.feedBase) -> URL {
        base.appendingPathComponent(pagePrefix).appendingPathComponent(id)
    }

    /// 커뮤니티 서버 주소가 배포 전 자리표시 값이면 공유 링크를 만들지 않는다.
    static var available: Bool { !CommunityStore.isPlaceholder }

    /// 공유 페이지 주소를 클립보드에 복사하고 사용 통계 `store.share`를 남긴다. 사용 통계는 설정에서 켠 경우에만 보낸다.
    @MainActor
    @discardableResult
    func copy() -> String {
        let text = pageURL().absoluteString
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        Telemetry.track("feature_used", feature: "store.share")
        return text
    }

    /// 링크의 스킨·묶음을 상점에서 찾지 못했을 때 보이는 문구.
    var missingText: String {
        switch self {
        case .skin: return "공유 링크의 스킨을 상점에서 찾지 못했어요. 지워졌거나 숨겨졌을 수 있어요"
        case .pack: return "공유 링크의 묶음을 상점에서 찾지 못했어요"
        }
    }
}

/// 공유 링크를 상점 목록에서 찾은 결과.
enum SkinShareResolution {
    case skin(SkinStoreListing)
    case collection(SkinStoreCollection)
    /// 목록을 아직 받는 중이라 판단을 미룬다.
    case waiting
    case missing(SkinShareLink)
}

enum SkinShareResolver {
    /// 서명을 확인한 목록에서만 찾는다. 스킨은 커뮤니티를 먼저 보고 공식을 본다(서버 공유 페이지와 같은 순서). `settled`가 false면 찾지 못해도 `waiting`이다.
    static func resolve(_ link: SkinShareLink, official: [SkinStoreEntry], community: [SkinStoreEntry],
                        collections: [SkinStoreCollection], settled: Bool) -> SkinShareResolution {
        switch link {
        case .skin(let id):
            if let e = community.first(where: { $0.id == id }) { return .skin(SkinStoreListing(source: .community, entry: e)) }
            if let e = official.first(where: { $0.id == id }) { return .skin(SkinStoreListing(source: .official, entry: e)) }
        case .pack(let id):
            if let c = collections.first(where: { $0.id == id }) { return .collection(c) }
        }
        return settled ? .missing(link) : .waiting
    }

    /// 두 상점 목록 모두 받기를 끝냈으면(성공이든 실패든) true.
    static func settled(_ phases: [SkinStoreModel.Phase]) -> Bool {
        phases.allSatisfy { phase in
            switch phase {
            case .loaded, .failed: return true
            case .idle, .loading: return false
            }
        }
    }
}

/// 스킨 파일을 받는 용도. 커뮤니티 서버는 `detail`은 받기 수로 세지 않고 `install`만 설치당 1회 센다.
enum SkinFetchPurpose: String {
    case detail
    case install

    static let header = "X-SessionPet-Purpose"
    static let installHeader = "X-SessionPet-Install"

    /// 설치 키와 스킨 id로 만든 SHA-256 hex. 스킨마다 값이 달라 서버가 한 설치의 여러 스킨 받기를 잇지 못하고, 설치 키 원문은 보내지 않는다.
    static func installToken(key: String, skinId: String) -> String {
        SkinStoreKit.sha256Hex(Data("skin-install\n\(key)\n\(skinId)".utf8))
    }
}

extension SkinStoreSource {
    /// 스킨 파일 요청에 싣는 헤더. 커뮤니티 서버에만 용도를 알리고 받기에는 설치 토큰을 더한다. 공식 목록(GitHub)에는 아무것도 싣지 않는다.
    func skinRequestHeaders(_ e: SkinStoreEntry, purpose: SkinFetchPurpose, key: () -> String = InstallKey.current) -> [String: String] {
        guard self == .community else { return [:] }
        var headers = [SkinFetchPurpose.header: purpose.rawValue]
        if purpose == .install {
            headers[SkinFetchPurpose.installHeader] = SkinFetchPurpose.installToken(key: key(), skinId: e.id)
        }
        return headers
    }
}

/// 상점 카드·자세히·묶음 화면의 "공유" 버튼. 누르면 공유 페이지 주소를 복사하고 잠시 "복사됨"으로 바뀐다. `compact`면 아이콘만 보인다.
struct SkinShareButton: View {
    let link: SkinShareLink
    var compact = false
    @State private var copied = false
    @State private var token = 0

    var body: some View {
        if SkinShareLink.available {
            Button {
                link.copy()
                token += 1
                let mine = token
                copied = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if token == mine { copied = false }
                }
            } label: {
                if compact {
                    Image(systemName: copied ? "checkmark" : "link")
                } else {
                    Label(copied ? "복사됨" : "공유", systemImage: copied ? "checkmark" : "link")
                }
            }
            .buttonStyle(.borderless)
            .help("공유 링크를 복사해요. 받은 사람은 웹에서 미리 보고 SessionPet에서 열 수 있어요")
            .accessibilityLabel(copied ? "공유 링크 복사됨" : "공유 링크 복사")
        }
    }
}

/// 스킨 상점 창에서 대기 중인 공유 링크(`SkinShopModel.link`)를 목록이 준비되는 대로 열어 준다. 받아 둔 목록에 없으면 목록을 한 번 새로 받은 뒤 다시 찾는다.
struct SkinShareLinkHandler: ViewModifier {
    @ObservedObject var model: SkinShopModel
    @ObservedObject var official: SkinStoreModel
    @ObservedObject var community: SkinStoreModel
    let open: (SkinShareResolution) -> Void
    @State private var refreshedFor: SkinShareLink?

    func body(content: Content) -> some View {
        content
            .onAppear(perform: resolve)
            .onChange(of: model.link) { _, _ in resolve() }
            .onChange(of: official.phase) { _, _ in resolve() }
            .onChange(of: community.phase) { _, _ in resolve() }
            .onChange(of: official.entries.count) { _, _ in resolve() }
            .onChange(of: community.entries.count) { _, _ in resolve() }
    }

    private func resolve() {
        guard let link = model.link else { return }
        official.loadIfNeeded()
        community.loadIfNeeded()
        let result = SkinShareResolver.resolve(link, official: official.entries, community: community.entries,
                                               collections: official.collections,
                                               settled: SkinShareResolver.settled([official.phase, community.phase]))
        if case .waiting = result { return }
        if case .missing = result, refreshedFor != link {
            refreshedFor = link
            official.refresh()
            community.refresh()
            return
        }
        refreshedFor = nil
        model.link = nil
        open(result)
    }
}

/// 공유 링크와 딥링크를 확인한다. `SESSIONPET_TEST_HOOKS=1 SessionPet --check-share-link`. 창을 열지 않고 클립보드도 쓰지 않는다.
enum SkinShareCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ ok: Bool, _ name: String) {
            print("\(ok ? "통과" : "실패"): \(name)")
            if !ok { failures += 1 }
        }
        func parse(_ text: String) -> SkinShareLink? { URL(string: text).flatMap(SkinShareLink.parse) }

        expect(parse("sessionpet://skin/yoo-jaesuk") == .skin("yoo-jaesuk"), "스킨 딥링크를 읽음")
        expect(parse("sessionpet://pack/muhan-sangsa-pack") == .pack("muhan-sangsa-pack"), "묶음 딥링크를 읽음")
        expect(parse("SessionPet://SKIN/abcde12345") == .skin("abcde12345"), "스킴과 호스트는 대소문자를 가리지 않음")
        let rejected = [
            "https://example.test/s/yoo-jaesuk", "sessionpet://user/yoo-jaesuk", "sessionpet://skin/", "sessionpet://skin",
            "sessionpet://skin/yoo/jaesuk", "sessionpet://skin/yoo-jaesuk/", "sessionpet://skin/Yoo", "sessionpet://skin/yoo%2Fjaesuk",
            "sessionpet://skin/yoo%2djaesuk", "sessionpet://skin/..", "sessionpet://skin/-yoo", "sessionpet://skin/yoo--jaesuk",
            "sessionpet://skin/yoo?x=1", "sessionpet://skin/yoo#top", "sessionpet://skin:80/yoo", "sessionpet://a@skin/yoo",
            "sessionpet://skin/" + String(repeating: "a", count: 41), "sessionpet:skin/yoo", "file:///tmp/a.sessionpet-skin",
        ]
        for text in rejected { expect(parse(text) == nil, "거부: \(text)") }
        expect(parse("sessionpet://skin/" + String(repeating: "a", count: 40)) == .skin(String(repeating: "a", count: 40)), "id 40자까지 받음")

        let base = URL(string: "https://store.example.test/")!
        expect(SkinShareLink.skin("abcde12345").pageURL(base: base).absoluteString == "https://store.example.test/s/abcde12345", "스킨 공유 주소")
        expect(SkinShareLink.pack("muhan-sangsa-pack").pageURL(base: base).absoluteString == "https://store.example.test/p/muhan-sangsa-pack", "묶음 공유 주소")
        expect(SkinShareLink.skin("yoo-jaesuk").appURL.absoluteString == "sessionpet://skin/yoo-jaesuk", "스킨 딥링크 주소")
        expect(SkinShareLink.pack("sanrio").appURL.absoluteString == "sessionpet://pack/sanrio", "묶음 딥링크 주소")
        for link in [SkinShareLink.skin("yoo-jaesuk"), .pack("sanrio")] {
            expect(SkinShareLink.parse(link.appURL) == link, "딥링크 왕복: \(link.appURL.absoluteString)")
        }

        func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T? { try? JSONDecoder().decode(type, from: Data(json.utf8)) }
        func entry(_ id: String) -> SkinStoreEntry? {
            let zero = String(repeating: "0", count: 64)
            return decode(SkinStoreEntry.self, """
            {"id":"\(id)","name":"\(id)","author":"SessionPet","description":"","file":"\(id).sessionpet-skin","sha256":"\(zero)",\
            "size":1,"preview":"\(id).png","previewSha256":"\(zero)","tags":[],"minAppVersion":"2.2.0"}
            """)
        }
        guard let yoo = entry("yoo-jaesuk"), let shared = entry("abcde12345"),
              let pack = decode(SkinStoreCollection.self, #"{"id":"muhan-sangsa-pack","name":"무한상사","description":"","skinIds":["yoo-jaesuk"]}"#) else {
            print("실패: 시험용 목록 항목을 만들지 못함")
            return 1
        }
        let official = [yoo, shared]
        let community = [shared]
        let packs = [pack]
        func source(_ r: SkinShareResolution) -> String {
            switch r {
            case .skin(let listing): return "skin:" + listing.id
            case .collection(let c): return "pack:" + c.id
            case .waiting: return "waiting"
            case .missing(let link): return "missing:" + link.id
            }
        }
        let resolve = { (link: SkinShareLink, settled: Bool) in
            source(SkinShareResolver.resolve(link, official: official, community: community, collections: packs, settled: settled))
        }
        expect(resolve(.skin("yoo-jaesuk"), false) == "skin:official:yoo-jaesuk", "공식 스킨은 목록을 받는 중에도 찾으면 엶")
        expect(resolve(.skin("abcde12345"), true) == "skin:community:abcde12345", "같은 id면 커뮤니티를 먼저 엶")
        expect(resolve(.pack("muhan-sangsa-pack"), false) == "pack:muhan-sangsa-pack", "묶음을 엶")
        expect(resolve(.skin("no-such"), false) == "waiting", "목록을 받는 중이면 기다림")
        expect(resolve(.skin("no-such"), true) == "missing:no-such", "목록을 다 받았는데 없으면 찾지 못함")
        expect(resolve(.pack("no-such"), true) == "missing:no-such", "없는 묶음은 찾지 못함")
        expect(SkinShareResolver.settled([.loaded, .failed("x")]), "성공·실패는 받기 끝")
        expect(!SkinShareResolver.settled([.loaded, .loading]) && !SkinShareResolver.settled([.idle, .loaded]), "받는 중·시작 전은 받기 끝이 아님")

        let key = String(repeating: "K", count: 43)
        let tokenA = SkinFetchPurpose.installToken(key: key, skinId: "abcde12345")
        let tokenB = SkinFetchPurpose.installToken(key: key, skinId: "zyxwv98765")
        expect(tokenA.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil, "설치 토큰은 64자 hex")
        expect(tokenA != tokenB, "설치 토큰은 스킨마다 다름")
        expect(tokenA == SkinFetchPurpose.installToken(key: key, skinId: "abcde12345"), "같은 설치·같은 스킨이면 같은 토큰")
        expect(!tokenA.contains(key.lowercased()) && !tokenA.contains(key), "설치 토큰에 설치 키 원문이 없음")
        let e = shared
        expect(SkinStoreSource.official.skinRequestHeaders(e, purpose: .install, key: { key }).isEmpty, "공식 목록 요청에는 헤더를 싣지 않음")
        expect(SkinStoreSource.community.skinRequestHeaders(e, purpose: .detail, key: { key }) == ["X-SessionPet-Purpose": "detail"],
               "자세히 요청은 용도만 싣고 설치 토큰은 싣지 않음")
        expect(SkinStoreSource.community.skinRequestHeaders(e, purpose: .install, key: { key })
               == ["X-SessionPet-Purpose": "install", "X-SessionPet-Install": tokenA], "받기 요청은 용도와 설치 토큰을 실음")

        print(failures == 0 ? "공유 링크 확인 통과" : "공유 링크 확인 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
