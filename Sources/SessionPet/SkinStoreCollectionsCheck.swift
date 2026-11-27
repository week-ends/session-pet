import Foundation

/// 2.3.x 앱이 쓰던 상점 목록 구조. 새 목록을 이전 앱이 읽는지 확인할 때만 쓴다.
struct LegacySkinStoreEntry: Codable {
    var id: String
    var name: String
    var author: String
    var description: String
    var file: String
    var sha256: String
    var size: Int
    var preview: String
    var previewSha256: String
    var tags: [String]
    var minAppVersion: String
    var animated: Bool?
}

struct LegacySkinStoreIndex: Codable {
    var version: Int
    var publishedAt: String
    var skins: [LegacySkinStoreEntry]
}

/// 묶음 점검(`--check-collections`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 메모리 안의 가짜 목록과 가짜 받기 함수만 쓰고 네트워크, 스킨 폴더, 설정을 쓰지 않는다.
@MainActor
enum SkinCollectionsCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        let hex = String(repeating: "a", count: 64)
        func entry(_ id: String, minApp: String = UpdateKit.runningVersion) -> SkinStoreEntry {
            SkinStoreEntry(id: id, name: id, author: "SessionPet", description: "", file: "\(id).sessionpet-skin",
                           sha256: hex, size: 10, preview: "\(id).png", previewSha256: hex, tags: [], minAppVersion: minApp)
        }
        func installed(_ id: String, sha: String) -> SkinInfo {
            var m = SkinManifest()
            m.storeId = id
            m.storeSha256 = sha
            return SkinInfo(id: "mine-\(id)", name: id, manifest: m, folder: URL(fileURLWithPath: "/nonexistent/\(id)", isDirectory: true))
        }

        let skins = ["a", "b", "c", "d", "e", "f", "g"].map { entry($0) } + [entry("new-only", minApp: "9999")]
        let collections: [[String: Any]] = [
            ["id": "mudo", "name": "무한도전", "description": "설명", "skinIds": ["ghost", "a", "b", "c", "a"], "coverSkinId": "ghost"],
            ["id": "big", "name": "큰 묶음", "skinIds": ["a", "b", "c", "d", "e", "f", "g", "new-only"], "coverSkinId": "e"],
            ["id": "empty", "name": "빈 묶음", "skinIds": ["ghost2"]],
            ["id": "Bad Id", "name": "형식", "skinIds": ["a"]],
            ["id": "mudo", "name": "겹침", "skinIds": ["a"]],
            ["id": "broken", "name": "skinIds 없음"],
        ]
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let skinsJSON = try? JSONSerialization.jsonObject(with: enc.encode(skins)),
              let json = try? JSONSerialization.data(withJSONObject: ["version": 1, "publishedAt": "2026-11-21T00:00:00Z",
                                                                      "skins": skinsJSON, "collections": collections]) else {
            print("실패: 가짜 목록을 만들지 못함")
            return 1
        }

        var report = SkinStoreReport(feed: URL(fileURLWithPath: "/"))
        SkinStoreKit.parse(index: json, source: .official, into: &report)
        let parsed = report.index?.collections ?? []
        expect("목록 읽기 성공", report.error == nil && report.index?.skins.count == skins.count)
        expect("형식 맞는 묶음만 남음(mudo, big)", parsed.map(\.id) == ["mudo", "big"])
        let mudo = parsed.first { $0.id == "mudo" }
        expect("없는 스킨 id와 겹친 id는 지움", mudo?.skinIds == ["a", "b", "c"])
        expect("없는 대표 스킨은 nil", mudo != nil && mudo?.coverSkinId == nil)
        expect("description 없는 묶음도 읽음", parsed.first { $0.id == "big" }?.description == "")
        let w = report.collectionWarnings
        expect("없는 스킨 경고", w.contains("묶음 mudo: 목록에 없는 스킨 ghost"))
        expect("겹친 스킨 경고", w.contains("묶음 mudo: 스킨 a 중복"))
        expect("남은 스킨 없는 묶음 경고", w.contains("묶음 empty: 남은 스킨 없음"))
        expect("id 형식 경고", w.contains("묶음 Bad Id: id 형식"))
        expect("묶음 id 중복 경고", w.contains("묶음 mudo: id 중복"))
        expect("형식이 틀린 묶음 수 경고", w.first == "읽지 못한 묶음 1개")

        if let plain = try? JSONSerialization.data(withJSONObject: ["version": 1, "publishedAt": "2026-11-21T00:00:00Z", "skins": skinsJSON]) {
            var r = SkinStoreReport(feed: URL(fileURLWithPath: "/"))
            SkinStoreKit.parse(index: plain, source: .official, into: &r)
            expect("묶음 키가 없는 목록도 읽음", r.error == nil && r.index?.skins.count == skins.count && r.index?.collections == nil)
        } else {
            expect("묶음 키 없는 목록 만들기", false)
        }
        if let broken = try? JSONSerialization.data(withJSONObject: ["version": 1, "publishedAt": "x", "skins": skinsJSON, "collections": "틀림"]) {
            var r = SkinStoreReport(feed: URL(fileURLWithPath: "/"))
            SkinStoreKit.parse(index: broken, source: .official, into: &r)
            expect("묶음 키 형식이 틀려도 스킨 목록은 읽음", r.error == nil && r.index?.skins.count == skins.count && r.index?.collections == [])
        }

        let big = parsed.first { $0.id == "big" } ?? SkinStoreCollection(id: "big", name: "", description: "", skinIds: [])
        expect("대표 스킨이 맨 앞, 최대 4개", SkinCollectionKit.coverEntries(of: big, in: skins).map(\.id) == ["e", "a", "b", "c"])
        let mine = [installed("a", sha: hex), installed("b", sha: String(repeating: "b", count: 64))]
        let p = SkinCollectionKit.progress(of: big, entries: skins, installed: mine)
        expect("받은 개수는 설치됨과 새 버전 있음을 셈(2/8)", p.received == 2 && p.total == 8)
        expect("남은 것은 안 받았고 받을 수 있는 것만", p.remaining == ["c", "d", "e", "f", "g"])
        expect("앱 업데이트가 필요한 스킨 수", p.needsNewerApp == 1 && !p.isComplete)
        expect("스킨이 든 묶음 찾기", SkinCollectionKit.containing("a", in: parsed).map(\.id) == ["mudo", "big"])

        var q = SkinBundleQueue()
        q.enqueue(p.remaining, for: "big")
        expect("모두 받기는 남은 것만 대기열에 넣음", q.pending == ["c", "d", "e", "f", "g"])
        expect("한 번에 2개만 시작", q.next() == ["c", "d"] && q.next().isEmpty)
        expect("대기열 밖 받기 1개가 있으면 1자리만 남음", { var r = SkinBundleQueue(); r.enqueue(["x", "y"], for: "k"); return r.next(otherInFlight: 1) == ["x"] }())
        q.finish("c", ok: true)
        expect("하나 끝나면 다음 하나", q.next() == ["e"])
        q.finish("d", ok: false)
        q.finish("f", ok: true)
        expect("기다리던 스킨이 다른 경로로 끝나도 대기열에서 빠짐", !q.pending.contains("f"))
        expect("다음 시작", q.next() == ["g"])
        q.finish("e", ok: true)
        q.finish("g", ok: false)
        let run = q.run(for: "big")
        expect("끝난 뒤 진행: 3개 받음, 2개 실패", run == SkinBundleQueue.Run(total: 5, done: 3, failed: ["d", "g"], active: false))
        expect("실패한 것만 다시 넣음", q.retryFailed(for: "big") == 2 && q.pending == ["d", "g"])
        expect("다시 받는 중", q.run(for: "big")?.active == true && q.run(for: "big")?.failed == [])
        _ = q.next()
        q.finish("d", ok: true)
        q.finish("g", ok: true)
        expect("다시 받은 뒤 모두 받음", q.run(for: "big") == SkinBundleQueue.Run(total: 5, done: 5, failed: [], active: false))
        var r2 = SkinBundleQueue()
        r2.enqueue(["x"], for: "k")
        _ = r2.next()
        r2.finish("x", ok: false)
        r2.finish("x", ok: true)
        expect("실패한 스킨을 개별로 받으면 실패에서 빠짐", r2.run(for: "k") == SkinBundleQueue.Run(total: 1, done: 1, failed: [], active: false))

        failures += checkModel(skins: skins, collection: big, installed: mine)
        failures += checkLegacy(skins: skins, collections: parsed)
        failures += checkToolValidation()

        print(failures == 0 ? "묶음 점검 통과" : "묶음 점검 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }

    /// 상점 모델로 모두 받기를 돌린다. 받기 함수는 가짜이고 완료를 직접 넘겨 동시 받기 수와 실패 재시도를 본다.
    private static func checkModel(skins: [SkinStoreEntry], collection: SkinStoreCollection, installed: [SkinInfo]) -> Int {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: 모델 \(name)")
            }
        }
        func drain() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let store = SkinStoreModel(source: .official)
        store.loadForSnapshot(entries: skins, previews: [:], collections: [collection])
        var logged: [String] = []
        store.log = { logged.append($0) }
        var started: [String] = []
        var waiting: [(String, (Result<Data, OnlineCheckError>) -> Void)] = []
        var peak = 0
        store.fetchSkin = { e, _, completion in
            started.append(e.id)
            waiting.append((e.id, completion))
        }
        func failNext() {
            guard !waiting.isEmpty else { return }
            let (_, done) = waiting.removeFirst()
            done(.failure(.network("가짜 실패")))
            drain()
            peak = max(peak, store.installing.count)
        }
        store.installAll(collection, installed: installed)
        peak = max(peak, store.installing.count)
        expect("처음에 2개만 받기 시작", started == ["c", "d"] && store.installing == ["c", "d"])
        while !waiting.isEmpty { failNext() }
        expect("동시 받기는 2개 이하", peak <= SkinBundleQueue.maxConcurrent)
        expect("남은 5개만 받기 시도", started == ["c", "d", "e", "f", "g"])
        expect("모두 실패로 끝남", store.bundle.run(for: collection.id) == SkinBundleQueue.Run(total: 5, done: 0, failed: ["c", "d", "e", "f", "g"], active: false))
        expect("끝나면 묶음 결과를 한 번 알림", store.banner?.isError == true && store.banner?.text.contains("5개는 받지 못했어요") == true)
        started = []
        store.retryFailed(collection)
        expect("다시 시도도 2개씩", started == ["c", "d"])
        while !waiting.isEmpty { failNext() }
        expect("다시 시도는 실패한 5개만", started == ["c", "d", "e", "f", "g"])
        expect("기록은 가짜 기록 함수로만", logged.contains { $0.contains("묶음 모두 받기 시작") } && logged.contains { $0.contains("묶음 받기 끝") })
        return failures
    }

    /// 묶음을 넣은 새 목록을 이전 앱 구조로 읽는다.
    private static func checkLegacy(skins: [SkinStoreEntry], collections: [SkinStoreCollection]) -> Int {
        var failures = 0
        let index = SkinStoreIndex(version: SkinStoreKit.indexVersion, publishedAt: "2026-11-21T00:00:00Z", skins: skins, collections: collections)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let json = try? enc.encode(index) else {
            print("실패: 새 목록 쓰기")
            return 1
        }
        let text = String(decoding: json, as: UTF8.self)
        if !text.contains("\"collections\"") || text.contains("unreadableCollections") {
            failures += 1
            print("실패: 새 목록에 collections 키만 들어가야 함")
        }
        do {
            let old = try JSONDecoder().decode(LegacySkinStoreIndex.self, from: json)
            if old.version != 1 || old.skins.map(\.id) != skins.map(\.id) {
                failures += 1
                print("실패: 이전 앱 구조로 읽은 스킨 목록이 다름")
            }
        } catch {
            failures += 1
            print("실패: 이전 앱 구조로 새 목록을 읽지 못함 (\(error))")
        }
        guard let back = try? JSONDecoder().decode(SkinStoreIndex.self, from: json), back.collections == collections else {
            print("실패: 새 앱 구조로 다시 읽은 묶음이 다름")
            return failures + 1
        }
        return failures
    }

    /// 상점 자산을 만들 때의 엄격한 검사.
    private static func checkToolValidation() -> Int {
        var failures = 0
        let ids: Set<String> = ["a", "b", "c"]
        func rejects(_ name: String, _ json: String) {
            if (try? SkinCollectionKit.validated(Data(json.utf8), skinIds: ids)) != nil {
                failures += 1
                print("실패: 자산 검사가 \(name)을 통과시킴")
            }
        }
        rejects("빈 id", #"[{"id":"","name":"x","skinIds":["a"]}]"#)
        rejects("묶음 id 중복", #"[{"id":"x","name":"x","skinIds":["a"]},{"id":"x","name":"y","skinIds":["b"]}]"#)
        rejects("스킨 중복", #"[{"id":"x","name":"x","skinIds":["a","a"]}]"#)
        rejects("없는 스킨", #"[{"id":"x","name":"x","skinIds":["a","zz"]}]"#)
        rejects("빈 이름", #"[{"id":"x","name":" ","skinIds":["a"]}]"#)
        rejects("빈 스킨 목록", #"[{"id":"x","name":"x","skinIds":[]}]"#)
        rejects("묶음에 없는 대표 스킨", #"[{"id":"x","name":"x","skinIds":["a"],"coverSkinId":"b"}]"#)
        rejects("배열이 아님", #"{"id":"x"}"#)
        let ok = try? SkinCollectionKit.validated(Data(#"[{"id":"x","name":"엑스","description":"d","skinIds":["b","a"],"coverSkinId":"a"}]"#.utf8), skinIds: ids)
        if ok?.first?.skinIds != ["b", "a"] {
            failures += 1
            print("실패: 자산 검사가 맞는 묶음을 거부하거나 순서를 바꿈")
        }
        return failures
    }
}
