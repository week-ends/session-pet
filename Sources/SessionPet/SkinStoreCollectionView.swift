import AppKit
import SwiftUI

/// 상점 기본 목록 위의 "묶음" 가로 줄.
struct SkinCollectionRow: View {
    @ObservedObject var model: SkinShopModel
    @ObservedObject var store: SkinStoreModel
    var title = "묶음"
    let onOpen: (SkinStoreCollection) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "square.stack.3d.up.fill")
                .font(.system(size: 13, weight: .semibold))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(store.collections) { c in
                        SkinCollectionCard(model: model, store: store, collection: c) { onOpen(c) }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

/// 묶음 카드. 대표 스킨 미리보기를 겹쳐 보이고 이름, 스킨 수, 받은 수를 보인다.
private struct SkinCollectionCard: View {
    @ObservedObject var model: SkinShopModel
    @ObservedObject var store: SkinStoreModel
    let collection: SkinStoreCollection
    let onTap: () -> Void

    var body: some View {
        let progress = SkinCollectionKit.progress(of: collection, entries: store.entries, installed: model.skins, source: store.source)
        let run = store.bundle.run(for: collection.id)
        Button(action: onTap) {
            HStack(spacing: 10) {
                SkinCollectionCover(store: store, entries: SkinCollectionKit.coverEntries(of: collection, in: store.entries), side: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(collection.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text("스킨 \(progress.total)개")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    if let run, run.active {
                        Text("받는 중 \(run.done)/\(run.total)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else if progress.isComplete {
                        Label("모두 받음", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color(red: 0.2, green: 0.68, blue: 0.45))
                    } else {
                        Text("\(progress.received)/\(progress.total) 받음")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(width: 250, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.035)))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .help(collection.description.isEmpty ? collection.name : collection.description)
        .accessibilityLabel("\(collection.name) 묶음, 스킨 \(progress.total)개 중 \(progress.received)개 받음")
    }
}

/// 묶음 스킨 미리보기를 왼쪽부터 겹쳐 놓는다. 앞 스킨이 위에 온다.
struct SkinCollectionCover: View {
    @ObservedObject var store: SkinStoreModel
    let entries: [SkinStoreEntry]
    let side: CGFloat

    var body: some View {
        HStack(spacing: -side * 0.55) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { i, e in
                tile(e)
                    .frame(width: side, height: side)
                    .zIndex(Double(entries.count - i))
            }
        }
        .onAppear { entries.forEach { store.loadPreviewIfNeeded($0) } }
        .accessibilityHidden(true)
    }

    private func tile(_ e: SkinStoreEntry) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .windowBackgroundColor))
            RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06))
            if let image = store.previews[e.previewSha256] {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(3)
            } else {
                Image(systemName: "photo").foregroundStyle(.tertiary)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.12), lineWidth: 1))
    }
}

/// 묶음 화면. 설명, 모두 받기, 포함 스킨 그리드를 보인다. 스킨마다 받기·적용·좋아요가 있고 "자세히"로 스킨 자세히 화면을 연다.
struct SkinCollectionSheet: View {
    @ObservedObject var model: SkinShopModel
    @ObservedObject var store: SkinStoreModel
    let collection: SkinStoreCollection
    let onSkin: (SkinStoreListing) -> Void
    @State private var updateTarget: SkinStoreEntry?
    @Environment(\.dismiss) private var dismiss

    private var items: [SkinStoreEntry] { SkinCollectionKit.entries(of: collection, in: store.entries) }

    var body: some View {
        let progress = SkinCollectionKit.progress(of: collection, entries: store.entries, installed: model.skins, source: store.source)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                SkinCollectionCover(store: store, entries: SkinCollectionKit.coverEntries(of: collection, in: store.entries), side: 72)
                VStack(alignment: .leading, spacing: 5) {
                    Text(collection.name).font(.system(size: 20, weight: .semibold))
                    Text("스킨 \(progress.total)개 · \(progress.received)/\(progress.total) 받음")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if !collection.description.isEmpty {
                        Text(collection.description)
                            .font(.system(size: 12.5))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if progress.needsNewerApp > 0 {
                        Text("\(progress.needsNewerApp)개는 앱을 업데이트한 뒤에 받을 수 있어요")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                installAll(progress)
            }
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(items) { e in
                        SkinCollectionItem(model: model, store: store, entry: e,
                                           onUpdate: { updateTarget = $0 },
                                           onDetail: { onSkin(SkinStoreListing(source: store.source, entry: e)) })
                    }
                }
                .padding(.bottom, 4)
            }
            if let b = store.banner { SkinStoreBannerView(banner: b) }
            HStack {
                if store.source == .official {
                    SkinShareButton(link: .pack(collection.id))
                }
                Spacer()
                Button("닫기") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 720, height: 640)
        .alert("'\(updateTarget?.name ?? "")' 스킨을 새 버전으로 바꿀까요?",
               isPresented: Binding(get: { updateTarget != nil }, set: { if !$0 { updateTarget = nil } })) {
            Button("업데이트") {
                if let e = updateTarget { store.install(e) }
                updateTarget = nil
            }
            Button("취소", role: .cancel) { updateTarget = nil }
        } message: {
            Text("받은 뒤에 고치지 않은 스킨은 새 버전으로 바뀌고 이전 폴더는 휴지통으로 옮깁니다. 직접 고친 스킨은 지우지 않고 '(내가 고친 것)'으로 남기고 새 버전을 따로 받습니다.")
        }
    }

    /// 모두 받기 버튼과 진행. 받는 중이면 진행률, 끝났는데 실패가 있으면 실패한 것만 다시 받기, 모두 받았으면 "모두 받음"이다.
    @ViewBuilder
    private func installAll(_ progress: SkinCollectionProgress) -> some View {
        let run = store.bundle.run(for: collection.id)
        VStack(alignment: .trailing, spacing: 6) {
            if let run, run.active {
                ProgressView(value: Double(run.done + run.failed.count), total: Double(max(1, run.total)))
                    .frame(width: 160)
                Text("받는 중 \(run.done)/\(run.total)\(run.failed.isEmpty ? "" : ", 실패 \(run.failed.count)")")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else if progress.isComplete {
                Label("모두 받음", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color(red: 0.2, green: 0.68, blue: 0.45))
            } else if let run, !run.failed.isEmpty {
                Button("실패한 \(run.failed.count)개 다시 받기") { store.retryFailed(collection) }
                    .buttonStyle(.borderedProminent)
                Text("\(run.failed.count)개를 받지 못했어요")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else if progress.remaining.isEmpty {
                Text("받을 수 있는 스킨을 모두 받았어요")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else {
                Button("모두 받기 (\(progress.remaining.count)개)") {
                    Telemetry.track("feature_used", feature: "store.collection.install-all")
                    store.installAll(collection, installed: model.skins)
                }
                    .buttonStyle(.borderedProminent)
                    .help("받지 않은 스킨만 받아요. 받은 뒤 적용은 하지 않아요")
                if progress.received > 0 {
                    Text("받은 \(progress.received)개는 건너뛰어요")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .controlSize(.regular)
    }
}

/// 묶음 화면의 스킨 한 칸.
private struct SkinCollectionItem: View {
    @ObservedObject var model: SkinShopModel
    @ObservedObject var store: SkinStoreModel
    let entry: SkinStoreEntry
    let onUpdate: (SkinStoreEntry) -> Void
    let onDetail: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06))
                if let image = store.previews[entry.previewSha256] {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(4)
                } else {
                    Image(systemName: "photo").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 72, height: 72)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text("\(entry.author) · \(entry.displaySize)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    SkinStoreActions(model: model, store: store, entry: entry, onUpdate: onUpdate)
                }
                HStack(spacing: 10) {
                    SkinHeartButton(id: entry.id)
                    Button("자세히", action: onDetail)
                        .buttonStyle(.link)
                        .help("상태별 모습과 자세한 정보를 봐요")
                }
            }
            .controlSize(.small)
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.035)))
        .onAppear { store.loadPreviewIfNeeded(entry) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AccessibilityText.skinCardLabel(name: entry.name, author: entry.author,
                                                            installed: SkinStoreKit.status(of: entry, installed: model.skins, source: store.source).kind != .notInstalled))
    }
}
