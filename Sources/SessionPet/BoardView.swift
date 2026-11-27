import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// 줄이 차면 다음 줄로 넘어가는 배치. 태그 칩에 쓴다.
struct BoardFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return CGSize(width: maxX, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// 이미지 원본 크기를 고집하지 않는 NSImageView. GIF를 움직이게 보여 줄 때 쓴다.
private final class BoardFlexibleImageView: NSImageView {
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }
}

/// GIF 표시. `animate`가 꺼져 있으면(애니메이션 끔 또는 동작 줄이기) 첫 프레임만 보여 준다.
private struct BoardAnimatedImage: NSViewRepresentable {
    let image: NSImage
    let animate: Bool

    func makeNSView(context: Context) -> NSImageView {
        let view = BoardFlexibleImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignCenter
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        view.image = image
        view.animates = animate
    }
}

/// 받은 이미지의 메모리 캐시. 키는 서버 경로다.
private final class BoardImageCache: @unchecked Sendable {
    static let shared = BoardImageCache()
    private let cache = NSCache<NSString, NSImage>()

    init() {
        cache.countLimit = 60
    }

    func image(for path: String) -> NSImage? { cache.object(forKey: path as NSString) }
    func store(_ image: NSImage, for path: String) { cache.setObject(image, forKey: path as NSString) }
}

private enum BoardImageDecode {
    /// GIF는 움직임을 지키려고 그대로 읽고, 나머지는 긴 변 1,400픽셀로 줄여 읽는다.
    static func image(data: Data, gif: Bool) -> NSImage? {
        if gif { return NSImage(data: data) }
        return BoardAttachmentSource.thumbnail(data, maxPixel: 1400)
    }
}

/// 서버에 있는 이미지 한 장. 받지 못하면 안내와 다시 시도 버튼을 보인다.
private struct BoardRemoteImage: View {
    let image: BoardImage
    var fixedHeight: CGFloat?
    var fixedWidth: CGFloat?
    @ObservedObject private var motion = MotionSettings.shared
    @State private var loaded: NSImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        shaped
            .task(id: attempt) { await load() }
            .accessibilityLabel("첨부 이미지")
    }

    @ViewBuilder
    private var shaped: some View {
        if let fixedWidth {
            rounded(content.frame(width: fixedWidth, height: fixedHeight))
        } else {
            BoardSingleImageLayout(ratio: BoardSingleImageLayout.ratio(image)) {
                rounded(content)
            }
        }
    }

    private func rounded(_ view: some View) -> some View {
        view
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
    }

    private var content: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if let loaded {
                if image.isGif {
                    BoardAnimatedImage(image: loaded, animate: motion.animationEnabled)
                } else {
                    Image(nsImage: loaded).resizable().scaledToFit()
                }
            } else if failed {
                VStack(spacing: 6) {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                    Text("이미지를 불러오지 못했어요").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Button("다시 시도") {
                        failed = false
                        attempt += 1
                    }
                    .controlSize(.small)
                }
                .padding(8)
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func load() async {
        if let cached = BoardImageCache.shared.image(for: image.path) {
            loaded = cached
            return
        }
        do {
            let data = try await BoardClient.imageData(path: image.path)
            let gif = image.isGif
            let decoded = await Task.detached(priority: .userInitiated) { BoardImageDecode.image(data: data, gif: gif) }.value
            guard let decoded else {
                failed = true
                return
            }
            BoardImageCache.shared.store(decoded, for: image.path)
            loaded = decoded
        } catch {
            failed = true
        }
    }
}

/// 이미지 한 장의 크기 규칙. 받은 폭 안에서 원래 비율을 지키고 높이는 320pt를 넘지 않으며 왼쪽에 붙는다.
/// 피드, 저장됨, 좋아요, 내 글, 스레드가 모두 이 규칙을 쓴다. 바깥 목록이 높이를 정하지 않아도 크기가 같다.
struct BoardSingleImageLayout: Layout {
    let ratio: CGFloat
    static let maxHeight: CGFloat = 320

    static func ratio(_ image: BoardImage) -> CGFloat {
        CGFloat(max(image.width, 1)) / CGFloat(max(image.height, 1))
    }

    static func size(width: CGFloat, ratio: CGFloat) -> CGSize {
        let height = min(maxHeight, width / ratio)
        return CGSize(width: min(width, height * ratio), height: height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? Self.maxHeight * ratio
        return CGSize(width: width, height: Self.size(width: width, ratio: ratio).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let size = Self.size(width: bounds.width, ratio: ratio)
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(size))
        }
    }
}

/// 글의 이미지. 1장은 원래 비율의 큰 둥근 이미지, 2장 이상은 가로로 넘기는 띠다.
private struct BoardImageGrid: View {
    let images: [BoardImage]
    static let stripHeight: CGFloat = 220

    var body: some View {
        switch images.count {
        case 0:
            EmptyView()
        case 1:
            BoardRemoteImage(image: images[0])
        default:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(images.enumerated()), id: \.offset) { _, item in
                        BoardRemoteImage(image: item, fixedHeight: Self.stripHeight, fixedWidth: Self.width(of: item))
                    }
                }
            }
            .frame(height: Self.stripHeight)
        }
    }

    static func width(of image: BoardImage) -> CGFloat {
        let ratio = CGFloat(max(image.width, 1)) / CGFloat(max(image.height, 1))
        return min(300, max(140, stripHeight * ratio))
    }
}


/// 별칭 첫 글자와 색으로 그린 원형 아바타. 색은 작성자 표시(6자)에서 정한다.
struct BoardAvatar: View {
    let name: String
    let tag: String
    var size: CGFloat = 36

    var body: some View {
        let seed = tag.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }
        ZStack {
            Circle().fill(Color(hue: Double(seed) / 360, saturation: 0.45, brightness: 0.85))
            Text(String(name.first ?? "?")).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 둥근 알약 모양 태그 칩. 구독 중이면 종 아이콘이 붙는다.
struct BoardTagChip: View {
    let tag: String
    var title: String?
    var selected = false
    var subscribed = false
    var removable = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if subscribed { Image(systemName: "bell.fill").font(.system(size: 9)) }
                Text(verbatim: title ?? "#\(tag)").font(.system(size: 12))
                if removable { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }
}

/// 글 머리에서 쓰는 회색 "> 태그" 글자.
struct BoardTagLabel: View {
    let tag: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: "> " + tag)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .help("#\(tag) 태그 페이지")
    }
}

/// 아바타 아래로 이어지는 스레드 선. 위아래 선은 앞뒤 글의 아바타와 이어진다.
struct BoardGutter: View {
    let name: String
    let tag: String
    var lineAbove = false
    var lineBelow = false
    static let lineColor = Color.primary.opacity(0.16)

    var body: some View {
        VStack(spacing: 0) {
            if lineAbove {
                Rectangle().fill(Self.lineColor).frame(width: 2, height: 12)
            } else {
                Color.clear.frame(width: 2, height: 12)
            }
            BoardAvatar(name: name, tag: tag)
            if lineBelow {
                Rectangle().fill(Self.lineColor).frame(width: 2).frame(maxHeight: .infinity).padding(.top, 4)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(width: 36)
    }
}

/// 하트. 누르면 빨갛게 차오르며 작게 튄다. 동작 줄이기를 켜면 튀지 않는다.
struct BoardHeartButton: View {
    let post: BoardPost
    let action: () -> Void
    @ObservedObject private var motion = MotionSettings.shared
    @State private var pop = false

    var body: some View {
        Button {
            let liking = !post.liked
            action()
            guard liking, motion.animationEnabled else { return }
            withAnimation(.spring(response: 0.22, dampingFraction: 0.45)) { pop = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { pop = false }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: post.liked ? "heart.fill" : "heart")
                    .font(.system(size: 15))
                    .foregroundStyle(post.liked ? Color.red : Color.secondary)
                    .scaleEffect(pop ? 1.3 : 1)
                if post.likeCount > 0 {
                    Text("\(post.likeCount)").font(.system(size: 12.5)).foregroundStyle(post.liked ? Color.red : Color.secondary)
                }
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(post.liked ? "좋아요 취소" : "좋아요")
        .accessibilityLabel(post.liked ? "좋아요 취소, \(post.likeCount)개" : "좋아요, \(post.likeCount)개")
    }
}

/// 이름 줄 맨 오른쪽 … 메뉴.
struct BoardMoreMenu<Items: View>: View {
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu {
            items()
        } label: {
            Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 24, height: 20)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("더 보기")
    }
}

/// 글 하나. 카드 테두리 없이 왼쪽 아바타, 오른쪽 열에 이름 줄·본문·이미지·행동 줄을 둔다.
struct BoardPostRow: View {
    @ObservedObject var model: BoardModel
    let post: BoardPost
    var inThread = false
    var lineBelow = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            BoardGutter(name: post.author.name, tag: post.author.tag, lineBelow: lineBelow)
            VStack(alignment: .leading, spacing: 6) {
                header
                Text(verbatim: post.body)
                    .font(.system(size: 14))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if post.tags.count > 1 {
                    BoardFlowLayout(spacing: 8) {
                        ForEach(post.tags.dropFirst(), id: \.self) { tag in
                            Button {
                                openTag(tag)
                            } label: {
                                Text(verbatim: "#" + tag).font(.system(size: 12.5)).foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                BoardImageGrid(images: post.images)
                actions
            }
            .padding(.top, 12)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .onTapGesture {
            if !inThread { model.openThread(post) }
        }
    }

    private func openTag(_ tag: String) {
        if inThread { model.closeThread() }
        model.setFilter(tag)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(verbatim: post.author.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                .help("#" + post.author.tag)
            if let first = post.tags.first {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                if let badge = post.community ?? BoardCommunityLabel.fallbacks[first] {
                    Button {
                        openTag(first)
                    } label: {
                        Text(verbatim: BoardCommunityLabel.text(tag: first, badge: badge)).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                } else {
                    BoardTagLabel(tag: first) { openTag(first) }
                }
            }
            Text(verbatim: "·").foregroundStyle(.tertiary)
            Text(BoardTime.relative(post.createdAt)).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            if let status = BoardStatusLabel.text(post) {
                Label(status, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.green)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.green.opacity(0.14)))
                    .fixedSize()
                    .help("운영자가 반영했다고 표시한 글")
            }
            Spacer(minLength: 0)
            BoardMoreMenu {
                Button("신고", role: .destructive) { model.report(post: post) }
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 22) {
            BoardHeartButton(post: post) { model.toggleLike(post) }
            Button {
                if inThread { return }
                model.openThread(post)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "bubble.left").font(.system(size: 15))
                    if post.replyCount > 0 { Text("\(post.replyCount)").font(.system(size: 12.5)) }
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .help("답글")
            .accessibilityLabel("답글 \(post.replyCount)개")
            Button {
                model.toggleSave(post)
            } label: {
                Image(systemName: post.saved == true ? "bookmark.fill" : "bookmark").font(.system(size: 15)).frame(minHeight: 24).contentShape(Rectangle())
            }
            .help(post.saved == true ? "저장 취소" : "저장")
            .accessibilityLabel(post.saved == true ? "저장 취소" : "저장")
            Spacer(minLength: 0)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .padding(.top, 2)
    }
}

/// 스레드 안의 답글 하나. 앞 글과 선으로 이어진다.
struct BoardReplyRow: View {
    @ObservedObject var model: BoardModel
    var opTag: String?
    let reply: BoardReply
    var lineBelow = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            BoardGutter(name: reply.author.name, tag: reply.author.tag, lineAbove: true, lineBelow: lineBelow)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: reply.author.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        .help("#" + reply.author.tag)
                    if BoardOfficialBadge.show(reply) {
                        Label(BoardOfficialBadge.text, systemImage: "checkmark.seal.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                            .fixedSize()
                            .help("SessionPet 운영자가 단 답글")
                    }
                    if BoardAuthorBadge.show(replyTag: reply.author.tag, postTag: opTag) {
                        Text("작성자")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                    }
                    Text(BoardTime.relative(reply.createdAt)).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    Spacer(minLength: 0)
                    BoardMoreMenu {
                        Button("신고", role: .destructive) { model.report(reply: reply) }
                    }
                }
                Text(verbatim: reply.body)
                    .font(.system(size: 14))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 12)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 16)
    }
}

/// 불러오는 중, 실패, 비어 있음을 보이는 가운데 정렬 안내.
struct BoardStateView: View {
    let icon: String
    let title: String
    var detail: String?
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 26)).foregroundStyle(.secondary)
            Text(title).font(.system(size: 13.5, weight: .medium))
            if let detail {
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if let retry {
                Button("다시 시도", action: retry).padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .padding(.horizontal, 24)
    }
}

/// 구독 중 탭이 비었을 때의 안내와 추천 태그 칩. 칩을 누르면 그 태그 페이지가 열린다.
private struct BoardFollowingEmpty: View {
    @ObservedObject var model: BoardModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "bell").font(.system(size: 26)).foregroundStyle(.secondary)
            Text("구독한 태그의 새 글이 여기에 표시돼요").font(.system(size: 13.5, weight: .medium))
            Text("추천 태그").font(.system(size: 12)).foregroundStyle(.secondary)
            BoardFlowLayout(spacing: 8) {
                ForEach(model.suggestedTags, id: \.self) { tag in
                    BoardTagChip(tag: tag, title: model.communityLabel(tag), subscribed: model.isSubscribed(tag)) { model.setFilter(tag) }
                }
            }
            .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 24)
    }
}

/// 피드 맨 위 한 줄 작성 행. 누르면 작성창이 열린다.
private struct BoardComposeRow: View {
    @ObservedObject var model: BoardModel

    var body: some View {
        Button {
            model.composerOpen = true
        } label: {
            HStack(spacing: 10) {
                BoardAvatar(name: model.alias.isEmpty ? "?" : model.alias, tag: model.alias)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.alias.isEmpty ? "별칭을 정해 주세요" : model.alias).font(.system(size: 14, weight: .semibold))
                    Text("새로운 소식이 있나요?").font(.system(size: 14)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text("게시")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.primary.opacity(0.1)))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("새 글 쓰기")
    }
}

/// 상단 피드 전환 탭 "추천 / 구독 중"과 오른쪽 … 메뉴.
private struct BoardTabBar: View {
    @ObservedObject var model: BoardModel

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 44, height: 1)
            ForEach(BoardTab.allCases) { tab in tabButton(tab) }
            menu.frame(width: 44)
        }
    }

    private func tabButton(_ tab: BoardTab) -> some View {
        let selected = model.tab == tab
        let dot = tab == .subscribed && model.showsTabDot
        return Button {
            model.selectTab(tab)
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Text(tab.title)
                        .font(.system(size: 14.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                    if dot { Circle().fill(Color.red).frame(width: 6, height: 6) }
                }
                .frame(height: 40)
                Rectangle().fill(selected ? Color.primary : Color.clear).frame(height: 2)
            }
            .fixedSize()
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(dot ? "\(tab.title), 새 글 있음" : tab.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var menu: some View {
        Menu {
            if model.tab == .subscribed {
                Button("구독 태그 관리") { model.manageTagsOpen = true }
                Divider()
            }
            Button("별칭 바꾸기") { model.aliasEditorOpen = true }
            Button("새로고침") {
                model.reload()
                Task { await model.refreshNewCount() }
            }
        } label: {
            Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .popover(isPresented: Binding(get: { model.aliasEditorOpen && !model.composerOpen }, set: { model.aliasEditorOpen = $0 }), arrowEdge: .bottom) {
            BoardAliasEditor(model: model)
        }
        .accessibilityLabel("더 보기")
    }
}

/// 태그 페이지 머리의 구독 버튼. 구독 전은 채운 알약, 구독 중은 테두리만 있는 알약이다.
struct BoardSubscribeButton: View {
    let subscribed: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(subscribed ? "구독 중" : "구독")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(subscribed ? Color.primary : Color(nsColor: .windowBackgroundColor))
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Capsule().fill(subscribed ? Color.primary.opacity(0.1) : Color.primary))
        }
        .buttonStyle(.plain)
        .help(subscribed ? "이 태그 구독 해지" : "이 태그를 구독 중 탭에 모아 보기")
    }
}

private struct BoardComposeBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct BoardFeedView: View {
    @ObservedObject var model: BoardModel
    @State private var composeBottom: CGFloat = 0
    private static let topId = "board-top"
    private static let space = "board-feed"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id(Self.topId)
                    if let tag = model.filterTag {
                        BoardCommunityHeader(model: model, tag: tag)
                        Divider()
                        BoardCommunityComposeRow(model: model, tag: tag)
                        Divider()
                    } else {
                        BoardComposeRow(model: model)
                        Divider()
                    }
                    Color.clear.frame(height: 0).background(GeometryReader { geo in
                        Color.clear.preference(key: BoardComposeBottomKey.self, value: geo.frame(in: .named(Self.space)).minY)
                    })
                    list
                }
            }
            .coordinateSpace(name: Self.space)
            .onPreferenceChange(BoardComposeBottomKey.self) { composeBottom = $0 }
            .overlay(alignment: .top) {
                if model.showsNewPill, let text = BoardNewPosts.pillText(model.newCount) {
                    newPill(text) {
                        model.reload()
                        withAnimation { proxy.scrollTo(Self.topId, anchor: .top) }
                    }
                    .padding(.top, BoardNewPosts.pillTop(composeBottom: composeBottom))
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: model.showsNewPill)
        }
    }

    private func newPill(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold))
                Text(text).font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(Color(nsColor: .windowBackgroundColor))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.primary))
            .shadow(color: Color.black.opacity(0.18), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(text), 누르면 맨 위로 이동하고 새로고침")
    }

    @ViewBuilder
    private var list: some View {
        let posts = model.visiblePosts
        if posts.isEmpty {
            switch model.phase {
            case .idle, .loading:
                BoardStateView(icon: "hourglass", title: "불러오는 중이에요")
            case .failed(let text):
                BoardStateView(icon: "wifi.exclamationmark", title: "이야기를 불러오지 못했어요", detail: text) { model.reload() }
            case .loaded:
                if model.tab == .subscribed, model.filterTag == nil {
                    BoardFollowingEmpty(model: model)
                } else {
                    BoardStateView(icon: "text.bubble", title: "아직 글이 없어요", detail: "첫 글을 남겨 보세요")
                }
            }
        } else {
            ForEach(posts) { post in
                BoardPostRow(model: model, post: post)
                    .onAppear { model.loadMoreIfNeeded(current: post) }
                Divider()
            }
            if model.loadingMore {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(12)
            }
        }
    }
}

private struct BoardThreadView: View {
    @ObservedObject var model: BoardModel

    var body: some View {
        if let thread = model.thread {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        chain(thread)
                        Divider()
                        more(thread)
                    }
                }
                Divider()
                replyBar(thread.post)
            }
        }
    }

    @ViewBuilder
    private func chain(_ thread: BoardThreadState) -> some View {
        let visible = model.visibleReplies
        BoardPostRow(model: model, post: thread.post, inThread: true, lineBelow: thread.phase == .loaded ? !visible.isEmpty : false)
        switch thread.phase {
        case .idle, .loading:
            BoardStateView(icon: "hourglass", title: "답글을 불러오는 중이에요")
        case .failed(let text):
            BoardStateView(icon: "wifi.exclamationmark", title: "답글을 불러오지 못했어요", detail: text) { model.reloadThread() }
        case .loaded:
            if visible.isEmpty {
                Text("아직 답글이 없어요").font(.system(size: 12.5)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 28)
            } else {
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, reply in
                    BoardReplyRow(model: model, opTag: thread.post.author.tag, reply: reply, lineBelow: index < visible.count - 1)
                }
            }
        }
    }

    @ViewBuilder
    private func more(_ thread: BoardThreadState) -> some View {
        if thread.phase == .loaded, thread.nextCursor != nil {
            Button(thread.loadingMore ? "불러오는 중…" : "답글 더 보기") { model.loadMoreReplies() }
                .disabled(thread.loadingMore)
                .frame(maxWidth: .infinity)
                .padding(12)
        }
    }

    private func replyBar(_ post: BoardPost) -> some View {
        let count = model.replyBody.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
        return HStack(alignment: .center, spacing: 10) {
            BoardAvatar(name: model.alias.isEmpty ? "?" : model.alias, tag: model.alias, size: 28)
            TextField("\(post.author.name)님에게 답글 남기기...", text: $model.replyBody, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .lineLimit(1...4)
            if count > 0 {
                Text("\(count)/\(BoardLimits.replyChars)")
                    .font(.system(size: 11))
                    .foregroundStyle(count > BoardLimits.replyChars ? Color.red : Color.secondary)
            }
            if model.alias.isEmpty {
                Button("별칭 정하기") { model.aliasEditorOpen = true }.buttonStyle(.borderless)
            }
            Button {
                model.sendReply()
            } label: {
                Group {
                    if model.replyBusy { ProgressView().controlSize(.small) } else { Text("게시") }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(count > 0 ? Color.primary : Color.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.primary.opacity(count > 0 ? 0.16 : 0.07)))
            }
            .buttonStyle(.plain)
            .disabled(model.replyBusy)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

/// 커뮤니티 창 내용. Threads처럼 세로 피드이고 글을 누르면 답글 스레드로 들어간다.
/// 커뮤니티 글 목록을 담는 둥근 테두리 카드. 밝은 모양에서는 흰 카드, 어두운 모양에서는 창 배경보다 한 단계 밝은 카드다.
enum BoardCard {
    static let radius: CGFloat = 18
    static let fill = Color(nsColor: NSColor(name: nil) { appearance in
        guard appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua else { return .textBackgroundColor }
        var color = NSColor.windowBackgroundColor
        appearance.performAsCurrentDrawingAppearance {
            color = NSColor.windowBackgroundColor.usingColorSpace(.sRGB)?.blended(withFraction: 0.07, of: .white) ?? .windowBackgroundColor
        }
        return color
    })
    static let border = Color.primary.opacity(0.1)

    /// 카드 좌우 여백. 내비를 뺀 폭이 좁으면 8pt, 넓으면 16pt다.
    static func margin(width: CGFloat) -> CGFloat { width < 560 ? 8 : 16 }
}

/// 화면 이미지용. 이 글 모델의 화면을 스킨 상점 창 모양(왼쪽 내비 포함)으로 그린다.
struct BoardRootView: View {
    let model: BoardModel
    @StateObject private var shop = SkinShopModel(store: nil)
    @StateObject private var nav: SkinShopNav

    init(model: BoardModel) {
        self.model = model
        let made = SkinShopNav()
        made.follow(model.route)
        _nav = StateObject(wrappedValue: made)
    }

    var body: some View {
        SkinShopView(shop: shop, board: model, nav: nav, openManager: {})
            .environment(\.snapshotMode, true)
    }
}

/// 글 화면의 알림 문구와 작성창·분야 편집 시트. 스킨 상점 창 전체에 건다.
struct BoardOverlays: ViewModifier {
    @ObservedObject var model: BoardModel

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let text = model.toast {
                    Text(text)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.primary.opacity(0.88)))
                        .padding(.bottom, model.banner == nil ? 18 : 56)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.18), value: model.toast)
            .sheet(isPresented: $model.composerOpen) { BoardComposeSheet(model: model) }
            .sheet(isPresented: $model.manageTagsOpen) { BoardManageTagsSheet(model: model) }
    }
}

/// 스킨 상점 창의 글 구역. 피드·스레드·찾기·활동·개인 모음을 가운데 카드에 그린다.
struct BoardPane: View {
    @ObservedObject var model: BoardModel
    /// 내비를 뺀 폭. 카드 좌우 여백을 정한다.
    let width: CGFloat
    /// false면 화면 제목 줄을 숨긴다. 위에 나눔 선택이 있는 화면에서 쓴다. 스레드의 뒤로 줄은 늘 보인다.
    var showsHeader = true

    var body: some View {
        content
            .background(BoardCard.fill)
            .clipShape(RoundedRectangle(cornerRadius: BoardCard.radius))
            .overlay(RoundedRectangle(cornerRadius: BoardCard.radius).stroke(BoardCard.border, lineWidth: 1))
            .frame(maxWidth: 640)
            .padding(.horizontal, BoardCard.margin(width: width))
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
    }

    private var content: some View {
        VStack(spacing: 0) {
            if showsHeader || model.thread != nil {
                header
                Divider()
            }
            if model.thread != nil {
                BoardThreadView(model: model)
            } else {
                switch model.route {
                case .home, .community:
                    BoardFeedView(model: model)
                case .search:
                    BoardSearchView(model: model)
                case .activity:
                    BoardActivityView(model: model)
                case .saved, .liked, .mine:
                    BoardPersonalListView(model: model)
                }
            }
            if let text = model.banner { banner(text) }
        }
    }

    @ViewBuilder
    private var header: some View {
        if model.thread != nil {
            titleBar(title: "스레드") { model.closeThread() } trailing: {
                Button {
                    model.reloadThread()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("새로고침")
            }
        } else if case .community(let tag) = model.route {
            titleBar(title: model.community(for: tag)?.name ?? "#" + tag) { model.setFilter(nil) } trailing: {
                Button {
                    model.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("새로고침")
            }
        } else if model.route == .home {
            BoardTabBar(model: model)
        } else {
            Text(model.route.title)
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .padding(.vertical, 8)
        }
    }

    private func titleBar<Trailing: View>(title: String, back: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack {
            Button(action: back) {
                Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold)).frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.cancelAction)
            .help("뒤로")
            .accessibilityLabel("뒤로")
            Spacer()
            Text(title).font(.system(size: 15, weight: .semibold))
            Spacer()
            trailing().frame(width: 28, height: 28)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func banner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.orange)
            Text(text).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                model.banner = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.orange.opacity(0.14))
    }
}

/// 화면 이미지용 보조. 서버 없이 이미지 캐시를 채우고 작성창만 따로 그린다.
@MainActor
enum BoardSnapshotSupport {
    static func primeImage(_ image: NSImage, path: String) {
        BoardImageCache.shared.store(image, for: path)
    }

    static func composeSheet(model: BoardModel) -> some View {
        BoardComposeSheet(model: model)
    }
}
