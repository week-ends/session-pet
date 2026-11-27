import AppKit
import Combine
import SwiftUI

/// 스킨 상점 창과 스킨 관리 창이 함께 쓰는 상점 상태. 공식·사용자 스킨 목록, 설치한 스킨, 적용 중인 스킨, 열 공유 링크를 둔다.
@MainActor
final class SkinShopModel: ObservableObject {
    let official = SkinStoreModel()
    let community = SkinStoreModel(source: .community)
    let store: SessionStore?
    /// 설치한 내 스킨. 상점 카드의 설치 여부와 업데이트 판정에 쓴다.
    @Published private(set) var skins: [SkinInfo]
    /// 상점 홈에서 열 공유 링크. 목록에서 찾으면 비운다.
    @Published var link: SkinShareLink?
    /// 상점에서 스킨을 받아 내 스킨이 바뀌면 부른다. 스킨 관리 창이 목록을 다시 읽는다. 없으면 상점이 직접 다시 읽는다.
    var onSkinsChanged: (() -> Void)?
    private var skinObserver: AnyCancellable?

    init(store: SessionStore?) {
        self.store = store
        skins = SkinStore.list(includeEmpty: true)
        skinObserver = store?.$skin
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        for model in [official, community] {
            model.onInstalled = { [weak self] _ in self?.installed() }
            model.onApply = { [weak self] id in self?.apply(id) }
        }
    }

    var applied: String { store?.skin ?? "" }

    /// 공식과 사용자 스킨 목록 전체.
    var allListings: [SkinStoreListing] {
        [official, community].flatMap { store in store.entries.map { SkinStoreListing(source: store.source, entry: $0) } }
    }

    func model(for source: SkinStoreSource) -> SkinStoreModel {
        source == .community ? community : official
    }

    /// 스킨 관리 창이 다시 읽은 내 스킨 목록을 넘긴다.
    func setSkins(_ list: [SkinInfo]) {
        skins = list
    }

    func reloadSkins() {
        skins = SkinStore.list(includeEmpty: true)
    }

    private func installed() {
        store?.reloadSkin()
        if let onSkinsChanged { onSkinsChanged() } else { reloadSkins() }
    }

    func apply(_ id: String) {
        store?.skin = id.isEmpty ? nil : id
        store?.reloadSkin()
        objectWillChange.send()
        official.show(id.isEmpty ? "기본 스킨으로 돌아갔어요" : "펫에 적용했어요", error: false)
    }
}

/// 스킨 상점 창 왼쪽 내비가 고르는 화면. 이야기와 분야는 글 피드, 나머지는 스킨 또는 글·스킨을 함께 보인다.
enum ShopPage: Hashable {
    case home
    case search
    case feed
    case upload
    case activity
    case liked
    case mine
    case insights
    case community(String)

    var navId: String {
        switch self {
        case .home: return "home"
        case .search: return "search"
        case .feed: return "feed"
        case .upload: return "upload"
        case .activity: return "activity"
        case .liked: return "liked"
        case .mine: return "mine"
        case .insights: return "insights"
        case .community(let tag): return "community:\(tag)"
        }
    }

    var title: String {
        switch self {
        case .home: return "홈"
        case .search: return "찾기"
        case .feed: return ShopNav.feedTitle
        case .upload: return "올리기"
        case .activity: return "활동"
        case .liked: return "좋아요"
        case .mine: return "내 글"
        case .insights: return "올린 스킨"
        case .community(let tag): return "#" + tag
        }
    }

    static let fixed: [ShopPage] = [.home, .search, .feed, .upload, .activity, .liked, .mine, .insights]
}

/// 찾기·좋아요 화면에서 스킨과 글 가운데 무엇을 볼지.
enum ShopSplit: String, CaseIterable {
    case skins
    case posts

    var label: String { self == .skins ? "스킨" : "글" }
}

/// 내 글 화면에서 쓴 글과 저장한 글 가운데 무엇을 볼지.
enum ShopMineSplit: String, CaseIterable {
    case written
    case saved

    var label: String { self == .written ? "쓴 글" : "저장한 글" }
}

/// 화면이 실제로 그리는 구역. 스킨 목록, 글 피드, 올리기 안내 가운데 하나다.
enum ShopPane: Equatable {
    case store(SkinStoreRoute)
    case board(BoardRoute)
    case upload

    static func of(_ page: ShopPage, search: ShopSplit, liked: ShopSplit, mine: ShopMineSplit) -> ShopPane {
        switch page {
        case .home: return .store(.home)
        case .search: return search == .skins ? .store(.search) : .board(.search)
        case .feed: return .board(.home)
        case .upload: return .upload
        case .activity: return .board(.activity)
        case .liked: return liked == .skins ? .store(.liked) : .board(.liked)
        case .mine: return .board(mine == .written ? .mine : .saved)
        case .insights: return .store(.insights)
        case .community(let tag): return .board(.community(tag))
        }
    }
}

/// 내비 항목 하나를 누른 결과. 화면 전환이거나 둘러보기 바로가기다.
enum ShopNavAction: Equatable {
    case page(ShopPage)
    case kind(String)
    case character(String)
    case collection(String)
}

/// 스킨 상점 창 왼쪽 내비 구성.
enum ShopNav {
    static let windowTitle = "스킨 상점"
    static let feedTitle = "이야기"
    static let communitiesSection = "communities"
    static let browseSection = "browse"
    static let shortcutLimit = 6

    static func sections(kinds: [SkinStoreKind], characters: [SkinStoreCharacter], collections: [SkinStoreCollection],
                         activity: Int, communities: [SideNavItem]) -> [SideNavSection] {
        let main = [
            SideNavItem(id: ShopPage.home.navId, title: "홈", icon: .symbol("house"), shortcut: "1"),
            SideNavItem(id: ShopPage.search.navId, title: "찾기", icon: .symbol("magnifyingglass"), shortcut: "2"),
            SideNavItem(id: ShopPage.feed.navId, title: feedTitle, icon: .symbol("bubble.left.and.bubble.right"), shortcut: "3"),
            SideNavItem(id: ShopPage.upload.navId, title: "올리기", icon: .symbol("square.and.arrow.up"), shortcut: "n"),
        ]
        let mine = [
            SideNavItem(id: ShopPage.activity.navId, title: "활동", icon: .symbol("bell"), badge: activity, shortcut: "4"),
            SideNavItem(id: ShopPage.liked.navId, title: "좋아요", icon: .symbol("heart"), shortcut: "5"),
            SideNavItem(id: ShopPage.mine.navId, title: "내 글", icon: .symbol("person.crop.circle"), shortcut: "6"),
            SideNavItem(id: ShopPage.insights.navId, title: "올린 스킨", icon: .symbol("chart.bar"), shortcut: "7"),
        ]
        let shortcuts = kinds.prefix(shortcutLimit).map { SideNavItem(id: "kind:" + $0.id, title: $0.name, icon: .symbol("tag")) }
            + characters.prefix(shortcutLimit).map { SideNavItem(id: "character:" + $0.id, title: $0.name, icon: .symbol("person")) }
            + collections.prefix(shortcutLimit).map { SideNavItem(id: "collection:" + $0.id, title: $0.name, icon: .symbol("square.stack")) }
        var sections = [
            SideNavSection(id: "main", title: nil, items: main),
            SideNavSection(id: "mine", title: "내 것", items: mine),
            SideNavSection(id: communitiesSection, title: "분야", items: communities, footer: "기타 피드 편집"),
        ]
        if !shortcuts.isEmpty { sections.append(SideNavSection(id: browseSection, title: "둘러보기", items: shortcuts)) }
        return sections
    }

    static func action(_ id: String) -> ShopNavAction? {
        if let found = ShopPage.fixed.first(where: { $0.navId == id }) { return .page(found) }
        let prefixes: [(String, (String) -> ShopNavAction)] = [
            ("community:", { .page(.community($0)) }), ("kind:", ShopNavAction.kind),
            ("character:", ShopNavAction.character), ("collection:", ShopNavAction.collection),
        ]
        for (prefix, make) in prefixes where id.hasPrefix(prefix) {
            return make(String(id.dropFirst(prefix.count)))
        }
        return nil
    }
}

/// 스킨 상점 창 하나의 화면 상태. 창을 닫으면 버린다.
@MainActor
final class SkinShopNav: ObservableObject {
    @Published var page: ShopPage
    @Published var search = ShopSplit.skins
    @Published var liked = ShopSplit.skins
    @Published var mine = ShopMineSplit.written
    /// 둘러보기에서 고른 묶음. 상점 화면이 열면서 비운다.
    @Published var pendingCollection: SkinStoreCollection?
    let browse = SkinStoreBrowse()
    let activity: SkinStoreActivityModel

    init(page: ShopPage = .home, activity: SkinStoreActivityModel? = nil) {
        self.page = page
        self.activity = activity ?? SkinStoreActivityModel()
    }

    var pane: ShopPane { ShopPane.of(page, search: search, liked: liked, mine: mine) }

    /// 찾기 화면의 스킨 쪽을 연다. 둘러보기 바로가기가 쓴다.
    func showSkinSearch() {
        search = .skins
        page = .search
    }

    /// 글 화면 안에서 바뀐 화면(글의 분야 칩, 뒤로)을 내비 선택에 맞춘다.
    func follow(_ route: BoardRoute) {
        switch route {
        case .home: page = .feed
        case .community(let tag): page = .community(tag)
        case .search: search = .posts; page = .search
        case .activity: page = .activity
        case .liked: liked = .posts; page = .liked
        case .mine: mine = .written; page = .mine
        case .saved: mine = .saved; page = .mine
        }
    }
}

/// 스킨 상점 창의 바탕. 왼쪽 내비 하나로 스킨 목록과 이야기(글 피드)를 오간다.
struct SkinShopView: View {
    @ObservedObject var shop: SkinShopModel
    @ObservedObject var official: SkinStoreModel
    @ObservedObject var community: SkinStoreModel
    @ObservedObject var board: BoardModel
    @ObservedObject var nav: SkinShopNav
    @ObservedObject var browse: SkinStoreBrowse
    let openManager: () -> Void
    @Environment(\.snapshotMode) private var snapshot
    @AppStorage(SideNavLayout.collapsedKey("store")) private var navCollapsed = false

    init(shop: SkinShopModel, board: BoardModel, nav: SkinShopNav, openManager: @escaping () -> Void) {
        self.shop = shop
        official = shop.official
        community = shop.community
        self.board = board
        self.nav = nav
        browse = nav.browse
        self.openManager = openManager
    }

    private var sections: [SideNavSection] {
        ShopNav.sections(kinds: browse.kinds(in: shop.allListings.map(\.entry)), characters: official.characters,
                         collections: official.collections, activity: board.activityCount, communities: BoardNav.communityItems(board))
    }

    var body: some View {
        GeometryReader { geo in
            let compact = SideNavLayout.compact(windowWidth: geo.size.width, userCollapsed: navCollapsed)
            HStack(spacing: 0) {
                CommunitySideNav(sections: sections, selection: nav.page.navId, compact: compact,
                                 canCollapse: geo.size.width >= SideNavLayout.autoCompactBelow,
                                 onSelect: select,
                                 onFooter: { _ in board.manageTagsOpen = true },
                                 onToggleCollapse: { navCollapsed.toggle() })
                Divider()
                VStack(spacing: 0) {
                    splitBar
                    pane(width: geo.size.width - SideNavLayout.width(compact: compact))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 484, minHeight: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .modifier(BoardOverlays(model: board))
        .onAppear {
            browse.setKinds(official.kinds)
            browse.setCharacters(official.characters)
            if !snapshot { official.loadIfNeeded() }
            apply(nav.pane)
        }
        .onChange(of: nav.pane) { _, next in apply(next) }
        .onChange(of: board.route) { _, route in
            if case .board = nav.pane { nav.follow(route) }
        }
        .onChange(of: official.kinds) { _, kinds in browse.setKinds(kinds) }
        .onChange(of: official.characters) { _, characters in browse.setCharacters(characters) }
    }

    @ViewBuilder
    private var splitBar: some View {
        switch nav.page {
        case .search: ShopSplitBar(selection: $nav.search, options: ShopSplit.allCases.map { ($0, $0.label) })
        case .liked: ShopSplitBar(selection: $nav.liked, options: ShopSplit.allCases.map { ($0, $0.label) })
        case .mine: ShopSplitBar(selection: $nav.mine, options: ShopMineSplit.allCases.map { ($0, $0.label) })
        default: EmptyView()
        }
    }

    private var hasSplit: Bool { [.search, .liked, .mine].contains(nav.page) }

    @ViewBuilder
    private func pane(width: CGFloat) -> some View {
        switch nav.pane {
        case .store(let route):
            SkinStoreView(shop: shop, nav: nav, route: route, openManager: openManager)
        case .board:
            BoardPane(model: board, width: width, showsHeader: !hasSplit)
        case .upload:
            ShopUploadView(openManager: openManager) { board.composerOpen = true }
        }
    }

    private func select(_ id: String) {
        guard let action = ShopNav.action(id) else { return }
        let before = nav.pane
        switch action {
        case .page(let page):
            nav.page = page
        case .kind(let kind):
            browse.kind = kind
            nav.showSkinSearch()
        case .character(let id):
            browse.query = official.characters.first { $0.id == id }?.name ?? id
            nav.showSkinSearch()
        case .collection(let id):
            guard let found = official.collections.first(where: { $0.id == id }) else { return }
            nav.page = .home
            nav.pendingCollection = found
        }
        if nav.pane == before { apply(before) }
    }

    private func apply(_ pane: ShopPane) {
        switch pane {
        case .store(let route):
            browse.likedOnly = route == .liked
            if route == .insights { Task { await nav.activity.loadSummary() } }
        case .board(let route):
            if snapshot, route == board.route { return }
            board.navigate(route)
        case .upload:
            break
        }
    }
}

/// 찾기·좋아요·내 글 위의 나눔 선택.
private struct ShopSplitBar<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 200)
        .padding(.top, 12)
        .padding(.bottom, 2)
    }
}

/// 올리기 화면. 스킨은 스킨 관리 창에서 올리고, 글은 이 창 작성창에서 쓴다.
struct ShopUploadView: View {
    let openManager: () -> Void
    let compose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("올리기").font(.system(size: 22, weight: .semibold)).padding(.top, 16)
            card(icon: "paintpalette", title: "스킨 올리기",
                 detail: "스킨 관리에서 내 스킨을 고르고 '상점에 올리기…'를 누르면 사용자 스킨 구역에 올라가요.",
                 button: "스킨 관리 열기", action: openManager)
            card(icon: "square.and.pencil", title: "글 쓰기",
                 detail: "만든 스킨 자랑, 바라는 기능, 질문을 \(ShopNav.feedTitle)에 남겨요.",
                 button: "새 글 쓰기", action: compose)
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func card(icon: String, title: String, detail: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: icon).font(.system(size: 22)).foregroundStyle(Color.accentColor).frame(width: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button(button, action: action)
        }
        .padding(16)
        .frame(maxWidth: 640, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.05)))
    }
}

/// 스킨 상점 창. 하나만 띄우고, 닫으면 화면 상태와 글 피드 상태를 버린다. 스킨 목록은 스킨 관리 창과 함께 쓰는 `SkinShopModel`에 남는다.
@MainActor
final class SkinShopWindow: NSObject, NSWindowDelegate {
    let shop: SkinShopModel
    /// 스킨 관리 창을 연다. 올리기와 "스킨 관리 열기"가 부른다.
    var openManager: () -> Void = {}
    private(set) var nav = SkinShopNav()
    private(set) var board: BoardModel?
    private var window: NSWindow?
    private var keyMonitor: Any?

    init(shop: SkinShopModel) {
        self.shop = shop
        super.init()
    }

    static func makeWindow(shop: SkinShopModel, board: BoardModel, nav: SkinShopNav, openManager: @escaping () -> Void) -> NSWindow {
        let host = NSHostingView(rootView: SkinShopView(shop: shop, board: board, nav: nav, openManager: openManager))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 780),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = ShopNav.windowTitle
        w.contentView = host
        w.contentMinSize = NSSize(width: 484, height: 520)
        w.isReleasedWhenClosed = false
        return w
    }

    /// 열 화면과 공유 링크를 정한다. 공유 링크는 홈에서 연다. 시험은 창을 띄우지 않고 이것만 부른다.
    func prepare(page: ShopPage?, link: SkinShareLink?) {
        if let link {
            shop.link = link
            nav.page = .home
        } else if let page {
            nav.page = page
        }
    }

    func show(page: ShopPage? = nil, link: SkinShareLink? = nil) {
        prepare(page: page, link: link)
        if window == nil {
            let board = BoardModel()
            let w = Self.makeWindow(shop: shop, board: board, nav: nav, openManager: { [weak self] in self?.openManager() })
            w.delegate = self
            w.center()
            window = w
            self.board = board
            board.start()
        }
        installKeys()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// 메뉴 막대가 없는 앱이라 입력란 편집 단축키와 ⌘W를 직접 처리한다.
    private func installKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let w = self?.window, event.window === w,
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
                let editor = w.firstResponder as? NSTextView
                switch key {
                case "v": editor?.paste(nil)
                case "c": editor?.copy(nil)
                case "x": editor?.cut(nil)
                case "a": editor?.selectAll(nil)
                case "z": editor?.undoManager?.undo()
                case "w": w.performClose(nil)
                default: return event
                }
                return editor == nil && key != "w" ? event : nil
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
        board?.stop()
        board = nil
        window = nil
        nav = SkinShopNav()
    }
}
