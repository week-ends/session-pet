import AppKit
import SwiftUI

/// 스킨 상점 탭의 상태와 동작. 목록과 미리보기는 메모리에만 두고, 설치는 기존 메모리 검증 가져오기 경로를 쓴다.
@MainActor
final class SkinStoreModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var entries: [SkinStoreEntry] = []
    /// 목록의 묶음. 목록에 묶음이 없으면 비어 있다.
    @Published private(set) var collections: [SkinStoreCollection] = []
    /// 목록의 종류 정의. 목록에 종류가 없으면 비어 있다.
    @Published private(set) var kinds: [SkinStoreKind] = []
    /// 목록의 캐릭터. 목록에 캐릭터가 없으면 비어 있다.
    @Published private(set) var characters: [SkinStoreCharacter] = []
    /// 묶음 "모두 받기" 대기열.
    @Published private(set) var bundle = SkinBundleQueue()
    /// 미리보기 sha256별 이미지. 디스크에 쓰지 않는다.
    @Published private(set) var previews: [String: NSImage] = [:]
    @Published private(set) var installing: Set<String> = []
    /// 공유 링크로 연 스킨 id. 이 스킨을 받으면 사용 통계 `store.install.link`를 더 남긴다.
    private(set) var linkedIds: Set<String> = []
    @Published var banner: SkinBanner?
    /// 덮어쓰기 확인을 기다리는 업데이트.
    @Published var updateTarget: SkinStoreEntry?
    /// 신고 확인을 기다리는 스킨. 커뮤니티 구역에서만 쓴다.
    @Published var reportTarget: SkinStoreEntry?
    @Published private(set) var reporting: Set<String> = []
    @Published private(set) var reported: Set<String> = CommunityUploads.reported

    let source: SkinStoreSource

    init(source: SkinStoreSource = .official) {
        self.source = source
    }

    /// 설치가 끝나면 메인 큐에서 부른다.
    var onInstalled: ((SkinInfo) -> Void)?
    /// "받고 적용"으로 받은 스킨의 설치가 끝나면 메인 큐에서 그 스킨 id로 부른다.
    var onApply: ((String) -> Void)?
    /// 기록 한 줄을 남기는 함수. 시험에서만 바꾼다.
    var log: (String) -> Void = { UpdateKit.log($0) }
    /// 스킨 파일을 받는 함수. 시험에서만 바꾼다.
    var fetchSkin: (SkinStoreEntry, SkinStoreSource, @escaping (Result<Data, OnlineCheckError>) -> Void) -> Void = { entry, source, completion in
        SkinStoreKit.fetchSkin(entry, source: source, completion: completion)
    }
    /// 목록을 받는 함수. 시험에서만 바꾼다.
    var fetchIndex: (SkinStoreSource, @escaping (SkinStoreReport) -> Void) -> Void = { source, completion in
        SkinStoreKit.fetchIndex(source: source, completion: completion)
    }
    /// 서명 검증을 통과한 목록을 두는 디스크 캐시. 시험에서만 바꾼다.
    var indexCache = SkinStoreIndexCache.live
    /// 디스크 캐시에서 읽은 목록을 보이는 중이면 true. 새 목록을 받으면 false.
    @Published private(set) var fromCache = false
    private var cacheReading = false
    private var deferredReport: (SkinStoreReport, Int)?
    private var applyAfterInstall: Set<String> = []
    private var previewRequested: Set<String> = []
    private var generation = 0
    private var bannerWork: DispatchWorkItem?

    func loadIfNeeded() {
        if phase == .idle { refresh() }
    }

    /// 목록을 새로 받는다. 보이는 목록이 없으면 디스크 캐시를 백그라운드에서 함께 읽어, 새 목록보다 먼저 읽히면 그것을 먼저 보인다.
    func refresh() {
        generation += 1
        let gen = generation
        phase = .loading
        if entries.isEmpty {
            cacheReading = true
            let cache = indexCache
            let source = source
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let cached = cache.load(source)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.applyCached(cached, generation: gen) }
                }
            }
        }
        fetchIndex(source) { [weak self] report in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finishRefresh(report, generation: gen) }
            }
        }
    }

    private func applyCached(_ index: SkinStoreIndex?, generation gen: Int) {
        cacheReading = false
        if gen == generation, phase == .loading, entries.isEmpty, let index, !index.skins.isEmpty {
            entries = index.skins
            collections = index.collections ?? []
            kinds = index.kinds ?? []
            characters = index.characters ?? []
            fromCache = true
        }
        if let pending = deferredReport {
            deferredReport = nil
            finishRefresh(pending.0, generation: pending.1)
        }
    }

    private func finishRefresh(_ report: SkinStoreReport, generation gen: Int) {
        guard gen == generation else { return }
        if cacheReading {
            deferredReport = (report, gen)
            return
        }
        log(SkinStoreKit.logLine(report, trigger: "창", source: source))
        if let error = report.error {
            var missing = false
            if case .notFound = error { missing = true }
            if fromCache, !(source == .community && missing) {
                phase = .loaded
                show("상점에 연결하지 못해 저장해 둔 목록을 보여 드려요. \(SkinStoreKit.message(for: error, source: source))", error: true)
                return
            }
            fromCache = false
            if case .badSignature = error, let kept = report.lastVerified {
                entries = kept.skins
                collections = kept.collections ?? []
                kinds = kept.kinds ?? []
                characters = kept.characters ?? []
                phase = .loaded
                show("목록을 새로 고치는 중이라 직전 목록을 보여 드려요. 잠시 뒤 새로고침해 주세요", error: true)
                return
            }
            entries = []
            collections = []
            kinds = []
            characters = []
            if source == .community, case .notFound = error {
                phase = .loaded
                return
            }
            phase = .failed(SkinStoreKit.message(for: error, source: source))
            return
        }
        entries = report.index?.skins ?? []
        collections = report.index?.collections ?? []
        kinds = report.index?.kinds ?? []
        characters = report.index?.characters ?? []
        phase = .loaded
        fromCache = false
        if let json = report.rawIndex, let sig = report.rawSignature {
            let cache = indexCache
            let source = source
            DispatchQueue.global(qos: .utility).async { cache.save(json, signature: sig, source: source) }
        }
    }

    /// 카드가 화면에 나타날 때 그 스킨의 미리보기만 받는다. 이미 받았거나 받는 중이면 다시 받지 않는다.
    func loadPreviewIfNeeded(_ e: SkinStoreEntry) {
        guard previews[e.previewSha256] == nil, previewRequested.insert(e.previewSha256).inserted else { return }
        SkinStoreKit.fetchPreview(e, source: source) { [weak self] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case .success(let data):
                        if let image = NSImage(data: data) { self?.previews[e.previewSha256] = image }
                    case .failure(let error):
                        self?.previewRequested.remove(e.previewSha256)
                        self?.log("스킨 상점 미리보기 실패: \(e.id) \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    /// 공유 링크로 연 스킨으로 표시한다.
    func markLinked(_ ids: [String]) { linkedIds.formUnion(ids) }

    func install(_ e: SkinStoreEntry, thenApply: Bool = false) {
        guard !installing.contains(e.id) else { return }
        Telemetry.track("feature_used", feature: "store.install")
        if linkedIds.contains(e.id) { Telemetry.track("feature_used", feature: "store.install.link") }
        startInstall(e, thenApply: thenApply)
    }

    private func startInstall(_ e: SkinStoreEntry, thenApply: Bool) {
        installing.insert(e.id)
        if thenApply { applyAfterInstall.insert(e.id) }
        fetchSkin(e, source) { [weak self] result in
            switch result {
            case .failure(let error):
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.finishInstall(e, .failure(error)) }
                }
            case .success(let data):
                DispatchQueue.global(qos: .userInitiated).async {
                    let source = self?.source ?? .official
                    let outcome = Result<SkinStoreKit.InstallResult, Error> { try SkinStoreKit.install(e, data: data, source: source) }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { self?.finishInstall(e, outcome) }
                    }
                }
            }
        }
    }

    private func finishInstall(_ e: SkinStoreEntry, _ outcome: Result<SkinStoreKit.InstallResult, Error>) {
        installing.remove(e.id)
        let applying = applyAfterInstall.remove(e.id) != nil
        let fromBundle = bundle.contains(e.id)
        let quiet = fromBundle && !applying
        let activeBefore = bundle.activeCollections
        if case .success = outcome {
            bundle.finish(e.id, ok: true)
        } else {
            bundle.finish(e.id, ok: false)
        }
        defer {
            if fromBundle {
                announceFinishedBundles(activeBefore)
                pumpBundle()
            }
        }
        switch outcome {
        case .success(let result):
            log("\(source.label) 설치 성공(창): \(e.id) -> \(result.info.id)\(result.replaced ? " (교체)" : "")\(result.keptEdited.map { " (고친 스킨 \($0.id) 보존)" } ?? "")")
            onInstalled?(result.info)
            if quiet && result.keptEdited == nil { return }
            if let kept = result.keptEdited {
                show("'\(result.info.name)'을(를) 새로 받았어요. 직접 고친 스킨은 지우지 않고 '\(kept.name)'으로 남겼어요", error: false)
            } else if applying {
                onApply?(result.info.id)
                show("'\(result.info.name)'을(를) \(result.replaced ? "새 버전으로 바꾸고" : "받아서") 펫에 적용했어요", error: false)
            } else {
                show("'\(result.info.name)'을(를) \(result.replaced ? "새 버전으로 바꿨어요" : "받았어요"). 적용을 누르면 펫에 보입니다", error: false)
            }
        case .failure(let error):
            let text = (error as? OnlineCheckError).map { SkinStoreKit.message(for: $0, source: source) } ?? error.localizedDescription
            log("\(source.label) 설치 실패(창): \(e.id) \(error.localizedDescription)")
            if quiet { return }
            show("'\(e.name)' 설치에 실패했어요. \(text)", error: true)
        }
    }

    /// 묶음의 받을 수 있는데 아직 받지 않은 스킨만 대기열에 넣고 받기 시작한다. 받은 스킨을 적용하지 않는다.
    func installAll(_ c: SkinStoreCollection, installed: [SkinInfo]) {
        let progress = SkinCollectionKit.progress(of: c, entries: entries, installed: installed, source: source)
        guard !progress.remaining.isEmpty else { return }
        log("\(source.label) 묶음 모두 받기 시작(창): \(c.id) 남은 \(progress.remaining.count)개 / 전체 \(progress.total)개")
        bundle.enqueue(progress.remaining, for: c.id)
        pumpBundle()
    }

    /// 묶음에서 받지 못한 스킨만 다시 받는다.
    func retryFailed(_ c: SkinStoreCollection) {
        guard bundle.retryFailed(for: c.id) > 0 else { return }
        log("\(source.label) 묶음 다시 받기(창): \(c.id)")
        pumpBundle()
    }

    /// 동시에 받는 수가 상한을 넘지 않게 대기열에서 꺼내 받는다. 다른 경로로 이미 받는 중인 스킨은 그 받기가 끝나기를 기다린다.
    private func pumpBundle() {
        var again = true
        while again {
            again = false
            let others = installing.subtracting(bundle.running).count
            for id in bundle.next(otherInFlight: others) where !installing.contains(id) {
                if let e = entries.first(where: { $0.id == id }) {
                    startInstall(e, thenApply: false)
                } else {
                    let activeBefore = bundle.activeCollections
                    bundle.finish(id, ok: false)
                    log("\(source.label) 묶음 받기 실패(창): \(id) 목록에 없음")
                    announceFinishedBundles(activeBefore)
                    again = true
                }
            }
        }
    }

    /// 받기를 마친 묶음마다 결과를 한 줄로 알린다.
    private func announceFinishedBundles(_ before: Set<String>) {
        for id in before.subtracting(bundle.activeCollections) {
            guard let run = bundle.run(for: id) else { continue }
            let name = collections.first { $0.id == id }?.name ?? id
            log("\(source.label) 묶음 받기 끝(창): \(id) 받음 \(run.done)개, 실패 \(run.failed.count)개")
            if run.failed.isEmpty {
                show("'\(name)' 묶음의 스킨 \(run.done)개를 받았어요. 적용은 스킨마다 골라 주세요", error: false)
            } else {
                show("'\(name)' 묶음에서 \(run.done)개를 받고 \(run.failed.count)개는 받지 못했어요. 묶음 화면에서 다시 시도해 주세요", error: true)
            }
        }
    }

    /// 커뮤니티 스킨을 신고한다. 같은 스킨을 두 번 신고하지 않는다.
    func report(_ e: SkinStoreEntry) {
        guard source == .community, !reporting.contains(e.id), !reported.contains(e.id) else { return }
        reporting.insert(e.id)
        CommunityClient.report(id: e.id) { [weak self] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.reporting.remove(e.id)
                    switch result {
                    case .success:
                        CommunityUploads.markReported(e.id)
                        self.reported = CommunityUploads.reported
                        self.log("커뮤니티 신고 성공: \(e.id)")
                        self.show("'\(e.name)'을(를) 신고했어요", error: false)
                    case .failure(let error):
                        self.log("커뮤니티 신고 실패: \(e.id) \(error.text)")
                        self.show("신고하지 못했어요. \(error.text)", error: true)
                    }
                }
            }
        }
    }

    func show(_ text: String, error: Bool) {
        banner = SkinBanner(text: text, isError: error)
        bannerWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.banner = nil }
        bannerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (error ? 8 : 4), execute: work)
    }

    /// 화면 캡처 시험용. 네트워크 없이 목록과 미리보기를 채운다.
    func loadForSnapshot(entries: [SkinStoreEntry], previews: [String: NSImage], collections: [SkinStoreCollection] = [],
                         kinds: [SkinStoreKind] = [], characters: [SkinStoreCharacter] = []) {
        self.entries = entries
        self.collections = collections
        self.kinds = kinds
        self.characters = characters
        self.previews = previews
        phase = .loaded
    }
}

/// 스킨 상점 탭 화면.
/// 스킨 상점 창의 스킨 구역. 홈·찾기·좋아요(스킨)·올린 스킨 화면을 그린다. 왼쪽 내비는 `SkinShopView`가 둔다.
struct SkinStoreView: View {
    @ObservedObject var model: SkinShopModel
    @ObservedObject var official: SkinStoreModel
    @ObservedObject var community: SkinStoreModel
    @ObservedObject var nav: SkinShopNav
    @ObservedObject private var browse: SkinStoreBrowse
    @ObservedObject private var activity: SkinStoreActivityModel
    @ObservedObject private var likes = SkinLikesModel.shared
    @State private var sheet: SkinStoreSheet?
    let route: SkinStoreRoute
    let openManager: () -> Void

    init(shop: SkinShopModel, nav: SkinShopNav, route: SkinStoreRoute, openManager: @escaping () -> Void) {
        model = shop
        official = shop.official
        community = shop.community
        self.nav = nav
        browse = nav.browse
        activity = nav.activity
        self.route = route
        self.openManager = openManager
    }

    /// 지금 구역에서 보여 줄 상점 모델. 좋아요는 공식과 사용자 스킨을 함께 모은다.
    private var zoneModels: [SkinStoreModel] {
        browse.likedOnly || route.allZones ? [official, community] : browse.zone.sources.map { $0 == .community ? community : official }
    }

    private func storeModel(for source: SkinStoreSource) -> SkinStoreModel {
        source == .community ? community : official
    }

    private var listings: [SkinStoreListing] {
        zoneModels.flatMap { store in store.entries.map { SkinStoreListing(source: store.source, entry: $0) } }
    }

    /// 스킨 id를 목록 이름으로 바꾼다. 목록에 없으면 id 그대로다.
    private func skinName(_ id: String) -> String {
        allListings.first { $0.entry.id == id }?.entry.name ?? id
    }

    var body: some View {
        Group {
            if route == .insights {
                VStack(alignment: .leading, spacing: 14) {
                    Text(route.title).font(.system(size: 22, weight: .semibold)).padding(.top, 16)
                    SkinStoreInsightsView(activity: activity, name: skinName, onUpload: openManager)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                storeBody
            }
        }
        .onAppear(perform: openPendingCollection)
        .onChange(of: nav.pendingCollection) { _, _ in openPendingCollection() }
    }

    private func openPendingCollection() {
        guard let c = nav.pendingCollection else { return }
        nav.pendingCollection = nil
        openCollection(c)
    }

    /// 구역과 상관없이 공식과 커뮤니티 목록 전체. 상세 화면의 "다른 버전"이 쓴다.
    private var allListings: [SkinStoreListing] {
        [official, community].flatMap { store in store.entries.map { SkinStoreListing(source: store.source, entry: $0) } }
    }

    private var zoneLoading: Bool { zoneModels.contains { $0.phase == .loading } }
    private var zoneIdle: Bool { zoneModels.allSatisfy { $0.phase == .idle } }
    private var zoneFailures: [String] {
        zoneModels.compactMap { if case .failed(let text) = $0.phase { return text } else { return nil } }
    }

    private var storeBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(route.title)
                        .font(.system(size: 22, weight: .semibold))
                    Text("서명을 확인한 스킨만 받습니다. 받은 스킨은 스킨 관리에도 나타납니다")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                if !route.allZones {
                    Picker("", selection: $browse.zone) {
                        ForEach(SkinStoreZone.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                }
                Spacer()
                if zoneLoading {
                    ProgressView().controlSize(.small)
                }
                Button {
                    zoneModels.forEach { $0.refresh() }
                    browse.loadStats()
                    likes.load(force: true)
                } label: { Label("새로고침", systemImage: "arrow.clockwise") }
                    .disabled(zoneLoading)
            }
            .padding(.top, 16)

            if route == .home {
            HStack(spacing: 8) {
                Image(systemName: "square.and.arrow.up").foregroundStyle(.secondary)
                Text(browse.zone == .official
                     ? "내 스킨은 스킨 관리에서 '상점에 올리기…'로 사용자 스킨 구역에 바로 올릴 수 있어요."
                     : "내 스킨은 스킨 관리에서 '상점에 올리기…'로 올릴 수 있어요. 다른 사용자가 올린 스킨은 올린 사람이 책임지며 신고할 수 있어요.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("스킨 관리 열기", action: openManager)
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
            }

            if !listings.isEmpty {
                SkinStoreSearchBar(browse: browse, entries: listings.map(\.entry),
                                   shownCount: browse.visible(listings, installed: model.skins, likes: likes.state).count)
            }

            if let text = likes.errorText {
                failureRows([text])
            }

            content

            ForEach(zoneModels, id: \.source) { store in
                if let b = store.banner { SkinStoreBannerView(banner: b) }
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            zoneModels.forEach { $0.loadIfNeeded() }
            browse.loadStats()
            likes.load()
        }
        .onChange(of: browse.zone) { _, _ in zoneModels.forEach { $0.loadIfNeeded() } }
        .onChange(of: browse.likedOnly) { _, _ in zoneModels.forEach { $0.loadIfNeeded() } }
        .onChange(of: sheet?.id) { _, _ in
            if case .skin(let listing)? = sheet, listing.entry.character != nil { [official, community].forEach { $0.loadIfNeeded() } }
        }
        .onChange(of: listings.map(\.id)) { _, _ in browse.pruneTag(in: listings.map(\.entry)) }
        .sheet(item: $sheet) { item in
            switch item {
            case .skin(let listing):
                SkinStoreDetailSheet(model: model, store: storeModel(for: listing.source), listing: listing,
                                     downloads: browse.stats?.count(source: listing.source, id: listing.entry.id),
                                     badges: browse.badges(listings)[listing.id] ?? SkinStoreBadges(),
                                     collections: SkinCollectionKit.containing(listing.entry.id, in: storeModel(for: listing.source).collections),
                                     onCollection: { openCollection($0) },
                                     characterCaption: SkinCharacterKit.caption(for: listing.entry, in: official.characters),
                                     otherVersions: SkinCharacterKit.otherVersions(of: listing, in: allListings),
                                     onOpenVersion: { other in
                                         Telemetry.track("feature_used", feature: "store.version")
                                         sheet = .skin(other)
                                     })
                .id(listing.id)
            case .collection(let collection):
                SkinCollectionSheet(model: model, store: collectionStore(collection), collection: collection) { listing in
                    Telemetry.track("feature_used", feature: "store.detail")
                    sheet = .skin(listing)
                }
            }
        }
        .modifier(SkinStoreAlerts(store: official))
        .modifier(SkinStoreAlerts(store: community))
        .modifier(SkinShareLinkHandler(model: model, official: official, community: community, open: openShared))
    }

    /// 전체·공식 구역의 기본 목록에서만 묶음 줄을 보인다. 검색·필터 중이거나 좋아요 모음이면 숨긴다.
    private var showsCollections: Bool {
route == .home && !browse.likedOnly && browse.zone != .community && !browse.isSearching && !official.collections.isEmpty
    }

    /// 전체·커뮤니티 구역의 기본 목록에서만 커뮤니티 추천 묶음과 새로 올라온 스킨 줄을 보인다. 검색 중이거나 좋아요 모음이면 숨긴다.
    private var showsCommunityRows: Bool {
        route == .home && !browse.likedOnly && browse.zone != .official && !browse.isSearching
    }

    /// 묶음을 가진 상점. 커뮤니티 목록이 만든 "추천" 묶음이면 커뮤니티, 아니면 공식이다.
    private func collectionStore(_ c: SkinStoreCollection) -> SkinStoreModel {
        community.collections.contains(c) ? community : official
    }

    private func openCollection(_ c: SkinStoreCollection) {
        Telemetry.track("feature_used", feature: "store.collection")
        sheet = .collection(c)
    }

    private func openShared(_ result: SkinShareResolution) {
        switch result {
        case .skin(let listing):
            storeModel(for: listing.source).markLinked([listing.entry.id])
            sheet = .skin(listing)
        case .collection(let c):
            official.markLinked(c.skinIds)
            sheet = .collection(c)
        case .missing(let link):
            official.show(link.missingText, error: true)
        case .waiting:
            break
        }
    }

    /// 목록 자리에 회색 카드를 보일지. 아직 받지 않았거나, 받는 중인데 보일 목록이 없으면 true.
    static func showsSkeleton(phases: [SkinStoreModel.Phase], hasListings: Bool) -> Bool {
        phases.allSatisfy { $0 == .idle } || (phases.contains(.loading) && !hasListings)
    }

    @ViewBuilder
    private var content: some View {
        let failures = zoneFailures
        if Self.showsSkeleton(phases: zoneModels.map(\.phase), hasListings: !listings.isEmpty) {
            SkinStoreSkeleton()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if listings.isEmpty && !failures.isEmpty {
            failureRows(failures)
            Spacer()
        } else if listings.isEmpty {
            Text("아직 올라온 스킨이 없어요").foregroundStyle(.secondary).padding(.top, 20)
            Spacer()
        } else {
            let shown = browse.visible(listings, installed: model.skins, likes: likes.state)
            let badges = browse.badges(listings)
            let loved = route != .home || browse.isSearching || browse.likedOnly || browse.effectiveSort == .likes ? [] : likes.state.loved(listings)
            let fresh = showsCommunityRows ? CommunityPicksKit.recent(listings, now: Date()) : []
            failureRows(failures)
            if shown.isEmpty && browse.likedOnly && !browse.isSearching {
                VStack(spacing: 8) {
                    Text("아직 좋아요를 누른 스킨이 없어요").foregroundStyle(.secondary)
                    Text("스킨 카드의 좋아요를 누르면 여기에 모여요").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 20)
                Spacer()
            } else if shown.isEmpty {
                VStack(spacing: 8) {
                    Text("찾는 스킨이 없어요").foregroundStyle(.secondary)
                    if browse.activeFilterCount > 0 {
                        Button("필터 풀기") { browse.resetFilters() }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 20)
                Spacer()
            } else {
                ScrollView {
                    if showsCollections {
                        SkinCollectionRow(model: model, store: official) { openCollection($0) }
                            .padding(.bottom, 8)
                    }
                    if showsCommunityRows && !community.collections.isEmpty {
                        SkinCollectionRow(model: model, store: community, title: CommunityPicksKit.featuredName) { openCollection($0) }
                            .padding(.bottom, 8)
                    }
                    if !fresh.isEmpty {
                        SkinLovedRow(items: fresh, likes: likes.state, storeModel: storeModel(for:),
                                     title: "새로 올라온 스킨", systemImage: "sparkles", tint: .orange) { item in
                            Telemetry.track("feature_used", feature: "store.detail")
                            sheet = .skin(item)
                        }
                        .padding(.bottom, 8)
                    }
                    if !loved.isEmpty {
                        SkinLovedRow(items: loved, likes: likes.state, storeModel: storeModel(for:)) { item in
                            Telemetry.track("feature_used", feature: "store.detail")
                            sheet = .skin(item)
                        }
                        .padding(.bottom, 8)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 12, alignment: .top)], spacing: 12) {
                        ForEach(shown) { item in
                            let store = storeModel(for: item.source)
                            SkinStoreCard(model: model, store: store, entry: item.entry,
                                          downloads: browse.stats?.count(source: item.source, id: item.entry.id),
                                          badges: badges[item.id] ?? SkinStoreBadges()) {
                                              Telemetry.track("feature_used", feature: "store.detail")
                                              sheet = .skin(item)
                                          }
                                .onAppear { store.loadPreviewIfNeeded(item.entry) }
                        }
                    }
                    .padding(.bottom, 4)
                }
            }
        }
    }

    @ViewBuilder
    private func failureRows(_ texts: [String]) -> some View {
        ForEach(texts, id: \.self) { text in
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.orange)
                Text(text).font(.system(size: 13))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.14)))
        }
    }
}

/// 상점 탭에서 여는 시트. 스킨 자세히와 묶음 화면 사이를 오가면 앞 시트를 닫고 새 시트를 연다.
enum SkinStoreSheet: Identifiable {
    case skin(SkinStoreListing)
    case collection(SkinStoreCollection)

    var id: String {
        switch self {
        case .skin(let listing): return "skin:" + listing.id
        case .collection(let c): return "collection:" + c.id
        }
    }
}

/// 상점 모델 하나의 업데이트 덮어쓰기 확인과 신고 확인 알림.
private struct SkinStoreAlerts: ViewModifier {
    @ObservedObject var store: SkinStoreModel

    func body(content: Content) -> some View {
        content
            .alert("'\(store.updateTarget?.name ?? "")' 스킨을 새 버전으로 바꿀까요?",
                   isPresented: Binding(get: { store.updateTarget != nil }, set: { if !$0 { store.updateTarget = nil } })) {
                Button("업데이트") {
                    if let e = store.updateTarget { store.install(e) }
                    store.updateTarget = nil
                }
                Button("취소", role: .cancel) { store.updateTarget = nil }
            } message: {
                Text("받은 뒤에 고치지 않은 스킨은 새 버전으로 바뀌고 이전 폴더는 휴지통으로 옮깁니다. 직접 고친 스킨은 지우지 않고 '(내가 고친 것)'으로 남기고 새 버전을 따로 받습니다.")
            }
            .alert("'\(store.reportTarget?.name ?? "")' 스킨을 신고할까요?",
                   isPresented: Binding(get: { store.reportTarget != nil }, set: { if !$0 { store.reportTarget = nil } })) {
                Button("신고", role: .destructive) {
                    if let e = store.reportTarget { store.report(e) }
                    store.reportTarget = nil
                }
                Button("취소", role: .cancel) { store.reportTarget = nil }
            } message: {
                Text("부적절한 이미지나 개인정보가 담겼을 때 신고해 주세요. 신고한 스킨은 운영자가 확인합니다.")
            }
    }
}

/// 검색창, 정렬 선택, 결과 수, 자주 쓰인 태그 칩.
private struct SkinStoreSearchBar: View {
    @ObservedObject var browse: SkinStoreBrowse
    let entries: [SkinStoreEntry]
    let shownCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                SkinSearchField(text: $browse.query, prompt: "이름, 캐릭터, 설명, 태그, 제작자로 찾기 (초성도 돼요)")
                    .frame(maxWidth: 360)
                sortMenu
                filterMenu
                Text(browse.isSearching ? "결과 \(shownCount)개 / 전체 \(entries.count)개" : "전체 \(entries.count)개")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            let tags = browse.chips(in: entries)
            if !tags.isEmpty {
                HStack(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        let on = browse.tag.map { SkinSearch.tagKey($0) == SkinSearch.tagKey(tag) } ?? false
                        Button { browse.tag = on ? nil : tag } label: {
                            Text(tag)
                                .font(.system(size: 11, weight: on ? .semibold : .regular))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .foregroundStyle(on ? Color.white : Color.primary)
                                .background(Capsule().fill(on ? Color.accentColor : Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            let kinds = browse.kinds(in: entries)
            if !kinds.isEmpty {
                let picked = SkinKindKit.resolve(browse.kind, in: browse.kindCatalog).flatMap { kinds.contains($0) ? $0 : nil }
                Section("종류") {
                    Button { browse.kind = nil } label: { checked("전체", on: picked == nil) }
                    ForEach(kinds) { kind in
                        Button { browse.kind = kind.id } label: { checked(kind.name, on: picked?.id == kind.id) }
                    }
                }
            }
            if SkinStoreFilter.hasAnimatedInfo(entries) {
                Section("움직임") {
                    Button { browse.animatedOnly.toggle() } label: { checked("움직이는 것만", on: browse.animatedOnly) }
                }
            }
            Section("설치 여부") {
                ForEach(SkinStoreInstallFilter.allCases, id: \.self) { option in
                    Button { browse.install = option } label: { checked(option.label, on: browse.install == option) }
                }
            }
            if browse.activeFilterCount > 0 {
                Divider()
                Button("필터 모두 풀기") { browse.resetFilters() }
            }
        } label: {
            Label(browse.activeFilterCount > 0 ? "필터 \(browse.activeFilterCount)" : "필터", systemImage: "line.3.horizontal.decrease.circle")
        }
        .fixedSize()
    }

    @ViewBuilder
    private func checked(_ text: String, on: Bool) -> some View {
        if on { Label(text, systemImage: "checkmark") } else { Text(text) }
    }

    private var sortMenu: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(SkinStoreSort.allCases, id: \.self) { option in
                    Button {
                        browse.sort = option
                    } label: {
                        if option == browse.effectiveSort {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                    .disabled(option.needsStats && !browse.statsAvailable)
                }
            } label: {
                Label("정렬: \(browse.effectiveSort.label)", systemImage: "arrow.up.arrow.down")
            }
            .fixedSize()
            .help(browse.statsAvailable ? "정렬 방식을 골라요" : "내려받기 집계 준비 중")
            if !browse.statsAvailable && !browse.statsLoading {
                Text("내려받기 집계 준비 중")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 지우기 버튼이 있는 검색 입력칸.
struct SkinSearchField: View {
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
    }
}

/// 상점 안내 줄. 받기·설치 결과와 오류를 한 줄로 보인다.
struct SkinStoreBannerView: View {
    let banner: SkinBanner

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(banner.isError ? Color.orange : Color.green)
            Text(banner.text).font(.system(size: 12.5))
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(banner.isError ? Color.orange.opacity(0.14) : Color.green.opacity(0.12)))
    }
}

/// 급상승, 누적 순위 배지.
struct SkinStoreBadgeRow: View {
    let badges: SkinStoreBadges

    var body: some View {
        HStack(spacing: 4) {
            if badges.trending {
                capsule("급상승", symbol: "flame.fill", color: Color.orange)
            }
            if let rank = badges.totalRank {
                capsule("누적 \(rank)위", symbol: "crown.fill", color: rank == 1 ? Color(red: 0.85, green: 0.65, blue: 0.1) : Color.gray)
            }
        }
    }

    private func capsule(_ text: String, symbol: String, color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(Color.white)
            .background(Capsule().fill(color))
    }
}

/// 카드와 상세 화면 이름 옆의 버전 배지. 버전 이름이 있는 스킨에만 붙는다.
struct SkinStoreVersionBadge: View {
    let version: String

    var body: some View {
        Text(version)
            .font(.system(size: 10, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(Color.accentColor)
            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
            .accessibilityLabel("버전 \(version)")
    }
}

private struct SkinStoreCard: View {
    @ObservedObject var model: SkinShopModel
    @ObservedObject var store: SkinStoreModel
    let entry: SkinStoreEntry
    var downloads: SkinDownloadCount?
    var badges = SkinStoreBadges()
    let onDetail: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06))
                if let image = store.previews[entry.previewSha256] {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(6)
                } else {
                    Image(systemName: "photo").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 96, height: 96)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    SkinStoreBadgeRow(badges: badges)
                    if let version = entry.version { SkinStoreVersionBadge(version: version) }
                }
                Text("\(entry.author) · \(entry.displaySize)\(downloads.map { " · 내려받기 \($0.total.formatted())회" } ?? "")")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if store.source == .community {
                    Label("다른 사용자가 올린 스킨", systemImage: "person.2")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Text(entry.description)
                    .font(.system(size: 12))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if !entry.tags.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(entry.tags.prefix(4), id: \.self) { tag in
                            Text(tag)
                                .font(.system(size: 10))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.primary.opacity(0.08)))
                        }
                    }
                }
                Spacer(minLength: 2)
                HStack(spacing: 8) {
                    SkinStoreActions(model: model, store: store, entry: entry) { store.updateTarget = $0 }
                    Button("자세히", action: onDetail)
                        .buttonStyle(.link)
                        .help("상태별 모습과 자세한 정보를 봐요")
                    SkinHeartButton(id: entry.id)
                    SkinShareButton(link: .skin(entry.id), compact: true)
                    if store.source == .community {
                        Spacer(minLength: 0)
                        reportButton
                    }
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(minHeight: 120)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.035)))
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture(perform: onDetail)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AccessibilityText.skinCardLabel(name: entry.name, author: entry.author, installed: installed))
    }

    private var installed: Bool {
        SkinStoreKit.status(of: entry, installed: model.skins, source: store.source).kind != .notInstalled
    }

    @ViewBuilder
    private var reportButton: some View {
        if store.reporting.contains(entry.id) {
            ProgressView().controlSize(.small)
        } else if store.reported.contains(entry.id) {
            Text("신고함").font(.system(size: 11)).foregroundStyle(.secondary)
        } else {
            Button("신고") { store.reportTarget = entry }
                .buttonStyle(.link)
                .help("부적절한 스킨이면 운영자에게 알려요")
        }
    }
}

/// 기본 목록 위의 "사랑받는 스킨" 줄. 좋아요가 많은 스킨 몇 개를 작게 보여 주고 누르면 자세히를 연다.
private struct SkinLovedRow: View {
    let items: [SkinStoreListing]
    let likes: SkinLikeState
    let storeModel: (SkinStoreSource) -> SkinStoreModel
    var title = "사랑받는 스킨"
    var systemImage = "heart.fill"
    var tint: Color = .pink
    let onDetail: (SkinStoreListing) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(items) { item in
                        SkinLovedChip(store: storeModel(item.source), entry: item.entry, count: likes.count(item.entry.id)) { onDetail(item) }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

private struct SkinLovedChip: View {
    @ObservedObject var store: SkinStoreModel
    let entry: SkinStoreEntry
    let count: Int
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06))
                    if let image = store.previews[entry.previewSha256] {
                        Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit).padding(3)
                    } else {
                        Image(systemName: "photo").foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Label("\(count.formatted())", systemImage: "heart.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(6)
            .frame(maxWidth: 200, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
        }
        .buttonStyle(.plain)
        .onAppear { store.loadPreviewIfNeeded(entry) }
        .accessibilityLabel("\(entry.name), 좋아요 \(count)개")
    }
}

/// 받기, 업데이트, 적용 버튼. 카드와 상세 시트가 함께 쓴다. 업데이트는 `onUpdate`로 확인을 거친 뒤 받는다.
struct SkinStoreActions: View {
    @ObservedObject var model: SkinShopModel
    @ObservedObject var store: SkinStoreModel
    let entry: SkinStoreEntry
    let onUpdate: (SkinStoreEntry) -> Void

    var body: some View {
        let status = SkinStoreKit.status(of: entry, installed: model.skins, source: store.source)
        if store.installing.contains(entry.id) {
            ProgressView().controlSize(.small)
            Text("받는 중…").font(.system(size: 11.5)).foregroundStyle(.secondary)
        } else if status.needsNewerApp {
            Text("앱 \(entry.minAppVersion) 이상이 필요해요").font(.system(size: 11.5)).foregroundStyle(.secondary)
        } else {
            switch status.kind {
            case .notInstalled:
                Button("받고 적용") { store.install(entry, thenApply: true) }
                    .buttonStyle(.borderedProminent)
                    .help("스킨을 받아서 바로 펫에 적용해요")
                Button("받기만") { store.install(entry) }
                    .help("스킨만 받아 두고, 적용은 나중에 해요")
            case .installed, .updatable:
                if status.kind == .updatable {
                    Button("업데이트") { onUpdate(entry) }
                } else {
                    Label("받음", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color(red: 0.2, green: 0.68, blue: 0.45))
                }
                if let id = status.installedId {
                    if status.kind == .installed {
                        Button(model.applied == id ? "사용 중" : "적용") { model.apply(id) }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.applied == id)
                    } else {
                        Button(model.applied == id ? "사용 중" : "적용") { model.apply(id) }
                            .buttonStyle(.bordered)
                            .disabled(model.applied == id)
                    }
                }
            }
        }
    }
}

/// 목록을 받기 전 목록 자리에 보이는 회색 카드. 동작 줄이기가 켜져 있으면 깜박이지 않는다.
struct SkinStoreSkeleton: View {
    @ObservedObject private var motion = MotionSettings.shared
    @State private var dim = false

    /// 회색 카드를 깜박일지. 동작 줄이기가 켜져 있으면 false.
    static func pulses(reduced: Bool) -> Bool { !reduced }

    var body: some View {
        let pulse = Self.pulses(reduced: motion.reduced)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], alignment: .leading, spacing: 12) {
            ForEach(0..<6, id: \.self) { _ in
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 8).frame(width: 96, height: 96)
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 3).frame(width: 120, height: 12)
                        RoundedRectangle(cornerRadius: 3).frame(width: 80, height: 10)
                        RoundedRectangle(cornerRadius: 3).frame(width: 60, height: 10)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.gray.opacity(0.18))
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).stroke(Color.gray.opacity(0.15)))
            }
        }
        .padding(16)
        .opacity(pulse && dim ? 0.55 : 1)
        .onAppear {
            guard pulse else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("목록을 불러오는 중")
    }
}
