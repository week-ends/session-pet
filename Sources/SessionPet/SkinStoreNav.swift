import SwiftUI

/// 스킨 상점 창 스킨 구역의 화면. 홈은 묶음·추천·새로 올라온·사랑받는 줄이 있는 첫 화면이다.
enum SkinStoreRoute: Equatable {
    case home
    case search
    case liked
    case insights

    var navId: String {
        switch self {
        case .home: return "home"
        case .search: return "search"
        case .liked: return "liked"
        case .insights: return "insights"
        }
    }

    var title: String {
        switch self {
        case .home: return "스킨 상점"
        case .search: return "찾기"
        case .liked: return "좋아요"
        case .insights: return "올린 스킨"
        }
    }

    /// 공식과 사용자 스킨 목록을 함께 모으는 화면인지. 구역 탭을 보이지 않는다.
    var allZones: Bool { self == .liked }
}

/// 올린 스킨 줄 문구.
enum SkinStoreActivityKit {
    static func skinLine(_ skin: SkinCreatorSummary.Skin) -> String {
        var parts = ["좋아요 \(skin.likes.formatted())", "내려받기 \(skin.downloads.formatted())"]
        if let installs = skin.installs { parts.append("설치 \(installs.formatted())") }
        let fresh = (skin.newLikes ?? 0) + (skin.newInstalls ?? 0)
        if fresh > 0 { parts.append("최근 7일 +\(fresh)") }
        return parts.joined(separator: " · ")
    }
}

/// 올린 스킨 화면의 상태. 요약은 `/me/creator`에서 받는다.
@MainActor
final class SkinStoreActivityModel: ObservableObject {
    @Published private(set) var summary: SkinCreatorSummary?
    @Published private(set) var summaryFailed: String?

    private var fixed = false

    /// 서버에서 요약을 받아 바꾼다. `setFixture`로 값을 넣은 모델은 받지 않고 넣은 값을 유지한다.
    func loadSummary(fetch: () async throws -> SkinCreatorSummary = { try await SkinLikesModel.shared.creator() }) async {
        guard !fixed else { return }
        do {
            summary = try await fetch()
            summaryFailed = nil
        } catch {
            summaryFailed = (error as? CommunityApiError)?.text ?? "불러오지 못했어요"
        }
    }

    /// 화면 이미지용 상태를 바로 넣는다. 이후 `loadSummary`가 이 값을 덮어쓰지 않는다.
    func setFixture(summary: SkinCreatorSummary) {
        self.summary = summary
        fixed = true
    }
}

/// 내가 올린 스킨별 받은 좋아요·내려받기·설치 수.
struct SkinStoreInsightsView: View {
    @ObservedObject var activity: SkinStoreActivityModel
    let name: (String) -> String
    var onUpload: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let summary = activity.summary {
                Text(summary.lineText).font(.system(size: 13)).foregroundStyle(.secondary)
                if summary.skins.isEmpty {
                    empty
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(summary.skins.sorted { $0.likes > $1.likes }, id: \.id) { skin in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: name(skin.id)).font(.system(size: 14, weight: .semibold))
                                    Text(SkinStoreActivityKit.skinLine(skin)).font(.system(size: 12.5)).foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 10)
                                Divider()
                            }
                        }
                    }
                }
            } else if let failed = activity.summaryFailed {
                Text(failed).font(.system(size: 13)).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 20)
            }
            Spacer(minLength: 0)
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Text("아직 올린 스킨이 없어요. 내 스킨 탭의 '상점에 올리기…'로 올려 보세요").font(.system(size: 13.5)).foregroundStyle(.secondary)
            Button("내 스킨 탭으로", action: onUpload)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }
}

/// 상점 내비·활동 점검(`--check-store-nav`). 서버에 연결하지 않는다.
enum SkinStoreNavCheck {
    @MainActor
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        let kinds = [SkinStoreKind(id: "cat", name: "고양이", tags: [])]
        let bug = SideNavItem(id: BoardRoute.community("버그").navId, title: "버그", icon: .emoji("🐞"), badge: 2, badgeStyle: .muted)
        let sections = ShopNav.sections(kinds: kinds, characters: [SkinStoreCharacter(id: "moka", name: "모카")],
                                        collections: [], activity: 3, communities: [bug])
        let items = sections.flatMap(\.items)
        expect("첫 묶음은 홈, 찾기, 이야기, 올리기", sections.first?.items.map(\.title) == ["홈", "찾기", "이야기", "올리기"])
        expect("내 것 묶음은 활동, 좋아요, 내 글, 올린 스킨", sections.first { $0.id == "mine" }?.items.map(\.title) == ["활동", "좋아요", "내 글", "올린 스킨"])
        expect("묶음 순서는 첫 묶음, 내 것, 분야, 둘러보기", sections.map(\.id) == ["main", "mine", ShopNav.communitiesSection, ShopNav.browseSection])
        expect("활동 숫자는 활동 항목에", items.first { $0.id == "activity" }?.badge == 3)
        expect("분야 묶음은 구독한 분야와 피드 편집", sections.first { $0.id == ShopNav.communitiesSection }.map { $0.items == [bug] && $0.footer != nil } == true)
        expect("둘러보기 묶음은 종류와 캐릭터 바로가기", sections.first { $0.id == ShopNav.browseSection }?.items.map(\.id) == ["kind:cat", "character:moka"])
        expect("다른 창 바로가기와 커뮤니티 항목이 없음", !items.contains { ["커뮤니티", "스킨 상점", "게시판", "저장됨"].contains($0.title) })
        expect("바로가기가 없으면 둘러보기 묶음을 뺌", !ShopNav.sections(kinds: [], characters: [], collections: [], activity: 0, communities: []).contains { $0.id == ShopNav.browseSection })
        expect("활동과 좋아요는 한 줄씩", items.filter { $0.title == "활동" }.count == 1 && items.filter { $0.title == "좋아요" }.count == 1)
        expect("단축키는 1부터 7과 올리기 n", items.compactMap(\.shortcut) == ["1", "2", "3", "n", "4", "5", "6", "7"])
        expect("내비 id와 화면이 서로 바뀜", ShopPage.fixed.allSatisfy { ShopNav.action($0.navId) == .page($0) })
        expect("분야와 둘러보기 바로가기 id 해석", ShopNav.action("community:버그") == .page(.community("버그")) && ShopNav.action("kind:cat") == .kind("cat")
               && ShopNav.action("character:moka") == .character("moka") && ShopNav.action("collection:spring") == .collection("spring") && ShopNav.action("unknown") == nil)
        func pane(_ page: ShopPage, _ split: ShopSplit = .skins, _ mine: ShopMineSplit = .written) -> ShopPane {
            ShopPane.of(page, search: split, liked: split, mine: mine)
        }
        expect("홈과 올린 스킨은 스킨 구역", pane(.home) == .store(.home) && pane(.insights) == .store(.insights))
        expect("이야기와 분야는 글 피드", pane(.feed) == .board(.home) && pane(.community("버그")) == .board(.community("버그")))
        expect("찾기는 스킨과 글로 나눔", pane(.search) == .store(.search) && pane(.search, .posts) == .board(.search))
        expect("좋아요는 스킨과 글로 나눔", pane(.liked) == .store(.liked) && pane(.liked, .posts) == .board(.liked))
        expect("내 글은 쓴 글과 저장한 글로 나눔", pane(.mine) == .board(.mine) && pane(.mine, .skins, .saved) == .board(.saved))
        expect("활동은 글 활동 하나(글·스킨 반응)", pane(.activity) == .board(.activity))
        expect("올리기는 안내 화면", pane(.upload) == .upload)
        let follow = SkinShopNav()
        follow.follow(.community("질문"))
        expect("글의 분야 칩으로 간 화면을 내비가 따라감", follow.page == .community("질문"))
        follow.follow(.saved)
        expect("저장한 글 화면은 내 글의 저장한 글", follow.page == .mine && follow.mine == .saved && follow.pane == .board(.saved))
        follow.follow(.liked)
        expect("글 좋아요 화면은 좋아요의 글", follow.page == .liked && follow.liked == .posts)
        follow.showSkinSearch()
        expect("둘러보기 바로가기는 찾기의 스킨", follow.pane == .store(.search))
        expect("좋아요만 공식과 사용자 스킨을 함께 모음", [SkinStoreRoute.home, .search, .liked, .insights].filter(\.allZones) == [.liked])
        expect("올린 스킨 화면 이름", SkinStoreRoute.insights.title == "올린 스킨")
        expect("창 이름과 글 화면 이름", ShopNav.windowTitle == "스킨 상점" && ShopPage.feed.title == "이야기")

        let creatorJSON = #"{"skins":[{"id":"neko-blue","likes":5,"downloads":9,"installs":4,"newLikes":2,"newInstalls":1}],"likes":5,"downloads":9,"installs":4,"newLikes":2,"newInstalls":1,"recentSince":"2026-11-15"}"#
        let summary = try? JSONDecoder().decode(SkinCreatorSummary.self, from: Data(creatorJSON.utf8))
        expect("스킨별 설치·최근 반응 디코딩", summary?.skins.first?.installs == 4 && summary?.skins.first?.newLikes == 2)
        expect("스킨별 줄", summary.map { SkinStoreActivityKit.skinLine($0.skins[0]) } == "좋아요 5 · 내려받기 9 · 설치 4 · 최근 7일 +3")
        let fixture = SkinStoreActivityModel()
        if let summary {
            fixture.setFixture(summary: summary)
            var loaded = false
            Task {
                await fixture.loadSummary(fetch: { SkinCreatorSummary(skins: [], likes: 0, downloads: 0) })
                loaded = true
            }
            while !loaded { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        expect("넣어 준 요약은 서버 조회로 덮이지 않음", fixture.summary == summary && summary != nil)
        let plain = SkinStoreActivityModel()
        var plainLoaded = false
        Task {
            await plain.loadSummary(fetch: { SkinCreatorSummary(skins: [], likes: 3, downloads: 4) })
            plainLoaded = true
        }
        while !plainLoaded { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        expect("넣지 않은 모델은 조회한 요약을 받음", plain.summary?.likes == 3)
        let old = try? JSONDecoder().decode(SkinCreatorSummary.self, from: Data(#"{"skins":[{"id":"a","likes":1,"downloads":2}],"likes":1,"downloads":2}"#.utf8))
        expect("최근 반응이 없는 종전 응답도 스킨별 줄", old.map { SkinStoreActivityKit.skinLine($0.skins[0]) } == "좋아요 1 · 내려받기 2")

        let migrationSuite = "SessionPetSavedMigration-\(UUID().uuidString)"
        if let d = UserDefaults(suiteName: migrationSuite) {
            defer { d.removePersistentDomain(forName: migrationSuite) }
            d.set(["new", "gone", "mid", "old", "mid"], forKey: SkinSavedMigration.legacyKey)
            d.set(["mid"], forKey: SkinFavorites.key)
            let added = SkinSavedMigration.run(existing: ["new", "mid", "old"], defaults: d)
            expect("설치된 저장 스킨만 저장한 순서(오래된 것부터)로 즐겨찾기 뒤에 합침", added == ["old", "new"] && SkinFavorites.load(d) == ["mid", "old", "new"])
            expect("저장값은 지우지 않고 설치 안 된 스킨도 그대로 남김", d.stringArray(forKey: SkinSavedMigration.legacyKey) == ["new", "gone", "mid", "old", "mid"])
            d.set(["later"], forKey: SkinSavedMigration.legacyKey)
            expect("이전은 한 번만 돎", SkinSavedMigration.run(existing: ["later"], defaults: d).isEmpty && !SkinFavorites.contains("later", defaults: d))
        } else {
            expect("이전 시험용 저장 영역", false)
        }
        print(failures == 0 ? "통과: 상점 내비" : "실패 \(failures)건: 상점 내비")
        return failures == 0 ? 0 : 1
    }
}
