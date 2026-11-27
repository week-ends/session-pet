import AppKit
import SwiftUI

/// 상점 목록의 한 항목과 그 출처.
struct SkinStoreListing: Identifiable, Equatable {
    var source: SkinStoreSource
    var entry: SkinStoreEntry

    var id: String { source.rawValue + ":" + entry.id }
}

extension SkinStoreEntry {
    /// 카드와 상세 화면에 보이는 파일 크기.
    var displaySize: String {
        size >= 1024 * 1024 ? String(format: "%.1fMB", Double(size) / 1024 / 1024) : "\(max(1, size / 1024))KB"
    }
}

/// 상세 화면의 상태 이미지를 풀어 두는 캐시 폴더. 설치하지 않고 검증을 통과한 스킨 파일만 푼다.
enum SkinStorePreviewCache {
    /// 남겨 두는 폴더 수.
    static let keep = 10
    static let tempPrefix = "tmp-"

    /// 캐시 폴더. `SESSIONPET_TEST_HOOKS=1`이면 `SESSIONPET_STORE_CACHE`로 바꿀 수 있다.
    static var root: URL {
        if UpdateKit.testHooksEnabled, let s = ProcessInfo.processInfo.environment["SESSIONPET_STORE_CACHE"], !s.isEmpty {
            return URL(fileURLWithPath: s, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: "\(NSHomeDirectory())/Library/Caches")
        return base.appendingPathComponent("SessionPet/skin-store-preview", isDirectory: true)
    }

    /// 출처, id, 파일 sha256 앞 12자로 정한 폴더. 파일 내용이 바뀌면 다른 폴더가 된다.
    static func folder(for listing: SkinStoreListing) -> URL {
        let e = listing.entry
        return root.appendingPathComponent("\(listing.source.rawValue)-\(e.id)-\(e.sha256.prefix(12))", isDirectory: true)
    }

    /// 이미 풀어 둔 폴더를 읽는다. 없거나 비어 있으면 nil.
    static func cached(at folder: URL, name: String) -> SkinInfo? {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &dir), dir.boolValue else { return nil }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("skin.json")),
              let manifest = try? JSONDecoder().decode(SkinManifest.self, from: data) else { return nil }
        let info = SkinInfo(id: folder.lastPathComponent, name: manifest.name ?? name, manifest: manifest, folder: folder)
        return info.isEmpty ? nil : info
    }

    /// 쓴 폴더를 최근 것으로 올린다.
    static func touch(_ folder: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
    }

    /// 스킨 파일을 검사해 임시 폴더에 푼 뒤 캐시 폴더로 옮기고, 최근 `keep`개만 남긴다.
    static func extract(data: Data, listing: SkinStoreListing) throws -> SkinInfo {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let temp = root.appendingPathComponent(tempPrefix + UUID().uuidString, isDirectory: true)
        let extracted: SkinInfo
        do {
            extracted = try SkinStore.extractPreview(data: data, label: listing.entry.file, to: temp)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        let target = folder(for: listing)
        if fm.fileExists(atPath: target.path) { try? fm.removeItem(at: target) }
        do {
            try fm.moveItem(at: temp, to: target)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        prune()
        return SkinInfo(id: target.lastPathComponent, name: extracted.manifest.name ?? listing.entry.name, manifest: extracted.manifest, folder: target)
    }

    /// 최근에 쓴 `keep`개만 남기고 지운다. 한 시간 넘게 남은 임시 폴더도 지운다.
    static func prune(keep: Int = keep, now: Date = Date()) {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
                                                     options: [.skipsHiddenFiles]) else { return }
        func modified(_ u: URL) -> Date {
            (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        var folders: [URL] = []
        for u in dirs {
            guard (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            if u.lastPathComponent.hasPrefix(tempPrefix) {
                if now.timeIntervalSince(modified(u)) > 3600 { try? fm.removeItem(at: u) }
            } else {
                folders.append(u)
            }
        }
        for u in folders.sorted(by: { modified($0) > modified($1) }).dropFirst(keep) {
            try? fm.removeItem(at: u)
        }
    }
}

/// 상세 화면의 상태 칸 8개를 그릴 프레임을 만든다. 시트를 닫으면 `release()`로 프레임을 놓는다.
@MainActor
final class SkinStorePreviewModel: ObservableObject {
    enum Phase: Equatable {
        case downloading
        case rendering
        case ready
        case failed(String)
    }

    /// 칸 하나의 그림 한 변(pt)과 배율. 한 변 256px로 그려 512px를 넘지 않는다.
    nonisolated static let side: CGFloat = 128
    nonisolated static let renderScale: CGFloat = 2
    /// 칸 하나의 프레임 상한.
    nonisolated static let maxFrames = 30

    @Published private(set) var phase: Phase = .downloading
    @Published private(set) var cells: [SkinSlot: PetAnimation] = [:]
    /// 설치된 스킨을 그리고 있으면 true.
    @Published private(set) var showingInstalled = false
    private var info: SkinInfo?
    private var generation = 0

    /// 설치본이 있으면 그것을, 없으면 캐시 폴더나 내려받은 스킨 파일을 그린다.
    func load(_ listing: SkinStoreListing, installed: SkinInfo?, reduced: Bool) {
        generation += 1
        let gen = generation
        cells = [:]
        if let installed {
            showingInstalled = true
            info = installed
            render(reduced: reduced, generation: gen)
            return
        }
        showingInstalled = false
        phase = .downloading
        let folder = SkinStorePreviewCache.folder(for: listing)
        if let cached = SkinStorePreviewCache.cached(at: folder, name: listing.entry.name) {
            SkinStorePreviewCache.touch(folder)
            info = cached
            render(reduced: reduced, generation: gen)
            return
        }
        SkinStoreKit.fetchSkin(listing.entry, source: listing.source, purpose: .detail) { [weak self] result in
            switch result {
            case .failure(let error):
                let text = SkinStoreKit.message(for: error, source: listing.source)
                UpdateKit.log("상세 보기 스킨 받기 실패: \(listing.entry.id) \(error.localizedDescription)")
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.fail(text, generation: gen) } }
            case .success(let data):
                DispatchQueue.global(qos: .userInitiated).async {
                    let outcome = Result<SkinInfo, Error> { try SkinStorePreviewCache.extract(data: data, listing: listing) }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            switch outcome {
                            case .success(let extracted):
                                guard let self, gen == self.generation else { return }
                                self.info = extracted
                                self.render(reduced: reduced, generation: gen)
                            case .failure(let error):
                                UpdateKit.log("상세 보기 스킨 풀기 실패: \(listing.entry.id) \(error.localizedDescription)")
                                self?.fail(error.localizedDescription, generation: gen)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 애니메이션 켬·끔이 바뀌었을 때 이미 풀어 둔 폴더로 다시 그린다.
    func rerender(reduced: Bool) {
        guard info != nil, phase == .ready || phase == .rendering else { return }
        generation += 1
        render(reduced: reduced, generation: generation)
    }

    /// 프레임을 놓는다.
    func release() {
        generation += 1
        cells = [:]
        info = nil
    }

    private func fail(_ text: String, generation gen: Int) {
        guard gen == generation else { return }
        phase = .failed(text)
    }

    private func render(reduced: Bool, generation gen: Int) {
        guard let info else { return }
        phase = .rendering
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var out: [SkinSlot: PetAnimation] = [:]
            var shared: [String: PetAnimation] = [:]
            for slot in SkinSlot.allCases {
                autoreleasepool {
                    guard let style = info.styleSlot(for: slot) else { return }
                    let key = style.key + "|" + info.resolvedFiles(for: slot).map(\.lastPathComponent).joined(separator: ",")
                    if let same = shared[key] {
                        out[slot] = same
                        return
                    }
                    if let a = SkinAnimator.animation(info: info, slot: slot, side: Self.side, scale: Self.renderScale, reduced: reduced, maxFrames: Self.maxFrames),
                       !a.frames.isEmpty {
                        shared[key] = a
                        out[slot] = a
                    }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, gen == self.generation else { return }
                    if out.isEmpty {
                        self.phase = .failed("상태 이미지를 읽지 못했어요")
                    } else {
                        self.cells = out
                        self.phase = .ready
                    }
                }
            }
        }
    }
}

/// 상태 칸 하나. 프레임이 둘 이상이고 애니메이션이 켜져 있으면 재생하고, 아니면 첫 프레임 한 장을 보여 준다.
private struct SkinStateCell: View {
    let slot: SkinSlot
    let animation: PetAnimation?
    let reduced: Bool

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06))
                if let a = animation, !a.frames.isEmpty {
                    if a.frames.count > 1 && !reduced {
                        TimelineView(.periodic(from: .now, by: 1.0 / 15)) { context in
                            frame(a, at: context.date.timeIntervalSinceReferenceDate)
                        }
                    } else {
                        frame(a, at: 0)
                    }
                } else {
                    Text("쓰지 않음").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 136, height: 136)
            Text(slot.label).font(.system(size: 12, weight: .semibold))
            Text(slot.hint)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccessibilityText.skinStateCellLabel(slot: slot, used: !(animation?.frames.isEmpty ?? true)))
    }

    private func frame(_ a: PetAnimation, at t: Double) -> some View {
        Image(decorative: a.frames[a.frameIndex(at: t)], scale: SkinStorePreviewModel.renderScale)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: SkinStorePreviewModel.side, height: SkinStorePreviewModel.side)
    }
}

/// 스킨 상세 시트. 정보와 8개 상태 칸, 받기·업데이트·적용 버튼을 보여 준다.
struct SkinStoreDetailSheet: View {
    @ObservedObject var model: SkinShopModel
    @ObservedObject var store: SkinStoreModel
    let listing: SkinStoreListing
    var downloads: SkinDownloadCount?
    var badges = SkinStoreBadges()
    /// 화면 캡처 시험에서 애니메이션 켬·끔을 고정할 때만 쓴다.
    var reducedOverride: Bool?
    /// 이 스킨이 들어 있는 묶음.
    var collections: [SkinStoreCollection] = []
    /// 묶음 이름을 누르면 부른다.
    var onCollection: ((SkinStoreCollection) -> Void)?
    /// "캐릭터 · 버전" 줄에 보일 글. nil이면 줄을 숨긴다.
    var characterCaption: String?
    /// 같은 캐릭터의 다른 스킨. 비어 있으면 "다른 버전" 줄을 숨긴다.
    var otherVersions: [SkinStoreListing] = []
    /// 다른 버전 칩을 누르면 부른다.
    var onOpenVersion: ((SkinStoreListing) -> Void)?
    @StateObject private var preview = SkinStorePreviewModel()
    @ObservedObject private var motion = MotionSettings.shared
    @State private var confirmingUpdate = false
    @Environment(\.dismiss) private var dismiss

    private var entry: SkinStoreEntry { listing.entry }

    private var reduced: Bool { reducedOverride ?? motion.reduced }

    private var installedSkin: SkinInfo? {
        let status = SkinStoreKit.status(of: entry, installed: model.skins, source: store.source)
        guard let id = status.installedId else { return nil }
        return model.skins.first { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            stateGrid
            if let b = store.banner { SkinStoreBannerView(banner: b) }
            Divider()
            HStack(spacing: 8) {
                SkinStoreActions(model: model, store: store, entry: entry) { _ in confirmingUpdate = true }
                SkinHeartButton(id: entry.id)
                SkinShareButton(link: .skin(entry.id))
                Spacer()
                Button("닫기") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .controlSize(.regular)
        }
        .padding(20)
        .frame(width: 720, height: 640)
        .onAppear { preview.load(listing, installed: installedSkin, reduced: reduced) }
        .onDisappear { preview.release() }
        .onChange(of: motion.reduced) { _, _ in preview.rerender(reduced: reduced) }
        .alert("'\(entry.name)' 스킨을 새 버전으로 바꿀까요?", isPresented: $confirmingUpdate) {
            Button("업데이트") { store.install(entry) }
            Button("취소", role: .cancel) {}
        } message: {
            Text("받은 뒤에 고치지 않은 스킨은 새 버전으로 바뀌고 이전 폴더는 휴지통으로 옮깁니다. 직접 고친 스킨은 지우지 않고 '(내가 고친 것)'으로 남기고 새 버전을 따로 받습니다.")
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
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
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(entry.name).font(.system(size: 20, weight: .semibold))
                    SkinStoreBadgeRow(badges: badges)
                    if let version = entry.version { SkinStoreVersionBadge(version: version) }
                }
                if let characterCaption {
                    Label(characterCaption, systemImage: "person.crop.square")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Text("제작자 \(CommunityPicksKit.creditName(entry.author)) · 크기 \(entry.displaySize) · 최소 앱 \(entry.minAppVersion)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                if let downloads {
                    Text("내려받기 누적 \(downloads.total.formatted())회 · 최근 7일 \(downloads.week.formatted())회")
                        .font(.system(size: 12))
                }
                if listing.source == .community {
                    Label("다른 사용자가 올린 스킨", systemImage: "person.2")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                if !entry.description.isEmpty {
                    Text(entry.description)
                        .font(.system(size: 12.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !entry.tags.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(entry.tags, id: \.self) { tag in
                            Text(tag)
                                .font(.system(size: 10.5))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.primary.opacity(0.08)))
                        }
                    }
                }
                if !otherVersions.isEmpty, let onOpenVersion {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Label("다른 버전:", systemImage: "square.on.square")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(otherVersions) { other in
                                    Button { onOpenVersion(other) } label: {
                                        Text(SkinCharacterKit.chipLabel(other))
                                            .font(.system(size: 11))
                                            .lineLimit(1)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 3)
                                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                                    }
                                    .buttonStyle(.plain)
                                    .help("'\(other.entry.name)' 상세를 열어요")
                                }
                            }
                        }
                    }
                }
                if !collections.isEmpty, let onCollection {
                    HStack(spacing: 6) {
                        Label("포함된 묶음:", systemImage: "square.stack.3d.up")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        ForEach(collections) { c in
                            Button(c.name) { onCollection(c) }
                                .buttonStyle(.link)
                                .font(.system(size: 11.5))
                                .help("'\(c.name)' 묶음을 열어요")
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var stateGrid: some View {
        switch preview.phase {
        case .downloading, .rendering:
            VStack(spacing: 10) {
                ProgressView()
                Text(preview.phase == .downloading ? "스킨 파일을 받는 중…" : "상태 이미지를 그리는 중…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let text):
            VStack(spacing: 12) {
                if let image = store.previews[entry.previewSha256] {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 200, height: 200)
                        .accessibilityHidden(true)
                }
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.orange)
                    Text("상태 이미지를 보여 주지 못했어요. \(text)").font(.system(size: 12.5))
                }
                Button("다시 시도") { preview.load(listing, installed: installedSkin, reduced: reduced) }
                    .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if preview.showingInstalled {
                        Text("설치된 스킨 기준으로 보여 줘요")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 14) {
                        ForEach(SkinSlot.allCases, id: \.self) { slot in
                            SkinStateCell(slot: slot, animation: preview.cells[slot], reduced: reduced)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}
