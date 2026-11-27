import Foundation

/// 커뮤니티 상점의 "추천" 묶음, "새로 올라온 스킨" 줄, 제작자 표기 규칙.
enum CommunityPicksKit {
    static let featuredId = "featured"
    static let featuredName = "추천"
    static let creditFallback = "커뮤니티 제작자"
    static let recentDays = 7
    static let recentLimit = 8

    /// 커뮤니티 목록의 `featured`로 만든 "추천" 묶음. 목록에 남은 스킨만 받은 순서대로 한 번씩 담고, 남은 스킨이 없으면 nil이다.
    static func featuredCollection(_ ids: [String]?, kept: Set<String>) -> SkinStoreCollection? {
        var seen: Set<String> = []
        let skinIds = (ids ?? []).filter { kept.contains($0) && seen.insert($0).inserted }.prefix(SkinCollectionKit.maxSkinsPerCollection)
        guard !skinIds.isEmpty else { return nil }
        return SkinStoreCollection(id: featuredId, name: featuredName, description: "운영자가 고른 사용자 스킨이에요.",
                                   skinIds: Array(skinIds), coverSkinId: nil)
    }

    /// 올린 시각. 없거나 형식이 틀리면 nil이다.
    static func createdDate(_ text: String?) -> Date? {
        text.flatMap { ISO8601DateFormatter().date(from: $0) }
    }

    /// 최근 7일 안에 올라온 커뮤니티 스킨. 최근 것이 앞이고 8개까지다. 올린 시각이 없는 스킨과 공식 스킨은 뺀다.
    static func recent(_ listings: [SkinStoreListing], now: Date) -> [SkinStoreListing] {
        let since = now.addingTimeInterval(-Double(recentDays) * 86_400)
        let dated = listings.compactMap { item -> (item: SkinStoreListing, at: Date)? in
            guard item.source == .community, let at = createdDate(item.entry.createdAt), at >= since else { return nil }
            return (item, at)
        }
        return dated
            .sorted { $0.at != $1.at ? $0.at > $1.at : $0.item.entry.id < $1.item.entry.id }
            .prefix(recentLimit)
            .map(\.item)
    }

    /// 상점에 보이는 제작자 이름. 업로드 때 공개로 적은 닉네임이 비어 있으면 "커뮤니티 제작자"다.
    static func creditName(_ author: String) -> String {
        let name = author.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? creditFallback : name
    }
}

/// 커뮤니티 추천·새 스킨·제작자 반응 점검(`--check-community-picks`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다. 네트워크와 저장된 설정을 쓰지 않는다.
enum CommunityPicksCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        let sha = String(repeating: "a", count: 64)
        func entryJSON(_ id: String, createdAt: String?) -> String {
            let created = createdAt.map { #","createdAt":"\#($0)""# } ?? ""
            return #"{"id":"\#(id)","name":"\#(id)","author":"","description":"https://example.invalid/donate","file":"skins/\#(id).sessionpet-skin","sha256":"\#(sha)","size":10,"preview":"previews/\#(id).png","previewSha256":"\#(sha)","tags":[],"minAppVersion":"2.2.0"\#(created)}"#
        }
        let a = "aaaaaaaaaa", b = "bbbbbbbbbb", c = "cccccccccc"
        let skins = [entryJSON(a, createdAt: "2026-11-20T01:00:00Z"), entryJSON(b, createdAt: "2026-11-21T02:00:00Z"), entryJSON(c, createdAt: nil)]
        let body = #"{"version":\#(SkinStoreKit.indexVersion),"publishedAt":"2026-11-21T03:00:00Z","skins":[\#(skins.joined(separator: ","))],"featured":["\#(b)","zzzzzzzzzz","\#(a)","\#(b)"]}"#
        let feed = URL(string: "https://example.invalid/")!

        var community = SkinStoreReport(feed: feed)
        SkinStoreKit.parse(index: Data(body.utf8), source: .community, into: &community)
        let picks = community.index?.collections ?? []
        expect("커뮤니티 목록 읽기", community.error == nil && community.index?.skins.count == 3)
        expect("추천 묶음은 목록에 있는 스킨만 받은 순서대로 한 번씩", picks.map(\.id) == ["featured"] && picks.first?.skinIds == [b, a])
        expect("추천 묶음 이름", picks.first?.name == "추천")
        expect("올린 시각 읽기", community.index?.skins.first?.createdAt == "2026-11-20T01:00:00Z")
        expect("올린 시각 없는 항목도 읽기", community.index?.skins.last?.createdAt == nil)

        var official = SkinStoreReport(feed: feed)
        SkinStoreKit.parse(index: Data(body.utf8), source: .official, into: &official)
        expect("공식 목록은 featured로 묶음을 만들지 않음", official.error == nil && official.index?.collections == nil)

        let none = #"{"version":\#(SkinStoreKit.indexVersion),"publishedAt":"2026-11-21T03:00:00Z","skins":[\#(entryJSON(a, createdAt: nil))]}"#
        var old = SkinStoreReport(feed: feed)
        SkinStoreKit.parse(index: Data(none.utf8), source: .community, into: &old)
        expect("featured 없는 목록은 추천 묶음 없음", old.error == nil && old.index?.featured == nil && old.index?.collections == nil)
        expect("featured가 전부 목록 밖이면 묶음 없음", CommunityPicksKit.featuredCollection(["zzzzzzzzzz"], kept: [a]) == nil)

        let now = ISO8601DateFormatter().date(from: "2026-11-21T12:00:00Z")!
        func listing(_ id: String, _ source: SkinStoreSource, hoursAgo: Double?) -> SkinStoreListing {
            let at = hoursAgo.map { ISO8601DateFormatter().string(from: now.addingTimeInterval(-$0 * 3600)) }
            return SkinStoreListing(source: source, entry: SkinStoreEntry(id: id, name: id, author: "a", description: "", file: "\(id).sessionpet-skin",
                                                                          sha256: sha, size: 1, preview: "\(id).png", previewSha256: sha,
                                                                          tags: [], minAppVersion: "2.2.0", createdAt: at))
        }
        var items = (0..<10).map { listing(String(format: "c%09d", $0), .community, hoursAgo: Double($0) * 10) }
        items.append(listing("oldskin001", .community, hoursAgo: 24 * 7 + 1))
        items.append(listing("official01", .official, hoursAgo: 1))
        items.append(listing("nodate0001", .community, hoursAgo: nil))
        let recent = CommunityPicksKit.recent(items.shuffled(), now: now).map(\.entry.id)
        expect("새로 올라온 스킨은 최근 순 8개", recent == (0..<8).map { String(format: "c%09d", $0) })
        expect("7일 지난 스킨, 공식 스킨, 시각 없는 스킨은 뺌",
               CommunityPicksKit.recent([items[10], items[11], items[12]], now: now).isEmpty)
        expect("7일 경계 안은 넣음", CommunityPicksKit.recent([listing("edge000001", .community, hoursAgo: 24 * 7)], now: now).count == 1)

        expect("닉네임이 비면 커뮤니티 제작자", CommunityPicksKit.creditName("  ") == "커뮤니티 제작자")
        expect("닉네임은 그대로", CommunityPicksKit.creditName(" 쿠리작가 ") == "쿠리작가")

        let decoder = JSONDecoder()
        let fresh = #"{"skins":[{"id":"\#(a)","likes":3,"downloads":5,"installs":4,"newLikes":2,"newInstalls":1}],"likes":3,"downloads":5,"installs":4,"newLikes":2,"newInstalls":1,"recentSince":"2026-11-15"}"#
        let summary = try? decoder.decode(SkinCreatorSummary.self, from: Data(fresh.utf8))
        expect("제작자 요약 새 필드 읽기", summary?.installs == 4 && summary?.newLikes == 2 && summary?.newInstalls == 1 && summary?.recentSince == "2026-11-15")
        expect("제작자 첫 줄에 설치 수", summary?.lineText == "내가 올린 스킨 1개 · 받은 좋아요 3 · 내려받기 5 · 4개 설치에서 함께하는 중")
        expect("최근 7일 새 반응 줄", summary?.recentText == "최근 7일 새 좋아요 2 · 새 설치 1")
        let legacy = #"{"skins":[{"id":"\#(a)","likes":3,"downloads":5}],"likes":3,"downloads":5}"#
        let before = try? decoder.decode(SkinCreatorSummary.self, from: Data(legacy.utf8))
        expect("이전 서버 응답도 읽고 첫 줄은 종전과 같음", before?.lineText == "내가 올린 스킨 1개 · 받은 좋아요 3 · 내려받기 5" && before?.recentText == nil)
        let quiet = SkinCreatorSummary(skins: [], likes: 0, downloads: 0, installs: 0, newLikes: 0, newInstalls: 0, recentSince: "2026-11-15")
        expect("새 반응이 없으면 최근 줄 없음", quiet.recentText == nil)

        print(failures == 0 ? "커뮤니티 추천 점검 통과" : "커뮤니티 추천 점검 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
