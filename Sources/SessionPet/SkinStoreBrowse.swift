import Foundation

/// 상점 목록 정렬 방식. 저장 값은 `rawValue`다. `recommended`는 이전 앱이 저장한 값이라 이름을 그대로 두고 화면에는 "기본순"으로 보인다.
enum SkinStoreSort: String, CaseIterable {
    case recommended
    case week
    case total
    case likes

    var label: String {
        switch self {
        case .recommended: return "기본순"
        case .week: return "인기 급상승"
        case .total: return "누적 1위"
        case .likes: return "좋아요 많은 순"
        }
    }

    /// 내려받기 집계가 있어야 쓸 수 있는 정렬이면 true.
    var needsStats: Bool { self == .week || self == .total }

    /// 시험용 명령줄 인자(`week`, `total`)로 정렬 방식을 읽는다.
    init?(argument: String) {
        switch argument {
        case "week": self = .week
        case "total": self = .total
        default: return nil
        }
    }
}

/// 설치 여부 필터.
enum SkinStoreInstallFilter: String, CaseIterable {
    case all
    case notInstalled
    case installed

    var label: String {
        switch self {
        case .all: return "전체"
        case .notInstalled: return "안 받은 것만"
        case .installed: return "받은 것만"
        }
    }
}

/// 보여 줄 구역. 저장 값은 `rawValue`다. 탭 순서는 전체, 공식, 커뮤니티이고 처음 기본 선택은 전체다.
enum SkinStoreZone: String, CaseIterable {
    case all
    case official
    case community

    static let migratedKey = "skinStoreZoneMigrated"

    /// 이 버전을 처음 실행할 때 한 번만 저장된 구역 선택을 지워 전체로 돌린다. 이후 사용자가 고른 값은 건드리지 않는다.
    static func migrateSavedZone(_ defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: migratedKey) else { return }
        defaults.set(true, forKey: migratedKey)
        defaults.removeObject(forKey: SkinStoreBrowse.zoneKey)
    }

    /// 저장된 값으로 정한 시작 구역. 저장 값이 없거나 알 수 없으면 전체다.
    static func initial(saved: String?) -> SkinStoreZone {
        saved.flatMap(SkinStoreZone.init(rawValue:)) ?? .all
    }

    var label: String {
        switch self {
        case .official: return "공식"
        case .community: return "사용자 스킨"
        case .all: return "전체"
        }
    }

    var sources: [SkinStoreSource] {
        switch self {
        case .official: return [.official]
        case .community: return [.community]
        case .all: return [.official, .community]
        }
    }
}

/// 상단 탭. 전체·공식·커뮤니티 구역에 내가 좋아요를 누른 스킨 모음을 더한다.
enum SkinStoreTab: Hashable {
    case zone(SkinStoreZone)
    case liked
}

/// 필터 선택지와 판정.
enum SkinStoreFilter {
    static let minKindUses = SkinKindKit.minUses

    /// `entries` 중 `minKindUses`개 이상 스킨이 속한 종류. `catalog`(목록의 `kinds`, 없으면 기본 종류) 순서를 따른다.
    static func kinds(in entries: [SkinStoreEntry], catalog: [SkinStoreKind] = SkinKindKit.fallback) -> [SkinStoreKind] {
        SkinKindKit.available(in: entries, catalog: catalog)
    }

    /// 목록 항목 중 움직임 정보(`animated`)가 있는 것이 하나라도 있으면 true.
    static func hasAnimatedInfo(_ entries: [SkinStoreEntry]) -> Bool {
        entries.contains { $0.animated != nil }
    }
}

/// 카드에 붙는 순위 배지.
struct SkinStoreBadges: Equatable {
    /// 최근 7일 내려받기 상위 3개이면 true.
    var trending = false
    /// 누적 내려받기 상위 3개이면 1~3.
    var totalRank: Int?

    var isEmpty: Bool { !trending && totalRank == nil }
}

/// 정렬과 순위 계산. 화면과 시험용 명령줄이 같은 함수를 쓴다.
enum SkinStoreOrder {
    static let badgeCount = 3

    private static func counts(_ item: SkinStoreListing, _ stats: SkinStoreStats?) -> SkinDownloadCount {
        stats?.count(source: item.source, id: item.entry.id) ?? SkinDownloadCount(total: 0, week: 0)
    }

    /// 정렬한 목록. 기본순이거나 집계가 없으면 받은 순서 그대로다.
    /// 받은 순서는 구역 안에서 목록 파일 순서이고(공식은 스킨 id 알파벳순, 커뮤니티는 서버 최신순), 전체 구역은 공식 뒤에 커뮤니티가 온다.
    /// 인기 급상승은 최근 7일 수, 누적 1위는 전체 수가 많은 순이고 같으면 다른 수가 많은 쪽, 그래도 같으면 받은 순서를 따른다.
    /// 좋아요 많은 순은 `likes`의 좋아요 수가 많은 순이고 같으면 받은 순서를 따른다.
    static func sorted(_ items: [SkinStoreListing], by sort: SkinStoreSort, stats: SkinStoreStats?,
                       likes: SkinLikeState? = nil) -> [SkinStoreListing] {
        if sort == .likes { return (likes ?? SkinLikeState()).ranked(items) }
        guard sort != .recommended, let stats else { return items }
        let indexed = items.enumerated().map { (index: $0.offset, item: $0.element, count: counts($0.element, stats)) }
        return indexed.sorted { a, b in
            let keyA = sort == .week ? (a.count.week, a.count.total) : (a.count.total, a.count.week)
            let keyB = sort == .week ? (b.count.week, b.count.total) : (b.count.total, b.count.week)
            if keyA != keyB { return keyA > keyB }
            return a.index < b.index
        }.map(\.item)
    }

    /// 목록 전체를 기준으로 한 배지. 내려받기 수가 0이면 배지를 달지 않는다. 키는 `SkinStoreListing.id`다.
    static func badges(_ items: [SkinStoreListing], stats: SkinStoreStats?) -> [String: SkinStoreBadges] {
        guard let stats else { return [:] }
        var out: [String: SkinStoreBadges] = [:]
        for item in sorted(items, by: .week, stats: stats).prefix(badgeCount) where counts(item, stats).week > 0 {
            out[item.id, default: SkinStoreBadges()].trending = true
        }
        for (rank, item) in sorted(items, by: .total, stats: stats).prefix(badgeCount).enumerated() where counts(item, stats).total > 0 {
            out[item.id, default: SkinStoreBadges()].totalRank = rank + 1
        }
        return out
    }
}

/// 상점 화면의 검색, 태그, 정렬 선택과 내려받기 집계. 정렬은 기기에 기억한다.
@MainActor
final class SkinStoreBrowse: ObservableObject {
    static let sortKey = "skinStoreSort"

    /// 검색창에 적은 말.
    @Published var query = ""
    /// 눌러서 고른 태그. nil이면 태그로 거르지 않는다.
    @Published var tag: String?
    @Published var sort: SkinStoreSort {
        didSet {
            guard sort != oldValue else { return }
            UserDefaults.standard.set(sort.rawValue, forKey: Self.sortKey)
            Telemetry.track("feature_used", feature: "store.sort")
        }
    }
    /// 고른 종류의 id. 이전 앱이 저장한 종류 이름도 읽는다. nil이면 종류로 거르지 않는다.
    @Published var kind: String? {
        didSet {
            guard kind != oldValue else { return }
            Self.store(kind, Self.kindKey)
            if kind != nil { Telemetry.track("feature_used", feature: "store.filter") }
        }
    }
    /// 움직이는 스킨만 보기.
    @Published var animatedOnly: Bool {
        didSet {
            guard animatedOnly != oldValue else { return }
            UserDefaults.standard.set(animatedOnly, forKey: Self.animatedKey)
            if animatedOnly { Telemetry.track("feature_used", feature: "store.filter") }
        }
    }
    @Published var install: SkinStoreInstallFilter {
        didSet {
            guard install != oldValue else { return }
            UserDefaults.standard.set(install.rawValue, forKey: Self.installKey)
            if install != .all { Telemetry.track("feature_used", feature: "store.filter") }
        }
    }
    @Published var zone: SkinStoreZone {
        didSet { if zone != oldValue { UserDefaults.standard.set(zone.rawValue, forKey: Self.zoneKey) } }
    }
    /// 내가 좋아요를 누른 스킨만 보기. 기기에 저장하지 않아 상점을 다시 열면 구역 탭으로 돌아간다.
    @Published var likedOnly = false {
        didSet { if likedOnly && !oldValue { Telemetry.track("feature_used", feature: "store.liked") } }
    }

    /// 상단 탭 선택. 좋아요 모음을 고르면 구역 선택은 그대로 둔다.
    var tab: SkinStoreTab {
        get { likedOnly ? .liked : .zone(zone) }
        set {
            switch newValue {
            case .liked:
                likedOnly = true
            case .zone(let z):
                likedOnly = false
                zone = z
            }
        }
    }
    @Published private(set) var stats: SkinStoreStats?
    @Published private(set) var statsLoading = false
    /// 종류 정의. 공식 목록의 `kinds`이고, 없거나 읽지 못했으면 기본 종류다.
    @Published private(set) var kindCatalog = SkinKindKit.fallback
    /// 공식 목록의 캐릭터. 검색이 캐릭터 이름으로도 걸리게 한다. 없으면 비어 있다.
    @Published private(set) var characterCatalog: [SkinStoreCharacter] = []

    static let kindKey = "skinStoreKind"
    static let animatedKey = "skinStoreAnimatedOnly"
    static let installKey = "skinStoreInstall"
    static let zoneKey = "skinStoreZone"

    private static func store(_ value: String?, _ key: String) {
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }

    init() {
        let d = UserDefaults.standard
        SkinStoreZone.migrateSavedZone(d)
        sort = d.string(forKey: Self.sortKey).flatMap(SkinStoreSort.init(rawValue:)) ?? .recommended
        kind = d.string(forKey: Self.kindKey)
        animatedOnly = d.bool(forKey: Self.animatedKey)
        install = d.string(forKey: Self.installKey).flatMap(SkinStoreInstallFilter.init(rawValue:)) ?? .all
        zone = SkinStoreZone.initial(saved: d.string(forKey: Self.zoneKey))
    }

    /// 공식 목록에서 읽은 종류를 반영한다. 비어 있으면 기본 종류를 쓴다.
    func setKinds(_ kinds: [SkinStoreKind]?) {
        let next = SkinKindKit.catalog(from: kinds)
        if next != kindCatalog { kindCatalog = next }
    }

    /// 공식 목록에서 읽은 캐릭터를 반영한다.
    func setCharacters(_ characters: [SkinStoreCharacter]) {
        if characters != characterCatalog { characterCatalog = characters }
    }

    /// 목록에서 3개 이상 쓰여 메뉴에 나오는 종류.
    func kinds(in entries: [SkinStoreEntry]) -> [SkinStoreKind] {
        SkinStoreFilter.kinds(in: entries, catalog: kindCatalog)
    }

    /// 태그 칩 목록. 같은 뜻의 태그(야구, KBO)는 칩 하나로 합친다.
    func chips(in entries: [SkinStoreEntry]) -> [String] {
        SkinKindKit.chips(entries, catalog: kindCatalog)
    }

    /// 지금 걸려 있는 필터 수. 구역은 세지 않는다.
    var activeFilterCount: Int {
        (kind != nil ? 1 : 0) + (animatedOnly ? 1 : 0) + (install != .all ? 1 : 0)
    }

    /// 종류, 움직임, 설치 여부 필터를 모두 푼다. 구역과 정렬은 그대로 둔다.
    func resetFilters() {
        kind = nil
        animatedOnly = false
        install = .all
    }

    /// 집계를 받았으면 true.
    var statsAvailable: Bool { stats != nil }

    /// 집계가 없으면 저장된 정렬이 인기순이어도 기본순으로 보인다. 저장 값은 그대로 둔다.
    var effectiveSort: SkinStoreSort { sort.needsStats && !statsAvailable ? .recommended : sort }

    /// 집계를 받는다. 10분 안에 받은 값이 있으면 그것을 쓴다.
    func loadStats() {
        guard !statsLoading else { return }
        statsLoading = true
        SkinStoreStatsKit.fetch { [weak self] stats in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.stats = stats
                    self?.statsLoading = false
                }
            }
        }
    }

    /// 화면 캡처 시험용. 네트워크 없이 집계를 채운다.
    func loadForSnapshot(stats: SkinStoreStats?) {
        self.stats = stats
    }

    var isSearching: Bool {
        !SkinSearch.terms(query).isEmpty || tag != nil || activeFilterCount > 0
    }

    /// 목록에 없는 태그를 고르고 있으면 푼다.
    func pruneTag(in entries: [SkinStoreEntry]) {
        if let tag, !chips(in: entries).contains(where: { SkinSearch.tagKey($0) == SkinSearch.tagKey(tag) }) { self.tag = nil }
    }

    /// 검색어, 태그, 필터로 거른 뒤 선택한 정렬로 늘어놓은 목록.
    /// 종류는 목록에서 3개 이상 스킨이 속할 때만, 움직임은 목록에 움직임 정보가 있을 때만 적용한다.
    /// 설치 여부는 `installed`(설치된 스킨)로 판정한다. 좋아요 모음이면 좋아요를 누른 스킨만 남기고, 기본순일 때는 최근에 누른 순서다.
    func visible(_ items: [SkinStoreListing], installed: [SkinInfo] = [], likes: SkinLikeState? = nil) -> [SkinStoreListing] {
        let keys = tag.map { SkinKindKit.tagKeys(for: $0, in: kindCatalog) }
        let entries = items.map(\.entry)
        let activeKind = SkinKindKit.resolve(kind, in: kindCatalog).flatMap { k in kinds(in: entries).contains(k) ? k : nil }
        let onlyAnimated = animatedOnly && SkinStoreFilter.hasAnimatedInfo(entries)
        let kept = items.filter { item in
            guard keys == nil || item.entry.tags.contains(where: { keys?.contains(SkinSearch.tagKey($0)) == true }),
                  SkinSearch.matches(query, entry: item.entry, characters: characterCatalog) else { return false }
            if let activeKind, !SkinKindKit.matches(item.entry, kind: activeKind) { return false }
            if onlyAnimated && item.entry.animated != true { return false }
            switch install {
            case .all: return true
            case .notInstalled: return SkinStoreKit.status(of: item.entry, installed: installed, source: item.source).kind == .notInstalled
            case .installed: return SkinStoreKit.status(of: item.entry, installed: installed, source: item.source).kind != .notInstalled
            }
        }
        if likedOnly {
            let mine = (likes ?? SkinLikeState()).likedOnly(kept)
            if effectiveSort == .recommended { return mine }
            return SkinStoreOrder.sorted(mine, by: effectiveSort, stats: stats, likes: likes)
        }
        return SkinStoreOrder.sorted(kept, by: effectiveSort, stats: stats, likes: likes)
    }

    func badges(_ items: [SkinStoreListing]) -> [String: SkinStoreBadges] {
        SkinStoreOrder.badges(items, stats: stats)
    }
}

/// 상점 구역 탭 점검(`--check-store-tabs`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다. 저장된 설정을 읽지 않는다.
enum SkinStoreTabsCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        expect("탭 순서는 전체, 공식, 사용자 스킨", SkinStoreZone.allCases.map(\.label) == ["전체", "공식", "사용자 스킨"])
        expect("저장 값이 없으면 전체", SkinStoreZone.initial(saved: nil) == .all)
        expect("알 수 없는 저장 값이면 전체", SkinStoreZone.initial(saved: "unknown") == .all)
        expect("고른 구역을 저장했으면 그대로 복원", SkinStoreZone.initial(saved: "official") == .official && SkinStoreZone.initial(saved: "community") == .community)
        expect("전체는 공식과 커뮤니티를 함께 보여 줌", SkinStoreZone.all.sources == [.official, .community])
        let suite = "io.github.week-ends.sessionpet.check-store-tabs"
        UserDefaults().removePersistentDomain(forName: suite)
        defer {
            UserDefaults().removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(atPath: NSHomeDirectory() + "/Library/Preferences/\(suite).plist")
        }
        let d = UserDefaults(suiteName: suite) ?? .standard
        d.set("official", forKey: SkinStoreBrowse.zoneKey)
        SkinStoreZone.migrateSavedZone(d)
        expect("이전: 저장된 구역 선택이 있어도 처음 한 번은 전체로", SkinStoreZone.initial(saved: d.string(forKey: SkinStoreBrowse.zoneKey)) == .all)
        d.set("community", forKey: SkinStoreBrowse.zoneKey)
        SkinStoreZone.migrateSavedZone(d)
        expect("이전은 한 번만 돌아 이후 고른 값은 유지", SkinStoreZone.initial(saved: d.string(forKey: SkinStoreBrowse.zoneKey)) == .community)
        let e = UserDefaults(suiteName: suite + ".2") ?? .standard
        e.removePersistentDomain(forName: suite + ".2")
        SkinStoreZone.migrateSavedZone(e)
        expect("이전: 저장값이 없으면 전체", SkinStoreZone.initial(saved: e.string(forKey: SkinStoreBrowse.zoneKey)) == .all)
        e.removePersistentDomain(forName: suite + ".2")
        try? FileManager.default.removeItem(atPath: NSHomeDirectory() + "/Library/Preferences/\(suite).2.plist")
        print(failures == 0 ? "상점 탭 점검 통과" : "상점 탭 점검 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}

/// 상점 종류 필터 점검(`--check-store-kinds`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다. 메모리 안의 목록만 쓴다.
enum SkinStoreKindsCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        func entry(_ id: String, _ tags: [String]) -> SkinStoreEntry {
            SkinStoreEntry(id: id, name: id, author: "", description: "", file: "", sha256: "", size: 0, preview: "", previewSha256: "", tags: tags, minAppVersion: "")
        }
        let fallbackNames = SkinKindKit.fallback.map(\.name)
        expect("기본 종류 순서는 캐릭터, 산리오, 야구 마스코트, 연예인, 무한도전, 아이돌, 방송인, 동물, 밈",
               fallbackNames == ["캐릭터", "산리오", "야구 마스코트", "연예인", "무한도전", "아이돌", "방송인", "동물", "밈"])
        expect("기본 종류가 규격에 맞음", SkinKindKit.sanitize(SkinKindKit.fallback) == SkinKindKit.fallback)
        let list = [
            entry("a", ["연예인", "무한도전"]),
            entry("b", ["연예인", "무한도전"]),
            entry("c", ["연예인", "무한도전"]),
            entry("d", ["산리오", "캐릭터"]),
            entry("e", ["산리오", "캐릭터"]),
        ]
        func names(_ entries: [SkinStoreEntry]) -> [String] { SkinStoreFilter.kinds(in: entries).map(\.name) }
        expect("산리오가 2개면 노출하지 않음", !names(list).contains("산리오"))
        expect("무한도전이 3개면 노출", names(list).contains("무한도전"))
        expect("노출 순서는 후보 순서", names(list) == ["연예인", "무한도전"])
        let more = list + [entry("f", ["산리오"])]
        expect("산리오가 3개면 노출하고 캐릭터보다 뒤", names(more) == ["산리오", "연예인", "무한도전"])
        expect("한 스킨이 연예인과 무한도전 둘 다에 나옴",
               SkinSearch.filter(more, query: "", tag: "연예인").map(\.id).contains("a") && SkinSearch.filter(more, query: "", tag: "무한도전").map(\.id).contains("a"))
        expect("무한도전 필터는 무한도전 태그 스킨만", SkinSearch.filter(more, query: "", tag: "무한도전").map(\.id) == ["a", "b", "c"])
        expect("산리오 필터는 산리오 태그 스킨만", SkinSearch.filter(more, query: "", tag: "산리오").map(\.id) == ["d", "e", "f"])

        let oldKindTags = ["캐릭터", "산리오", "연예인", "무한도전", "아이돌", "방송인", "동물", "밈"]
        func oldMatches(_ e: SkinStoreEntry, _ kind: String) -> Bool {
            e.tags.contains { SkinSearch.tagKey($0.trimmingCharacters(in: .whitespaces)) == SkinSearch.tagKey(kind) }
        }
        func oldKinds(_ entries: [SkinStoreEntry]) -> [String] {
            oldKindTags.filter { kind in entries.filter { oldMatches($0, kind) }.count >= 3 }
        }
        let mixed = more + [
            entry("g", ["방송인", "무한도전"]), entry("h", ["방송인"]), entry("i", [" 방송인 ", "동물"]),
            entry("j", ["동물"]), entry("k", ["동물", "밈"]), entry("l", ["밈"]), entry("m", ["MEME"]), entry("n", ["아이돌"]),
        ]
        for sample in [list, more, mixed, Array(mixed.prefix(3)), []] {
            expect("종전 종류 판정과 같은 종류 목록(\(sample.count)개)", names(sample).filter { oldKindTags.contains($0) } == oldKinds(sample))
            let fromNew = SkinKindKit.fallback.filter { oldKindTags.contains($0.name) }
            expect("종전 판정과 같은 소속(\(sample.count)개)",
                   fromNew.allSatisfy { kind in sample.allSatisfy { SkinKindKit.matches($0, kind: kind) == oldMatches($0, kind.name) } })
        }

        let baseball = (1...10).map { entry("kbo-\($0)", ["야구", "KBO", "마스코트"]) }
        let onlyKbo = entry("only-kbo", ["KBO"])
        let onlyBaseball = entry("only-yagu", ["야구"])
        let withBaseball = baseball + [onlyKbo, onlyBaseball, entry("x", ["캐릭터"])]
        expect("야구 마스코트는 3개 이상이면 노출", names(withBaseball) == ["야구 마스코트"])
        expect("야구 마스코트는 야구 태그와 KBO 태그 어느 쪽이든 속함",
               [onlyKbo, onlyBaseball].allSatisfy { SkinKindKit.matches($0, kind: SkinKindKit.fallback[2]) } && !SkinKindKit.matches(entry("x", ["캐릭터"]), kind: SkinKindKit.fallback[2]))
        expect("야구 스킨이 2개면 야구 마스코트는 노출하지 않음", !names(Array(baseball.prefix(2))).contains("야구 마스코트"))
        let chips = SkinKindKit.chips(withBaseball, catalog: SkinKindKit.fallback)
        expect("야구와 KBO 칩은 하나로 합쳐 야구만 남음", chips.contains("야구") && !chips.contains("KBO") && chips.filter { $0 == "야구" }.count == 1)
        expect("합친 칩은 다른 태그 칩 순서를 유지", chips == ["야구", "마스코트", "캐릭터"])
        expect("종류 없이 만든 칩은 종전처럼 태그 그대로", SkinKindKit.chips(withBaseball, catalog: []) == SkinSearch.topTags(withBaseball))
        expect("태그 칩을 누르면 야구와 KBO 태그 스킨이 모두 맞음",
               SkinKindKit.tagKeys(for: "야구", in: SkinKindKit.fallback) == Set(["야구", "kbo"]) && SkinKindKit.tagKeys(for: "캐릭터", in: SkinKindKit.fallback) == Set(["캐릭터"]))
        expect("칩 개수는 상한 이내", SkinKindKit.chips(withBaseball, catalog: SkinKindKit.fallback, limit: 2).count == 2)

        expect("저장된 id로 종류를 찾음", SkinKindKit.resolve("baseball", in: SkinKindKit.fallback)?.name == "야구 마스코트")
        expect("이전 앱이 저장한 이름으로도 종류를 찾음", SkinKindKit.resolve("연예인", in: SkinKindKit.fallback)?.id == "celebrity")
        expect("모르는 저장값은 종류 없음", SkinKindKit.resolve("없음", in: SkinKindKit.fallback) == nil && SkinKindKit.resolve(nil, in: SkinKindKit.fallback) == nil)

        failures += checkIndexData(list: list)
        failures += checkToolValidation()
        print(failures == 0 ? "상점 종류 점검 통과" : "상점 종류 점검 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }

    /// 목록의 `kinds` 키를 읽는 경로. 키가 없거나 깨져도 스킨 목록은 읽고, 이전 앱 구조도 같은 목록을 읽는다.
    private static func checkIndexData(list: [SkinStoreEntry]) -> Int {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        let hex = String(repeating: "a", count: 64)
        let skins = list.map { e in
            SkinStoreEntry(id: e.id, name: e.id, author: "SessionPet", description: "", file: "\(e.id).sessionpet-skin", sha256: hex, size: 10,
                           preview: "\(e.id).png", previewSha256: hex, tags: e.tags, minAppVersion: UpdateKit.runningVersion)
        }
        guard let skinsJSON = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(skins)) else {
            print("실패: 가짜 목록을 만들지 못함")
            return 1
        }
        func parse(_ extra: [String: Any]) -> SkinStoreReport {
            var report = SkinStoreReport(feed: URL(fileURLWithPath: "/"))
            var root: [String: Any] = ["version": 1, "publishedAt": "2026-11-21T00:00:00Z", "skins": skinsJSON]
            root.merge(extra) { _, new in new }
            guard let json = try? JSONSerialization.data(withJSONObject: root) else { return report }
            SkinStoreKit.parse(index: json, source: .official, into: &report)
            return report
        }
        let kinds: [[String: Any]] = [
            ["id": "baseball", "name": "야구 마스코트", "tags": ["야구", "KBO"]],
            ["id": "celebrity", "name": " 연예인 ", "tags": ["연예인", " 연예인 ", "", "배우"]],
            ["id": "Bad Id", "name": "형식", "tags": ["x"]],
            ["id": "baseball", "name": "겹침", "tags": ["x"]],
            ["id": "empty-name", "name": " ", "tags": ["x"]],
            ["id": "no-tags", "name": "태그 없음", "tags": [" "]],
            ["id": "broken", "name": "tags 없음"],
        ]
        let report = parse(["kinds": kinds])
        let read = report.index?.kinds ?? []
        expect("종류가 있는 목록 읽기 성공", report.error == nil && report.index?.skins.count == skins.count)
        expect("형식 맞는 종류만 남음", read.map(\.id) == ["baseball", "celebrity"])
        expect("이름 공백과 중복·빈 태그를 정리", read.last == SkinStoreKind(id: "celebrity", name: "연예인", tags: ["연예인", "배우"]))
        expect("형식이 틀린 종류 수를 셈", report.index?.unreadableKinds == 1)
        expect("읽은 종류를 화면 종류로 씀", SkinKindKit.catalog(from: read).map(\.id) == ["baseball", "celebrity"])

        let absent = parse([:])
        expect("종류 키가 없는 목록도 읽음", absent.error == nil && absent.index?.kinds == nil && absent.index?.skins.count == skins.count)
        expect("종류 키가 없으면 기본 종류", SkinKindKit.catalog(from: absent.index?.kinds) == SkinKindKit.fallback)
        let broken = parse(["kinds": "틀림"])
        expect("종류 키 형식이 틀려도 스킨 목록은 읽음", broken.error == nil && broken.index?.skins.count == skins.count && broken.index?.kinds == [])
        expect("종류 키가 깨지면 기본 종류", SkinKindKit.catalog(from: broken.index?.kinds) == SkinKindKit.fallback)
        let allBad = parse(["kinds": [["id": "Bad Id", "name": "x", "tags": ["x"]]]])
        expect("남은 종류가 없으면 기본 종류", SkinKindKit.catalog(from: allBad.index?.kinds) == SkinKindKit.fallback)
        let empty = parse(["kinds": [[String: Any]]()])
        expect("빈 종류 배열이면 기본 종류", empty.error == nil && SkinKindKit.catalog(from: empty.index?.kinds) == SkinKindKit.fallback)

        let index = SkinStoreIndex(version: SkinStoreKit.indexVersion, publishedAt: "2026-11-21T00:00:00Z", skins: skins, kinds: SkinKindKit.fallback)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let json = try? enc.encode(index) else {
            print("실패: 새 목록 쓰기")
            return failures + 1
        }
        let text = String(decoding: json, as: UTF8.self)
        expect("새 목록에 kinds 키만 들어가고 읽지 못한 수는 안 들어감", text.contains("\"kinds\"") && !text.contains("unreadableKinds") && !text.contains("\"collections\""))
        do {
            let old = try JSONDecoder().decode(LegacySkinStoreIndex.self, from: json)
            expect("이전 앱 구조로 읽은 스킨 목록이 같음", old.version == 1 && old.skins.map(\.id) == skins.map(\.id))
        } catch {
            expect("이전 앱 구조로 새 목록을 읽음 (\(error))", false)
        }
        let back = try? JSONDecoder().decode(SkinStoreIndex.self, from: json)
        expect("새 앱 구조로 다시 읽은 종류가 같음", back?.kinds == SkinKindKit.fallback)
        let plain = try? enc.encode(SkinStoreIndex(version: 1, publishedAt: "x", skins: skins))
        expect("종류가 없으면 kinds 키를 쓰지 않음", plain.map { !String(decoding: $0, as: UTF8.self).contains("\"kinds\"") } == true)
        return failures
    }

    /// 상점 자산을 만들 때의 엄격한 검사.
    private static func checkToolValidation() -> Int {
        var failures = 0
        func rejects(_ name: String, _ json: String) {
            if (try? SkinKindKit.validated(Data(json.utf8))) != nil {
                failures += 1
                print("실패: 종류 자산 검사가 \(name)을 통과시킴")
            }
        }
        rejects("빈 id", #"[{"id":"","name":"x","tags":["a"]}]"#)
        rejects("id 형식", #"[{"id":"Bad Id","name":"x","tags":["a"]}]"#)
        rejects("종류 id 중복", #"[{"id":"x","name":"x","tags":["a"]},{"id":"x","name":"y","tags":["b"]}]"#)
        rejects("빈 이름", #"[{"id":"x","name":" ","tags":["a"]}]"#)
        rejects("태그 없음", #"[{"id":"x","name":"x","tags":[]}]"#)
        rejects("빈 태그", #"[{"id":"x","name":"x","tags":["a"," "]}]"#)
        rejects("겹친 태그", #"[{"id":"x","name":"x","tags":["KBO","kbo"]}]"#)
        rejects("tags 키 없음", #"[{"id":"x","name":"x"}]"#)
        rejects("배열이 아님", #"{"id":"x"}"#)
        rejects("빈 배열", "[]")
        let ok = try? SkinKindKit.validated(Data(#"[{"id":"x","name":"엑스","tags":["b","a"]}]"#.utf8))
        if ok?.first?.tags != ["b", "a"] {
            failures += 1
            print("실패: 종류 자산 검사가 맞는 종류를 거부하거나 태그 순서를 바꿈")
        }
        if (try? SkinKindKit.validated(Data(JSONEncoder().encode(SkinKindKit.fallback)))) == nil {
            failures += 1
            print("실패: 종류 자산 검사가 기본 종류를 거부함")
        }
        return failures
    }
}
