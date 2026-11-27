import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// 안내 한 줄 옆에 붙는 버튼.
enum SkinBannerAction: Hashable {
    case revealFile(URL)
    case shareFile(URL)
    case selectSlot(SkinSlot)
}

/// 창 안에 잠깐 보이는 안내 한 줄.
struct SkinBanner: Equatable {
    var text: String
    var isError: Bool
    var actions: [SkinBannerAction] = []
}

/// 시트 한 장에서 나눈 조각과 조각별 칸 선택. `choice`는 `SkinSlot.allCases`의 번호이고 -1은 사용 안 함.
struct SheetDraft: Identifiable {
    let id = UUID()
    var name: String
    var pieces: [PreparedImage]
    var choice: [Int]
}

/// 스킨 관리 창의 상태와 동작. 파일 변경은 즉시 스킨 폴더에 저장한다.
@MainActor
final class SkinManagerModel: ObservableObject {
    @Published var skins: [SkinInfo] = []
    @Published var selection = "" {
        didSet { if selection != oldValue { loadDraft() } }
    }
    @Published var activeState: SkinSlot = .idle
    @Published var banner: SkinBanner?
    @Published var busy: Set<SkinSlot> = []
    @Published var working = false
    @Published var sheetDraft: SheetDraft?
    @Published var urlText: [SkinSlot: String] = [:]
    @Published var renaming = false
    @Published var renameText = ""
    /// 이름 입력이 끝난 뒤 보여 줄 안내.
    private var pendingTip: SkinBanner?
    /// true면 이름 입력창이 방금 만든 스킨의 첫 이름을 묻는 중이다.
    @Published var renamingNew = false
    @Published var confirmingDelete = false
    @Published private(set) var revision = 0
    /// 편집 중인 skin.json. 움직임과 조정은 여기서 바꾸고 잠시 뒤 저장한다.
    @Published private(set) var draft = SkinManifest()
    /// true면 조정 패널이 스킨 전체 기본값을 바꾼다.
    @Published var editAll = false
    /// "더 많은 상태" 영역을 펼쳤는지.
    @Published var showMore = false
    /// 격자 자르기 행과 열.
    @Published var gridRows = 1
    @Published var gridCols = 4
    @Published private(set) var canUndo = false
    /// 내 스킨 목록 검색창에 적은 말.
    @Published var mineQuery = ""
    /// 열려 있는 "상점에 올리기" 입력창.
    @Published var uploadForm: CommunityUploadModel?
    /// 내 스킨 폴더 이름별 커뮤니티 스킨 id. 상점에 올린 스킨만 들어 있다.
    @Published private(set) var uploads: [String: String] = CommunityUploads.all
    @Published var confirmingUnpublish = false
    @Published private(set) var unpublishing = false

    let store: SessionStore?
    /// 스킨 상점 창과 함께 쓰는 상점 상태.
    let shop: SkinShopModel
    var storeModel: SkinStoreModel { shop.official }
    var communityModel: SkinStoreModel { shop.community }
    /// 오류를 펫 말풍선으로도 알릴 때 부른다.
    var notify: ((String) -> Void)?
    private var animations: [String: PetAnimation] = [:]
    private var blurCache: [String: Int?] = [:]
    private var stills: [String: CGImage] = [:]
    private var bannerWork: DispatchWorkItem?
    private var looks: [String: PetAnimation] = [:]
    private var lookShown: [String: PetAnimation] = [:]
    private var lookRunning: [String: String] = [:]
    private var lookWanted: [String: LookJob] = [:]
    private var lookEpoch = 0
    private let lookQueue = DispatchQueue(label: "io.github.week-ends.sessionpet.skin-looks", qos: .userInitiated)
    private var thumbs: [String: (epoch: Int, animation: PetAnimation)] = [:]
    private var thumbQueued: Set<String> = []
    private var thumbEpoch = 0
    private var thumbFlush: DispatchWorkItem?
    private let thumbQueue = DispatchQueue(label: "io.github.week-ends.sessionpet.skin-thumbnails", qos: .userInitiated)
    private var undoStack: [SkinManifest] = []
    private var lastUndoPush = Date.distantPast
    private var saveWork: DispatchWorkItem?
    private var reprocessWork: DispatchWorkItem?
    private var motionObserver: AnyCancellable?
    private var skinObserver: AnyCancellable?
    /// 즐겨찾기한 스킨 id. 먼저 한 것이 앞이고 기본 스킨은 빈 문자열이다.
    @Published private(set) var favorites: [String] = SkinFavorites.load()

    init(store: SessionStore?, shop: SkinShopModel? = nil) {
        self.store = store
        self.shop = shop ?? SkinShopModel(store: store)
        reload()
        motionObserver = MotionSettings.shared.$reduced
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.animations.removeAll()
                self?.resetLooks(keepShown: true)
                self?.thumbEpoch += 1
                self?.revision += 1
            }
        selection = store?.skin ?? ""
        skinObserver = store?.$skin
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        self.shop.onSkinsChanged = { [weak self] in self?.reload() }
    }

    /// 검색어에 맞는 내 스킨. 이름과 폴더 이름에서 찾는다.
    var visibleSkins: [SkinInfo] {
        skins.filter { SkinSearch.matches(mineQuery, names: [$0.name, $0.id]) }
    }

    /// 기본 스킨 행을 보일지. 검색어가 없거나 "기본 스킨"이 검색어에 맞을 때만 보인다.
    var showsBaseCharacter: Bool {
        SkinSearch.matches(mineQuery, names: ["기본 스킨"])
    }

    /// 내 스킨 목록에 보이는 행 id. 적용 중인 행이 맨 위이고 기본 스킨은 빈 문자열이다.
    var listRowIds: [String] {
        SkinListOrder.rowIds(skins: skins.map { (id: $0.id, name: $0.name) }, query: mineQuery, applied: applied, favorites: favorites)
    }

    func isFavorite(_ id: String) -> Bool { favorites.contains(id) }

    /// 즐겨찾기를 켜고 끈다. 켜면 목록 맨 뒤에 붙고 펫 우클릭 메뉴에도 보인다.
    func toggleFavorite(_ id: String) {
        SkinFavorites.toggle(id)
        favorites = SkinFavorites.load()
    }

    var applied: String { store?.skin ?? "" }
    var selected: SkinInfo? { skins.first { $0.id == selection } }

    /// 앱에 들어 있는 견본. 읽기 전용이며 사용자 스킨 목록과 따로 둔다.
    let bundledSamples: [SkinInfo] = SkinStore.bundledSamples()

    /// "견본으로 시작"에서 복제할 수 있는 스킨. 앱 견본이 맨 앞이고, 상점에서 받은 이미지가 들어 있는 스킨이 뒤따른다.
    /// 앱 견본과 폴더 이름이 같은 사용자 스킨은 견본 쪽에만 보인다.
    var sampleSkins: [SkinInfo] {
        let bundledNames = Set(bundledSamples.map { $0.id.replacingOccurrences(of: SkinStore.bundledSamplePrefix, with: "") })
        return bundledSamples + skins.filter { $0.manifest.storeId != nil && !$0.isEmpty && !bundledNames.contains($0.id) }
    }

    func reload() {
        skins = SkinStore.list(includeEmpty: true)
        shop.setSkins(skins)
        if !selection.isEmpty && selected == nil { selection = "" }
        if saveWork == nil, let m = selected?.manifest, m != draft {
            draft = m
        }
        animations.removeAll()
        resetLooks(keepShown: true)
        stills.removeAll()
        blurCache.removeAll()
        PetFrames.resetSkins()
        thumbEpoch += 1
        revision += 1
    }

    /// 목록 행과 견본 칸의 미리보기. 처음 부르면 nil을 돌려주고 백그라운드에서 그린 뒤 화면을 다시 그린다.
    /// 스킨을 다시 읽은 뒤에는 새 그림이 나올 때까지 전에 그린 그림을 돌려준다. 기본 스킨은 바로 돌려준다.
    func thumbnail(_ id: String) -> PetAnimation? {
        let cached = thumbs[id]
        if cached?.epoch != thumbEpoch, !thumbQueued.contains(id) {
            let info = id.isEmpty ? nil : (bundledSamples.first { $0.id == id } ?? skins.first { $0.id == id })
            guard let info else {
                let base = PetFrames.animation(for: .idle, side: 80, scale: 2, skin: nil, reduced: reduced)
                thumbs[id] = (thumbEpoch, base)
                return base
            }
            thumbQueued.insert(id)
            let epoch = thumbEpoch
            let reduced = reduced
            thumbQueue.async { [weak self] in
                let a = SkinAnimator.animation(info: info, slot: .idle, side: 80, scale: 2, reduced: reduced)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.finishThumbnail(id, a, epoch: epoch) }
                }
            }
        }
        return cached?.animation
    }

    private func finishThumbnail(_ id: String, _ a: PetAnimation?, epoch: Int) {
        thumbQueued.remove(id)
        if epoch == thumbEpoch {
            thumbs[id] = (epoch, a ?? PetFrames.animation(for: .idle, side: 80, scale: 2, skin: nil, reduced: reduced))
        }
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard thumbFlush == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.thumbFlush = nil
            self?.objectWillChange.send()
        }
        thumbFlush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    /// 백그라운드에서 그리는 중인 미리보기가 없으면 true.
    var thumbnailsIdle: Bool { thumbQueued.isEmpty && lookRunning.isEmpty && thumbFlush == nil }

    func changed() {
        reload()
        store?.reloadSkin()
    }

    private var reduced: Bool { MotionSettings.shared.reduced }

    /// 미리보기 애니메이션. 스킨이 비었거나 읽지 못하면 기본 스킨.
    func animation(_ id: String, _ slot: SkinSlot) -> PetAnimation {
        let key = "\(id)|\(slot.key)"
        if let a = animations[key] { return a }
        if let sample = bundledSamples.first(where: { $0.id == id }) {
            let a = SkinAnimator.animation(info: sample, slot: slot, side: 80, scale: 2, reduced: reduced)
                ?? PetFrames.animation(for: slot, side: 80, scale: 2, skin: nil, reduced: reduced)
            animations[key] = a
            return a
        }
        let a = PetFrames.animation(for: slot, side: 80, scale: 2, skin: id.isEmpty ? nil : id, reduced: reduced)
        animations[key] = a
        return a
    }

    /// 편집 중인 값으로 그린 선택한 스킨의 미리보기. 비어 있는 반응 칸이면 nil. 기본 스킨이면 내장 그림.
    /// 처음 보는 값이면 백그라운드에서 그리고, 다 그릴 때까지 같은 칸에 마지막으로 그린 그림을 돌려준다. 그린 적이 없으면 nil.
    /// 한 칸에는 한 번에 하나만 그리고, 그리는 동안 값이 바뀌면 마지막 값만 이어서 그린다.
    func look(_ slot: SkinSlot, side: CGFloat = 80) -> PetAnimation? {
        guard let info = selected else {
            return slot.isReaction ? nil : animation("", slot)
        }
        let key = "\(slot.key)|\(side)|\(draft.hashValue)|\(EdgeSmoothing.radius)"
        if let a = looks[key] { return a }
        let edited = SkinInfo(id: info.id, name: info.name, manifest: draft, folder: info.folder)
        guard edited.styleSlot(for: slot) != nil else { return nil }
        let job = LookJob(key: key, lane: "\(slot.key)|\(side)", info: edited, slot: slot, side: side)
        if let running = lookRunning[job.lane] {
            if running != key { lookWanted[job.lane] = job }
        } else {
            startLook(job)
        }
        return lookShown[job.lane]
    }

    /// 선택한 스킨의 그 칸이 비어 있어 미리보기를 그리지 않으면 true.
    func lookIsEmpty(_ slot: SkinSlot) -> Bool {
        guard let info = selected else { return slot.isReaction }
        return SkinInfo(id: info.id, name: info.name, manifest: draft, folder: info.folder).styleSlot(for: slot) == nil
    }

    /// 칸 미리보기 한 장을 그리는 일. `lane`은 칸과 크기, `key`는 거기에 편집 값까지 더한 것이다.
    private struct LookJob {
        let key: String
        let lane: String
        let info: SkinInfo
        let slot: SkinSlot
        let side: CGFloat
    }

    private func startLook(_ job: LookJob) {
        lookRunning[job.lane] = job.key
        let epoch = lookEpoch
        let reduced = reduced
        lookQueue.async { [weak self] in
            let a = SkinAnimator.animation(info: job.info, slot: job.slot, side: job.side, scale: 2, reduced: reduced)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finishLook(job, a, epoch: epoch) }
            }
        }
    }

    private func finishLook(_ job: LookJob, _ a: PetAnimation?, epoch: Int) {
        guard epoch == lookEpoch else { return }
        lookRunning[job.lane] = nil
        let shown = a ?? PetFrames.animation(for: job.slot, side: job.side, scale: 2, skin: nil, reduced: reduced)
        if looks.count > 64 { looks.removeAll() }
        looks[job.key] = shown
        lookShown[job.lane] = shown
        if let next = lookWanted.removeValue(forKey: job.lane), looks[next.key] == nil {
            startLook(next)
        }
        scheduleFlush()
    }

    /// 칸 미리보기를 버린다. 그리던 결과도 버린다. `keepShown`이면 새 그림이 나올 때까지 마지막 그림을 계속 보인다.
    private func resetLooks(keepShown: Bool) {
        looks.removeAll()
        lookRunning.removeAll()
        lookWanted.removeAll()
        if !keepShown { lookShown.removeAll() }
        lookEpoch += 1
    }

    private func loadDraft() {
        draft = selected?.manifest ?? SkinManifest()
        undoStack.removeAll()
        canUndo = false
        saveWork?.cancel()
        saveWork = nil
        resetLooks(keepShown: false)
    }

    /// 지금 조정 패널이 바꾸는 값. 이 칸 값 또는 스킨 전체 기본값.
    var editingStyle: SlotStyle {
        editAll ? (draft.style ?? SlotStyle()) : (draft.slots?[activeState.key] ?? SlotStyle())
    }

    /// 기본값까지 채운 지금 칸의 값. 조정 패널에 보이는 숫자다.
    var effectiveStyle: ResolvedStyle {
        ResolvedStyle(slot: activeState, manifest: draft, animated: !editAll && isAnimated(activeState))
    }

    /// 그 칸 원본이 GIF·APNG이거나 프레임 애니메이션 재생이면 true.
    func isAnimated(_ slot: SkinSlot) -> Bool {
        guard let info = selected else { return false }
        let files = info.files(for: slot)
        if files.contains(where: { GifDecoder.frameCount($0) > 1 }) { return true }
        let playback = draft.slots?[slot.key]?.playback ?? draft.style?.playback
        return files.count > 1 && playback == .frames
    }

    /// 그 칸에 원본이 보존된 이미지가 있으면 true.
    func hasOriginals(_ slot: SkinSlot) -> Bool {
        guard let info = selected else { return false }
        return info.files(for: slot).contains { info.originalURL(for: $0.lastPathComponent) != nil }
    }

    /// 조정 값을 바꾼다. 미리보기는 즉시, 저장은 0.3초 뒤에 한다.
    func edit(_ change: (inout SlotStyle) -> Void) {
        guard !selection.isEmpty else { return }
        pushUndo()
        var st = editingStyle
        change(&st)
        if editAll {
            draft.style = st.isEmpty ? nil : st
        } else {
            var slots = draft.slots ?? [:]
            slots[activeState.key] = st.isEmpty ? nil : st
            draft.slots = slots.isEmpty ? nil : slots
        }
        scheduleSave()
    }

    /// 배지 위치, 강조색, 간격 같은 스킨 단위 값을 바꾼다.
    func editSkin(_ change: (inout SkinManifest) -> Void) {
        guard !selection.isEmpty else { return }
        pushUndo()
        change(&draft)
        scheduleSave()
    }

    /// 소품을 고른다. nil이면 소품을 뺀다. 처음 고를 때 위치와 크기는 머리 위, 보통으로 함께 저장한다.
    func setProp(_ prop: SkinProp?) {
        guard !selection.isEmpty, draft.accessory?.prop != prop else { return }
        editSkin { m in
            guard let prop else {
                m.accessory = nil
                return
            }
            var a = m.accessory ?? AccessorySetting()
            a.prop = prop
            a.placement = a.placement ?? .headTop
            a.size = a.size ?? .normal
            m.accessory = a
        }
        if prop != nil { Telemetry.track("feature_used", feature: "skin.accessory") }
    }

    /// 고른 소품의 위치를 바꾼다. 소품이 없으면 아무 일도 하지 않는다.
    func setPlacement(_ placement: PropPlacement) {
        editAccessory { $0.placement = placement }
    }

    /// 고른 소품의 크기를 바꾼다. 소품이 없으면 아무 일도 하지 않는다.
    func setPropSize(_ size: PropSize) {
        editAccessory { $0.size = size }
    }

    private func editAccessory(_ change: (inout AccessorySetting) -> Void) {
        guard !selection.isEmpty, var a = draft.accessory, a.prop != nil else { return }
        let before = a
        change(&a)
        guard a != before else { return }
        editSkin { $0.accessory = a }
        Telemetry.track("feature_used", feature: "skin.accessory")
    }

    /// 지금 편집 범위의 값을 모두 지워 기본값으로 돌린다.
    func resetStyle() {
        guard !selection.isEmpty else { return }
        pushUndo(force: true)
        let hadBackground = !editAll && (editingStyle.background != nil || editingStyle.tolerance != nil)
        if editAll {
            draft.style = nil
        } else {
            draft.slots?[activeState.key] = nil
        }
        scheduleSave()
        if hadBackground { scheduleReprocess() }
        show(editAll ? "모든 칸 공통 값을 처음 값으로 돌렸어요" : "\(activeState.label) 칸을 기본값으로 돌렸어요", error: false)
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        let backgroundChanged = last.slots?[activeState.key]?.background != draft.slots?[activeState.key]?.background
            || last.slots?[activeState.key]?.tolerance != draft.slots?[activeState.key]?.tolerance
        draft = last
        canUndo = !undoStack.isEmpty
        lastUndoPush = .distantPast
        scheduleSave()
        if backgroundChanged { scheduleReprocess() }
    }

    /// 슬라이더를 끄는 동안 생기는 연속 변경은 하나로 묶는다.
    private func pushUndo(force: Bool = false) {
        let now = Date()
        if force || now.timeIntervalSince(lastUndoPush) > 0.6 {
            undoStack.append(draft)
            if undoStack.count > 50 { undoStack.removeFirst() }
            canUndo = true
        }
        lastUndoPush = now
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let id = selection
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.saveWork = nil
                do {
                    try SkinStore.updateLook(id, from: self.draft)
                    self.skins = SkinStore.list(includeEmpty: true)
                    self.animations.removeAll()
                    PetFrames.resetSkins()
                    self.store?.reloadSkin()
                } catch {
                    self.show(error.localizedDescription, error: true)
                }
            }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// 배경 제거 설정을 바꾸면 원본에서 다시 처리한다. 원본이 없는 이미지는 그대로 둔다.
    func editBackground(_ change: (inout SlotStyle) -> Void) {
        edit(change)
        scheduleReprocess()
    }

    private func scheduleReprocess() {
        reprocessWork?.cancel()
        let id = selection
        let slot = activeState
        let style = ResolvedStyle(slot: slot, manifest: draft, animated: false)
        let work = DispatchWorkItem { [weak self] in
            self?.working = true
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try SkinStore.reprocess(id, slot: slot, mode: style.background, tolerance: style.tolerance) }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.working = false
                        switch result {
                        case .success(let n):
                            self.stills.removeAll()
                            self.looks.removeAll()
                            self.changed()
                            if n == 0 { self.show("원본이 보존된 이미지가 없어 다시 처리하지 않았어요", error: false) }
                        case .failure(let e):
                            self.show(e.localizedDescription, error: true)
                        }
                    }
                }
            }
        }
        reprocessWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// 실제 펫이 지금 칸 모습으로 5초 보였다가 돌아온다. 세션 상태는 바꾸지 않는다.
    func previewOnPet() {
        guard let store else {
            SkinStore.broadcastPreview(activeState, seconds: 5)
            return
        }
        store.showPreview(activeState, seconds: 5, skin: selection)
        show("펫이 \(activeState.label) 모습을 5초 보여 줘요", error: false)
    }

    /// 시트 한 장을 행×열 격자로 잘라 지금 칸의 프레임 애니메이션으로 넣는다.
    func chooseGridSheet() {
        guard !selection.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "\(gridRows)행 \(gridCols)열로 자를 이미지"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let id = selection
        let slot = activeState
        let rows = gridRows
        let cols = gridCols
        let fps = effectiveStyle.fps
        working = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () throws -> Int in
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                guard size <= SkinStore.maxFileBytes else { throw SkinError.tooLarge(url.lastPathComponent, SkinStore.maxFileBytes) }
                guard let data = try? Data(contentsOf: url) else { throw SkinError.notImage(url.lastPathComponent) }
                return try SkinStore.addGrid(data: data, label: url.lastPathComponent, rows: rows, cols: cols, fps: fps, to: id, slot: slot)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.working = false
                    switch result {
                    case .success(let n):
                        self.saveWork?.cancel()
                        self.saveWork = nil
                        self.changed()
                        self.draft = self.selected?.manifest ?? self.draft
                        self.show("\(slot.label) 칸에 그림 \(n)장을 넣었어요", error: false)
                    case .failure(let e):
                        self.show(e.localizedDescription, error: true)
                    }
                }
            }
        }
    }

    /// 펫에 적용된 스킨의 원본이 늘어나 흐려지기 시작하는 크기(pt). 기본 스킨이나 읽을 이미지가 없으면 nil.
    func blurThreshold(for id: String) -> Int? {
        guard !id.isEmpty else { return nil }
        if let cached = blurCache[id] { return cached }
        let value = SkinStore.skin(id: id).flatMap { SkinStore.blurThresholdSide($0) }
        blurCache[id] = value
        return value
    }

    func still(_ url: URL) -> CGImage? {
        if let s = stills[url.path] { return s }
        let s = SkinImageKit.loadStill(url).flatMap { SkinImageKit.downsample($0, maxPixel: 96) }
        stills[url.path] = s
        return s
    }

    func show(_ text: String, error: Bool, actions: [SkinBannerAction] = [], seconds: Double? = nil) {
        banner = SkinBanner(text: text, isError: error, actions: actions)
        if error { notify?(text) }
        bannerWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.banner = nil }
        bannerWork = work
        let duration = seconds ?? (error ? 8 : (actions.isEmpty ? 4 : 10))
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func perform(_ action: SkinBannerAction) {
        switch action {
        case .revealFile(let url):
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .shareFile:
            break
        case .selectSlot(let slot):
            activeState = slot
            banner = nil
        }
    }

    func apply(_ id: String) {
        store?.skin = id.isEmpty ? nil : id
        store?.reloadSkin()
        objectWillChange.send()
        show(id.isEmpty ? "기본 스킨으로 돌아갔어요" : "펫에 적용했어요", error: false)
    }

    func createEmpty() {
        do {
            let info = try SkinStore.create(name: "새 스킨")
            changed()
            selection = info.id
            activeState = .idle
            show("빈 스킨을 만들었어요. 칸마다 이미지를 넣어 주세요", error: false)
            promptName(info.name)
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    func beginRename() {
        renameText = selected?.name ?? ""
        renamingNew = false
        renaming = true
    }

    /// 방금 만든 스킨의 이름을 묻는다. 비워 두거나 취소하면 `suggested`를 그대로 쓴다.
    private func promptName(_ suggested: String) {
        renameText = suggested
        renamingNew = true
        renaming = true
    }

    /// 이름 입력창이 닫힌 뒤 기다리던 안내를 5초 보여 준다.
    func finishNaming() {
        guard let tip = pendingTip else { return }
        pendingTip = nil
        show(tip.text, error: false, actions: tip.actions, seconds: 5)
    }

    func commitRename() {
        if renamingNew && renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        do {
            try SkinStore.rename(selection, to: renameText)
            changed()
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    /// 견본이나 상점에서 받은 스킨을 복제해 새 스킨으로 시작한다. 원래 스킨과 앱 견본은 그대로 둔다.
    func startFromSample(_ id: String) {
        do {
            let info: SkinInfo
            if let sample = bundledSamples.first(where: { $0.id == id }) {
                info = try SkinStore.duplicateSample(sample)
            } else {
                info = try SkinStore.duplicate(id)
            }
            changed()
            selection = info.id
            activeState = .idle
            show("'\(info.name)'을(를) 만들었어요. 칸마다 이미지를 바꿔 나만의 스킨으로 고쳐 보세요", error: false)
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    /// 선택한 스킨의 "상점에 올리기" 입력창을 연다.
    func openUpload() {
        guard let info = selected, uploads[info.id] == nil else { return }
        let form = CommunityUploadModel(skin: info)
        form.follow(storeModel)
        storeModel.loadIfNeeded()
        form.onClose = { [weak self] in self?.uploadForm = nil }
        form.onPublished = { [weak self] published in
            guard let self else { return }
            self.uploads = CommunityUploads.all
            self.communityModel.refresh()
            self.show(published.tokenSaved
                      ? "'\(info.name)'을(를) 사용자 스킨 구역에 올렸어요"
                      : "'\(info.name)'을(를) 올렸지만 삭제 토큰을 키체인에 저장하지 못해 이 앱에서는 내릴 수 없어요",
                      error: !published.tokenSaved, seconds: 8)
        }
        uploadForm = form
    }

    /// 선택한 스킨을 사용자 스킨 구역에서 내린다. 확인 창을 거친 뒤 부른다.
    func unpublish() {
        guard let info = selected, let id = uploads[info.id], !unpublishing else { return }
        unpublishing = true
        CommunityPublisher.unpublish(id: id) { [weak self] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.unpublishing = false
                    self.uploads = CommunityUploads.all
                    switch result {
                    case .success:
                        self.communityModel.refresh()
                        self.show("'\(info.name)'을(를) 사용자 스킨 구역에서 내렸어요", error: false)
                    case .failure(let error):
                        self.show("상점에서 내리지 못했어요. \(error.text)", error: true)
                    }
                }
            }
        }
    }

    /// 스킨 상점 창을 연다.
    func openStore() {
        PetController.openSkinStore()
    }

    func duplicate() {
        do {
            let info = try SkinStore.duplicate(selection)
            changed()
            selection = info.id
            show("'\(info.name)'을(를) 만들었어요", error: false)
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    func delete() {
        let id = selection
        do {
            try SkinStore.delete(id, toTrash: true)
            if store?.skin == id { store?.skin = nil }
            favorites = SkinFavorites.load()
            selection = ""
            changed()
            show("스킨을 휴지통으로 옮겼어요", error: false)
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    func export() {
        guard let info = selected else { return }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.title = "스킨 내보내기"
        panel.nameFieldStringValue = "\(info.name).\(SkinStore.fileExtension)"
        if let t = UTType(filenameExtension: SkinStore.fileExtension) { panel.allowedContentTypes = [t] }
        let compat = NSButton(checkboxWithTitle: "1.7.3 이하 앱에서도 열기(원본 사진 빠짐)", target: nil, action: nil)
        compat.state = .off
        compat.toolTip = "1.7.3 이하 버전 앱을 쓰는 사람에게 보낼 때만 켜세요. 처음 넣은 원본 사진이 파일에서 빠집니다"
        compat.sizeToFit()
        let note = NSTextField(wrappingLabelWithString: "옛 버전 앱을 쓰는 사람에게 보낼 때만 켜세요. 켜면 받는 사람이 배경 제거를 다시 조정할 수 없어요. 잘 모르겠으면 그대로 두세요.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        let width = max(compat.frame.width, 360)
        note.preferredMaxLayoutWidth = width
        let noteHeight = ceil(note.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height ?? 32)
        note.frame = NSRect(x: 0, y: 0, width: width, height: noteHeight)
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: width + 40, height: compat.frame.height + note.frame.height + 28))
        note.setFrameOrigin(NSPoint(x: 20, y: 8))
        compat.setFrameOrigin(NSPoint(x: 20, y: note.frame.maxY + 6))
        accessory.addSubview(note)
        accessory.addSubview(compat)
        panel.accessoryView = accessory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SkinStore.export(info.id, to: url, compat: compat.state == .on)
            var saved = url
            if saved.pathExtension != SkinStore.fileExtension { saved.appendPathExtension(SkinStore.fileExtension) }
            show("\(saved.lastPathComponent)로 저장했어요", error: false, actions: [.revealFile(saved), .shareFile(saved)], seconds: 12)
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    func importPanel() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "스킨 가져오기 (.\(SkinStore.fileExtension) 파일 또는 스킨 폴더)"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importSkin(url)
    }

    func importSkin(_ url: URL) {
        do {
            let info = try SkinStore.importSkin(from: url)
            changed()
            selection = info.id
            let warnings = CellScale.warnings(info: info)
            if let first = warnings.first, let text = CellScale.warningText(warnings) {
                show("'\(info.name)'을(를) 가져왔어요. \(text)", error: false, actions: [.selectSlot(first.slot)], seconds: 12)
            } else {
                show("'\(info.name)'을(를) 가져왔어요", error: false)
            }
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    func choose(for state: SkinSlot) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "\(state.label) 칸에 넣을 이미지"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        handle(urls: panel.urls, data: [], state: state)
    }

    func addURL(_ state: SkinSlot) {
        let text = urlText[state] ?? ""
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        busy.insert(state)
        let id = selection
        SkinDownloader.fetchImage(text) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.busy.remove(state)
                switch result {
                case .success(let images):
                    self.urlText[state] = ""
                    self.save(images, id: id, state: state)
                case .failure(let e):
                    self.show(e.localizedDescription, error: true)
                }
            }
        }
    }

    /// 클립보드의 파일, 이미지, https 주소를 붙여넣는다. `state`가 nil이면 새 스킨을 만든다.
    func paste(into state: SkinSlot?) {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            handle(urls: urls, data: [], state: target(state))
            return
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff, NSPasteboard.PasteboardType("public.jpeg"), NSPasteboard.PasteboardType("public.heic")] {
            if let d = pb.data(forType: type) {
                handle(urls: [], data: [("붙여넣은 이미지", d)], state: target(state))
                return
            }
        }
        if let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), s.lowercased().hasPrefix("http") {
            let st = target(state) ?? .idle
            if selection.isEmpty {
                show("주소로 넣으려면 먼저 스킨을 고르거나 새 스킨을 만들어 주세요", error: false)
                return
            }
            urlText[st] = s
            addURL(st)
            return
        }
        show("클립보드에 붙여넣을 이미지가 없어요", error: false)
    }

    private func target(_ state: SkinSlot?) -> SkinSlot? {
        selection.isEmpty ? nil : (state ?? activeState)
    }

    /// 끌어다 놓은 항목을 읽는다. 파일, 이미지 데이터, https 주소 순으로 본다.
    func drop(_ providers: [NSItemProvider], state: SkinSlot?) -> Bool {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        var datas: [(String, Data)] = []
        var links: [String] = []
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { lock.lock(); urls.append(url); lock.unlock() }
                    group.leave()
                }
            } else if let type = p.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) {
                group.enter()
                p.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                    if let data { lock.lock(); datas.append(("끌어온 이미지", data)); lock.unlock() }
                    group.leave()
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { lock.lock(); links.append(url.absoluteString); lock.unlock() }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !urls.isEmpty || !datas.isEmpty {
                    self.handle(urls: urls, data: datas, state: state)
                } else if let link = links.first, let st = state, !self.selection.isEmpty {
                    self.urlText[st] = link
                    self.addURL(st)
                } else if !links.isEmpty {
                    self.show("웹 이미지는 칸 아래 주소 입력란에 넣어 주세요", error: false)
                }
            }
        }
        return !providers.isEmpty
    }

    /// 파일과 데이터를 정규화해 넣는다. `state`가 있으면 선택한 스킨의 그 칸에, 없으면 새 스킨으로 만든다.
    func handle(urls: [URL], data: [(String, Data)], state: SkinSlot?) {
        let skinFiles = urls.filter { $0.pathExtension == SkinStore.fileExtension || $0.hasDirectoryPath }
        if let f = skinFiles.first {
            importSkin(f)
            return
        }
        let images = urls.filter { !$0.hasDirectoryPath }
        guard !images.isEmpty || !data.isEmpty else { return }
        let id = selection
        let name = images.first?.deletingPathExtension().lastPathComponent ?? "새 스킨"
        let single = state == nil && images.count + data.count == 1
        working = true
        DispatchQueue.global(qos: .userInitiated).async {
            var prepared: [PreparedImage] = []
            var errors: [String] = []
            var pieces: [PreparedImage] = []
            for u in images {
                do {
                    if single {
                        let size = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                        guard size <= SkinStore.maxFileBytes else { throw SkinError.tooLarge(u.lastPathComponent, SkinStore.maxFileBytes) }
                        guard let d = try? Data(contentsOf: u) else { throw SkinError.notImage(u.lastPathComponent) }
                        pieces = try SkinImageKit.prepareSheet(data: d, label: u.lastPathComponent, source: nil)
                    } else {
                        prepared.append(try SkinImageKit.prepareFile(u))
                    }
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
            for (label, d) in data {
                do {
                    if single {
                        pieces = try SkinImageKit.prepareSheet(data: d, label: label, source: nil)
                    } else {
                        prepared.append(try SkinImageKit.prepare(data: d, label: label, source: nil))
                    }
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
            let readyPieces = pieces
            let readyImages = prepared
            let readyErrors = errors
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.working = false
                    if let e = readyErrors.first { self.show(e, error: true) }
                    if let state {
                        if !readyImages.isEmpty { self.save(readyImages, id: id, state: state) }
                    } else if readyPieces.count >= 2 {
                        self.sheetDraft = SheetDraft(name: name, pieces: readyPieces,
                                                     choice: readyPieces.indices.map { min($0, 2) })
                    } else if readyPieces.count == 1 {
                        self.createSkin(name: name, plan: [.idle: readyPieces, .working: readyPieces, .waiting: readyPieces], sameImageTip: true)
                    } else if !readyImages.isEmpty {
                        self.createSkin(name: name, plan: SkinImageKit.assignInOrder(readyImages))
                    }
                }
            }
        }
    }

    private func save(_ images: [PreparedImage], id: String, state: SkinSlot) {
        do {
            try SkinStore.add(images, to: id, state: state)
            changed()
            show("\(state.label) 칸에 \(images.count)장을 넣었어요", error: false)
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    func removeFile(_ url: URL, state: SkinSlot) {
        do {
            try SkinStore.remove(file: url.lastPathComponent, from: selection, state: state)
            changed()
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    func commitSheet(_ draft: SheetDraft) {
        var plan: [SkinSlot: [PreparedImage]] = [:]
        for (i, piece) in draft.pieces.enumerated() where SkinSlot.allCases.indices.contains(draft.choice[i]) {
            plan[SkinSlot.allCases[draft.choice[i]], default: []].append(piece)
        }
        sheetDraft = nil
        guard !plan.isEmpty else {
            show("상태를 고른 조각이 없어 만들지 않았어요", error: false)
            return
        }
        createSkin(name: draft.name, plan: plan, askName: false)
    }

    private func createSkin(name: String, plan: [SkinSlot: [PreparedImage]], askName: Bool = true, sameImageTip: Bool = false) {
        do {
            let info = try SkinStore.create(name: name)
            for st in SkinSlot.allCases {
                if let imgs = plan[st], !imgs.isEmpty { try SkinStore.add(imgs, to: info.id, state: st) }
            }
            changed()
            selection = info.id
            show("'\(info.name)' 스킨을 만들었어요. 적용을 누르면 펫이 바뀌어요", error: false)
            if sameImageTip {
                pendingTip = SkinBanner(text: "세 칸에 같은 사진이 들어갔어요. 작업·대기 칸은 다른 사진으로 바꿔 보세요",
                                        isError: false, actions: [.selectSlot(.waiting)])
            }
            if askName { promptName(info.name) } else { finishNaming() }
        } catch {
            show(error.localizedDescription, error: true)
        }
    }
}

/// 스킨 관리 창. 하나만 열고, 닫으면 숨긴다.
@MainActor
final class SkinManagerWindow: NSObject, NSWindowDelegate {
    let model: SkinManagerModel
    private var window: NSWindow?
    private var keyMonitor: Any?

    init(store: SessionStore?, shop: SkinShopModel? = nil) {
        model = SkinManagerModel(store: store, shop: shop)
        super.init()
    }

    static func makeWindow(model: SkinManagerModel) -> NSWindow {
        let host = NSHostingView(rootView: SkinManagerView(model: model))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 780),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "스킨 관리"
        w.titlebarAppearsTransparent = true
        w.contentView = host
        w.contentMinSize = NSSize(width: 900, height: 620)
        w.isReleasedWhenClosed = false
        return w
    }

    func show() {
        model.reload()
        if window == nil {
            let w = Self.makeWindow(model: model)
            w.delegate = self
            w.center()
            window = w
        }
        installKeys()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// 메뉴 막대가 없는 앱이라 편집 단축키를 직접 처리한다. 입력란 밖에서 ⌘V를 누르면 선택한 칸에 이미지를 붙여넣는다.
    private func installKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let w = self.window, event.window === w,
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
                let editor = w.firstResponder as? NSTextView
                switch key {
                case "v":
                    if let editor { editor.paste(nil) } else { self.model.paste(into: nil) }
                case "c": editor?.copy(nil)
                case "x": editor?.cut(nil)
                case "a": editor?.selectAll(nil)
                case "z":
                    if let editor { editor.undoManager?.undo() } else { self.model.undo() }
                case "w": w.performClose(nil)
                default: return event
                }
                return nil
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
    }
}

private let skinStateColors: [SkinSlot: Color] = [
    .idle: Color(red: 0.46, green: 0.51, blue: 0.94),
    .working: Color(red: 0.2, green: 0.74, blue: 0.58),
    .waiting: Color(red: 0.98, green: 0.52, blue: 0.22),
    .permission: Color(red: 0.93, green: 0.36, blue: 0.3),
    .answer: Color(red: 0.95, green: 0.66, blue: 0.16),
    .subagent: Color(red: 0.16, green: 0.62, blue: 0.82),
    .done: Color(red: 0.36, green: 0.72, blue: 0.3),
    .usage: Color(red: 0.78, green: 0.3, blue: 0.72)
]

/// 미리 그린 프레임을 시간에 맞춰 바꿔 보여 준다. 오프스크린 렌더에서는 한 장만 그린다.
struct SkinAnimationView: View {
    let animation: PetAnimation
    let side: CGFloat
    @Environment(\.snapshotMode) private var snapshot

    var body: some View {
        if animation.frames.isEmpty {
            Color.clear.frame(width: side, height: side)
        } else if snapshot || animation.frames.count == 1 {
            frame(animation.frames[min(animation.frames.count - 1, Int(Double(animation.frames.count) * 0.18))])
        } else {
            TimelineView(.periodic(from: .now, by: max(1.0 / 30, animation.duration / Double(animation.frames.count)))) { ctx in
                frame(animation.frames[animation.frameIndex(at: ctx.date.timeIntervalSinceReferenceDate)])
            }
        }
    }

    private func frame(_ img: CGImage) -> some View {
        Image(decorative: img, scale: 2)
            .resizable()
            .interpolation(.high)
            .frame(width: side, height: side)
    }
}

struct SkinManagerView: View {
    @ObservedObject var model: SkinManagerModel
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            Text("내 스킨")
                .font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 38)
            Divider()
            HStack(spacing: 0) {
                SkinSidebar(model: model)
                    .frame(width: 236)
                Divider()
                SkinEditor(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 900, minHeight: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .onDrop(of: [.fileURL, .image, .url], isTargeted: $dropping) { model.drop($0, state: nil) }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color.accentColor.opacity(0.08)))
                    .overlay(Label("놓으면 새 스킨을 만듭니다", systemImage: "sparkles").font(.title3.weight(.semibold)))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if model.working {
                ProgressView("이미지를 정리하는 중…")
                    .padding(20)
                    .background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial))
            }
        }
        .sheet(item: $model.sheetDraft) { draft in
            SheetAssignView(model: model, draft: draft)
        }
        .sheet(item: $model.uploadForm) { form in
            CommunityUploadView(model: form)
        }
        .alert("'\(model.selected?.name ?? "")' 스킨을 상점에서 내릴까요?", isPresented: $model.confirmingUnpublish) {
            Button("내리기", role: .destructive) { model.unpublish() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("사용자 스킨 목록에서 사라집니다. 이미 받아 간 사람의 스킨은 그대로 남습니다. 내 스킨은 지워지지 않습니다.")
        }
        .alert(model.renamingNew ? "새 스킨 이름" : "이름 바꾸기", isPresented: $model.renaming) {
            TextField("스킨 이름", text: $model.renameText)
            Button(model.renamingNew ? "정하기" : "바꾸기") { model.commitRename(); model.finishNaming() }
            Button("취소", role: .cancel) { model.finishNaming() }
        } message: {
            if model.renamingNew {
                Text("비워 두거나 취소하면 지금 이름을 그대로 써요. 나중에 '이름 바꾸기'로 바꿀 수 있어요.")
            }
        }
        .alert("'\(model.selected?.name ?? "")' 스킨을 삭제할까요?", isPresented: $model.confirmingDelete) {
            Button("삭제", role: .destructive) { model.delete() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("스킨 폴더를 휴지통으로 옮깁니다. 휴지통에서 되살릴 수 있습니다.")
        }
    }
}

private struct SkinSidebar: View {
    @ObservedObject var model: SkinManagerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("스킨")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 8)
            SkinSearchField(text: $model.mineQuery, prompt: "이름으로 찾기 (초성도 돼요)")
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            let rowIds = model.listRowIds
            if !SkinSearch.terms(model.mineQuery).isEmpty {
                Text("결과 \(rowIds.count)개 / 전체 \(model.skins.count + 1)개")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
            }
            if rowIds.isEmpty {
                Text("찾는 스킨이 없어요")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(rowIds, id: \.self) { id in
                                if let s = model.skins.first(where: { $0.id == id }) {
                                    SkinRow(model: model, id: s.id, name: s.name, detail: detail(s))
                                } else if id == SkinListOrder.baseId {
                                    SkinRow(model: model, id: "", name: "기본 스킨", detail: "내장")
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                    .onChange(of: model.applied) { _, _ in
                        if let first = model.listRowIds.first { proxy.scrollTo(first, anchor: .top) }
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button { model.createEmpty() } label: { Label("새 스킨", systemImage: "plus") }
                    Button { model.importPanel() } label: { Label("가져오기…", systemImage: "square.and.arrow.down") }
                }
                SampleStartMenu(model: model)
            }
            .controlSize(.regular)
            .padding(12)
        }
        .background(Color.primary.opacity(0.035))
    }

    private func detail(_ s: SkinInfo) -> String {
        let n = SkinSlot.allCases.reduce(0) { $0 + s.files(for: $1).count }
        return n == 0 ? "비어 있음" : "이미지 \(n)장"
    }
}

private struct SkinRow: View {
    @ObservedObject var model: SkinManagerModel
    let id: String
    let name: String
    let detail: String

    var body: some View {
        let selected = model.selection == id
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.06))
                if let a = model.thumbnail(id) {
                    SkinAnimationView(animation: a, side: 40)
                        .environment(\.snapshotMode, true)
                }
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            let favorite = model.isFavorite(id)
            Button { model.toggleFavorite(id) } label: {
                Image(systemName: favorite ? "star.fill" : "star")
                    .font(.system(size: 13))
                    .foregroundStyle(favorite ? Color.yellow : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(favorite ? "즐겨찾기 해제" : "즐겨찾기 추가")
            .accessibilityLabel(favorite ? "즐겨찾기 해제" : "즐겨찾기 추가")
            if model.skins.first(where: { $0.id == id })?.manifest.bundled == true {
                Text("기본 포함")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.1)))
            }
            if model.uploads[id] != nil {
                Text("상점에 올림")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor.opacity(0.16)))
            }
            if model.applied == id {
                Text("사용 중")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color(red: 0.2, green: 0.68, blue: 0.45)))
            }
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.accentColor.opacity(0.18) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { model.selection = id }
        .contextMenu {
            Button(model.isFavorite(id) ? "즐겨찾기 해제" : "즐겨찾기 추가") { model.toggleFavorite(id) }
        }
    }
}

private struct SkinEditor: View {
    @ObservedObject var model: SkinManagerModel
    @Environment(\.snapshotMode) private var snapshot
    /// 조정 패널과 그 아래 줄을 그릴지. 창을 처음 그릴 때 한 번에 배치하는 양을 줄이려고 첫 화면 다음 차례에 켠다.
    @State private var lowerReady = false

    var body: some View {
        let info = model.selected
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(info?.name ?? "기본 스킨")
                        .font(.system(size: 22, weight: .semibold))
                        .lineLimit(1)
                    Text(model.applied == model.selection ? "지금 펫에 보이는 스킨입니다" : "적용을 누르면 펫이 이 스킨으로 바뀝니다")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if info != nil {
                    Button("이름 바꾸기") { model.beginRename() }
                    Button("복제") { model.duplicate() }
                    Button("내보내기…") { model.export() }
                    if model.uploads[info?.id ?? ""] != nil {
                        Button("상점에서 내리기") { model.confirmingUnpublish = true }
                            .disabled(model.unpublishing)
                    } else {
                        Button("상점에 올리기…") { model.openUpload() }
                            .disabled(info?.isEmpty ?? true)
                    }
                    Button("삭제", role: .destructive) { model.confirmingDelete = true }
                }
                Button(model.applied == model.selection ? "사용 중" : "적용") { model.apply(model.selection) }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.applied == model.selection)
            }
            .controlSize(.regular)
            .padding(.top, 22)

            if snapshot {
                content(info)
            } else {
                ScrollView {
                    content(info)
                        .padding(.bottom, 4)
                }
            }

            if let store = model.store {
                PetSizeRow(model: model, store: store)
                MotionRow()
            }
            HStack(spacing: 8) {
                Image(systemName: "hand.draw")
                Text("이미지를 창에 끌어다 놓으면 새 스킨을 만듭니다. 칸에 놓으면 그 상태에 더합니다. ⌘V로 붙여넣고 ⌘Z로 조정을 되돌립니다.")
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            if let b = model.banner {
                HStack(spacing: 8) {
                    Image(systemName: b.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(b.isError ? Color.orange : Color.green)
                    Text(b.text).font(.system(size: 12.5))
                    Spacer()
                    ForEach(b.actions, id: \.self) { action in
                        bannerButton(action)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 10).fill(b.isError ? Color.orange.opacity(0.14) : Color.green.opacity(0.12)))
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
    }

    @ViewBuilder
    private func bannerButton(_ action: SkinBannerAction) -> some View {
        switch action {
        case .revealFile:
            Button("Finder에서 보기") { model.perform(action) }
                .controlSize(.small)
        case .shareFile(let url):
            ShareLink(item: url) { Text("공유…") }
                .controlSize(.small)
        case .selectSlot(let slot):
            Button("\(slot.label) 칸 보기") { model.perform(action) }
                .controlSize(.small)
        }
    }

    @ViewBuilder
    private func content(_ info: SkinInfo?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(SkinSlot.basic, id: \.self) { st in
                    StateCard(model: model, info: info, state: st, compact: false)
                }
            }
            if info != nil {
                DisclosureGroup(isExpanded: $model.showMore) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 10) {
                        ForEach(SkinSlot.extra, id: \.self) { st in
                            StateCard(model: model, info: info, state: st, compact: true)
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    HStack(spacing: 6) {
                        Text("더 많은 상태").font(.system(size: 13, weight: .semibold))
                        Text("권한 요청, 답 기다림, 서브에이전트, 완료 직후, 사용량 경고. 비워 두면 대기·작업 칸을 쓰거나 반응을 건너뜁니다.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(MotionSettings.shared.reduced ? nil : .default) { model.showMore.toggle() } }
                }
                if lowerReady || snapshot {
                    AdjustPanel(model: model)
                    SkinLookRow(model: model)
                    AccessoryRow(model: model)
                } else {
                    Color.clear.frame(height: 420)
                }
            } else {
                DropHint()
                SampleStartCards(model: model)
            }
        }
        .onAppear {
            guard !lowerReady else { return }
            DispatchQueue.main.async { lowerReady = true }
        }
    }
}

/// 사이드바의 "견본으로 시작" 메뉴. 앱 견본이나 받아 둔 상점 스킨을 고르면 복제해서 시작한다.
private struct SampleStartMenu: View {
    @ObservedObject var model: SkinManagerModel

    var body: some View {
        Menu {
            if model.sampleSkins.isEmpty {
                Text("받아 둔 견본이나 상점 스킨이 없어요")
            } else {
                ForEach(model.sampleSkins) { s in
                    Button(s.name) { model.startFromSample(s.id) }
                }
            }
            Divider()
            Button("상점에서 받기") { model.openStore() }
        } label: {
            Label("견본으로 시작", systemImage: "square.on.square")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("견본이나 상점에서 받은 스킨을 복제해 이미지만 바꿔 가며 만들 수 있어요")
    }
}

/// 스킨을 고르지 않았을 때 보이는 "견본으로 시작" 안내. 앱 견본과 받아 둔 상점 스킨을 보여 주고 상점으로도 안내한다.
private struct SampleStartCards: View {
    @ObservedObject var model: SkinManagerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("견본으로 시작")
                .font(.system(size: 13, weight: .semibold))
            if model.sampleSkins.isEmpty {
                Text("쓸 수 있는 견본이 없어요. 상점에서 마음에 드는 스킨을 받으면 복제해서 이미지만 바꿔 쓸 수 있어요.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Button("상점에서 받기") { model.openStore() }
            } else {
                Text("견본이나 상점 스킨을 복제해서 이미지만 바꿔 쓰세요. 원래 스킨은 그대로 남아요.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(model.sampleSkins.prefix(8)) { s in
                            SampleCard(model: model, skin: s)
                        }
                    }
                }
                Button("상점에서 더 받기") { model.openStore() }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
    }
}

private struct SampleCard: View {
    @ObservedObject var model: SkinManagerModel
    let skin: SkinInfo

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.06))
                if let a = model.thumbnail(skin.id) {
                    SkinAnimationView(animation: a, side: 56)
                        .environment(\.snapshotMode, true)
                }
            }
            .frame(width: 64, height: 64)
            Text(skin.name)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .frame(width: 96)
            Button("복제해서 시작") { model.startFromSample(skin.id) }
                .controlSize(.small)
        }
        .padding(8)
    }
}

/// 선택한 칸의 움직임과 이미지 조정. 값을 바꾸면 왼쪽 미리보기가 바로 바뀐다.
private struct AdjustPanel: View {
    @ObservedObject var model: SkinManagerModel

    var body: some View {
        let slot = model.activeState
        let eff = model.effectiveStyle
        let tint = skinStateColors[slot] ?? .accentColor
        HStack(alignment: .top, spacing: 18) {
            VStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(LinearGradient(colors: [tint.opacity(0.14), tint.opacity(0.04)], startPoint: .top, endPoint: .bottom))
                    if let a = model.look(slot, side: 80) {
                        SkinAnimationView(animation: a, side: 168)
                    } else if model.lookIsEmpty(slot) {
                        Text("비어 있어 이 반응은 쓰지 않아요")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 196, height: 196)
                Button { model.previewOnPet() } label: { Label("펫에서 미리 보기", systemImage: "play.circle") }
                    .frame(maxWidth: .infinity)
                HStack(spacing: 6) {
                    Button { model.undo() } label: { Label("되돌리기", systemImage: "arrow.uturn.backward") }
                        .disabled(!model.canUndo)
                        .help("방금 바꾼 조정을 되돌려요(⌘Z)")
                    Button("기본값으로") { model.resetStyle() }
                        .help("지금 고르고 있는 범위의 조정을 모두 지우고 처음 값으로 돌려요")
                }
                .controlSize(.small)
            }
            .frame(width: 196)

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("조정").font(.system(size: 14, weight: .semibold))
                    Picker("", selection: $model.editAll) {
                        Text("\(slot.label) 칸만").tag(false)
                        Text("모든 칸 공통").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 260)
                    .help("\(slot.label) 칸만: 이 칸에만 적용해요. 모든 칸 공통: 값을 따로 정하지 않은 모든 칸에 같이 적용해요")
                    Spacer()
                }
                row("움직임", tip: "이 칸 이미지에 계속 입히는 동작이에요. 숨쉬기: 천천히 부풀었다 줄어요. 통통: 위아래로 튀어요. 흔들기: 가끔 좌우로 흔들려요. 둥둥: 천천히 위아래로 떠다녀요. 회전 흔들기: 좌우로 기울며 흔들려요. 깜빡임: 흐려졌다 돌아와요. 팝: 가끔 커졌다 돌아와요") {
                    Picker("", selection: Binding(get: { eff.motion }, set: { v in model.edit { $0.motion = v } })) {
                        ForEach(SkinMotion.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                    Spacer(minLength: 12)
                    Toggle("후광", isOn: Binding(get: { eff.halo }, set: { v in model.edit { $0.halo = v } }))
                        .help("펫 뒤에 은은하게 빛나는 색 테두리를 그려요. 오른쪽 색 칸에서 색을 골라요")
                    ColorPicker("", selection: Binding(
                        get: { eff.haloColor.color },
                        set: { c in model.edit { $0.haloColor = RGBColor(c).hex } }), supportsOpacity: false)
                        .labelsHidden()
                        .disabled(!eff.halo)
                    Toggle("바닥 그림자", isOn: Binding(get: { eff.shadow }, set: { v in model.edit { $0.shadow = v } }))
                        .help("펫 발밑에 옅은 그림자를 깔아요")
                }
                slider("속도", tip: "움직임이 빠르거나 느린 정도예요. 1.0배가 기본이에요", value: eff.speed, range: 0.5...2, step: 0.1, text: String(format: "%.1f배", eff.speed)) { v in model.edit { $0.speed = v } }
                slider("세기", tip: "움직임이 큰 정도예요. 0이면 거의 움직이지 않고, 클수록 크게 움직여요", value: eff.strength, range: 0...2, step: 0.1, text: String(format: "%.1f배", eff.strength)) { v in model.edit { $0.strength = v } }
                slider("크기", tip: "펫 안에서 이 칸 이미지가 보이는 크기예요. 100%가 기본이에요", value: eff.size, range: 50...150, step: 1, text: "\(Int(eff.size))%") { v in model.edit { $0.size = v } }
                slider("가로 위치", tip: "이미지를 좌우로 옮겨요. 0이 가운데예요. 오른쪽은 +, 왼쪽은 -예요", value: eff.offsetX, range: -40...40, step: 1, text: "\(Int(eff.offsetX))") { v in model.edit { $0.offsetX = v } }
                slider("세로 위치", tip: "이미지를 위아래로 옮겨요. 0이 가운데예요. 위쪽은 +, 아래쪽은 -예요", value: eff.offsetY, range: -40...40, step: 1, text: "\(Int(eff.offsetY))") { v in model.edit { $0.offsetY = v } }
                row("회전", tip: "이미지를 기울여요. 0°가 원래 모습이에요") {
                    Slider(value: Binding(get: { eff.rotation }, set: { v in model.edit { $0.rotation = v.rounded() } }), in: -180...180)
                        .frame(maxWidth: 260)
                    Text("\(Int(eff.rotation))°").monospacedDigit().frame(width: 52, alignment: .leading)
                    Toggle("좌우 반전", isOn: Binding(
                        get: { model.editingStyle.flip ?? false },
                        set: { v in model.edit { $0.flip = v } }))
                        .help("이미지를 거울처럼 좌우로 뒤집어요")
                    Spacer()
                }
                slider("가장자리 부드럽게", tip: "이미지의 투명한 가장자리가 계단처럼 거칠 때 알파 가장자리를 부드럽게 보여 줘요. 0이면 끄고 원본 그대로 보여 줘요. 클수록 더 넓게 부드러워져요(최대 3.0px, 1.0px이 기본). 보여 줄 때만 처리하고 넣은 파일은 바뀌지 않아요. 값을 정하지 않은 칸은 설정 창의 전체 \"가장자리 부드럽게\" 값을 따르고, 전체 값이 0이면 이 설정과 무관하게 원본 그대로예요",
                       value: eff.smoothRadius, range: 0...EdgeSmoother.maxRadius, step: EdgeSmoothing.step, text: EdgeSmoothing.label(eff.smoothRadius)) { v in model.edit { $0.smoothEdges = SmoothRadius(v) } }
                if !model.editAll {
                    Divider()
                    row("배경 제거", tip: "사진의 배경을 투명하게 지워요. 끔: 지우지 않아요. 자동: 가장자리 색과 비슷한 부분을 지워요. 강하게: 더 넓게 지워요") {
                        Picker("", selection: Binding(get: { eff.background }, set: { v in model.editBackground { $0.background = v } })) {
                            ForEach(BackgroundMode.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 180)
                        Text("지우는 정도").font(.system(size: 12)).foregroundStyle(.secondary)
                            .help("클수록 배경과 비슷한 색을 더 많이 지워요")
                        Slider(value: Binding(get: { Double(eff.tolerance) }, set: { v in model.editBackground { $0.tolerance = Int(v.rounded()) } }),
                               in: 5...120)
                            .frame(maxWidth: 140)
                            .disabled(eff.background == .off)
                            .help("클수록 배경과 비슷한 색을 더 많이 지워요")
                        Text("\(eff.tolerance)").monospacedDigit().frame(width: 30, alignment: .leading)
                        Spacer()
                    }
                    .disabled(!model.hasOriginals(slot))
                    .help(model.hasOriginals(slot) ? "사진의 배경을 투명하게 지워요. 처음 넣은 사진에서 다시 처리해요" : "처음 넣은 사진이 남아 있지 않아 배경을 다시 지울 수 없어요. 1.8.0부터 넣은 이미지는 처음 사진이 남아요")
                    row("여러 장", tip: "한 칸에 이미지를 여러 장 넣었을 때 보여 주는 방식이에요. 번갈아 보기: 정해진 간격마다 한 장씩 바꿔요. 프레임 애니메이션: 그림을 빠르게 넘겨 움직이는 것처럼 보여 줘요") {
                        Picker("", selection: Binding(get: { eff.playback }, set: { v in model.edit { $0.playback = v } })) {
                            ForEach(SkinPlayback.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 220)
                        if eff.playback == .frames {
                            Slider(value: Binding(get: { eff.fps }, set: { v in model.edit { $0.fps = v.rounded() } }), in: 1...30)
                                .frame(maxWidth: 140)
                            Text("초당 \(Int(eff.fps))장").monospacedDigit().frame(width: 64, alignment: .leading)
                                .help("1초에 몇 장을 넘겨 보여 줄지 정해요")
                        } else {
                            Slider(value: Binding(get: { model.draft.clampedInterval }, set: { v in model.editSkin { $0.interval = (v * 10).rounded() / 10 } }),
                                   in: 0.3...10)
                                .frame(maxWidth: 140)
                            Text(String(format: "%.1f초", model.draft.clampedInterval)).monospacedDigit().frame(width: 44, alignment: .leading)
                        }
                        Spacer()
                    }
                    row("그림 나누기", tip: "한 장에 그림이 여러 개 놓인 파일을 가로·세로 칸 수대로 잘라서, 순서대로 넘겨 보이게 넣어요") {
                        Stepper("\(model.gridRows)행", value: $model.gridRows, in: 1...16).fixedSize()
                        Stepper("\(model.gridCols)열", value: $model.gridCols, in: 1...16).fixedSize()
                        Button("나눌 파일 선택…") { model.chooseGridSheet() }
                        Text("칸마다 한 장씩 잘라 순서대로 넘겨 보여 줘요")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
            }
            .font(.system(size: 12.5))
            .controlSize(.small)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(tint.opacity(0.5), lineWidth: 1))
    }

    private func row<C: View>(_ label: String, tip: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 78, alignment: .leading)
            content()
        }
        .help(tip)
    }

    private func slider(_ label: String, tip: String, value: Double, range: ClosedRange<Double>, step: Double, text: String,
                        set: @escaping (Double) -> Void) -> some View {
        row(label, tip: tip) {
            Slider(value: Binding(get: { value }, set: { v in set((v / step).rounded() * step) }), in: range)
                .frame(maxWidth: 260)
            Text(text).monospacedDigit().frame(width: 52, alignment: .leading)
            Spacer()
        }
    }
}

/// 스킨 전체에 쓰는 배지 위치와 말풍선 강조색.
private struct SkinLookRow: View {
    @ObservedObject var model: SkinManagerModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "bubble.left")
                .foregroundStyle(.secondary)
            Text("대기 배지")
                .font(.system(size: 12.5, weight: .semibold))
                .help("Claude가 입력을 기다릴 때 펫 모서리에 붙는 작은 알림 표시의 위치예요")
            Picker("", selection: Binding(get: { model.draft.badgePosition }, set: { v in model.editSkin { $0.badge = v == .topRight ? nil : v } })) {
                ForEach(BadgePosition.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 230)
            Text("말풍선 강조색")
                .font(.system(size: 12.5, weight: .semibold))
                .help("펫이 알려 줄 때 뜨는 말풍선의 포인트 색이에요")
            ColorPicker("", selection: Binding(
                get: { model.draft.accentColor?.color ?? Color(red: 1, green: 0.52, blue: 0.2) },
                set: { c in model.editSkin { $0.accent = RGBColor(c).hex } }), supportsOpacity: false)
                .labelsHidden()
            Button("기본색") { model.editSkin { $0.accent = nil } }
                .disabled(model.draft.accent == nil)
            Spacer()
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }
}

/// 스킨에 얹는 소품 고르기. 소품 썸네일 줄(없음 포함), 위치, 크기를 고른다. 이 컴퓨터의 스킨에만 저장하고 내보내지 않는다.
private struct AccessoryRow: View {
    @ObservedObject var model: SkinManagerModel

    var body: some View {
        let current = model.draft.accessory
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.secondary)
                Text("소품")
                    .font(.system(size: 12.5, weight: .semibold))
                    .help("펫 머리에 얹는 소품이에요. 이 스킨에만 적용하고, 내보내거나 상점에 올릴 때는 들어가지 않아요")
                propButton(nil, selected: current?.prop == nil)
                ForEach(SkinProp.allCases, id: \.self) { prop in
                    propButton(prop, selected: current?.prop == prop)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Text("위치")
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(width: 46, alignment: .leading)
                    .help("소품을 놓는 높이예요. 스킨 이미지의 불투명한 부분 위쪽 가운데가 기준이에요")
                Picker("", selection: Binding<PropPlacement?>(get: { current?.placement }, set: { v in if let v { model.setPlacement(v) } })) {
                    ForEach(PropPlacement.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 230)
                Text("크기")
                    .font(.system(size: 12.5, weight: .semibold))
                    .help("소품의 크기예요. 스킨 이미지의 불투명한 부분 가로 폭에 맞춰요")
                Picker("", selection: Binding<PropSize?>(get: { current?.size }, set: { v in if let v { model.setPropSize(v) } })) {
                    ForEach(PropSize.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 170)
                Spacer(minLength: 0)
            }
            .disabled(current?.prop == nil)
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }

    private func propButton(_ prop: SkinProp?, selected: Bool) -> some View {
        let label = prop?.label ?? "소품 없음"
        return Button { model.setProp(prop) } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                if let prop, let art = AccessoryArt.image(prop) {
                    Image(decorative: art, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .padding(4)
                } else {
                    Image(systemName: "nosign")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 36, height: 36)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension SkinSlot {
    /// 칸 카드에 보이는 "언제 이 칸이 보이는지" 설명. 실제 펫이 칸을 고르는 조건과 맞춘다.
    var whenShown: String {
        switch self {
        case .idle: return "Claude가 쉬는 동안"
        case .working: return "Claude가 일하는 동안"
        case .waiting: return "Claude가 내 입력을 기다릴 때"
        case .permission: return "허락을 물어볼 때"
        case .answer: return "질문에 답을 기다릴 때"
        case .subagent: return "보조 작업이 함께 돌 때"
        case .done: return "일이 끝난 뒤 3초 동안"
        case .usage: return "사용량이 90%를 넘을 때"
        }
    }
}

private struct StateCard: View {
    @ObservedObject var model: SkinManagerModel
    let info: SkinInfo?
    let state: SkinSlot
    let compact: Bool
    @State private var targeted = false

    private var subtitle: String {
        guard let info else { return state.whenShown }
        if compact && info.files(for: state).isEmpty {
            if state.isReaction { return "비어 있으면 쓰지 않음" }
            if let f = state.fallback { return "비어 있어 \(f.label) 칸 사용" }
        }
        return state.whenShown
    }

    var body: some View {
        let files = info?.files(for: state) ?? []
        let active = info != nil && model.activeState == state
        let tint = skinStateColors[state] ?? .accentColor
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 8, height: 8)
                Text(state.label).font(.system(size: compact ? 12 : 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if info != nil {
                    Text("\(files.count)장").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            Text(subtitle)
                .font(.system(size: compact ? 10.5 : 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .help(state == .usage ? "Claude 5시간 사용량이 90%를 넘었을 때" : state.whenShown)
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(LinearGradient(colors: [tint.opacity(0.10), tint.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                if let a = model.look(state) {
                    SkinAnimationView(animation: a, side: compact ? 84 : 130)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if info != nil && files.isEmpty && !compact {
                    Text(info?.isEmpty == true ? "비어 있어 기본 스킨으로 보여요" : "비어 있어 다른 칸 이미지로 보여요")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 6)
                }
            }
            .frame(height: compact ? 96 : 150)
            if let info {
                FileStrip(model: model, files: files, state: state, compact: compact)
                HStack(spacing: 6) {
                    Button(compact ? "파일…" : "파일 선택…") { model.activeState = state; model.choose(for: state) }
                    if !compact {
                        Button("붙여넣기") { model.activeState = state; model.paste(into: state) }
                    }
                }
                .controlSize(.small)
                if !compact {
                    HStack(spacing: 6) {
                        TextField("https:// 이미지 주소", text: Binding(
                            get: { model.urlText[state] ?? "" },
                            set: { model.urlText[state] = $0 }))
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .onSubmit { model.addURL(state) }
                        if model.busy.contains(state) {
                            ProgressView().controlSize(.small)
                        } else {
                            Button { model.addURL(state) } label: { Image(systemName: "arrow.down.circle.fill") }
                                .buttonStyle(.borderless)
                                .help("주소의 이미지 넣기")
                        }
                    }
                    .id(info.id)
                }
            }
        }
        .padding(compact ? 9 : 12)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(targeted ? Color.accentColor : (active ? tint.opacity(0.9) : Color.primary.opacity(0.1)), lineWidth: targeted || active ? 2 : 1)
        )
        .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
        .contentShape(Rectangle())
        .onTapGesture { if info != nil { model.activeState = state } }
        .onDrop(of: [.fileURL, .image, .url], isTargeted: $targeted) { providers in
            guard info != nil else { return model.drop(providers, state: nil) }
            model.activeState = state
            return model.drop(providers, state: state)
        }
    }
}

private struct FileStrip: View {
    @ObservedObject var model: SkinManagerModel
    let files: [URL]
    let state: SkinSlot
    var compact = false

    var body: some View {
        let side: CGFloat = compact ? 28 : 38
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if files.isEmpty {
                    Text(compact ? "끌어다 놓기" : "이미지를 끌어다 놓으세요")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .frame(height: side)
                }
                ForEach(files, id: \.path) { url in
                    ZStack(alignment: .topTrailing) {
                        RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06))
                        if let img = model.still(url) {
                            Image(decorative: img, scale: 1).resizable().scaledToFit().padding(3)
                        }
                        Button { model.removeFile(url, state: state) } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.white, Color.black.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 4, y: -4)
                        .help("이 이미지 빼기")
                    }
                    .frame(width: side, height: side)
                }
            }
            .padding(.top, 4)
            .padding(.trailing, 4)
        }
        .frame(height: side + 6)
    }
}

/// 시트에서 나눈 조각마다 칸을 고르는 창.
private struct SheetAssignView: View {
    @ObservedObject var model: SkinManagerModel
    @State var draft: SheetDraft

    init(model: SkinManagerModel, draft: SheetDraft) {
        self.model = model
        _draft = State(initialValue: draft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("캐릭터 \(draft.pieces.count)개를 찾았어요")
                .font(.system(size: 17, weight: .semibold))
            Text("조각마다 어느 상태에 쓸지 고르세요. 같은 상태에 여러 조각을 고르면 번갈아 보여 줍니다.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            TextField("스킨 이름", text: $draft.name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 260)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(draft.pieces.indices, id: \.self) { i in
                        VStack(spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06))
                                Image(decorative: draft.pieces[i].preview, scale: 1)
                                    .resizable()
                                    .scaledToFit()
                                    .padding(8)
                            }
                            .frame(width: 120, height: 120)
                            Picker("", selection: $draft.choice[i]) {
                                ForEach(Array(SkinSlot.allCases.enumerated()), id: \.offset) { n, slot in
                                    Text(slot.label).tag(n)
                                }
                                Text("사용 안 함").tag(-1)
                            }
                            .labelsHidden()
                            .frame(width: 120)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("취소", role: .cancel) { model.sheetDraft = nil }
                    .keyboardShortcut(.cancelAction)
                Button("만들기") { model.commitSheet(draft) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(minWidth: 560)
    }
}
/// 펫 크기 슬라이더. 끄는 동안에는 펫이 바로 따라 바뀌고, 놓으면 저장한다.
private struct PetSizeRow: View {
    @ObservedObject var model: SkinManagerModel
    @ObservedObject var store: SessionStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            controls
            if let limit = model.blurThreshold(for: store.skin ?? ""), limit < PetSize.maximum {
                Text("적용된 스킨의 원본이 작아 약 \(limit)pt(\(String(format: "%.1f", Double(limit) / Double(PetSize.reference)))배) 이상에서 흐려질 수 있어요")
                    .font(.system(size: 11.5))
                    .foregroundStyle(store.petSide > limit ? Color.orange : Color.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .foregroundStyle(.secondary)
            Text("펫 크기")
                .font(.system(size: 12.5, weight: .semibold))
            Slider(
                value: Binding(get: { Double(store.petSide) }, set: { store.setPetSide(Int($0.rounded())) }),
                in: Double(PetSize.minimum)...Double(PetSize.maximum),
                step: Double(PetSize.step),
                onEditingChanged: { editing in if !editing { store.setPetSide(store.petSide, settle: true) } }
            )
            .frame(maxWidth: 320)
            Text("\(store.petSide) pt")
                .font(.system(size: 12.5, weight: .medium))
                .monospacedDigit()
                .frame(width: 64, alignment: .leading)
            Spacer(minLength: 0)
        }
    }
}

/// 애니메이션 선택. 켬, 끔, 시스템 설정 따르기 중에서 고른다.
private struct MotionRow: View {
    @ObservedObject private var motion = MotionSettings.shared

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "figure.walk.motion")
                .foregroundStyle(.secondary)
            Text("애니메이션")
                .font(.system(size: 12.5, weight: .semibold))
                .help("끄면 펫의 숨쉬기, 통통, 흔들림, 반짝임과 상태 전환 효과가 멈추고 스킨은 첫 장면만 보여요. 시스템 설정 따르기는 macOS 손쉬운 사용의 동작 줄이기를 따라요")
            Picker("", selection: Binding(get: { motion.preference }, set: { motion.set($0) })) {
                ForEach(MotionPreference.pickerOrder, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 300)
            if motion.preference == .system {
                Text("지금 \(motion.reduced ? "끔" : "켬")")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }
}

private struct DropHint: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.secondary)
            Text("이미지를 여기에 끌어다 놓아 새 스킨 만들기")
                .font(.system(size: 14, weight: .semibold))
            Text("1장이면 기본 세 상태 모두에, 3장이면 유휴, 작업, 대기 순서로 넣습니다. 여러 캐릭터가 붙은 시트 1장은 조각마다 상태를 고릅니다.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.primary.opacity(0.18), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
        )
    }
}

