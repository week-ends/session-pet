import AppKit
import SwiftUI

/// 스킨 상점 창 점검(`--check-store-window`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다. 창을 앞으로 띄우지 않고 화면 밖에서 그리며, 서버와 스킨 폴더를 바꾸지 않는다.
enum SkinShopCheck {
    @MainActor
    static func run() -> Int32 {
        var failures = 0
        func expect(_ ok: Bool, _ name: String) {
            if !ok { failures += 1 }
            print("\(ok ? "통과" : "실패"): \(name)")
        }
        func quiet(_ shop: SkinShopModel) {
            for m in [shop.official, shop.community] {
                m.log = { _ in }
                m.indexCache = SkinStoreIndexCache(root: FileManager.default.temporaryDirectory.appendingPathComponent("sessionpet-shop-check-\(UUID().uuidString)"))
                m.fetchIndex = { _, _ in }
            }
        }

        let shop = SkinShopModel(store: nil)
        quiet(shop)
        let manager = SkinManagerModel(store: nil, shop: shop)
        expect(manager.storeModel === shop.official && manager.communityModel === shop.community, "스킨 관리 창과 스킨 상점 창이 같은 상점 목록을 씀")
        expect(shop.onSkinsChanged != nil, "상점에서 받은 스킨은 스킨 관리 창 목록을 다시 읽게 함")
        expect([shop.official, shop.community].allSatisfy { $0.onInstalled != nil && $0.onApply != nil }, "설치·받고 적용 경로가 공유 상점 모델로 이어짐")
        expect(shop.skins.map(\.id) == manager.skins.map(\.id), "상점의 설치 판정 목록은 스킨 관리 창이 읽은 목록")
        shop.apply("")
        expect(shop.official.banner?.text == "기본 스킨으로 돌아갔어요", "상점에서 적용하면 상점 창에 안내")

        let window = SkinShopWindow(shop: shop)
        window.prepare(page: .feed, link: nil)
        expect(window.nav.page == .feed, "화면을 정해 열면 그 화면")
        let url = URL(string: "sessionpet://skin/sample-1")!
        guard let link = SkinShareLink.parse(url) else {
            expect(false, "딥링크 해석")
            return 1
        }
        window.prepare(page: .feed, link: link)
        expect(shop.link == link && window.nav.page == .home, "딥링크는 스킨 상점 창 홈에서 열고 화면 지정보다 우선")
        window.prepare(page: nil, link: SkinShareLink.parse(URL(string: "sessionpet://pack/spring")!))
        expect(shop.link == .pack("spring"), "묶음 딥링크도 같은 창")

        let entry = SkinStoreEntry(id: "sample-1", name: "견본 하나", author: "SessionPet", description: "점검용",
                                   file: "sample-1.sessionpet-skin", sha256: String(repeating: "a", count: 64), size: 1000,
                                   preview: "sample-1.png", previewSha256: String(repeating: "b", count: 64), tags: [], minAppVersion: "2.0.0")
        let linked = SkinShopModel(store: nil)
        quiet(linked)
        linked.official.loadForSnapshot(entries: [entry], previews: [:])
        linked.community.loadForSnapshot(entries: [], previews: [:])
        let target = SkinShopWindow(shop: linked)
        target.prepare(page: .feed, link: link)
        let board = BoardModel(settings: BoardSettings(defaults: UserDefaults(suiteName: "SessionPetShopCheck-\(UUID().uuidString)") ?? .standard), fixtures: [])
        let drawn = SkinShopWindow.makeWindow(shop: linked, board: board, nav: target.nav, openManager: {})
        expect(drawn.title == "스킨 상점", "창 이름은 스킨 상점")
        drawn.contentView?.layoutSubtreeIfNeeded()
        StoreOpenTimingCheck.draw(drawn)
        let resolved = StoreOpenTimingCheck.pump(timeout: 2) { linked.link == nil }
        expect(resolved, "목록에 있는 스킨 딥링크를 새 창 상점 홈에서 찾아 엶")
        expect(linked.official.linkedIds.contains("sample-1"), "딥링크로 연 스킨은 링크 설치 통계 대상")

        target.nav.page = .upload
        StoreOpenTimingCheck.draw(drawn)
        expect(target.nav.pane == .upload, "올리기 화면")
        target.nav.page = .feed
        StoreOpenTimingCheck.draw(drawn)
        expect(board.route == .home, "이야기를 고르면 글 피드 화면")
        target.nav.page = .mine
        target.nav.mine = .saved
        StoreOpenTimingCheck.draw(drawn)
        _ = StoreOpenTimingCheck.pump(timeout: 0.3) { board.route == .saved }
        expect(board.route == .saved, "내 글의 저장한 글은 글 저장 목록")
        board.setFilter("버그")
        _ = StoreOpenTimingCheck.pump(timeout: 0.3) { target.nav.page == .community("버그") }
        expect(target.nav.page == .community("버그"), "글 화면 안에서 분야로 가면 내비도 그 분야")
        target.nav.page = .home
        StoreOpenTimingCheck.draw(drawn)
        expect(target.nav.pane == .store(.home), "홈으로 돌아오면 스킨 목록")
        drawn.close()

        expect(PetMenuInfo.layout(optionHeld: false, hub: false).filter { $0 == .shop }.count == 1, "우클릭 메뉴에 스킨 상점 줄 하나")
        expect(PetMenuInfo.shopPage(unseen: 3) == .feed && PetMenuInfo.shopPage(unseen: 1) == .feed, "메뉴에 새 글 수가 있으면 이야기 화면으로 엶")
        expect(PetMenuInfo.shopPage(unseen: 0) == nil, "새 글 수가 없으면 화면을 지정하지 않아 마지막 화면")
        let feedWindow = SkinShopWindow(shop: shop)
        feedWindow.prepare(page: PetMenuInfo.shopPage(unseen: 2), link: nil)
        expect(feedWindow.nav.page == .feed, "새 글 수가 있을 때 창이 이야기 화면으로 준비됨")
        feedWindow.nav.page = .liked
        feedWindow.prepare(page: PetMenuInfo.shopPage(unseen: 0), link: nil)
        expect(feedWindow.nav.page == .liked, "새 글 수가 없으면 열려 있던 화면을 그대로 둠")
        print(failures == 0 ? "통과: 스킨 상점 창" : "실패 \(failures)건: 스킨 상점 창")
        return failures == 0 ? 0 : 1
    }
}
