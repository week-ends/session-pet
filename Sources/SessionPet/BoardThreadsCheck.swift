import Foundation

/// 커뮤니티 사이드 내비·저장됨·활동·커뮤니티 점검. `BoardCheck.run()`이 함께 부른다. 서버에 연결하지 않는다.
enum BoardThreadsCheck {
    static let postJSON = """
    {"id":1795000000000123,"author":{"name":"모카","tag":"a1b2c3"},"body":"본문","createdAt":"2026-11-20T06:26:10Z","tags":["기능제안"],"images":[],
     "replyCount":1,"likeCount":0,"liked":false,"saved":true,"mine":false,"community":{"name":"기능제안","emoji":"💡"}}
    """

    static let activityJSON = """
    {"items":[
      {"kind":"reply","at":"2026-11-20T07:00:00Z","target":{"type":"post","id":"1795000000000123"},"count":1,"actor":{"name":"라떼","tag":"d4e5f6"},"preview":"좋아요"},
      {"kind":"skin_install","at":"2026-11-19T00:00:00Z","target":{"type":"skin","id":"neko-blue"},"count":3}
    ],"next":"2026-11-19T00:00:00Z"}
    """

    static let pulseJSON = #"{"newPosts":{"count":4,"latestId":1795000000000999,"byTag":{"기능제안":3,"버그":1}},"activity":97}"#

    static let communityJSON = #"{"tag":"기능제안","official":true,"name":"기능제안","emoji":"💡","description":"펫에 바라는 기능을 적어 주세요","posts":12,"posts30":5,"subscribed":true}"#

    @MainActor
    static func run(_ expect: (String, Bool) -> Void) {
        let decoder = JSONDecoder()
        let post = try? decoder.decode(BoardPost.self, from: Data(postJSON.utf8))
        expect("저장·내 글·커뮤니티 필드 디코딩", post?.saved == true && post?.mine == false && post?.community == BoardCommunityBadge(name: "기능제안", emoji: "💡"))
        let old = try? decoder.decode(BoardPost.self, from: Data(#"{"id":1,"author":{"name":"a","tag":"b"},"body":"c","createdAt":"d","tags":[],"images":[],"replyCount":0,"likeCount":0,"liked":false}"#.utf8))
        expect("새 필드가 없는 종전 응답도 디코딩", old != nil && old?.saved == nil && old?.community == nil)

        let activity = try? decoder.decode(BoardActivityPage.self, from: Data(activityJSON.utf8))
        expect("활동 디코딩", activity?.items.count == 2 && activity?.next == "2026-11-19T00:00:00Z")
        let reply = activity?.items.first
        expect("답글 활동은 글 id로 이어짐", reply?.postId == 1_795_000_000_000_123 && reply?.isBoard == true)
        expect("스킨 활동은 커뮤니티 묶음이 아님", activity?.items.last?.isBoard == false && activity?.items.last?.postId == nil)
        expect("활동 문구", reply.map(BoardActivityText.line) == "라떼 #d4e5f6님이 답글을 남겼어요" && activity.map { BoardActivityText.line($0.items[1]) } == "내 스킨 neko-blue를 3곳에서 받았어요")
        expect("본 적 없으면 모두 새 줄", reply.map { BoardActivityText.isNew($0, seenAt: nil) } == true)
        expect("본 시각 이후만 새 줄", reply.map { BoardActivityText.isNew($0, seenAt: "2026-11-20T07:00:00Z") } == false && reply.map { BoardActivityText.isNew($0, seenAt: "2026-11-20T06:00:00Z") } == true)

        let pulse = try? decoder.decode(BoardPulse.self, from: Data(pulseJSON.utf8))
        expect("새 소식 디코딩", pulse?.newPosts.byTag["기능제안"] == 3 && pulse?.activity == 97)
        expect("메뉴 숫자는 새 글과 활동의 합이고 99에서 멈춤", pulse?.total == 99)
        let query = BoardQuery.pulse(tags: ["기능제안", "버그"], afters: [10, 20], activitySince: "2026-11-20T00:00:00Z")
        expect("새 소식 질의는 태그마다 기준 id를 같은 순서로", query.first { $0.name == "after" }?.value == "10,20" && query.first { $0.name == "tags" }?.value == "기능제안,버그" && query.contains { $0.name == "activitySince" })
        expect("구독 태그가 없으면 태그 질의를 빼고 보냄", BoardQuery.pulse(tags: [], afters: [], activitySince: nil).isEmpty)
        expect("인기순만 sort 질의를 붙임", BoardQuery.feed(tags: ["a"], cursor: nil, sort: .popular).contains { $0.name == "sort" && $0.value == "popular" } && !BoardQuery.feed(tags: ["a"], cursor: nil, sort: .latest).contains { $0.name == "sort" })

        let info = try? decoder.decode(BoardCommunityInfo.self, from: Data(communityJSON.utf8))
        expect("커뮤니티 머리 숫자 줄(구독자 수 없으면 뺌)", info.map(BoardCommunityLabel.stats) == "글 12개 · 최근 30일 5개")
        expect("지정 커뮤니티는 이모지와 이름, 그 밖은 #태그", BoardCommunityLabel.text(tag: "기능제안", badge: BoardCommunityBadge(name: "기능제안", emoji: "💡")) == "💡 기능제안" && BoardCommunityLabel.text(tag: "macos", badge: nil) == "#macos")
        expect("서버 분야 이름이 없으면 기능제안은 앱 기본 이름 의견, 서버 이름이 오면 그것이 우선", BoardCommunityLabel.text(tag: "기능제안", badge: nil) == "💡 의견" && BoardCommunityLabel.text(tag: "기능제안", badge: BoardCommunityBadge(name: "건의", emoji: "📮")) == "📮 건의")

        expect("작성자 배지는 같은 작성자 표시일 때만", BoardAuthorBadge.show(replyTag: "a1b2c3", postTag: "a1b2c3") && !BoardAuthorBadge.show(replyTag: "d4e5f6", postTag: "a1b2c3") && !BoardAuthorBadge.show(replyTag: "a1b2c3", postTag: nil))
        expect("작성자 표시는 설치 키 해시 앞 6자", BoardIdentity.authorTag(of: "k").count == 6 && BoardIdentity.authorTag(of: "k") == BoardIdentity.authorTag(of: "k") && BoardIdentity.authorTag(of: "k") != BoardIdentity.authorTag(of: "j"))

        expect("760pt 미만이면 아이콘 열", SideNavLayout.compact(windowWidth: 759, userCollapsed: false) && !SideNavLayout.compact(windowWidth: 760, userCollapsed: false))
        expect("넓어도 접으면 아이콘 열", SideNavLayout.compact(windowWidth: 1200, userCollapsed: true))
        expect("내비 폭 200/64", SideNavLayout.width(compact: false) == 200 && SideNavLayout.width(compact: true) == 64)
        expect("내비 접근성 문구에 숫자 포함", SideNavLayout.accessibilityLabel(SideNavItem(id: "a", title: "활동", icon: .symbol("bell"), badge: 120)) == "활동, 새 소식 99+개")
        expect("배지 숫자 문구", BoardBadge.text(0) == nil && BoardBadge.text(5) == "5" && BoardBadge.text(100) == "99+")
        let wide = BoardSingleImageLayout.size(width: 480, ratio: 640.0 / 380.0)
        expect("가로 이미지는 폭을 채우고 비율대로 높이", abs(wide.width - 480) < 0.5 && abs(wide.height - 285) < 0.5)
        let tall = BoardSingleImageLayout.size(width: 480, ratio: 400.0 / 800.0)
        expect("세로 이미지는 높이 320pt에서 멈추고 폭을 줄임", tall.height == 320 && tall.width == 160)
        expect("새 글 알약은 글쓰기 줄 아래, 스크롤하면 맨 위", BoardNewPosts.pillTop(composeBottom: 70) == 80 && BoardNewPosts.pillTop(composeBottom: -300) == 10)
        expect("내비 id와 화면이 서로 바뀜", [BoardRoute.home, .search, .activity, .saved, .liked, .mine, .community("버그")].allSatisfy { BoardNav.route($0.navId) == $0 } && BoardNav.route("upload") == nil)

        expect("첫 동기화는 서버 목록 뒤에 기기 목록을 합침", BoardSubscriptionSync.merged(server: ["버그"], device: ["기능제안", "버그"], firstSync: true) == ["버그", "기능제안"])
        expect("이후 동기화는 서버 목록을 따름", BoardSubscriptionSync.merged(server: ["버그"], device: ["기능제안"], firstSync: false) == ["버그"])
        expect("첫 동기화 때 서버에 없는 태그만 올림", BoardSubscriptionSync.uploads(server: ["버그"], device: ["기능제안", "버그"]) == ["기능제안"])

        let suite = "SessionPetBoardThreadsCheck-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            expect("임시 설정 저장소", false)
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = BoardSettings(defaults: defaults)
        settings.markSeen(500)
        expect("커뮤니티별 기준은 처음에 종전 기준을 복사", settings.seenId(tag: "버그") == 500)
        settings.markSeen(tag: "버그", id: 700)
        settings.markSeen(tag: "버그", id: 600)
        expect("커뮤니티별 기준은 뒤로 가지 않음", settings.seenId(tag: "버그") == 700 && settings.seenId(tag: "질문") == 500)
        expect("활동 기준은 처음에 없음", settings.activitySeenAt == nil)
        settings.markActivitySeen("2026-11-20T07:00:00Z")
        settings.markActivitySeen("2026-11-19T00:00:00Z")
        expect("활동 기준은 뒤로 가지 않음", settings.activitySeenAt == "2026-11-20T07:00:00Z")
        expect("활동 기준이 있으면 첫 확인 기준도 그 값", settings.activityBaseline(now: Date(timeIntervalSince1970: 1_900_000_000)) == "2026-11-20T07:00:00Z")
        let freshSuite = "SessionPetBoardThreadsCheckFresh-\(UUID().uuidString)"
        if let freshDefaults = UserDefaults(suiteName: freshSuite) {
            let fresh = BoardSettings(defaults: freshDefaults)
            let baseline = fresh.activityBaseline(now: Date(timeIntervalSince1970: 1_795_000_000))
            expect("활동 화면을 연 적 없으면 첫 확인 때 지금 시각을 기준으로 저장", baseline == "2026-11-18T11:06:40Z" && fresh.activitySeenAt == baseline)
            expect("저장한 기준은 다음 확인에도 그대로", fresh.activityBaseline(now: Date(timeIntervalSince1970: 1_796_000_000)) == baseline)
            freshDefaults.removePersistentDomain(forName: freshSuite)
        }
        settings.replaceSubscriptions([])
        expect("서버 구독이 비면 기기도 빈 목록", settings.subscribedTags.isEmpty)

        let model = BoardModel(settings: settings, fixtures: [post].compactMap { $0 })
        model.navigate(.community("기능제안"))
        expect("커뮤니티로 가면 필터가 그 태그", model.filterTag == "기능제안" && model.route == .community("기능제안"))
        model.setFilter(nil)
        expect("커뮤니티에서 뒤로 가면 들어오기 전 화면", model.route == .home && model.filterTag == nil)
        model.navigate(.saved)
        model.navigate(.community("버그"))
        model.setFilter(nil)
        expect("저장됨에서 들어간 커뮤니티의 뒤로는 저장됨", model.route == .saved)
        if let post { model.openThreadForFixture(post, replies: []) }
        model.navigate(.activity)
        expect("화면을 바꾸면 스레드를 닫음", model.thread == nil && model.route == .activity)
        if let post {
            model.setThreadsFixture(list: [post])
            model.toggleSave(post)
            expect("저장 토글은 목록 글에도 반영", model.listPosts.first?.saved == false)
        }
    }
}
