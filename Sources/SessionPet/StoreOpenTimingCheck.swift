import AppKit
import CryptoKit
import SwiftUI

/// 메인 스레드가 얼마나 오래 막혔는지 잰다. 10ms마다 메인 큐에 일을 넣고 실행될 때까지 걸린 시간의 최댓값을 남긴다.
final class MainStallProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var worst: Double = 0
    private var timer: DispatchSourceTimer?

    func start() {
        lock.lock()
        worst = 0
        lock.unlock()
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        t.schedule(deadline: .now(), repeating: .milliseconds(10))
        t.setEventHandler { [weak self] in
            let sent = CFAbsoluteTimeGetCurrent()
            DispatchQueue.main.async { self?.record(CFAbsoluteTimeGetCurrent() - sent) }
        }
        t.resume()
        timer = t
    }

    /// 멈추고 가장 길게 막힌 시간(초)을 돌려준다.
    func stop() -> Double {
        timer?.cancel()
        timer = nil
        lock.lock()
        defer { lock.unlock() }
        return worst
    }

    private func record(_ gap: Double) {
        lock.lock()
        worst = max(worst, gap)
        lock.unlock()
    }
}

/// 상점 창 열기 점검(`--check-store-open-timing`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 옵션 없이는 네트워크 대신 가짜 목록과 임시 폴더 캐시로 캐시 경로, 서명이 맞지 않는 캐시 폐기, 회색 카드 전환, 첫 화면 1초 이내를 확인한다.
/// `--live`를 붙이면 실제 상점 주소로 창을 화면 밖에서 열고 구간별 시간을 잰다. 캐시는 임시 폴더에 두고 끝나면 지운다.
/// 어느 쪽이든 창을 화면에 띄우지 않고 앱을 앞으로 가져오지 않으며, 설정은 읽기만 하고 하트 기록은 기기에 저장하지 않는다.
@MainActor
enum StoreOpenTimingCheck {
    static func run(_ args: [String]) -> Int32 {
        _ = NSApplication.shared
        if args.contains("--live") { return live() }
        return offline()
    }

    private static func now() -> Double { CFAbsoluteTimeGetCurrent() }

    private static func ms(_ seconds: Double) -> String { String(format: "%.0fms", seconds * 1000) }

    /// 조건이 맞거나 제한 시간이 지날 때까지 런루프를 돌린다. 조건이 맞았으면 true.
    @discardableResult
    static func pump(timeout: Double, until done: () -> Bool) -> Bool {
        let end = now() + timeout
        while now() < end {
            if done() { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        return done()
    }

    /// 창 내용을 배치하고 한 번 그린다. 화면에 띄우지 않은 창이라 그리기를 직접 부른다.
    static func draw(_ window: NSWindow) {
        guard let view = window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
        }
    }

    private static func quietLikes(_ transport: SkinLikesTransport = SkinLikesHTTP.live) -> SkinLikesModel {
        SkinLikesModel(transport: transport, cached: [], save: { _ in })
    }

    private static func offline() -> Int32 {
        var failures = 0
        func expect(_ ok: Bool, _ name: String) {
            print("\(ok ? "통과" : "실패"): \(name)")
            if !ok { failures += 1 }
        }
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("sessionpet-store-open-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        let key = Curve25519.Signing.PrivateKey()
        func sign(_ data: Data) -> String { (try? key.signature(for: data))?.base64EncodedString() ?? "" }
        func cache(_ name: String) -> SkinStoreIndexCache {
            var c = SkinStoreIndexCache(root: tmp.appendingPathComponent(name, isDirectory: true))
            c.verify = { _, json, sig in
                guard let raw = Data(base64Encoded: sig.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
                return key.publicKey.isValidSignature(raw, for: json)
            }
            return c
        }
        let hex = String(repeating: "a", count: 64)
        let entry = SkinStoreEntry(id: "cached-one", name: "cached-one", author: "SessionPet", description: "", file: "cached-one.sessionpet-skin",
                                   sha256: hex, size: 10, preview: "cached-one.png", previewSha256: hex, tags: [], minAppVersion: UpdateKit.runningVersion)
        let entryJSON = String(decoding: (try? JSONEncoder().encode(entry)) ?? Data(), as: UTF8.self)
        let json = Data("{\"version\":\(SkinStoreKit.indexVersion),\"publishedAt\":\"2026-11-21T00:00:00Z\",\"skins\":[\(entryJSON)]}".utf8)

        print("== 캐시 경로 ==")
        let normal = SkinStoreIndexCache.root(environment: [:])
        expect(normal.path.hasSuffix("/Library/Application Support/SessionPet/store-cache"), "기본 캐시 폴더 \(normal.path)")
        expect(SkinStoreIndexCache.root(environment: ["SESSIONPET_STORE_INDEX_CACHE": "/tmp/x"]).path == normal.path, "시험 훅 없이 바꾼 경로는 무시")
        expect(SkinStoreIndexCache.root(environment: ["SESSIONPET_TEST_HOOKS": "1", "SESSIONPET_STORE_INDEX_CACHE": "/tmp/x"]).path == "/tmp/x", "시험 훅이면 바꾼 경로를 씀")
        let c1 = cache("roundtrip")
        expect(c1.indexURL(.official).path == c1.root.path + "/official/index.json"
               && c1.signatureURL(.community).path == c1.root.path + "/community/index.json.sig", "출처별 파일 이름")
        expect(c1.load(.official) == nil, "파일이 없으면 nil")
        expect(c1.save(json, signature: sign(json), source: .official), "검증한 목록 저장")
        expect(c1.load(.official)?.skins.map(\.id) == ["cached-one"], "저장한 목록을 서명 확인 뒤 읽음")

        print("== 서명이 맞지 않는 캐시 폐기 ==")
        let c2 = cache("tampered")
        c2.save(json, signature: sign(Data("다른 내용".utf8)), source: .official)
        expect(c2.load(.official) == nil, "서명이 맞지 않으면 nil")
        expect(!fm.fileExists(atPath: c2.indexURL(.official).path) && !fm.fileExists(atPath: c2.signatureURL(.official).path), "서명이 맞지 않으면 두 파일을 지움")
        let c3 = cache("edited")
        c3.save(json, signature: sign(json), source: .official)
        try? Data(json.dropLast()).write(to: c3.indexURL(.official))
        expect(c3.load(.official) == nil && !fm.fileExists(atPath: c3.indexURL(.official).path), "원문이 바뀌면 지움")
        let real = SkinStoreIndexCache(root: tmp.appendingPathComponent("real-key", isDirectory: true))
        real.save(json, signature: sign(json), source: .official)
        expect(real.load(.official) == nil && !fm.fileExists(atPath: real.indexURL(.official).path), "실제 공개키는 시험 키 서명을 받지 않음")

        print("== 회색 카드 전환 ==")
        func report(_ ok: Bool) -> SkinStoreReport {
            var r = SkinStoreReport(feed: SkinStoreSource.official.feedBase)
            if ok {
                r.signatureValid = true
                r.rawIndex = json
                r.rawSignature = sign(json)
                SkinStoreKit.parse(index: json, source: .official, into: &r)
            } else {
                r.error = .network("연결 끊김")
            }
            return r
        }
        func storeModel(_ c: SkinStoreIndexCache, fetch: @escaping (@escaping (SkinStoreReport) -> Void) -> Void) -> SkinStoreModel {
            let m = SkinStoreModel()
            m.log = { _ in }
            m.indexCache = c
            m.fetchIndex = { _, done in fetch(done) }
            return m
        }
        func skeleton(_ m: SkinStoreModel) -> Bool { SkinStoreView.showsSkeleton(phases: [m.phase], hasListings: !m.entries.isEmpty) }
        var pending: ((SkinStoreReport) -> Void)?
        let cold = storeModel(cache("cold")) { pending = $0 }
        expect(skeleton(cold), "받기 전(idle)에는 회색 카드")
        cold.loadIfNeeded()
        pump(timeout: 0.3) { false }
        expect(cold.phase == .loading && skeleton(cold), "받는 중이고 캐시가 없으면 회색 카드")
        pending?(report(true))
        pump(timeout: 1) { cold.phase == .loaded }
        expect(cold.phase == .loaded && cold.entries.count == 1 && !skeleton(cold) && !cold.fromCache, "목록이 오면 회색 카드를 내림")
        pump(timeout: 2) { fm.fileExists(atPath: cold.indexCache.signatureURL(.official).path) }
        expect(cold.indexCache.load(.official)?.skins.count == 1, "받은 목록을 캐시에 저장")

        print("== 캐시 먼저 보이기 ==")
        let warmCache = cache("warm")
        warmCache.save(json, signature: sign(json), source: .official)
        let warm = storeModel(warmCache) { _ in }
        let tw = now()
        warm.loadIfNeeded()
        let shown = pump(timeout: 1) { !warm.entries.isEmpty }
        expect(shown && warm.fromCache && warm.phase == .loading && !skeleton(warm), "새 목록을 기다리는 동안 캐시 목록을 보임(\(ms(now() - tw)))")

        print("== 네트워크 없이 캐시로 열기 ==")
        let offCache = cache("offline")
        offCache.save(json, signature: sign(json), source: .official)
        let off = storeModel(offCache) { $0(report(false)) }
        off.loadIfNeeded()
        pump(timeout: 1) { off.phase != .loading }
        expect(off.phase == .loaded && off.entries.count == 1 && off.banner?.isError == true, "연결이 끊겨도 캐시 목록과 알림을 보임")
        let none = storeModel(cache("empty")) { $0(report(false)) }
        none.loadIfNeeded()
        pump(timeout: 1) { none.phase != .loading }
        var failedPhase = false
        if case .failed = none.phase { failedPhase = true }
        expect(failedPhase && none.entries.isEmpty, "캐시가 없으면 종전처럼 실패 화면")

        print("== 동작 줄이기 ==")
        expect(!SkinStoreSkeleton.pulses(reduced: true) && SkinStoreSkeleton.pulses(reduced: false), "동작 줄이기가 켜지면 회색 카드가 깜박이지 않음")

        print("== 첫 화면 1초 이내 ==")
        SkinLikesModel.shared = quietLikes(SkinLikesTransport(counts: { [:] }, myLikes: { [] },
                                                              setLike: { _, _ in throw CommunityApiError(status: 503, code: "offline", text: "시험") },
                                                              creator: { SkinCreatorSummary(skins: [], likes: 0, downloads: 0) }))
        do {
            let t = now()
            let shop = SkinShopModel(store: SessionStore())
            for m in [shop.official, shop.community] {
                m.log = { _ in }
                m.indexCache = cache("window")
                m.fetchIndex = { _, _ in }
            }
            let board = BoardModel(settings: BoardSettings(defaults: UserDefaults(suiteName: "SessionPetStoreOpen-\(UUID().uuidString)") ?? .standard), fixtures: [])
            let window = SkinShopWindow.makeWindow(shop: shop, board: board, nav: SkinShopNav(), openManager: {})
            window.contentView?.layoutSubtreeIfNeeded()
            draw(window)
            let first = now() - t
            expect(first <= 1, "스킨 상점 창 첫 화면 \(ms(first)) (1초 이내)")
            pump(timeout: 0.3) { false }
            draw(window)
            expect(SkinStoreView.showsSkeleton(phases: [shop.official.phase, shop.community.phase], hasListings: false),
                   "스킨 상점 창은 목록을 받는 동안 회색 카드")
            window.close()
        }
        do {
            let t = now()
            let manager = SkinManagerWindow(store: SessionStore())
            let model = manager.model
            for m in [model.storeModel, model.communityModel] {
                m.log = { _ in }
                m.indexCache = cache("window")
                m.fetchIndex = { _, _ in }
            }
            model.reload()
            let window = SkinManagerWindow.makeWindow(model: model)
            window.contentView?.layoutSubtreeIfNeeded()
            let laidOut = now() - t
            draw(window)
            let first = now() - t
            expect(first <= 1, "스킨 관리 창 첫 화면 \(ms(first)) (1초 이내)")
            print("스킨 관리 창 첫 화면 중 모델 준비와 배치 \(ms(laidOut)), 화면 밖 창을 비트맵으로 그리기 \(ms(first - laidOut))")
            let stallProbe = MainStallProbe()
            stallProbe.start()
            let filled = pump(timeout: 15) { model.thumbnailsIdle }
            draw(window)
            print("내 스킨 미리보기 채움: \(ms(now() - t)) (스킨 \(model.skins.count)개, \(filled ? "완료" : "시간 초과"))")
            let stall = stallProbe.stop()
            expect(stall <= 0.2, "스킨 관리 창 첫 화면 뒤 미리보기를 채우는 동안 메인 스레드 최장 정지 \(ms(stall)) (0.2초 이내, 선택한 스킨 \(model.selected?.name ?? "기본 스킨"))")
            window.close()
        }
        print(failures == 0 ? "통과: 상점 창 열기 점검" : "실패: \(failures)건")
        return failures == 0 ? 0 : 1
    }

    private static func live() -> Int32 {
        SkinLikesModel.shared = quietLikes()
        let cacheRoot = FileManager.default.temporaryDirectory.appendingPathComponent("sessionpet-live-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheRoot) }
        print("== 창 열기(실제 주소, 화면 밖, 캐시 없음) ==")
        let probe = MainStallProbe()
        probe.start()
        let t0 = now()
        var last = t0
        func mark(_ name: String) {
            let t = now()
            print("\(name): +\(ms(t - last)) (누적 \(ms(t - t0)))")
            last = t
        }
        let shop = SkinShopModel(store: SessionStore())
        for m in [shop.official, shop.community] {
            m.log = { _ in }
            m.indexCache = SkinStoreIndexCache(root: cacheRoot)
        }
        mark("모델 준비(내 스킨 폴더 스캔 포함)")
        let window = SkinShopWindow.makeWindow(shop: shop, board: BoardModel(fixtures: []), nav: SkinShopNav(), openManager: {})
        mark("창 만들기")
        draw(window)
        mark("첫 화면 그리기(SwiftUI 첫 렌더)")
        let stores = [shop.official, shop.community]
        pump(timeout: 2) { stores.allSatisfy { $0.phase != .idle } }
        draw(window)
        mark("목록 자리 표시(회색 카드)")
        let filled = pump(timeout: 30) { stores.allSatisfy { $0.phase != .idle && $0.phase != .loading } }
        mark("목록 받기 완료(\(filled ? "완료" : "시간 초과"), 공식 \(shop.official.entries.count)개, 커뮤니티 \(shop.community.entries.count)개)")
        draw(window)
        mark("목록 그리기")
        var count = 0
        var lastArrival = now()
        pump(timeout: 20) {
            let n = stores.reduce(0) { $0 + $1.previews.count }
            if n != count {
                count = n
                lastArrival = now()
            }
            return now() - lastArrival > 2.5
        }
        print("보이는 미리보기 채움: 누적 \(ms(lastArrival - t0)), \(count)장")
        draw(window)
        print("메인 스레드 최장 정지: \(ms(probe.stop()))")
        window.close()

        print("== 다시 열기(실제 주소, 캐시 있음) ==")
        let saved = pump(timeout: 3) { FileManager.default.fileExists(atPath: SkinStoreIndexCache(root: cacheRoot).signatureURL(.official).path) }
        let warmProbe = MainStallProbe()
        warmProbe.start()
        let tw = now()
        let warm = SkinShopModel(store: SessionStore())
        for m in [warm.official, warm.community] {
            m.log = { _ in }
            m.indexCache = SkinStoreIndexCache(root: cacheRoot)
        }
        let warmWindow = SkinShopWindow.makeWindow(shop: warm, board: BoardModel(fixtures: []), nav: SkinShopNav(), openManager: {})
        draw(warmWindow)
        print("첫 화면 그리기: \(ms(now() - tw)) (캐시 저장 \(saved ? "됨" : "안 됨"))")
        pump(timeout: 2) { !warm.official.entries.isEmpty }
        draw(warmWindow)
        print("목록 그리기: \(ms(now() - tw)) (공식 \(warm.official.entries.count)개, 캐시에서 \(warm.official.fromCache ? "읽음" : "안 읽음"))")
        pump(timeout: 30) { [warm.official, warm.community].allSatisfy { $0.phase != .idle && $0.phase != .loading } }
        print("새 목록 받기 완료: \(ms(now() - tw))")
        print("메인 스레드 최장 정지: \(ms(warmProbe.stop()))")
        warmWindow.close()

        print("== 구간별 ==")
        components()
        print("== 스킨 관리 창 열기(화면 밖) ==")
        let mineProbe = MainStallProbe()
        mineProbe.start()
        let t1 = now()
        let mine = SkinManagerWindow(store: SessionStore())
        mine.model.reload()
        let mineWindow = SkinManagerWindow.makeWindow(model: mine.model)
        draw(mineWindow)
        print("내 스킨 탭 첫 화면: \(ms(now() - t1)) (스킨 \(mine.model.skins.count)개)")
        pump(timeout: 15) { mine.model.thumbnailsIdle }
        draw(mineWindow)
        print("내 스킨 미리보기 채움: \(ms(now() - t1)), 메인 스레드 최장 정지: \(ms(mineProbe.stop()))")
        mineWindow.close()
        print("== 내 스킨 편집 칸 구간별(메인 스레드 밖에서 하는 일) ==")
        editorComponents(mine.model)
        return 0
    }

    /// 선택한 스킨의 기본 칸마다 미리보기 그리기, 파일 썸네일, 움직이는 그림 판정에 걸리는 시간을 따로 잰다.
    /// `look`은 그림을 기다리지 않고 돌아오므로 호출 시간도 함께 보인다.
    private static func editorComponents(_ model: SkinManagerModel) {
        guard let info = model.selected else {
            print("선택한 스킨 없음(기본 스킨)")
            return
        }
        var drawTotal = 0.0
        var stillTotal = 0.0
        var countTotal = 0.0
        var lookTotal = 0.0
        for slot in SkinSlot.basic {
            let files = info.files(for: slot)
            var t = now()
            _ = SkinAnimator.animation(info: info, slot: slot, side: 80, scale: 2, reduced: false)
            drawTotal += now() - t
            t = now()
            for f in files { _ = SkinImageKit.loadStill(f).flatMap { SkinImageKit.downsample($0, maxPixel: 96) } }
            stillTotal += now() - t
            t = now()
            for f in files { _ = GifDecoder.frameCount(f) }
            countTotal += now() - t
            model.reload()
            t = now()
            _ = model.look(slot)
            lookTotal += now() - t
        }
        print("스킨 \(info.name): 칸 미리보기 그리기 \(ms(drawTotal)), 파일 썸네일 \(ms(stillTotal)), 움직이는 그림 판정 \(ms(countTotal)), look 호출 \(ms(lookTotal))")
        pump(timeout: 15) { model.thumbnailsIdle }
    }

    private static func components() {
        func timed<T>(_ name: String, _ body: () -> T) -> T {
            let t = now()
            let out = body()
            print("\(name): \(ms(now() - t))")
            return out
        }
        func fetch(_ name: String, _ url: URL, limit: Int, header: String? = nil) -> (Data?, String?) {
            var result: (Data?, String?)?
            let t = now()
            FeedFetcher.fetch(url, limit: limit, header: header) { r, h in
                DispatchQueue.main.async {
                    if case .success(let d) = r { result = (d, h) } else { result = (nil, nil) }
                }
            }
            pump(timeout: 30) { result != nil }
            print("\(name): \(ms(now() - t))\(result?.0 == nil ? " (실패)" : " (\(result?.0?.count ?? 0)B)")")
            return result ?? (nil, nil)
        }
        for source in [SkinStoreSource.official, .community] {
            let base = source.feedBase
            let (json, headerSig) = fetch("\(source.label) index.json 네트워크", base.appendingPathComponent("index.json"),
                                          limit: source.indexLimit, header: SkinStoreKit.signatureHeader)
            guard let json else { continue }
            var sigText = headerSig
            if sigText == nil {
                let (sig, _) = fetch("\(source.label) index.json.sig 네트워크", base.appendingPathComponent("index.json.sig"), limit: 4096)
                sigText = sig.map { String(decoding: $0, as: UTF8.self) }
            }
            guard let key = try? source.publicKey(), let sigText,
                  let raw = Data(base64Encoded: sigText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                print("\(source.label) 서명 확인 불가")
                continue
            }
            let ok = timed("\(source.label) 서명 검증") { key.isValidSignature(raw, for: json) }
            var report = SkinStoreReport(feed: base)
            timed("\(source.label) 디코딩·정리") { SkinStoreKit.parse(index: json, source: source, into: &report) }
            print("\(source.label) 서명 \(ok ? "통과" : "실패"), 스킨 \(report.index?.skins.count ?? 0)개")
            if source == .official, let entries = report.index?.skins.prefix(6) {
                var done = 0
                var datas: [Data] = []
                let t = now()
                for e in entries {
                    SkinStoreKit.fetchPreview(e, source: source) { r in
                        DispatchQueue.main.async {
                            done += 1
                            if case .success(let d) = r { datas.append(d) }
                        }
                    }
                }
                pump(timeout: 30) { done == entries.count }
                print("미리보기 \(entries.count)장 동시 받기: \(ms(now() - t)), 평균 \(datas.isEmpty ? 0 : datas.reduce(0) { $0 + $1.count } / datas.count / 1024)KB")
                let td = now()
                for d in datas {
                    guard let image = NSImage(data: d) else { continue }
                    let thumb = NSImage(size: NSSize(width: 96, height: 96))
                    thumb.lockFocus()
                    image.draw(in: NSRect(x: 0, y: 0, width: 96, height: 96))
                    thumb.unlockFocus()
                }
                print("미리보기 \(datas.count)장 디코딩·96pt 그리기(메인): \(ms(now() - td))")
            }
        }
        if let url = SkinStoreStatsKit.url {
            _ = fetch("내려받기 집계 네트워크", url, limit: SkinStoreStatsKit.maxBytes)
        }
        var likesDone = false
        let tl = now()
        var tCounts = 0.0
        Task {
            _ = try? await SkinLikesHTTP.live.counts()
            tCounts = now() - tl
            _ = try? await SkinLikesHTTP.live.myLikes()
            likesDone = true
        }
        pump(timeout: 60) { likesDone }
        print("좋아요 수 조회: \(ms(tCounts)), 이어서 내 좋아요 조회까지: \(ms(now() - tl))")
        _ = timed("내 스킨 폴더 스캔(SkinStore.list)") { SkinStore.list(includeEmpty: true).count }
        _ = timed("앱 견본 스캔") { SkinStore.bundledSamples().count }
    }
}
