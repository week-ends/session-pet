import AppKit
import SwiftUI

/// 화면 녹화 권한 없이 실제 뷰를 PNG로 렌더링한다(`--snapshot <폴더>`).
@MainActor
enum Snapshot {
    /// 실제 스캔 결과만으로 목록 패널을 밝은 화면과 어두운 화면 두 장으로 그린다(`--snapshot-list <폴더>`).
    static func list(dir: String, prefix: String, usageSample: Bool = false, usageDenied: Bool = false) {
        _ = NSApplication.shared
        let store = SessionStore()
        let usage = UsageMonitor()
        if usageSample {
            let now = Date()
            usage.inject(UsageSnapshot(
                fiveHour: UsageWindow(percent: 93, resetsAt: now.addingTimeInterval(2 * 3600 + 5 * 60)),
                sevenDay: UsageWindow(percent: 74, resetsAt: now.addingTimeInterval(3 * 86400)),
                models: [
                    ModelUsage(label: "Fable", window: UsageWindow(percent: 41, resetsAt: now.addingTimeInterval(3 * 86400))),
                    ModelUsage(label: "Opus", window: UsageWindow(percent: 12, resetsAt: now.addingTimeInterval(3 * 86400))),
                    ModelUsage(label: "Cowork", window: UsageWindow(percent: 5, resetsAt: now.addingTimeInterval(3 * 86400)))
                ]))
        }
        if usageDenied { usage.injectForSnapshot(state: .needsPermission) }
        let scanner = SessionScanner(summarize: false)
        _ = scanner.scan()
        let list = scanner.scan()
        store.inject(list)
        let groups = [SessionState.waiting, .working, .idle].compactMap { s -> (SessionState, Int)? in
            let n = list.filter { $0.state == s }.count
            return n == 0 ? nil : (s, n)
        }
        let h = ListMetrics.contentHeight(groups: groups, cap: 4000, usageLine: usage.state.line != nil, accountLine: usage.account != nil) + ListMetrics.margin * 2
        for (name, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let scene = SessionListView(store: store, usage: usage, onSelect: { _ in })
                .environment(\.snapshotMode, true)
                .frame(height: h)
                .padding(24)
                .background(scheme == .dark ? Color(white: 0.14) : Color(red: 0.9, green: 0.92, blue: 0.96))
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: scene)
            renderer.scale = 2
            if let img = renderer.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                let path = "\(dir)/\(prefix)-\(name).png"
                BundledSkins.writeOutput(png, toPath: path)
                print(path)
            }
        }
    }

    static func run(dir: String) {
        _ = NSApplication.shared
        let store = SessionStore()
        let scanner = SessionScanner(summarize: false)
        _ = scanner.scan()
        var list = scanner.scan()
        list.append(SessionInfo(
            id: "demo", pid: 0, relatedPids: [], isBackground: false, cwd: "/tmp", title: "결제 취소 API 리뷰 반영",
            titleCandidates: [], activity: "AskUserQuestion · 반영 방식 선택", state: .waiting, waitingKind: .answer,
            since: Date().addingTimeInterval(-180), warning: nil))
        list.append(SessionInfo(
            id: "demo2", pid: 0, relatedPids: [], isBackground: false, cwd: "/tmp", title: "쿠폰 만료 배치 점검",
            titleCandidates: [], activity: "Bash · ./gradlew :coupon:test", state: .working, waitingKind: nil,
            since: Date().addingTimeInterval(-12), warning: nil))
        list.append(SessionInfo(
            id: "demo3", pid: 0, relatedPids: [], isBackground: true, cwd: "/tmp", title: "손상된 기록 예시",
            titleCandidates: [], activity: "대화 기록을 해석하지 못했어요", state: .idle, waitingKind: nil,
            since: Date().addingTimeInterval(-3600), warning: "대화 기록을 해석하지 못했어요"))
        for i in list.indices {
            switch list[i].id {
            case "demo":
                list[i].summary = SessionSummary(situation: "리뷰 3건 반영, 커밋 대기", blocker: "반영 방식 선택 대기", next: "방식 A·B 중 선택해 답하기")
                list[i].summaryStatus = .ready
            case "demo2": list[i].summaryStatus = .pending
            case "demo3": list[i].summaryStatus = .failed
            default: break
            }
        }
        list.sort { $0.state != $1.state ? $0.state < $1.state : $0.since > $1.since }
        store.inject(list)

        let skin = store.skin
        let suffix = skin == nil ? "" : "-skin"
        for (scheme_name, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
            let name = "\(suffix.isEmpty ? "" : "skin-")\(scheme_name)"
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let groups = [SessionState.waiting, .working, .idle].compactMap { s -> (SessionState, Int)? in
                let n = list.filter { $0.state == s }.count
                return n == 0 ? nil : (s, n)
            }
            let h = ListMetrics.contentHeight(groups: groups, cap: 2000) + ListMetrics.margin * 2
            let bubbleModel = BubbleModel()
            bubbleModel.item = BubbleItem(sessionId: "demo", title: "결제 취소 API 리뷰 반영", phrase: "답 기다려요", since: Date().addingTimeInterval(-180), notice: false, next: "방식 A·B 중 선택해 답하기")

            let scene = HStack(alignment: .bottom, spacing: 28) {
                VStack(spacing: 6) {
                    BubbleView(model: bubbleModel, tailX: 150, tailOnBottom: true, onTap: {})
                    HStack(spacing: 4) {
                        PetStateTile(skin: skin, state: .idle, waiting: 0, working: 0)
                        PetStateTile(skin: skin, state: .working, waiting: 0, working: 2)
                        PetStateTile(skin: skin, state: .waiting, waiting: 2, working: 1)
                    }
                }
                SessionListView(store: store, usage: UsageMonitor(), onSelect: { _ in })
                    .environment(\.snapshotMode, true)
                    .environment(\.forcedExpandId, "demo")
                    .frame(height: h)
            }
            .padding(36)
            .background(
                LinearGradient(
                    colors: scheme == .dark ? [Color(white: 0.11), Color(white: 0.2)] : [Color(red: 0.86, green: 0.9, blue: 0.97), Color(red: 0.96, green: 0.93, blue: 0.9)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .environment(\.colorScheme, scheme)

            let renderer = ImageRenderer(content: scene)
            renderer.scale = 2
            if let img = renderer.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                let path = "\(dir)/snapshot-\(name).png"
                BundledSkins.writeOutput(png, toPath: path)
                print(path)
            }

            let big = HStack(spacing: 24) {
                PetStateTile(skin: skin, state: .idle, waiting: 0, working: 0)
                PetStateTile(skin: skin, state: .working, waiting: 0, working: 2)
                PetStateTile(skin: skin, state: .waiting, waiting: 2, working: 1)
            }
            .scaleEffect(3)
            .frame(width: 80 * 3 * 3 + 24 * 6, height: 80 * 3)
            .padding(24)
            .background(scheme == .dark ? Color(white: 0.14) : Color(white: 0.96))
            .environment(\.colorScheme, scheme)
            let r2 = ImageRenderer(content: big)
            r2.scale = 2
            if let img = r2.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                BundledSkins.writeOutput(png, toPath: "\(dir)/pet-\(name).png")
            }

            let sizes = VStack(alignment: .leading, spacing: 16) {
                ForEach(PetSize.menuSteps, id: \.side) { option in
                    HStack(alignment: .bottom, spacing: 16) {
                        PetStateTile(skin: skin, state: .idle, waiting: 0, working: 0, side: CGFloat(option.side))
                        PetStateTile(skin: skin, state: .working, waiting: 0, working: 2, side: CGFloat(option.side))
                        PetStateTile(skin: skin, state: .waiting, waiting: 2, working: 1, side: CGFloat(option.side))
                    }
                }
            }
            .padding(24)
            .background(scheme == .dark ? Color(white: 0.14) : Color(white: 0.96))
            .environment(\.colorScheme, scheme)
            let r3 = ImageRenderer(content: sizes)
            r3.scale = 2
            if let img = r3.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                BundledSkins.writeOutput(png, toPath: "\(dir)/pet-sizes-\(name).png")
            }
        }
    }
}

extension Snapshot {
    /// 크기와 스킨을 정해 세 상태의 프레임을 차례로 그리며 장 수, 걸린 시간, 프로세스 상주 메모리를 출력한다(`--bench-memory <pt> [스킨|default]`).
    static func benchMemory(side: CGFloat, skin: String?) {
        _ = NSApplication.shared
        func rss() -> Int {
            var info = mach_task_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
            }
            return kr == KERN_SUCCESS ? Int(info.resident_size) / 1_048_576 : -1
        }
        print("시작 rss=\(rss())MB")
        for round in 0..<2 {
            for st in SkinSlot.basic {
                let t0 = Date()
                let a = PetFrames.animation(for: st, side: side, scale: 2, skin: skin)
                print("\(round) \(st) 프레임=\(a.frames.count) 한변=\(a.frames.first?.width ?? 0)px \(Int(Date().timeIntervalSince(t0) * 1000))ms rss=\(rss())MB")
            }
        }
    }

    /// 크기별 펫과 배지를 한 장에 그린다(`--snapshot-sizes <파일> [--skin <스킨|default>[,<스킨>...]] [--sides 48,80,128,200] [--scale 3]`).
    /// 스킨과 크기마다 한 행에 유휴, 작업, 대기, 두 자리 수 배지를 늘어놓는다.
    static func sizes(path: String, skins: [String?], sides: [CGFloat], scale: CGFloat) {
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named: .aqua)
        let rows = skins.flatMap { skin in sides.map { (skin, $0) } }
        let board = VStack(alignment: .leading, spacing: 22) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                let (skin, side) = row
                HStack(alignment: .bottom, spacing: 20) {
                    Text("\(skin ?? "default")\n\(Int(side)) pt")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 96, alignment: .leading)
                    PetStateTile(skin: skin, state: .idle, waiting: 0, working: 0, side: side)
                    PetStateTile(skin: skin, state: .working, waiting: 0, working: 2, side: side)
                    PetStateTile(skin: skin, state: .waiting, waiting: 2, working: 1, side: side)
                    PetStateTile(skin: skin, state: .waiting, waiting: 12, working: 12, side: side)
                }
            }
        }
        .padding(24)
        .background(Color(white: 0.96))
        .environment(\.colorScheme, .light)
        let r = ImageRenderer(content: board)
        r.scale = scale
        if let img = r.cgImage, let png = SkinImageKit.pngData(img) {
            BundledSkins.writeOutput(png, toPath: path)
            print(path)
        }
    }

    /// 스킨의 상태별 프레임을 시간 순서로 늘어놓아 PNG로 저장한다(`--snapshot-skin <스킨> <파일>`).
    static func skin(id: String, path: String) {
        _ = NSApplication.shared
        PetFrames.resetSkins()
        let steps = [0.0, 0.25, 0.5, 0.75]
        let rows = VStack(alignment: .leading, spacing: 10) {
            ForEach(SkinSlot.basic, id: \.self) { st in
                let a = PetFrames.animation(for: st, side: 104, scale: 2, skin: id)
                HStack(spacing: 12) {
                    Text(st.label)
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 40, alignment: .leading)
                    ForEach(steps, id: \.self) { k in
                        Image(decorative: a.frames[min(a.frames.count - 1, Int(Double(a.frames.count) * k))], scale: 2)
                            .frame(width: 104, height: 104)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.93)))
                    }
                    Text("\(a.frames.count)프레임 \(String(format: "%.1f", a.duration))초")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .background(Color.white)
        .environment(\.colorScheme, .light)
        let r = ImageRenderer(content: rows)
        r.scale = 2
        if let img = r.cgImage, let png = SkinImageKit.pngData(img) {
            BundledSkins.writeOutput(png, toPath: path)
            print(path)
        }
    }

    /// 스킨 관리 창을 화면에 띄우지 않고 그려 라이트·다크 PNG로 저장한다(`--snapshot-manager <폴더> [--select <스킨>]`).
    static func manager(dir: String, select: String?, prefix: String = "", slot: SkinSlot = .idle) {
        _ = NSApplication.shared
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            let model = SkinManagerModel(store: SessionStore())
            if let select { model.selection = select }
            model.activeState = slot
            model.showMore = true
            let host = NSHostingView(rootView: SkinManagerView(model: model).environment(\.snapshotMode, true))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 1240),
                                  styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            let path = "\(dir)/skin-manager-\(prefix)\(name).png"
            BundledSkins.writeOutput(rep.representation(using: .png, properties: [:]), toPath: path)
            print(path)
        }
    }

    /// 스킨 상점 탭을 밝은 모양과 어두운 모양으로 그린다(`--snapshot-store <폴더>`). 네트워크 없이 견본 목록을 채운다. 활동·올린 스킨 화면도 두 모양으로 그린다.
    static func store(dir: String) {
        _ = NSApplication.shared
        func sample(_ color: NSColor) -> NSImage {
            let img = NSImage(size: NSSize(width: 192, height: 192))
            img.lockFocus()
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 24, y: 24, width: 144, height: 144)).fill()
            img.unlockFocus()
            return img
        }
        let colors: [NSColor] = [.systemOrange, .systemTeal, .systemPink]
        let names = ["견본 하나", "견본 둘", "견본 셋"]
        let entries = names.enumerated().map { i, name in
            SkinStoreEntry(id: "sample-\(i + 1)", name: name, author: "SessionPet", description: "상점 화면을 확인하기 위한 견본 설명입니다. 두 줄이 넘어가면 줄여서 보입니다.",
                           file: "sample-\(i + 1).sessionpet-skin", sha256: String(repeating: "a", count: 64), size: 180_000 + i * 90_000,
                           preview: "sample-\(i + 1).png", previewSha256: String(repeating: "b", count: 63) + "\(i)", tags: ["밈", "견본"],
                           minAppVersion: i == 2 ? "9.0.0" : "2.0.0")
        }
        let previews = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($1.previewSha256, sample(colors[$0])) })
        let suite = "SessionPetStoreSnapshot-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return }
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        func at(_ ago: TimeInterval) -> String { ISO8601DateFormatter().string(from: now.addingTimeInterval(-ago)) }
        let summary = SkinCreatorSummary(skins: [.init(id: "sample-1", likes: 12, downloads: 40, installs: 31, newLikes: 3, newInstalls: 0),
                                                 .init(id: "sample-2", likes: 7, downloads: 22, installs: 18, newLikes: 1, newInstalls: 5)],
                                         likes: 19, downloads: 62, installs: 49, newLikes: 4, newInstalls: 5, recentSince: String(at(6 * 86_400).prefix(10)))
        let communities = [
            BoardCommunity(tag: "스킨", name: "스킨", emoji: "🎨", description: "만든 스킨 자랑", posts30: 4, subscribers: nil),
            BoardCommunity(tag: "기능제안", name: "의견", emoji: "💡", description: "바라는 기능", posts30: 2, subscribers: nil),
        ]
        for (page, label) in [(ShopPage.home, ""), (.insights, "-insights"), (.upload, "-upload"), (.liked, "-liked")] {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: appearance)
                let shop = SkinShopModel(store: SessionStore())
                shop.official.loadForSnapshot(entries: entries, previews: previews)
                if page == .home { shop.official.show("'견본 하나'을(를) 받았어요. 적용을 누르면 펫에 보입니다", error: false) }
                let activity = SkinStoreActivityModel()
                activity.setFixture(summary: summary)
                let board = BoardModel(settings: BoardSettings(defaults: defaults), fixtures: [])
                for tag in ["스킨", "기능제안"] where !board.isSubscribed(tag) { board.toggleSubscription(tag) }
                board.setThreadsFixture(communities: communities, communityNew: ["스킨": 2], activityCount: 3)
                let nav = SkinShopNav(page: page, activity: activity)
                let view = SkinShopView(shop: shop, board: board, nav: nav, openManager: {})
                let host = NSHostingView(rootView: view.environment(\.snapshotMode, true))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 680),
                                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.4))
                host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                let path = "\(dir)/skin-store\(label)-\(name).png"
                BundledSkins.writeOutput(rep.representation(using: .png, properties: [:]), toPath: path)
                print(path)
            }
        }
    }

    /// 커뮤니티 화면을 서버 없이 견본 글로 그려 PNG 여섯 장으로 저장한다(`--snapshot-board <폴더>`).
    /// 한 장에 화면 둘을 나란히 둔다. 1: 추천 탭과 작성창(밝게), 2: 구독 중 탭 새 글 알약과 빈 상태(어둡게), 3: 스레드와 태그 페이지(밝게),
    /// 4: 활동과 저장됨(밝게), 5: 검색과 내 글(어둡게), 6: 스레드 넓게·좁게(어둡게). 첫 글은 "반영됨", 스레드 마지막 답글은 운영자 답글이다.
    static func board(dir: String) {
        _ = NSApplication.shared
        let suite = "SessionPetBoardSnapshot-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return }
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = BoardSettings(defaults: defaults)
        settings.alias = "별이"

        func sample(_ color: NSColor, _ size: NSSize) -> NSImage {
            let img = NSImage(size: size)
            img.lockFocus()
            NSGradient(colors: [color, color.blended(withFraction: 0.55, of: .white) ?? color])?.draw(in: NSRect(origin: .zero, size: size), angle: 40)
            img.unlockFocus()
            return img
        }
        func iso(_ ago: TimeInterval) -> String { ISO8601DateFormatter().string(from: Date().addingTimeInterval(-ago)) }
        func image(_ key: String, _ w: Int, _ h: Int, _ color: NSColor) -> BoardImage {
            let path = "board/images/\(key).png"
            BoardSnapshotSupport.primeImage(sample(color, NSSize(width: w, height: h)), path: path)
            return BoardImage(path: path, type: "image/png", width: w, height: h, size: 1000)
        }
        func author(_ name: String, _ tag: String) -> BoardAuthor { BoardAuthor(name: name, tag: tag) }

        let posts = [
            BoardPost(id: 1_795_000_000_000_500, author: author("모카", "a1b2c3"),
                      body: "스킨 검색에 초성 검색이 있으면 좋겠어요. 지금은 이름을 다 쳐야 해서 스킨이 많아지면 찾기 어려워요.",
                      createdAt: iso(300), tags: ["기능제안", "스킨"], images: [], replyCount: 4, likeCount: 12, liked: true, status: "done"),
            BoardPost(id: 1_795_000_000_000_400, author: author("라떼", "d4e5f6"),
                      body: "말풍선이 가끔 펫 얼굴을 가려요. 화면 가장자리에서만 생기는 것 같아요.",
                      createdAt: iso(2 * 3600), tags: ["버그"], images: [image("aaaaaaaaaaaaaaa1", 640, 380, .systemOrange)], replyCount: 1, likeCount: 3, liked: false),
            BoardPost(id: 1_795_000_000_000_300, author: author("코코", "778899"),
                      body: "새로 만든 스킨 후보예요. 어떤 색이 좋을까요?",
                      createdAt: iso(26 * 3600), tags: ["스킨", "질문"],
                      images: [image("aaaaaaaaaaaaaaa2", 400, 400, .systemTeal), image("aaaaaaaaaaaaaaa3", 400, 400, .systemPink), image("aaaaaaaaaaaaaaa4", 300, 400, .systemIndigo)],
                      replyCount: 0, likeCount: 0, liked: false),
            BoardPost(id: 1_795_000_000_000_200, author: author("두유", "0f1e2d"),
                      body: "알림 소리를 끌 수 있나요?", createdAt: iso(3 * 86_400), tags: ["질문"], images: [], replyCount: 2, likeCount: 1, liked: false),
        ]
        let replies = [
            BoardReply(id: 1_795_000_000_000_501, author: author("라떼", "d4e5f6"), body: "저도 같은 생각이에요. 초성 검색이면 ㅅㅋ만 쳐도 나오겠네요.", createdAt: iso(240)),
            BoardReply(id: 1_795_000_000_000_502, author: author("두유", "0f1e2d"), body: "스킨 관리 창에 이미 검색이 있어요. 거기에 붙이면 될 것 같아요.", createdAt: iso(120)),
            BoardReply(id: 1_795_000_000_000_503, author: author("모카", "a1b2c3"), body: "맞아요, 거기요!", createdAt: iso(40)),
            BoardReply(id: 1_795_000_000_000_504, author: author("운영자", "admin"), body: "다음 버전에서 스킨 검색에 초성 검색을 넣었어요.", createdAt: iso(20), official: true),
        ]

        let communityList = [
            BoardCommunity(tag: "기능제안", name: "기능제안", emoji: "💡", description: "펫에 바라는 기능을 적어 주세요", posts30: 18, subscribers: 42),
            BoardCommunity(tag: "버그", name: "버그", emoji: "🐞", description: "이상하게 움직이면 알려 주세요", posts30: 7, subscribers: 15),
            BoardCommunity(tag: "스킨", name: "스킨", emoji: "🎨", description: "만든 스킨과 만들고 싶은 스킨 이야기", posts30: 11, subscribers: nil),
            BoardCommunity(tag: "질문", name: "질문", emoji: "❓", description: "쓰는 법이 궁금할 때", posts30: 4, subscribers: nil),
        ]
        let decorated = posts.map { raw -> BoardPost in
            var post = raw
            if let found = communityList.first(where: { $0.tag == post.tags.first }) { post.community = BoardCommunityBadge(name: found.name, emoji: found.emoji) }
            post.saved = post.id == posts[1].id
            return post
        }
        func model(_ list: [BoardPost]) -> BoardModel {
            let made = BoardModel(settings: settings, fixtures: list)
            made.setThreadsFixture(communities: communityList, communityNew: ["버그": 2, "스킨": 1], activityCount: 3)
            return made
        }
        func pane(_ view: some View, width: CGFloat = 760) -> some View {
            view.frame(width: width, height: 800, alignment: .top).background(Color(nsColor: .windowBackgroundColor))
        }

        let recommended = model(decorated)
        recommended.setNewCountForFixture(3)

        let composing = model(decorated)
        composing.composeBody = "상점에서 받은 스킨을 바로 즐겨찾기에 넣을 수 있으면 좋겠어요."
        composing.composeTags = ["기능제안", "스킨"]
        composing.setThreadsFixture(communities: communityList.filter { $0.tag != "기능제안" }, communityNew: [:], activityCount: 0)

        let following = model(decorated)
        for tag in ["버그", "스킨"] where !following.isSubscribed(tag) { following.toggleSubscription(tag) }
        following.selectTab(.subscribed)
        following.setNewCountForFixture(3)

        let narrow = model(decorated)

        let threaded = model(decorated)
        threaded.openThreadForFixture(decorated[0], replies: replies)
        let threadedDark = model(decorated)
        threadedDark.openThreadForFixture(decorated[0], replies: replies)
        let threadedNarrow = model(decorated)
        threadedNarrow.openThreadForFixture(decorated[0], replies: replies)

        let community = model(decorated)
        community.navigate(.community("기능제안"))
        community.setThreadsFixture(info: BoardCommunityInfo(tag: "기능제안", official: true, name: "기능제안", emoji: "💡", description: "펫에 바라는 기능을 적어 주세요",
                                                             posts: 124, posts30: 18, subscribers: 42, subscribed: true))

        let activity = model(decorated)
        activity.navigate(.activity)
        activity.setThreadsFixture(activity: [
            BoardActivityItem(kind: "reply", at: iso(240), target: .init(type: "post", id: String(decorated[0].id)), count: 1, actor: author("라떼", "d4e5f6"), preview: "저도 같은 생각이에요. 초성 검색이면 ㅅㅋ만 쳐도 나오겠네요."),
            BoardActivityItem(kind: "post_like", at: iso(3600), target: .init(type: "post", id: String(decorated[0].id)), count: 4, preview: "스킨 검색에 초성 검색이 있으면 좋겠어요"),
            BoardActivityItem(kind: "skin_like", at: iso(5 * 3600), target: .init(type: "skin", id: "neko-blue"), count: 2),
            BoardActivityItem(kind: "skin_install", at: iso(2 * 86_400), target: .init(type: "skin", id: "neko-blue"), count: 6),
        ], activitySeenBefore: iso(2 * 3600))

        let saved = model(decorated)
        saved.navigate(.saved)
        saved.setThreadsFixture(list: decorated.filter { $0.saved == true })

        let search = model(decorated)
        search.navigate(.search)

        let mine = model(decorated)
        mine.navigate(.mine)
        mine.setThreadsFixture(list: [])

        let scenes: [(String, NSAppearance.Name, AnyView, AnyView)] = [
            ("board-1-home-compose-light", .aqua,
             AnyView(pane(BoardRootView(model: recommended))), AnyView(pane(BoardSnapshotSupport.composeSheet(model: composing), width: 480))),
            ("board-2-following-narrow-dark", .darkAqua,
             AnyView(pane(BoardRootView(model: following))), AnyView(pane(BoardRootView(model: narrow), width: 484))),
            ("board-3-thread-community-light", .aqua,
             AnyView(pane(BoardRootView(model: threaded))), AnyView(pane(BoardRootView(model: community)))),
            ("board-4-activity-saved-light", .aqua,
             AnyView(pane(BoardRootView(model: activity))), AnyView(pane(BoardRootView(model: saved)))),
            ("board-5-search-mine-dark", .darkAqua,
             AnyView(pane(BoardRootView(model: search))), AnyView(pane(BoardRootView(model: mine)))),
            ("board-6-thread-official-dark", .darkAqua,
             AnyView(pane(BoardRootView(model: threadedDark))), AnyView(pane(BoardRootView(model: threadedNarrow), width: 484))),
        ]
        for (name, appearance, left, right) in scenes {
            NSApp.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: HStack(spacing: 0) { left; Divider(); right }.fixedSize())
            let size = host.fittingSize
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            let path = "\(dir)/\(name).png"
            BundledSkins.writeOutput(rep.representation(using: .png, properties: [:]), toPath: path)
            print(path)
        }
    }

    /// 스킨 파일 하나의 상세 시트를 그린다(`--snapshot-store-detail <스킨 파일> <파일> [reduced]`).
    /// `SESSIONPET_TEST_HOOKS=1`과 `SESSIONPET_STORE_CACHE`가 있어야 하며 네트워크와 설치 없이 그 캐시 폴더에 풀어 그린다.
    static func storeDetail(archive: String, path: String, reduced: Bool) {
        _ = NSApplication.shared
        guard UpdateKit.testHooksEnabled, ProcessInfo.processInfo.environment["SESSIONPET_STORE_CACHE"] != nil,
              let data = try? Data(contentsOf: URL(fileURLWithPath: archive)) else {
            print("SESSIONPET_TEST_HOOKS=1, SESSIONPET_STORE_CACHE, 읽을 수 있는 스킨 파일이 필요합니다")
            return
        }
        let id = URL(fileURLWithPath: archive).deletingPathExtension().lastPathComponent
        let entry = SkinStoreEntry(id: id, name: id, author: "SessionPet", description: "상세 시트를 확인하기 위한 견본 설명입니다.",
                                   file: "\(id).sessionpet-skin", sha256: SkinStoreKit.sha256Hex(data), size: data.count,
                                   preview: "\(id).png", previewSha256: String(repeating: "b", count: 64), tags: ["밈", "견본"],
                                   minAppVersion: "2.0.0")
        let listing = SkinStoreListing(source: .official, entry: entry)
        do {
            _ = try SkinStorePreviewCache.extract(data: data, listing: listing)
        } catch {
            print("풀기 실패: \(error.localizedDescription)")
            return
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        let model = SkinShopModel(store: nil)
        model.official.loadForSnapshot(entries: [entry], previews: [:])
        let host = NSHostingView(rootView: SkinStoreDetailSheet(model: model, store: model.official, listing: listing, reducedOverride: reduced)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.snapshotMode, true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        BundledSkins.writeOutput(rep.representation(using: .png, properties: [:]), toPath: path)
        print(path)
    }

    /// 처음 설정 창을 Claude Code가 있는 Mac과 없는 Mac 두 경우로 그린다(`--snapshot-onboarding <폴더>`).
    static func onboarding(dir: String) {
        _ = NSApplication.shared
        let withCode = EnvironmentReport(desktopInstalled: true, desktopVersion: "5.0.0", desktopRunning: true,
                                         claudeCodePath: "/usr/local/bin/claude", claudeCodeLogin: true)
        let withoutCode = EnvironmentReport(desktopInstalled: true, desktopVersion: "5.0.0", desktopRunning: true,
                                            claudeCodePath: nil, claudeCodeLogin: false)
        for (name, env) in [("with-code", withCode), ("desktop-only", withoutCode)] {
            let model = OnboardingModel(env: env, notifier: nil)
            let usage = UsageMonitor()
            usage.injectForSnapshot(guided: false)
            let host = NSHostingView(rootView: OnboardingView(model: model, store: SessionStore(), usage: usage))
            let size = host.fittingSize
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            let path = "\(dir)/onboarding-\(name).png"
            BundledSkins.writeOutput(rep.representation(using: .png, properties: [:]), toPath: path)
            print(path)
        }
    }

    /// 여러 스킨의 기본 3칸을 한 장에 그린다(`--snapshot-skins-compat <파일> <스킨,스킨,...>`).
    static func compat(path: String, skins: [String]) {
        _ = NSApplication.shared
        PetFrames.resetSkins()
        let rows = VStack(alignment: .leading, spacing: 14) {
            ForEach(skins, id: \.self) { id in
                HStack(spacing: 12) {
                    Text(id).font(.system(size: 13, weight: .semibold)).frame(width: 90, alignment: .leading)
                    ForEach(SkinSlot.basic, id: \.self) { st in
                        let a = PetFrames.animation(for: st, side: 104, scale: 2, skin: id)
                        VStack(spacing: 4) {
                            frameTile(a, 0.18)
                            Text("\(st.label) \(a.frames.count)프레임 \(String(format: "%.1f", a.duration))초")
                                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        render(rows, path: path)
    }

    /// 한 스킨의 8칸을 시간 순서로 그린다(`--snapshot-skin-states <스킨> <파일>`). 빈 반응 칸은 "쓰지 않음"으로 표시한다.
    /// `accessory`가 있으면 그 소품을 메모리로만 얹어 그린다. `bundled`가 true면 사용자 스킨 폴더 대신 앱에 들어 있는 기본 스킨을 읽는다.
    /// `skin`을 주면 그 스킨 정보를 그대로 읽는다.
    static func states(id: String, path: String, accessory: AccessorySetting? = nil, bundled: Bool = false, skin: SkinInfo? = nil) {
        _ = NSApplication.shared
        PetFrames.resetSkins()
        var override: SkinInfo?
        if skin != nil || bundled || accessory != nil {
            guard var info = skin ?? (bundled ? AccessoryCheck.bundledSkin(id) : SkinStore.skin(id: id)) else { print("스킨 없음: \(id)"); return }
            info = SkinInfo(id: info.id, name: info.name, manifest: { var m = info.manifest; m.accessory = accessory; return m }(), folder: info.folder)
            override = info
        }
        let steps = [0.0, 0.2, 0.4, 0.6, 0.8]
        let rows = VStack(alignment: .leading, spacing: 10) {
            ForEach(SkinSlot.allCases, id: \.self) { st in
                HStack(spacing: 12) {
                    Text(st.label).font(.system(size: 12, weight: .semibold)).frame(width: 84, alignment: .leading)
                    if let a = override.flatMap({ SkinAnimator.animation(info: $0, slot: st, side: 104, scale: 2) }) ?? (override == nil ? PetFrames.skinAnimation(skin: id, slot: st, side: 104, scale: 2) : nil), !a.frames.isEmpty {
                        ForEach(steps, id: \.self) { k in frameTile(a, k) }
                        Text("\(a.frames.count)프레임 \(String(format: "%.1f", a.duration))초")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        Text("비어 있어 쓰지 않음").font(.system(size: 11)).foregroundStyle(.secondary).frame(height: 104)
                    }
                }
            }
        }
        render(rows, path: path)
    }

    /// 한 스킨의 유휴 칸에 소품 6개를 위치 3단계로 차례로 얹어 그린다. 소품은 메모리로만 얹는다.
    static func accessoryGallery(info: SkinInfo, path: String) {
        _ = NSApplication.shared
        func tile(_ prop: SkinProp, _ placement: PropPlacement) -> CGImage? {
            var m = info.manifest
            m.accessory = AccessorySetting(prop: prop, placement: placement, size: .normal)
            let edited = SkinInfo(id: info.id, name: info.name, manifest: m, folder: info.folder)
            return SkinAnimator.animation(info: edited, slot: .idle, side: 104, scale: 2, reduced: true)?.frames.first
        }
        let rows = VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("").frame(width: 84)
                ForEach(SkinProp.allCases, id: \.self) { prop in
                    Text(prop.label).font(.system(size: 11, weight: .semibold)).frame(width: 104)
                }
            }
            ForEach(PropPlacement.allCases, id: \.self) { placement in
                HStack(spacing: 8) {
                    Text(placement.label).font(.system(size: 12, weight: .semibold)).frame(width: 84, alignment: .leading)
                    ForEach(SkinProp.allCases, id: \.self) { prop in
                        if let frame = tile(prop, placement) {
                            Image(decorative: frame, scale: 2)
                                .frame(width: 104, height: 104)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.93)))
                        }
                    }
                }
            }
        }
        render(rows, path: path)
    }

    /// 유휴 칸에 움직임 8가지와 이미지 조정을 차례로 입혀 그린다(`--snapshot-skin-motions <스킨> <파일>`).
    static func motions(id: String, path: String) {
        _ = NSApplication.shared
        guard let base = SkinStore.list().first(where: { $0.id == id }) else { print("스킨 없음: \(id)"); return }
        let steps = [0.0, 0.17, 0.33, 0.5, 0.67, 0.83]
        var cases: [(String, SlotStyle)] = SkinMotion.allCases.map { m in ("움직임 \(m.label)", SlotStyle(motion: m)) }
        cases += [
            ("크기 60%", SlotStyle(motion: SkinMotion.none, size: 60)),
            ("크기 140%", SlotStyle(motion: SkinMotion.none, size: 140)),
            ("위치 +20,+20", SlotStyle(motion: SkinMotion.none, offsetX: 20, offsetY: 20)),
            ("회전 45°", SlotStyle(motion: SkinMotion.none, rotation: 45)),
            ("좌우 반전", SlotStyle(motion: SkinMotion.none, flip: true)),
            ("후광 파랑", SlotStyle(motion: .sway, halo: true, haloColor: "#3080FF")),
            ("그림자 끔", SlotStyle(motion: SkinMotion.none, shadow: false)),
            ("통통 2배속 세기2", SlotStyle(motion: .bounce, speed: 2, strength: 2)),
        ]
        let rows = VStack(alignment: .leading, spacing: 8) {
            ForEach(cases.indices, id: \.self) { i in
                let (label, style) = cases[i]
                var m = base.manifest
                let _ = { m.slots = ["idle": style] }()
                let info = SkinInfo(id: base.id, name: base.name, manifest: m, folder: base.folder)
                HStack(spacing: 10) {
                    Text(label).font(.system(size: 12, weight: .semibold)).frame(width: 120, alignment: .leading)
                    if let a = SkinAnimator.animation(info: info, slot: .idle, side: 104, scale: 2), !a.frames.isEmpty {
                        ForEach(steps, id: \.self) { k in frameTile(a, k) }
                        Text("\(a.frames.count)프레임 \(String(format: "%.1f", a.duration))초")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        render(rows, path: path)
    }

    private static func frameTile(_ a: PetAnimation, _ k: Double) -> some View {
        Image(decorative: a.frames[min(a.frames.count - 1, Int(Double(a.frames.count) * k))], scale: 2)
            .frame(width: 104, height: 104)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.93)))
    }

    private static func render<V: View>(_ content: V, path: String) {
        let view = content.padding(18).background(Color.white).environment(\.colorScheme, .light)
        let r = ImageRenderer(content: view)
        r.scale = 2
        if let img = r.cgImage, let png = SkinImageKit.pngData(img) {
            BundledSkins.writeOutput(png, toPath: path)
            print(path)
        }
    }
}

private struct PetStateTile: View {
    let skin: String?
    let state: SessionState
    let waiting: Int
    let working: Int
    var side: CGFloat = 80

    var body: some View {
        ZStack {
            if let skin, let a = PetFrames.skinAnimation(skin: skin, slot: SkinSlot(state), side: side, scale: 3), !a.frames.isEmpty {
                let frame = a.frames[Int(Double(a.frames.count) * 0.18)]
                Image(decorative: frame, scale: CGFloat(frame.width) / side)
            } else {
                PetFrameImage(state: state, t: PetLoop.period(state) * 0.18, side: side)
            }
            PetBadges(waiting: waiting, working: working, side: side)
        }
        .frame(width: side, height: side)
    }
}
