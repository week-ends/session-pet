import SwiftUI

/// 답글 작성자 표시 규칙. 글쓴이와 같은 설치에서 쓴 답글이면 "작성자" 배지를 붙인다.
enum BoardAuthorBadge {
    static func show(replyTag: String, postTag: String?) -> Bool {
        guard let postTag else { return false }
        return replyTag == postTag
    }
}

/// 글 머리의 커뮤니티 표시. 지정 커뮤니티는 이모지와 이름, 그 밖의 태그는 "#태그"다.
enum BoardCommunityLabel {
    /// 서버가 분야 이름을 주지 않을 때 앱이 쓰는 기본 표시. 서버 값이 있으면 그것이 우선한다.
    static let fallbacks: [String: BoardCommunityBadge] = ["기능제안": BoardCommunityBadge(name: "의견", emoji: "💡")]

    static func text(tag: String, badge: BoardCommunityBadge?) -> String {
        guard let shown = badge ?? fallbacks[tag] else { return "#" + tag }
        return "\(shown.emoji) \(shown.name)"
    }

    /// 커뮤니티 머리의 숫자 줄. 구독자는 서버가 3명 이상일 때만 준다.
    static func stats(_ info: BoardCommunityInfo) -> String {
        var parts = ["글 \(info.posts)개", "최근 30일 \(info.posts30)개"]
        if let subscribers = info.subscribers { parts.append("구독 \(subscribers)명") }
        return parts.joined(separator: " · ")
    }
}

/// 스킨 상점 창 내비의 글 쪽 항목. 구독한 분야 줄과 내비 id 해석이다.
enum BoardNav {
    /// 구독한 분야 줄. 새 글 수는 흐린 숫자로 붙인다.
    @MainActor
    static func communityItems(_ model: BoardModel) -> [SideNavItem] {
        model.subscribed.map { tag -> SideNavItem in
            let official = model.community(for: tag)
            return SideNavItem(id: BoardRoute.community(tag).navId, title: official?.name ?? "#" + tag,
                               icon: official.map { .emoji($0.emoji) } ?? .symbol("number"),
                               badge: model.communityNew[tag] ?? 0, badgeStyle: .muted)
        }
    }

    /// 내비 id를 글 화면으로 바꾼다. 글 화면이 아니면 nil이다.
    static func route(_ id: String) -> BoardRoute? {
        let fixed: [BoardRoute] = [.home, .search, .activity, .saved, .liked, .mine]
        if let found = fixed.first(where: { $0.navId == id }) { return found }
        let prefix = "community:"
        if id.hasPrefix(prefix) { return .community(String(id.dropFirst(prefix.count))) }
        return nil
    }
}

/// 개인 모음 화면의 빈 목록 문구.
enum BoardPersonalText {
    static func empty(_ route: BoardRoute) -> String {
        switch route {
        case .saved: return "저장한 글이 없어요. 글 아래 책갈피를 누르면 여기에 모여요"
        case .liked: return "좋아요한 글이 없어요. 마음에 드는 글에 좋아요를 눌러 보세요"
        case .mine: return "아직 쓴 글이 없어요. 새 글로 첫 글을 남겨 보세요"
        default: return ""
        }
    }
}

/// 저장됨·좋아요·내 글 목록.
struct BoardPersonalListView: View {
    @ObservedObject var model: BoardModel

    var body: some View {
        switch model.listPhase {
        case .loading, .idle:
            BoardStateView(icon: "hourglass", title: "불러오는 중이에요")
        case .failed(let text):
            BoardStateView(icon: "wifi.exclamationmark", title: "불러오지 못했어요", detail: text) { model.reloadRoute() }
        case .loaded:
            if model.listPosts.isEmpty {
                Text(BoardPersonalText.empty(model.route))
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.listPosts) { post in
                            BoardPostRow(model: model, post: post)
                                .onAppear { if post.id == model.listPosts.last?.id { model.loadMoreList() } }
                            Divider()
                        }
                        if model.listLoadingMore { ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(14) }
                    }
                }
            }
        }
    }
}

/// 활동 화면. 커뮤니티(답글·좋아요)과 스킨(좋아요·받기) 묶음으로 나누고, 마지막으로 연 뒤 생긴 줄에 파란 점을 둔다.
struct BoardActivityView: View {
    @ObservedObject var model: BoardModel

    var body: some View {
        switch model.activityPhase {
        case .loading, .idle:
            BoardStateView(icon: "hourglass", title: "불러오는 중이에요")
        case .failed(let text):
            BoardStateView(icon: "wifi.exclamationmark", title: "불러오지 못했어요", detail: text) { model.reloadRoute() }
        case .loaded:
            if model.activityItems.isEmpty {
                Text("아직 새 소식이 없어요. 내 글에 답글이나 좋아요가 달리면 여기에 보여요")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        group(ShopNav.feedTitle, model.activityItems.filter(\.isBoard))
                        group("스킨", model.activityItems.filter { !$0.isBoard })
                        if model.activityNext != nil {
                            Button("더 보기") { model.loadMoreActivity() }.buttonStyle(.borderless).frame(maxWidth: .infinity).padding(14)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ items: [BoardActivityItem]) -> some View {
        if !items.isEmpty {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 4)
            ForEach(items) { item in
                row(item)
                Divider().padding(.leading, 52)
            }
        }
    }

    private func row(_ item: BoardActivityItem) -> some View {
        let fresh = BoardActivityText.isNew(item, seenAt: model.activitySeenBefore)
        return Button {
            if let id = item.postId { model.openThread(id: id) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: BoardActivityText.icon(item))
                    .font(.system(size: 14))
                    .foregroundStyle(item.kind == "reply" ? Color.accentColor : Color.pink)
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(BoardActivityText.line(item)).font(.system(size: 13.5, weight: fresh ? .semibold : .regular))
                    if item.kind == "reply", let preview = item.preview {
                        Text(verbatim: preview).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Text(BoardTime.relative(item.at)).font(.system(size: 12)).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                if fresh {
                    Circle().fill(Color.accentColor).frame(width: 8, height: 8).padding(.top, 6).accessibilityLabel("새 소식")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 찾기 화면. 태그 입력, 운영자 지정 커뮤니티 카드, 최근 많이 쓴 태그를 보인다.
struct BoardSearchView: View {
    @ObservedObject var model: BoardModel
    @State private var query = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("분야 이름이나 태그", text: $query)
                        .textFieldStyle(.plain)
                        .onSubmit(open)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
                if !model.communities.isEmpty {
                    Text("분야").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    ForEach(model.communities) { community in
                        card(community)
                    }
                }
                if !model.popularTags.isEmpty {
                    Text("최근 많이 쓴 태그").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    BoardFlowLayout(spacing: 8) {
                        ForEach(model.popularTags, id: \.self) { tag in
                            BoardTagChip(tag: tag, title: model.communityLabel(tag), selected: false) { model.navigate(.community(tag)) }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func open() {
        let parsed = BoardTags.parse(query)
        guard let tag = parsed.tags.first else {
            model.banner = "태그는 글자·숫자·_·-로 \(BoardLimits.tagChars)자까지예요"
            return
        }
        query = ""
        model.navigate(.community(tag))
    }

    private func card(_ community: BoardCommunity) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: community.emoji).font(.system(size: 24)).frame(width: 40, height: 40)
                .background(Circle().fill(Color.primary.opacity(0.06)))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: community.name).font(.system(size: 14, weight: .semibold))
                Text(verbatim: community.description).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
                Text("최근 30일 글 \(community.posts30)개").font(.system(size: 11.5)).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            BoardSubscribeButton(subscribed: model.isSubscribed(community.tag)) { model.toggleSubscription(community.tag) }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.1)))
        .contentShape(Rectangle())
        .onTapGesture { model.navigate(.community(community.tag)) }
    }
}

/// 커뮤니티 페이지 머리. 이모지, 이름, 설명, 숫자, 구독 버튼, 정렬을 보인다.
struct BoardCommunityHeader: View {
    @ObservedObject var model: BoardModel
    let tag: String

    var body: some View {
        let info = model.communityInfo?.tag == tag ? model.communityInfo : nil
        let official = model.community(for: tag)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Text(verbatim: info?.emoji ?? official?.emoji ?? "#")
                    .font(.system(size: 28, weight: .semibold))
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: info?.name ?? official?.name ?? tag).font(.system(size: 19, weight: .bold)).lineLimit(1)
                    if let info {
                        Text(BoardCommunityLabel.stats(info)).font(.system(size: 12)).foregroundStyle(.secondary)
                    } else {
                        Text(model.tagCountText(tag)).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                BoardSubscribeButton(subscribed: model.isSubscribed(tag)) { model.toggleSubscription(tag) }
            }
            if let text = info?.description ?? official?.description, !text.isEmpty {
                Text(verbatim: text).font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true)
            }
            Picker("정렬", selection: Binding(get: { model.communitySort }, set: { model.setCommunitySort($0) })) {
                ForEach(BoardSort.allCases) { sort in
                    Text(sort.title).tag(sort)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 180)
        }
        .padding(16)
    }
}

/// 커뮤니티 페이지의 작성 줄. 누르면 그 커뮤니티 태그를 붙인 작성창을 연다.
struct BoardCommunityComposeRow: View {
    @ObservedObject var model: BoardModel
    let tag: String

    var body: some View {
        Button {
            model.composeTags = [tag]
            model.composerOpen = true
        } label: {
            HStack(spacing: 10) {
                BoardAvatar(name: model.alias.isEmpty ? "?" : model.alias, tag: model.myTag, size: 32)
                Text(verbatim: "\(BoardCommunityLabel.text(tag: tag, badge: model.community(for: tag).map { BoardCommunityBadge(name: $0.name, emoji: $0.emoji) }))에 글쓰기...")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
