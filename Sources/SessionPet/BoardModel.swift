import AppKit
import ImageIO

/// 작성란에 붙인 이미지 한 장. `image.data`는 올릴 바이트이고 JPEG는 이미 위치 정보를 지운 것이다.
struct BoardAttachment: Identifiable {
    let id = UUID()
    var image: BoardPreparedImage
    var thumbnail: NSImage?
}

struct BoardThreadState {
    var post: BoardPost
    var replies: [BoardReply] = []
    var nextCursor: String?
    var phase: BoardModel.Phase = .loading
    var loadingMore = false
}

/// 파일과 클립보드에서 이미지를 읽는 보조 함수.
enum BoardAttachmentSource {
    /// 파일 크기를 먼저 보고 5MB를 넘으면 읽지 않는다.
    static func read(_ url: URL) -> Result<Data, CommunityApiError> {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > BoardLimits.imageBytes {
            return .failure(CommunityApiError(status: 0, code: nil, text: "이미지는 한 장에 5MB까지예요"))
        }
        guard let data = try? Data(contentsOf: url) else {
            return .failure(CommunityApiError(status: 0, code: nil, text: "파일을 읽지 못했어요"))
        }
        return .success(data)
    }

    /// 클립보드의 이미지 파일과 이미지 데이터. 스크린샷처럼 TIFF로 들어온 것은 PNG로 바꾼다.
    static func clipboardImages(_ pb: NSPasteboard = .general) -> (files: [URL], blobs: [Data]) {
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let imageURLs = urls.filter { ["png", "jpg", "jpeg", "gif", "webp"].contains($0.pathExtension.lowercased()) }
        if !imageURLs.isEmpty { return (imageURLs, []) }
        let types = ["public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp"].map { NSPasteboard.PasteboardType($0) }
        for type in types {
            if let data = pb.data(forType: type) { return ([], [data]) }
        }
        if let tiff = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            return ([], [png])
        }
        return ([], [])
    }

    static func thumbnail(_ data: Data, maxPixel: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

/// 커뮤니티 창의 상태. 피드 탭, 태그 페이지, 글 하나의 답글 스레드, 작성창, 태그 구독을 함께 들고 있다.
/// `fixtures`를 주면 서버에 연결하지 않고 그 글로만 동작한다(점검과 화면 이미지용).
@MainActor
final class BoardModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        case failed(String)
        case loaded
    }

    private let settings: BoardSettings
    private let fixtureMode: Bool
    private let key: String
    private var generation = 0
    private var threadGeneration = 0
    private var likeBusy = Set<Int>()
    private var pendingAttachments = 0
    private var toastToken = 0
    private var pollTask: Task<Void, Never>?

    @Published private(set) var tab: BoardTab = BoardFeedRules.defaultTab
    /// 값이 있으면 그 태그의 태그 페이지를 보고 있다.
    @Published private(set) var filterTag: String?
    @Published private(set) var posts: [BoardPost] = []
    @Published private(set) var nextCursor: String?
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var loadingMore = false
    @Published private(set) var subscribed: [String]
    @Published private(set) var popularTags: [String] = []
    @Published private(set) var tagCounts: [String: Int] = [:]
    @Published private(set) var newCount = 0
    @Published private(set) var alias: String
    @Published private(set) var reported: Set<String>
    @Published private(set) var thread: BoardThreadState?
    @Published var banner: String?
    @Published var aliasEditorOpen = false
    @Published var composerOpen = false
    @Published var manageTagsOpen = false
    @Published private(set) var toast: String?

    @Published var composeBody = ""
    @Published var composeTags: [String] = [BoardLimits.defaultSubscription]
    @Published var composeTagInput = ""
    @Published private(set) var attachments: [BoardAttachment] = []
    @Published private(set) var composeBusy = false
    @Published private(set) var attachBusy = false

    @Published var replyBody = ""
    @Published private(set) var replyBusy = false

    @Published private(set) var route: BoardRoute = .home
    @Published private(set) var listPosts: [BoardPost] = []
    @Published private(set) var listNext: String?
    @Published private(set) var listPhase: Phase = .idle
    @Published private(set) var listLoadingMore = false
    @Published private(set) var activityItems: [BoardActivityItem] = []
    @Published private(set) var activityNext: String?
    @Published private(set) var activityPhase: Phase = .idle
    @Published private(set) var activitySeenBefore: String?
    @Published private(set) var activityCount = 0
    @Published private(set) var communities: [BoardCommunity] = []
    @Published private(set) var communityInfo: BoardCommunityInfo?
    @Published private(set) var communitySort: BoardSort = .latest
    @Published private(set) var communityNew: [String: Int] = [:]
    /// 이 설치로 쓴 글의 작성자 표시. 작성 줄 아바타에 쓴다.
    let myTag: String
    private var routeBeforeCommunity: BoardRoute = .home
    private var saveBusy = Set<Int>()
    private var listGeneration = 0

    init(settings: BoardSettings = BoardSettings(), fixtures: [BoardPost]? = nil) {
        self.settings = settings
        fixtureMode = fixtures != nil
        key = settings.installKey()
        myTag = BoardIdentity.authorTag(of: key)
        subscribed = settings.subscribedTags
        alias = settings.alias
        reported = settings.reported
        if let fixtures {
            posts = fixtures
            phase = .loaded
        } else {
            newCount = BoardNewPosts.capped(BoardWatcher.shared.unseen)
        }
    }

    var visiblePosts: [BoardPost] {
        if filterTag != nil, communitySort == .popular { return posts.filter { !reported.contains("p\($0.id)") } }
        return BoardFeedRules.visible(posts: posts, tab: tab, filter: filterTag, subscribed: subscribed, reported: reported)
    }

    /// 태그 페이지 머리에 보일 글 수 문구.
    func tagCountText(_ tag: String) -> String {
        BoardTagInfo.countText(tag: tag, popular: tagCounts, loaded: visiblePosts.count, hasMore: nextCursor != nil)
    }

    var showsNewPill: Bool { BoardNewPosts.showsPill(tab: tab, filter: filterTag, count: newCount) }

    var showsTabDot: Bool { filterTag == nil && BoardNewPosts.showsTabDot(tab: tab, count: newCount) }

    var visibleReplies: [BoardReply] { (thread?.replies ?? []).filter { !reported.contains("r\($0.id)") } }

    /// 필터 줄에 보여 줄 태그. 기본 태그, 구독 태그, 최근 많이 쓴 태그 순이며 중복은 뺀다.
    var suggestedTags: [String] {
        var list: [String] = []
        for tag in BoardLimits.defaultTags + subscribed + popularTags where !list.contains(tag) { list.append(tag) }
        return list
    }

    func start() {
        guard !fixtureMode else { return }
        reload()
        syncSubscriptions()
        loadCommunities()
        Task { [self] in
            if let list = try? await BoardClient.tagList(key: key) {
                popularTags = list.popular.map(\.tag)
                tagCounts = Dictionary(list.popular.map { ($0.tag, $0.count) }, uniquingKeysWith: { first, _ in first })
            }
        }
        pollTask?.cancel()
        pollTask = Task { [self] in
            await refreshNewCount()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(BoardLimits.newPillInterval * 1_000_000_000))
                if Task.isCancelled { break }
                await refreshNewCount()
            }
        }
    }

    /// 창을 닫을 때 새 글 확인을 멈춘다.
    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// 구독 커뮤니티별 마지막으로 본 글 이후 새 글 수와 활동 수를 서버에서 받아 내비 숫자와 알약에 반영한다.
    func refreshNewCount() async {
        guard !fixtureMode, BoardClient.unavailableProblem == nil else { return }
        let tags = Array(subscribed.prefix(BoardLimits.filterTags))
        let afters = tags.map { settings.seenId(tag: $0) }
        if let pulse = try? await BoardClient.pulse(tags: tags, afters: afters, activitySince: settings.activityBaseline(), key: key) {
            applyPulse(pulse)
            BoardWatcher.shared.apply(pulse)
        }
    }

    func applyPulse(_ pulse: BoardPulse) {
        newCount = BoardNewPosts.capped(pulse.newPosts.count)
        communityNew = pulse.newPosts.byTag
        activityCount = BoardNewPosts.capped(pulse.activity)
    }

    /// 점검과 화면 이미지용으로 새 글 수를 직접 넣는다.
    func setNewCountForFixture(_ count: Int) {
        newCount = BoardNewPosts.capped(count)
    }

    func showToast(_ text: String) {
        toastToken += 1
        let token = toastToken
        toast = text
        Task { [self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toastToken == token { toast = nil }
        }
    }

    func copyLink(_ post: BoardPost) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(BoardShare.postURL(id: post.id, base: CommunityStore.feedBase), forType: .string)
        showToast("링크를 복사했어요")
    }

    func isSubscribed(_ tag: String) -> Bool { subscribed.contains(tag) }

    func selectTab(_ next: BoardTab) {
        guard next != tab else { return }
        tab = next
        filterTag = nil
        resetList()
        reload()
    }

    /// 커뮤니티 페이지로 들어가거나(`tag`) 들어오기 전 화면으로 돌아간다(nil).
    func setFilter(_ tag: String?) {
        navigate(tag.map { .community($0) } ?? routeBeforeCommunity)
    }

    private func resetList() {
        guard !fixtureMode else { return }
        posts = []
        nextCursor = nil
    }

    private func failureText(_ error: Error) -> String {
        (error as? CommunityApiError)?.text ?? "알 수 없는 오류가 났어요"
    }

    /// 서버가 별칭을 거절했으면 별칭 입력창을 열어 바로 고치게 한다.
    private func openAliasEditorIfReserved(_ error: Error) {
        if (error as? CommunityApiError)?.code == BoardClient.reservedNameCode { aliasEditorOpen = true }
    }

    private func isCancelled(_ error: Error) -> Bool {
        (error as? CommunityApiError)?.code == "cancelled"
    }

    func reload() {
        generation += 1
        let gen = generation
        loadingMore = false
        guard !fixtureMode else { return }
        guard let tags = BoardScope.tags(tab: tab, filter: filterTag, subscribed: subscribed) else {
            posts = []
            nextCursor = nil
            phase = .loaded
            return
        }
        phase = .loading
        Task { [self] in
            do {
                let page = try await BoardClient.feed(tags: tags, cursor: nil, sort: feedSort, key: key)
                guard gen == generation else { return }
                posts = page.posts
                nextCursor = page.nextCursor
                phase = .loaded
                markSubscriptionSeen()
            } catch {
                guard gen == generation, !isCancelled(error) else { return }
                if posts.isEmpty {
                    phase = .failed(failureText(error))
                } else {
                    phase = .loaded
                    banner = failureText(error)
                }
            }
        }
    }

    private var feedSort: BoardSort { filterTag == nil ? .latest : communitySort }

    private func markSubscriptionSeen() {
        if let tag = filterTag {
            guard communitySort == .latest, let first = posts.first else { return }
            settings.markSeen(tag: tag, id: first.id)
            communityNew[tag] = nil
            return
        }
        guard tab == .subscribed else { return }
        if let first = posts.first {
            settings.markSeen(first.id)
            for tag in subscribed { settings.markSeen(tag: tag, id: first.id) }
        }
        BoardWatcher.shared.clear()
        newCount = 0
        communityNew = [:]
    }

    func loadMoreIfNeeded(current post: BoardPost) {
        guard post.id == posts.last?.id else { return }
        loadMore()
    }

    func loadMore() {
        guard let cursor = nextCursor, !loadingMore, phase == .loaded,
              let tags = BoardScope.tags(tab: tab, filter: filterTag, subscribed: subscribed) else { return }
        loadingMore = true
        let gen = generation
        Task { [self] in
            do {
                let page = try await BoardClient.feed(tags: tags, cursor: cursor, sort: feedSort, key: key)
                guard gen == generation else { return }
                let known = Set(posts.map(\.id))
                posts.append(contentsOf: page.posts.filter { !known.contains($0.id) })
                nextCursor = page.nextCursor
                loadingMore = false
            } catch {
                guard gen == generation else { return }
                loadingMore = false
                if !isCancelled(error) { banner = failureText(error) }
            }
        }
    }

    func openThread(_ post: BoardPost) {
        threadGeneration += 1
        replyBody = ""
        thread = BoardThreadState(post: post)
        loadThread(after: nil)
    }

    func closeThread() {
        threadGeneration += 1
        thread = nil
    }

    func reloadThread() {
        guard let current = thread else { return }
        thread = BoardThreadState(post: current.post)
        loadThread(after: nil)
    }

    func loadMoreReplies() {
        guard let current = thread, let cursor = current.nextCursor, !current.loadingMore else { return }
        thread?.loadingMore = true
        loadThread(after: cursor)
    }

    private func loadThread(after: String?) {
        guard let id = thread?.post.id else { return }
        let gen = threadGeneration
        Task { [self] in
            do {
                let page = try await BoardClient.thread(id: id, after: after, key: key)
                guard gen == threadGeneration, thread?.post.id == id else { return }
                var next = thread
                next?.post = page.post
                let known = Set((next?.replies ?? []).map(\.id))
                next?.replies.append(contentsOf: page.replies.filter { !known.contains($0.id) })
                next?.nextCursor = page.nextCursor
                next?.phase = .loaded
                next?.loadingMore = false
                thread = next
                syncPost(page.post)
            } catch {
                guard gen == threadGeneration, !isCancelled(error) else { return }
                if after == nil {
                    thread?.phase = .failed(failureText(error))
                } else {
                    thread?.loadingMore = false
                    banner = failureText(error)
                }
            }
        }
    }

    private func syncPost(_ post: BoardPost) {
        if let index = posts.firstIndex(where: { $0.id == post.id }) { posts[index] = post }
        if let index = listPosts.firstIndex(where: { $0.id == post.id }) { listPosts[index] = post }
    }

    private func mutatePost(_ id: Int, _ change: (inout BoardPost) -> Void) {
        if let index = posts.firstIndex(where: { $0.id == id }) { change(&posts[index]) }
        if let index = listPosts.firstIndex(where: { $0.id == id }) { change(&listPosts[index]) }
        if thread?.post.id == id { change(&thread!.post) }
    }

    func toggleLike(_ post: BoardPost) {
        guard !likeBusy.contains(post.id) else { return }
        likeBusy.insert(post.id)
        let target = !post.liked
        mutatePost(post.id) {
            $0.liked = target
            $0.likeCount = max(0, $0.likeCount + (target ? 1 : -1))
        }
        Task { [self] in
            defer { likeBusy.remove(post.id) }
            do {
                let result = try await BoardClient.like(postId: post.id, liked: target, key: key)
                mutatePost(post.id) {
                    $0.liked = result.liked
                    $0.likeCount = result.likeCount
                }
            } catch {
                mutatePost(post.id) {
                    $0.liked = !target
                    $0.likeCount = max(0, $0.likeCount + (target ? -1 : 1))
                }
                banner = failureText(error)
            }
        }
    }

    func report(post: BoardPost) {
        sendReport(replyKind: false, id: post.id)
    }

    func report(reply: BoardReply) {
        sendReport(replyKind: true, id: reply.id)
    }

    private func sendReport(replyKind: Bool, id: Int) {
        let mark = (replyKind ? "r" : "p") + String(id)
        Task { [self] in
            do {
                let result = try await BoardClient.report(replyKind: replyKind, id: id, key: key)
                settings.markReported(mark)
                reported = settings.reported
                banner = result.hidden ? "신고가 모여 \(replyKind ? "답글" : "글")을 숨겼어요" : "신고했어요. 이 \(replyKind ? "답글" : "글")은 이 기기에서 더 보이지 않아요"
                if !replyKind, thread?.post.id == id { closeThread() }
            } catch {
                banner = failureText(error)
            }
        }
    }

    /// 구독을 켜고 끈다. 구독 중 탭은 바로 다시 거르고 서버에서도 다시 받는다.
    func toggleSubscription(_ tag: String) {
        if subscribed.contains(tag) {
            subscribed = settings.unsubscribe(tag)
        } else if subscribed.count >= BoardLimits.filterTags {
            banner = "구독 태그는 \(BoardLimits.filterTags)개까지 담을 수 있어요"
            return
        } else {
            subscribed = settings.subscribe(tag)
            newCount = 0
        }
        if tab == .subscribed, filterTag == nil, route == .home { reload() }
        if communityInfo?.tag == tag { communityInfo?.subscribed = subscribed.contains(tag) }
        guard !fixtureMode else { return }
        let on = subscribed.contains(tag)
        Task { [self] in
            do {
                _ = try await BoardClient.subscribe(tag: tag, subscribed: on, key: key)
            } catch {
                banner = failureText(error)
            }
            await refreshNewCount()
        }
    }

    /// 입력한 태그를 구독한다. 문제가 있으면 문구를 돌려주고, 구독했으면 nil이다.
    @discardableResult
    func subscribe(typed raw: String) -> String? {
        let parsed = BoardTags.parse(raw)
        if let bad = parsed.rejected.first { return "태그는 글자·숫자·_·-로 \(BoardLimits.tagChars)자까지예요: \(bad)" }
        if parsed.tags.isEmpty { return "구독할 태그를 적어 주세요" }
        for tag in parsed.tags where !subscribed.contains(tag) {
            if subscribed.count >= BoardLimits.filterTags { return "구독 태그는 \(BoardLimits.filterTags)개까지 담을 수 있어요" }
            toggleSubscription(tag)
        }
        return nil
    }

    /// 별칭을 저장한다. 문제가 있으면 문구를 돌려주고, 저장하면 nil이다.
    @discardableResult
    func saveAlias(_ raw: String) -> String? {
        let name = raw.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        let count = name.unicodeScalars.count
        if count < 1 || count > BoardLimits.nameChars { return "별칭은 1~\(BoardLimits.nameChars)자로 적어 주세요" }
        if name.contains(where: \.isNewline) { return "별칭은 한 줄로 적어 주세요" }
        settings.alias = name
        alias = name
        return nil
    }

    var composeBodyCount: Int { composeBody.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count }

    func commitTagInput() {
        let parsed = BoardTags.parse(composeTagInput)
        composeTagInput = ""
        for tag in parsed.tags where !composeTags.contains(tag) {
            if composeTags.count >= BoardLimits.tagsPerPost {
                banner = "태그는 \(BoardLimits.tagsPerPost)개까지 붙일 수 있어요"
                break
            }
            composeTags.append(tag)
        }
        if let bad = parsed.rejected.first {
            banner = "태그는 글자·숫자·_·-로 \(BoardLimits.tagChars)자까지예요: \(bad)"
        }
    }

    func toggleComposeTag(_ tag: String) {
        if let index = composeTags.firstIndex(of: tag) {
            composeTags.remove(at: index)
        } else if composeTags.count >= BoardLimits.tagsPerPost {
            banner = "태그는 \(BoardLimits.tagsPerPost)개까지 붙일 수 있어요"
        } else {
            composeTags.append(tag)
        }
    }

    /// 올리기 전 입력 확인. 문제가 있으면 문구를 돌려준다.
    var composeProblem: String? {
        if alias.isEmpty { return "별칭을 먼저 정해 주세요" }
        if composeBodyCount < 1 { return "내용을 적어 주세요" }
        if composeBodyCount > BoardLimits.bodyChars { return "글은 \(BoardLimits.bodyChars)자까지 적을 수 있어요" }
        if composeTags.isEmpty { return "태그를 하나 이상 붙여 주세요" }
        return nil
    }

    func attach(fileURLs: [URL]) {
        for url in fileURLs {
            attach { BoardAttachmentSource.read(url) }
        }
    }

    func attach(data: Data) {
        attach { .success(data) }
    }

    func pasteFromClipboard() {
        let found = BoardAttachmentSource.clipboardImages()
        if found.files.isEmpty, found.blobs.isEmpty {
            banner = "클립보드에 붙일 이미지가 없어요"
            return
        }
        attach(fileURLs: found.files)
        found.blobs.forEach { attach(data: $0) }
    }

    private func attach(_ load: @escaping @Sendable () -> Result<Data, CommunityApiError>) {
        if attachments.count + pendingAttachments >= BoardLimits.images {
            banner = "이미지는 한 글에 \(BoardLimits.images)장까지 붙일 수 있어요"
            return
        }
        pendingAttachments += 1
        attachBusy = true
        let existing = attachments.count + pendingAttachments - 1
        Task.detached(priority: .userInitiated) { [weak self] in
            var outcome: Result<(BoardPreparedImage, NSImage?), CommunityApiError>
            switch load() {
            case .failure(let error):
                outcome = .failure(error)
            case .success(let data):
                switch BoardImagePrep.prepare(data, existingCount: existing) {
                case .failure(let error):
                    outcome = .failure(error)
                case .success(let prepared):
                    outcome = .success((prepared, BoardAttachmentSource.thumbnail(prepared.data, maxPixel: 160)))
                }
            }
            let result = outcome
            let owner = self
            await MainActor.run { owner?.finishAttach(result) }
        }
    }

    private func finishAttach(_ result: Result<(BoardPreparedImage, NSImage?), CommunityApiError>) {
        pendingAttachments = max(0, pendingAttachments - 1)
        attachBusy = pendingAttachments > 0
        switch result {
        case .failure(let error):
            banner = error.text
        case .success(let value):
            if attachments.count >= BoardLimits.images {
                banner = "이미지는 한 글에 \(BoardLimits.images)장까지 붙일 수 있어요"
            } else {
                attachments.append(BoardAttachment(image: value.0, thumbnail: value.1))
            }
        }
    }

    func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
    }

    private func postMatchesCurrentList(_ post: BoardPost) -> Bool {
        guard let tags = BoardScope.tags(tab: tab, filter: filterTag, subscribed: subscribed) else { return false }
        return tags.isEmpty || !Set(tags).isDisjoint(with: post.tags)
    }

    /// 점검과 화면 이미지용으로 답글 스레드를 서버 없이 연다.
    func openThreadForFixture(_ post: BoardPost, replies: [BoardReply]) {
        thread = BoardThreadState(post: post, replies: replies, nextCursor: nil, phase: .loaded, loadingMore: false)
    }

    func sendPost() {
        guard !composeBusy, !attachBusy else { return }
        commitTagInput()
        if let why = composeProblem {
            banner = why
            if alias.isEmpty { aliasEditorOpen = true }
            return
        }
        composeBusy = true
        banner = nil
        let body = composeBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = composeTags
        let images = attachments.map(\.image)
        let name = alias
        Task { [self] in
            do {
                let post = try await BoardClient.createPost(alias: name, body: body, tags: tags, images: images, key: key)
                composeBusy = false
                composerOpen = false
                composeBody = ""
                composeTags = [BoardLimits.defaultSubscription]
                composeTagInput = ""
                attachments = []
                if !Set(subscribed).isDisjoint(with: post.tags) { settings.markSeen(post.id) }
                if postMatchesCurrentList(post) {
                    posts.insert(post, at: 0)
                    if phase != .loaded { phase = .loaded }
                } else {
                    banner = "글을 올렸어요. 지금 보는 목록에는 맞지 않아 보이지 않아요"
                }
            } catch {
                composeBusy = false
                banner = failureText(error)
                openAliasEditorIfReserved(error)
            }
        }
    }

    var replyProblem: String? {
        let count = replyBody.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
        if alias.isEmpty { return "별칭을 먼저 정해 주세요" }
        if count < 1 { return "내용을 적어 주세요" }
        if count > BoardLimits.replyChars { return "답글은 \(BoardLimits.replyChars)자까지 적을 수 있어요" }
        return nil
    }

    func sendReply() {
        guard !replyBusy, let current = thread else { return }
        if let why = replyProblem {
            banner = why
            if alias.isEmpty { aliasEditorOpen = true }
            return
        }
        replyBusy = true
        banner = nil
        let body = replyBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let postId = current.post.id
        let name = alias
        Task { [self] in
            do {
                let reply = try await BoardClient.reply(postId: postId, alias: name, body: body, key: key)
                replyBusy = false
                replyBody = ""
                mutatePost(postId) { $0.replyCount += 1 }
                if thread?.post.id == postId {
                    if thread?.nextCursor == nil {
                        thread?.replies.append(reply)
                    } else {
                        banner = "답글을 올렸어요. 답글 더 보기를 누르면 나와요"
                    }
                }
            } catch {
                replyBusy = false
                banner = failureText(error)
                openAliasEditorIfReserved(error)
            }
        }
    }

    /// 화면을 바꾼다. 열린 스레드는 닫는다.
    func navigate(_ next: BoardRoute) {
        if thread != nil { closeThread() }
        guard next != route else { return }
        if case .community = next {
            if case .community = route {} else { routeBeforeCommunity = route }
        }
        route = next
        if case .community(let tag) = next {
            filterTag = tag
            communitySort = .latest
            communityInfo = nil
            resetList()
            reload()
            loadCommunityInfo(tag)
            return
        }
        if filterTag != nil {
            filterTag = nil
            resetList()
            reload()
        }
        switch next {
        case .saved, .liked, .mine: loadList()
        case .activity: openActivity()
        case .search: loadCommunities()
        default: break
        }
    }

    func community(for tag: String) -> BoardCommunity? {
        communities.first { $0.tag == tag }
    }

    /// 칩과 목록에 보일 태그 이름. 운영자 지정 분야면 "이모지 이름", 아니면 "#태그"다.
    func communityLabel(_ tag: String) -> String {
        BoardCommunityLabel.text(tag: tag, badge: community(for: tag).map { BoardCommunityBadge(name: $0.name, emoji: $0.emoji) })
    }

    func setCommunitySort(_ sort: BoardSort) {
        guard sort != communitySort else { return }
        communitySort = sort
        resetList()
        reload()
    }

    private func loadCommunities() {
        guard !fixtureMode else { return }
        Task { [self] in
            if let list = try? await BoardClient.communities(key: key) { communities = list.communities }
        }
    }

    private func loadCommunityInfo(_ tag: String) {
        guard !fixtureMode else { return }
        Task { [self] in
            if let info = try? await BoardClient.community(tag: tag, key: key), filterTag == tag { communityInfo = info }
        }
    }

    private func fetchList(_ route: BoardRoute, cursor: String?) async throws -> (posts: [BoardPost], next: String?) {
        switch route {
        case .saved:
            let page = try await BoardClient.savedPosts(before: cursor, key: key)
            return (page.posts, page.next)
        case .liked:
            let page = try await BoardClient.likedPosts(before: cursor, key: key)
            return (page.posts, page.next)
        default:
            let page = try await BoardClient.myPosts(cursor: cursor, key: key)
            return (page.posts, page.nextCursor)
        }
    }

    private func loadList() {
        listGeneration += 1
        let gen = listGeneration
        listLoadingMore = false
        guard !fixtureMode else { return }
        listPosts = []
        listNext = nil
        listPhase = .loading
        let current = route
        Task { [self] in
            do {
                let page = try await fetchList(current, cursor: nil)
                guard gen == listGeneration else { return }
                listPosts = page.posts.filter { !reported.contains("p\($0.id)") }
                listNext = page.next
                listPhase = .loaded
            } catch {
                guard gen == listGeneration, !isCancelled(error) else { return }
                listPhase = .failed(failureText(error))
            }
        }
    }

    func loadMoreList() {
        guard let cursor = listNext, !listLoadingMore, listPhase == .loaded, route.isPersonalList, !fixtureMode else { return }
        listLoadingMore = true
        let gen = listGeneration
        let current = route
        Task { [self] in
            do {
                let page = try await fetchList(current, cursor: cursor)
                guard gen == listGeneration else { return }
                let known = Set(listPosts.map(\.id))
                listPosts.append(contentsOf: page.posts.filter { !known.contains($0.id) && !reported.contains("p\($0.id)") })
                listNext = page.next
                listLoadingMore = false
            } catch {
                guard gen == listGeneration else { return }
                listLoadingMore = false
                if !isCancelled(error) { banner = failureText(error) }
            }
        }
    }

    /// 활동 화면을 연다. 열기 전 기준 시각을 남겨 새 줄을 표시하고, 받은 가장 새 줄의 시각을 읽음 기준으로 저장한다.
    private func openActivity() {
        activitySeenBefore = settings.activitySeenAt
        guard !fixtureMode else { return }
        activityItems = []
        activityNext = nil
        activityPhase = .loading
        Task { [self] in
            do {
                let page = try await BoardClient.activity(before: nil, key: key)
                guard route == .activity else { return }
                activityItems = page.items
                activityNext = page.next
                activityPhase = .loaded
                if let newest = page.items.map(\.at).max() { settings.markActivitySeen(newest) }
                activityCount = 0
                BoardWatcher.shared.clearActivity()
            } catch {
                guard !isCancelled(error) else { return }
                activityPhase = .failed(failureText(error))
            }
        }
    }

    func loadMoreActivity() {
        guard let cursor = activityNext, !fixtureMode else { return }
        activityNext = nil
        Task { [self] in
            do {
                let page = try await BoardClient.activity(before: cursor, key: key)
                activityItems.append(contentsOf: page.items)
                activityNext = page.next
            } catch {
                activityNext = cursor
                banner = failureText(error)
            }
        }
    }

    /// 저장을 켜고 끈다. 화면을 먼저 바꾸고 서버가 거절하면 되돌린다.
    func toggleSave(_ post: BoardPost) {
        guard !saveBusy.contains(post.id) else { return }
        let target = post.saved != true
        mutatePost(post.id) { $0.saved = target }
        guard !fixtureMode else { return }
        saveBusy.insert(post.id)
        Task { [self] in
            defer { saveBusy.remove(post.id) }
            do {
                let result = try await BoardClient.save(postId: post.id, saved: target, key: key)
                mutatePost(post.id) { $0.saved = result.saved }
                showToast(result.saved ? "저장했어요" : "저장을 취소했어요")
            } catch {
                mutatePost(post.id) { $0.saved = !target }
                banner = failureText(error)
            }
        }
    }

    /// 활동 줄처럼 글 id만 알 때 스레드를 연다.
    func openThread(id: Int) {
        if let post = (posts + listPosts).first(where: { $0.id == id }) {
            openThread(post)
            return
        }
        guard !fixtureMode else { return }
        threadGeneration += 1
        let gen = threadGeneration
        Task { [self] in
            do {
                let page = try await BoardClient.thread(id: id, after: nil, key: key)
                guard gen == threadGeneration else { return }
                replyBody = ""
                thread = BoardThreadState(post: page.post, replies: page.replies, nextCursor: page.nextCursor, phase: .loaded, loadingMore: false)
            } catch {
                guard !isCancelled(error) else { return }
                banner = failureText(error)
            }
        }
    }

    /// 기기 구독 목록을 서버와 맞춘다. 처음 한 번은 기기 목록을 서버에 올려 합치고, 이후에는 서버 목록을 따른다.
    private func syncSubscriptions() {
        guard !fixtureMode else { return }
        Task { [self] in
            guard let list = try? await BoardClient.subscriptions(key: key) else { return }
            let server = list.subscriptions.filter { $0.kind == "tag" }.map(\.target)
            let first = !settings.subscriptionsSynced
            if first {
                for tag in BoardSubscriptionSync.uploads(server: server, device: settings.subscribedTags) {
                    guard (try? await BoardClient.subscribe(tag: tag, subscribed: true, key: key)) != nil else { return }
                }
            }
            let merged = BoardSubscriptionSync.merged(server: server, device: settings.subscribedTags, firstSync: first)
            settings.replaceSubscriptions(merged)
            settings.subscriptionsSynced = true
            if merged != subscribed {
                subscribed = merged
                if tab == .subscribed, route == .home { reload() }
            }
            await refreshNewCount()
        }
    }

    /// 지금 화면을 처음부터 다시 받는다.
    func reloadRoute() {
        switch route {
        case .saved, .liked, .mine: loadList()
        case .activity: openActivity()
        case .search: loadCommunities()
        default: reload()
        }
    }

    /// 점검과 화면 이미지용으로 새 화면들의 상태를 서버 없이 넣는다.
    func setThreadsFixture(communities: [BoardCommunity]? = nil, info: BoardCommunityInfo? = nil, list: [BoardPost]? = nil,
                           activity: [BoardActivityItem]? = nil, activitySeenBefore: String? = nil,
                           communityNew: [String: Int]? = nil, activityCount: Int? = nil) {
        if let communities { self.communities = communities }
        if let info { communityInfo = info }
        if let list {
            listPosts = list
            listPhase = .loaded
        }
        if let activity {
            activityItems = activity
            activityPhase = .loaded
            self.activitySeenBefore = activitySeenBefore
        }
        if let communityNew { self.communityNew = communityNew }
        if let activityCount { self.activityCount = activityCount }
    }
}
