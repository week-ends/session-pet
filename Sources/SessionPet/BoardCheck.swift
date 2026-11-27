import AppKit
import Foundation
import ImageIO

/// 커뮤니티 점검(`--check-board`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 가짜 응답 JSON과 임시 UserDefaults만 쓰고 서버에 연결하지 않으며 창을 띄우지 않는다.
enum BoardCheck {
    static let feedJSON = """
    {"posts":[
      {"id":1795000000000123,"author":{"name":"모카","tag":"a1b2c3"},"body":"스킨 검색에 초성 검색이 있으면 좋겠어요","createdAt":"2026-11-20T06:26:10Z","tags":["기능제안","스킨"],
       "images":[{"path":"board/images/0123456789abcdef.gif","type":"image/gif","width":320,"height":240,"size":123456}],"replyCount":2,"likeCount":5,"liked":true},
      {"id":1794000000000456,"author":{"name":"라떼","tag":"d4e5f6"},"body":"버그 신고","createdAt":"2026-11-19T01:00:00Z","tags":["버그"],"images":[],"replyCount":0,"likeCount":0,"liked":false}
    ],"nextCursor":"1794000000000456"}
    """

    static let threadJSON = """
    {"post":{"id":1795000000000123,"author":{"name":"모카","tag":"a1b2c3"},"body":"본문","createdAt":"2026-11-20T06:26:10Z","tags":["기능제안"],"images":[],"replyCount":1,"likeCount":0,"liked":false},
     "replies":[{"id":1795000000009999,"author":{"name":"라떼","tag":"d4e5f6"},"body":"좋아요","createdAt":"2026-11-20T07:00:00Z"}],"nextCursor":null}
    """

    @MainActor
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        let decoder = JSONDecoder()

        let feed = try? decoder.decode(BoardFeedPage.self, from: Data(BoardCheck.feedJSON.utf8))
        expect("피드 디코딩", feed != nil)
        expect("글 2건과 다음 커서", feed?.posts.count == 2 && feed?.nextCursor == "1794000000000456")
        let first = feed?.posts.first
        expect("글 필드", first?.author.name == "모카" && first?.author.tag == "a1b2c3" && first?.tags == ["기능제안", "스킨"] && first?.replyCount == 2 && first?.likeCount == 5 && first?.liked == true)
        expect("큰 id를 잃지 않음", first?.id == 1_795_000_000_000_123)
        expect("이미지 필드", first?.images.first?.isGif == true && first?.images.first?.width == 320 && first?.images.first?.path == "board/images/0123456789abcdef.gif")
        expect("마지막 페이지는 커서 없음", (try? decoder.decode(BoardFeedPage.self, from: Data(#"{"posts":[],"nextCursor":null}"#.utf8)))?.nextCursor == nil)

        let thread = try? decoder.decode(BoardThreadPage.self, from: Data(BoardCheck.threadJSON.utf8))
        expect("스레드 디코딩", thread?.post.id == 1_795_000_000_000_123 && thread?.replies.count == 1 && thread?.replies.first?.body == "좋아요" && thread?.nextCursor == nil)
        expect("글 작성 응답", (try? decoder.decode(BoardPostEnvelope.self, from: Data(("{\"post\":" + #"{"id":5,"author":{"name":"a","tag":"b"},"body":"c","createdAt":"2026-11-20T06:26:10Z","tags":["x"],"images":[],"replyCount":0,"likeCount":0,"liked":false}}"#).utf8)))?.post.id == 5)
        expect("답글 작성 응답", (try? decoder.decode(BoardReplyEnvelope.self, from: Data(#"{"reply":{"id":7,"author":{"name":"a","tag":"b"},"body":"c","createdAt":"2026-11-20T06:26:10Z"}}"#.utf8)))?.reply.id == 7)
        let statusJSON = #"{"post":{"id":9,"author":{"name":"모카","tag":"a1b2c3"},"body":"b","createdAt":"2026-11-20T06:26:10Z","tags":["기능제안"],"images":[],"replyCount":2,"likeCount":0,"liked":false,"status":"done"},"replies":[{"id":10,"author":{"name":"운영자","tag":"admin"},"body":"반영했어요","createdAt":"2026-11-21T00:00:00Z","official":true},{"id":11,"author":{"name":"운영자","tag":"d4e5f6"},"body":"흉내","createdAt":"2026-11-21T00:01:00Z","official":false}],"nextCursor":null}"#
        let withStatus = try? decoder.decode(BoardThreadPage.self, from: Data(statusJSON.utf8))
        expect("반영됨 상태와 운영자 답글 디코딩", withStatus?.post.status == "done" && withStatus?.replies.map(\.official) == [true, false])
        expect("반영됨 글은 라벨 반영됨", withStatus.map { BoardStatusLabel.text($0.post) } == "반영됨")
        expect("운영자 배지는 official 답글에만, 이름이 운영자여도 official이 아니면 없음", withStatus?.replies.map(BoardOfficialBadge.show) == [true, false] && BoardOfficialBadge.text == "운영자")
        let nullStatus = try? decoder.decode(BoardPostEnvelope.self, from: Data(#"{"post":{"id":5,"author":{"name":"a","tag":"b"},"body":"c","createdAt":"2026-11-20T06:26:10Z","tags":["x"],"images":[],"replyCount":0,"likeCount":0,"liked":false,"status":null}}"#.utf8))
        expect("status null은 라벨 없음", nullStatus != nil && nullStatus?.post.status == nil && nullStatus.flatMap { BoardStatusLabel.text($0.post) } == nil)
        expect("구버전 서버 응답(status·official 없음)은 nil이고 표시 없음", thread?.post.status == nil && thread.flatMap { BoardStatusLabel.text($0.post) } == nil
               && thread?.replies.first?.official == nil && thread?.replies.first.map(BoardOfficialBadge.show) == false)
        var unknown = withStatus?.post
        unknown?.status = "planned"
        expect("모르는 status 값은 표시하지 않음", unknown.flatMap(BoardStatusLabel.text) == nil)
        expect("새 글 수 응답", (try? decoder.decode(BoardCount.self, from: Data(#"{"count":3,"latestId":99}"#.utf8))) == BoardCount(count: 3, latestId: 99))
        expect("새 글 수 응답에 글이 없으면 latestId null", (try? decoder.decode(BoardCount.self, from: Data(#"{"count":0,"latestId":null}"#.utf8)))?.latestId == nil)
        let tagList = try? decoder.decode(BoardTagList.self, from: Data(#"{"defaults":["스킨","기능제안","질문","버그"],"popular":[{"tag":"기능제안","count":4}]}"#.utf8))
        expect("태그 목록 응답", tagList?.defaults == BoardLimits.defaultTags && tagList?.popular.first?.count == 4)
        expect("좋아요 응답", (try? decoder.decode(BoardLikeResult.self, from: Data(#"{"liked":true,"likeCount":6}"#.utf8))) == BoardLikeResult(liked: true, likeCount: 6))
        expect("신고 응답", (try? decoder.decode(BoardReportResult.self, from: Data(#"{"counted":true,"hidden":false}"#.utf8))) == BoardReportResult(counted: true, hidden: false))

        expect("태그 앞 # 제거와 소문자", BoardTags.normalize("#Bug") == "bug")
        expect("한글 태그 유지", BoardTags.normalize("기능제안") == "기능제안")
        expect("공백 든 태그 거부", BoardTags.normalize("a b") == nil)
        expect("특수문자 태그 거부", BoardTags.normalize("a!") == nil && BoardTags.normalize("a/b") == nil)
        expect("21자 태그 거부", BoardTags.normalize(String(repeating: "a", count: 21)) == nil && BoardTags.normalize(String(repeating: "a", count: 20)) != nil)
        expect("빈 태그 거부", BoardTags.normalize("") == nil && BoardTags.normalize("#") == nil)
        let parsed = BoardTags.parse("#기능제안, Bug 기능제안  a!b")
        expect("태그 입력 해석은 중복을 한 번만 남기고 순서를 지킴", parsed.tags == ["기능제안", "bug"])
        expect("형식이 틀린 조각은 따로 모음", parsed.rejected == ["a!b"])

        let subs = ["기능제안", "스킨"]
        expect("추천 탭 필터 없음은 태그 조건 없음", BoardScope.tags(tab: .recommended, filter: nil, subscribed: subs) == [])
        expect("추천 탭에서 태그 페이지를 열면 그 태그만", BoardScope.tags(tab: .recommended, filter: "버그", subscribed: subs) == ["버그"])
        expect("구독 중 탭은 구독 태그 전체", BoardScope.tags(tab: .subscribed, filter: nil, subscribed: subs) == subs)
        expect("구독 중 탭에서 태그 페이지를 열면 그 태그만", BoardScope.tags(tab: .subscribed, filter: "스킨", subscribed: subs) == ["스킨"])
        expect("구독이 없으면 구독 중 탭은 요청할 것이 없음", BoardScope.tags(tab: .subscribed, filter: nil, subscribed: []) == nil)
        expect("구독 태그는 10개까지만 요청", BoardScope.tags(tab: .subscribed, filter: nil, subscribed: (1...12).map { "t\($0)" })?.count == 10)

        let query = BoardQuery.feed(tags: ["기능제안", "스킨"], cursor: "77", limit: 20)
        expect("목록 질의", query.map(\.name) == ["tags", "cursor", "limit"] && query[0].value == "기능제안,스킨" && query[1].value == "77" && query[2].value == "20")
        expect("태그 없는 목록 질의는 tags 생략", BoardQuery.feed(tags: [], cursor: nil).map(\.name) == ["limit"])
        let countQuery = BoardQuery.count(tags: ["기능제안"], after: 12)
        expect("새 글 수 질의", countQuery.map(\.name) == ["tags", "after"] && countQuery[1].value == "12")

        let suite = "SessionPetBoardCheck-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            print("실패: 임시 설정 저장소를 만들지 못함")
            return 1
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = BoardSettings(defaults: defaults)
        expect("기본 구독은 스킨 하나", settings.subscribedTags == ["스킨"] && settings.isSubscribed("스킨"))
        expect("기본 구독 상수", BoardLimits.defaultSubscription == "스킨")
        expect("기본 태그 순서는 스킨, 기능제안, 질문, 버그", BoardLimits.defaultTags == ["스킨", "기능제안", "질문", "버그"])
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        expect("기능제안 구독 추가", settings.subscribe("기능제안", now: now) == ["스킨", "기능제안"] && settings.isSubscribed("기능제안"))
        expect("같은 태그를 두 번 구독해도 한 번", settings.subscribe("기능제안", now: now) == ["스킨", "기능제안"])
        expect("구독 해지", settings.unsubscribe("스킨") == ["기능제안"])
        expect("모두 해지하면 기본값으로 되돌아가지 않음", settings.unsubscribe("기능제안").isEmpty && settings.subscribedTags.isEmpty)
        expect("구독 목록이 저장소에 남음", defaults.stringArray(forKey: BoardSettings.subscribedKey) == [])
        expect("새 글 확인 기본값 켬", settings.checkEnabled)
        settings.checkEnabled = false
        expect("새 글 확인 끄기 저장", !settings.checkEnabled)
        let freshSeen = settings.seenId(now: now)
        expect("마지막으로 본 글이 없으면 지금 기준으로 시작", freshSeen == BoardIds.approximate(at: now))
        settings.markSeen(freshSeen + 50)
        settings.markSeen(freshSeen + 10)
        expect("마지막으로 본 글은 줄어들지 않음", settings.seenId(now: now) == freshSeen + 50)
        settings.markReported("p5")
        expect("신고한 글 기억", settings.reported == ["p5"])
        expect("별칭 기본값은 빈 문자열", settings.alias.isEmpty)

        let key = settings.installKey()
        expect("설치 키는 base64url 43자", BoardIdentity.isValid(key) && key.count == 43)
        expect("설치 키는 저장돼 다시 읽어도 같음", settings.installKey() == key)
        expect("설치 키는 매번 다른 값", BoardIdentity.makeKey() != BoardIdentity.makeKey())
        expect("잘못된 설치 키 형식 거부", !BoardIdentity.isValid("짧음") && !BoardIdentity.isValid(String(repeating: "a", count: 44)) && !BoardIdentity.isValid(String(repeating: "+", count: 43)))

        expect("메뉴 문구 새 글 없음", BoardMenu.title(unseen: 0) == "스킨 상점")
        expect("메뉴 문구 새 글 3건", BoardMenu.title(unseen: 3) == "스킨 상점 (3)")
        expect("메뉴 문구 99건 이상", BoardMenu.title(unseen: 99) == "스킨 상점 (99+)" && BoardMenu.title(unseen: 150) == "스킨 상점 (99+)")
        expect("확인 주기는 5분 이상", BoardLimits.checkInterval >= 300)

        let base = Date(timeIntervalSince1970: 1_795_000_000)
        func iso(_ ago: TimeInterval) -> String {
            let f = ISO8601DateFormatter()
            return f.string(from: base.addingTimeInterval(-ago))
        }
        expect("상대 시간 방금", BoardTime.relative(iso(20), now: base) == "방금")
        expect("상대 시간 분", BoardTime.relative(iso(5 * 60 + 5), now: base) == "5분 전")
        expect("상대 시간 시간", BoardTime.relative(iso(3 * 3600 + 5), now: base) == "3시간 전")
        expect("상대 시간 일", BoardTime.relative(iso(2 * 86_400 + 5), now: base) == "2일 전")
        expect("7일이 넘으면 날짜", BoardTime.relative(iso(10 * 86_400), now: base).hasSuffix("일") && !BoardTime.relative(iso(10 * 86_400), now: base).contains("전"))
        expect("읽지 못하는 시각은 빈 문자열", BoardTime.relative("어제", now: base).isEmpty)

        let site = URL(string: "https://example.test/")!
        expect("이미지 경로 형식 허용", BoardImagePath.url("board/images/0123456789abcdef.webp", base: site)?.absoluteString == "https://example.test/board/images/0123456789abcdef.webp")
        expect("이미지 경로 이탈 거부", BoardImagePath.url("board/images/../admin.png", base: site) == nil && BoardImagePath.url("https://evil.test/a.png", base: site) == nil && BoardImagePath.url("board/images/short.png", base: site) == nil)

        let png = makeImage(width: 8, height: 8, type: "public.png", properties: nil)
        let jpegPlain = makeImage(width: 16, height: 8, type: "public.jpeg", properties: nil)
        let gif = makeImage(width: 8, height: 8, type: "com.compuserve.gif", properties: nil)
        let webp = Data("RIFF".utf8) + Data([0x24, 0, 0, 0]) + Data("WEBPVP8 ".utf8)
        expect("PNG 형식 판정", BoardImageRules.kind(of: png) == .png)
        expect("JPEG 형식 판정", BoardImageRules.kind(of: jpegPlain) == .jpeg)
        expect("GIF 형식 판정", BoardImageRules.kind(of: gif) == .gif)
        expect("WebP 형식 판정", BoardImageRules.kind(of: webp) == .webp)
        expect("BMP·PDF·텍스트는 형식 거부", BoardImageRules.kind(of: Data("BM".utf8) + Data(count: 20)) == nil && BoardImageRules.kind(of: Data("%PDF-1.7".utf8)) == nil && BoardImageRules.kind(of: Data("hello".utf8)) == nil && BoardImageRules.kind(of: Data()) == nil)
        expect("이미지 4장까지 허용", BoardImageRules.problem(existingCount: 3, byteCount: 100, kind: .png) == nil)
        expect("이미지 5번째 거부", BoardImageRules.problem(existingCount: 4, byteCount: 100, kind: .png) != nil)
        expect("5MB 허용과 5MB 초과 거부", BoardImageRules.problem(existingCount: 0, byteCount: 5 * 1024 * 1024, kind: .png) == nil && BoardImageRules.problem(existingCount: 0, byteCount: 5 * 1024 * 1024 + 1, kind: .png) != nil)
        expect("형식 없음 거부", BoardImageRules.problem(existingCount: 0, byteCount: 100, kind: nil) != nil)
        expect("가로 8,192 허용과 8,193 거부", BoardImageRules.pixelProblem(width: 8192, height: 100) == nil && BoardImageRules.pixelProblem(width: 8193, height: 100) != nil)
        expect("4천만 화소 허용과 초과 거부", BoardImageRules.pixelProblem(width: 8000, height: 5000) == nil && BoardImageRules.pixelProblem(width: 8192, height: 5000) != nil)
        expect("크기 0 거부", BoardImageRules.pixelProblem(width: 0, height: 10) != nil)
        expect("PNG는 그대로 통과", { if case .success(let p) = BoardImagePrep.prepare(png, existingCount: 0) { return p.data == png && p.kind == .png && p.width == 8 }; return false }())
        expect("GIF는 그대로 통과", { if case .success(let p) = BoardImagePrep.prepare(gif, existingCount: 0) { return p.data == gif && p.kind == .gif }; return false }())
        expect("형식이 틀리면 준비 실패", { if case .failure = BoardImagePrep.prepare(Data("hello".utf8), existingCount: 0) { return true }; return false }())
        expect("5장째는 준비 실패", { if case .failure = BoardImagePrep.prepare(png, existingCount: 4) { return true }; return false }())
        let wide = makeImage(width: 9000, height: 1, type: "public.png", properties: nil)
        expect("가로 9,000픽셀 이미지는 준비 실패", { if case .failure = BoardImagePrep.prepare(wide, existingCount: 0) { return true }; return false }())

        let secret = "SecretCam9000"
        let gps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: 37.5665, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 126.9780, kCGImagePropertyGPSLongitudeRef: "E",
        ]
        let tiffProps: [CFString: Any] = [kCGImagePropertyTIFFMake: secret, kCGImagePropertyTIFFOrientation: 6]
        let exifProps: [CFString: Any] = [kCGImagePropertyExifUserComment: secret]
        let tagged = makeImage(width: 40, height: 20, type: "public.jpeg", properties: [
            kCGImagePropertyGPSDictionary: gps, kCGImagePropertyTIFFDictionary: tiffProps,
            kCGImagePropertyExifDictionary: exifProps, kCGImagePropertyOrientation: 6,
        ])
        let before = properties(of: tagged)
        expect("시험용 JPEG에 위치 정보가 들어 있음", before?[kCGImagePropertyGPSDictionary] != nil && tagged.range(of: Data(secret.utf8)) != nil)
        let cleaned = BoardImagePrep.stripJPEG(tagged)
        expect("JPEG 재인코딩 성공", cleaned != nil && cleaned.flatMap(BoardImageRules.kind(of:)) == .jpeg)
        if let cleaned {
            let after = properties(of: cleaned)
            expect("재인코딩 뒤 위치 정보 없음", after?[kCGImagePropertyGPSDictionary] == nil)
            expect("재인코딩 뒤 카메라 이름 문자열이 바이트에 없음", cleaned.range(of: Data(secret.utf8)) == nil)
            expect("재인코딩 뒤 위도·경도 키가 없음", (after?[kCGImagePropertyGPSDictionary] as? [CFString: Any])?[kCGImagePropertyGPSLatitude] == nil)
            let orientation = (after?[kCGImagePropertyOrientation] as? Int) ?? 1
            expect("회전 값을 픽셀에 반영하고 값은 1", orientation == 1)
            expect("회전 6이면 가로세로가 바뀜", (after?[kCGImagePropertyPixelWidth] as? Int) == 20 && (after?[kCGImagePropertyPixelHeight] as? Int) == 40)
        }
        expect("JPEG 준비는 위치 정보를 지운 바이트를 돌려줌", { if case .success(let p) = BoardImagePrep.prepare(tagged, existingCount: 0) { return p.kind == .jpeg && p.data.range(of: Data(secret.utf8)) == nil && p.data != tagged }; return false }())
        expect("깨진 JPEG는 재인코딩하지 않고 실패", BoardImagePrep.stripJPEG(Data([0xFF, 0xD8, 0xFF, 0x00, 0x01, 0x02])) == nil)
        expect("깨진 JPEG는 준비 실패(원본을 그대로 올리지 않음)", { if case .failure = BoardImagePrep.prepare(Data([0xFF, 0xD8, 0xFF, 0x00, 0x01, 0x02]), existingCount: 0) { return true }; return false }())

        let request = BoardClient.request(method: "GET", path: "board/posts", query: BoardQuery.feed(tags: ["기능제안", "스킨"], cursor: nil), key: key)
        expect("요청에 설치 키 헤더", request?.value(forHTTPHeaderField: "X-Board-Key") == key)
        expect("요청 경로와 질의", request?.url?.path.hasSuffix("/board/posts") == true && request?.url?.query?.contains("limit=20") == true && request?.url?.absoluteString.contains("tags=") == true)
        expect("요청 주소는 커뮤니티 서버 주소 아래", request?.url?.host == CommunityStore.feedBase.host)
        let body = BoardClient.multipartBody(boundary: "B", alias: "모카", body: "내용", tags: ["기능제안", "스킨"],
                                             images: [BoardPreparedImage(data: png, kind: .png, width: 8, height: 8), BoardPreparedImage(data: gif, kind: .gif, width: 8, height: 8)])
        let text = String(decoding: body, as: UTF8.self)
        expect("글 작성 본문 필드", text.contains("name=\"authorName\"\r\n\r\n모카") && text.contains("name=\"body\"\r\n\r\n내용") && text.contains("name=\"tags\"\r\n\r\n기능제안,스킨"))
        expect("글 작성 본문 이미지 필드 이름과 형식", text.components(separatedBy: "name=\"image\"").count == 3 && text.contains("filename=\"image-1.png\"") && text.contains("Content-Type: image/png") && text.contains("filename=\"image-2.gif\"") && text.contains("Content-Type: image/gif"))
        expect("글 작성 본문 끝 경계", text.hasSuffix("--B--\r\n"))
        let apiError = BoardClient.apiError(status: 429, data: Data(#"{"error":"minute_limit","message":"1분에 글 3개까지 쓸 수 있습니다"}"#.utf8))
        expect("오류 본문을 문구로", apiError.status == 429 && apiError.code == "minute_limit" && apiError.text == "1분에 글 3개까지 쓸 수 있습니다")
        let reserved = BoardClient.apiError(status: 400, data: Data(#"{"error":"reserved_name","message":"사용할 수 없는 별칭(authorName)입니다"}"#.utf8))
        expect("reserved_name은 앱 문구로 보임", reserved.status == 400 && reserved.code == "reserved_name" && reserved.text == "이 이름은 쓸 수 없어요")
        expect("다른 400 오류는 서버 문구 그대로", BoardClient.apiError(status: 400, data: Data(#"{"error":"invalid_field","message":"본문(body)은 1~1000자여야 합니다"}"#.utf8)).text == "본문(body)은 1~1000자여야 합니다")
        expect("본문 없는 오류도 상태 코드 문구", BoardClient.apiError(status: 502, data: Data()).text.contains("502"))
        expect("리다이렉트는 오류로", BoardClient.apiError(status: 302, data: Data()).text.contains("다른 주소"))

        expect("탭 이름", BoardTab.recommended.title == "추천" && BoardTab.subscribed.title == "구독 중" && BoardTab.allCases == [.recommended, .subscribed])
        expect("탭 기본값은 추천", BoardFeedRules.defaultTab == .recommended)

        func post(_ id: Int, _ tags: [String]) -> BoardPost {
            BoardPost(id: id, author: BoardAuthor(name: "모카", tag: "a1b2c3"), body: "글 \(id)", createdAt: "2026-11-20T06:26:10Z", tags: tags,
                      images: [], replyCount: 0, likeCount: 0, liked: false)
        }
        let fixture = [post(3, ["스킨", "버그"]), post(5, ["기능제안"]), post(4, ["버그"]), post(6, ["질문"])]
        let rulesAll = BoardFeedRules.visible(posts: fixture, tab: .recommended, filter: nil, subscribed: ["기능제안"], reported: [])
        expect("추천 탭은 모든 글을 최신순으로", rulesAll.map(\.id) == [6, 5, 4, 3])
        expect("신고한 글은 숨김", BoardFeedRules.visible(posts: fixture, tab: .recommended, filter: nil, subscribed: [], reported: ["p6"]).map(\.id) == [5, 4, 3])
        expect("구독 태그가 없으면 구독 중 탭은 빈 목록", BoardFeedRules.visible(posts: fixture, tab: .subscribed, filter: nil, subscribed: [], reported: []).isEmpty)

        let modelSuite = "SessionPetBoardCheckModel-\(UUID().uuidString)"
        guard let modelDefaults = UserDefaults(suiteName: modelSuite) else {
            print("실패: 임시 설정 저장소를 만들지 못함")
            return 1
        }
        defer { modelDefaults.removePersistentDomain(forName: modelSuite) }
        let model = BoardModel(settings: BoardSettings(defaults: modelDefaults), fixtures: fixture)
        expect("처음 탭은 추천", model.tab == .recommended && model.filterTag == nil)
        expect("추천 탭에는 구독하지 않은 태그 글도 보임", model.visiblePosts.map(\.id) == [6, 5, 4, 3])
        model.selectTab(.subscribed)
        expect("구독 중 탭은 구독한 태그(기본 스킨) 글만", model.visiblePosts.map(\.id) == [3])
        model.toggleSubscription("기능제안")
        expect("기능제안을 구독하면 구독 중 탭에 바로 반영, 최신순", model.visiblePosts.map(\.id) == [5, 3])
        model.toggleSubscription("기능제안")
        expect("구독을 해지하면 구독 중 탭에서 바로 빠짐", model.visiblePosts.map(\.id) == [3])

        model.setFilter("버그")
        expect("태그 페이지는 그 태그 글만", model.filterTag == "버그" && model.visiblePosts.map(\.id) == [4, 3])
        expect("태그 페이지 머리는 구독 전", !model.isSubscribed("버그"))
        model.toggleSubscription("버그")
        expect("태그 페이지에서 구독하면 구독 상태가 바뀜", model.isSubscribed("버그") && modelDefaults.stringArray(forKey: BoardSettings.subscribedKey)?.contains("버그") == true)
        expect("태그 페이지 목록은 구독과 상관없이 그 태그 글", model.visiblePosts.map(\.id) == [4, 3])
        model.setFilter(nil)
        expect("태그 페이지에서 나오면 구독 중 탭에 그 태그 글이 바로 보임", model.tab == .subscribed && model.visiblePosts.map(\.id) == [4, 3])
        model.setFilter("버그")
        model.toggleSubscription("버그")
        model.setFilter(nil)
        expect("태그 페이지에서 구독을 해지하면 구독 중 탭에서 빠짐", model.visiblePosts.map(\.id) == [3])

        expect("알약 문구 새 글 없음", BoardNewPosts.pillText(0) == nil && BoardNewPosts.pillText(-2) == nil)
        expect("알약 문구 새 글 3개", BoardNewPosts.pillText(3) == "새 글 3개")
        expect("알약 문구 99개 이상", BoardNewPosts.pillText(99) == "새 글 99+개" && BoardNewPosts.pillText(150) == "새 글 99+개")
        expect("새 글 수는 0~99로 맞춤", BoardNewPosts.capped(-1) == 0 && BoardNewPosts.capped(150) == 99 && BoardNewPosts.capped(7) == 7)
        expect("알약은 구독 중 탭 맨 위에서 새 글이 있을 때만", BoardNewPosts.showsPill(tab: .subscribed, filter: nil, count: 3)
               && !BoardNewPosts.showsPill(tab: .subscribed, filter: nil, count: 0)
               && !BoardNewPosts.showsPill(tab: .recommended, filter: nil, count: 3)
               && !BoardNewPosts.showsPill(tab: .subscribed, filter: "버그", count: 3))
        expect("탭 점은 구독 중 탭이 아닌 곳에서 새 글이 있을 때만", BoardNewPosts.showsTabDot(tab: .recommended, count: 1) && !BoardNewPosts.showsTabDot(tab: .subscribed, count: 1) && !BoardNewPosts.showsTabDot(tab: .recommended, count: 0))
        model.selectTab(.recommended)
        model.setNewCountForFixture(4)
        expect("추천 탭에서는 점만 보이고 알약은 없음", model.showsTabDot && !model.showsNewPill && model.newCount == 4)
        model.selectTab(.subscribed)
        expect("구독 중 탭에서는 알약이 보이고 점은 없음", model.showsNewPill && !model.showsTabDot && BoardNewPosts.pillText(model.newCount) == "새 글 4개")
        model.setFilter("버그")
        expect("태그 페이지에서는 알약과 점 모두 없음", !model.showsNewPill && !model.showsTabDot)
        model.setFilter(nil)

        expect("태그 글 수 문구 인기 태그는 서버 값", BoardTagInfo.countText(tag: "버그", popular: ["버그": 4], loaded: 2, hasMore: false) == "최근 30일 글 4개")
        expect("태그 글 수 문구 마지막 페이지면 받은 글 수", BoardTagInfo.countText(tag: "질문", popular: [:], loaded: 2, hasMore: false) == "글 2개")
        expect("태그 글 수 문구 더 있으면 이상", BoardTagInfo.countText(tag: "질문", popular: [:], loaded: 20, hasMore: true) == "글 20개 이상")
        expect("글 링크는 서버 글 주소", BoardShare.postURL(id: 5, base: site) == "https://example.test/board/posts/5")

        let capModel = BoardModel(settings: BoardSettings(defaults: modelDefaults), fixtures: [])
        for n in 1...12 { capModel.toggleSubscription("t\(n)") }
        expect("구독 태그는 10개까지", capModel.subscribed.count == BoardLimits.filterTags && !capModel.subscribed.contains("t12") && capModel.banner != nil)
        expect("형식이 틀린 구독 입력은 문구를 돌려줌", capModel.subscribe(typed: "a!b") != nil && capModel.subscribe(typed: "  ") != nil)
        capModel.toggleSubscription("t1")
        expect("해지 뒤 입력으로 구독", capModel.subscribe(typed: "#새태그") == nil && capModel.isSubscribed("새태그"))

        BoardThreadsCheck.run(expect)
        print(failures == 0 ? "통과: 커뮤니티" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }

    private static func properties(of data: Data) -> [CFString: Any]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    }

    private static func makeImage(width: Int, height: Int, type: String, properties: [CFString: Any]?) -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return Data() }
        ctx.setFillColor(CGColor(red: 0.9, green: 0.4, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else { return Data() }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary?)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}
