import AppKit
import Foundation
import SwiftUI

let args = CommandLine.arguments

if let i = args.firstIndex(of: "--hook-event"), args.count > i + 1 {
    let agent = args.firstIndex(of: "--agent").flatMap { $0 + 1 < args.count ? AgentKind(rawValue: args[$0 + 1]) : nil }
    if args.contains("--agent"), agent == nil { exit(0) }
    HookEventWriter.run(ev: args[i + 1], agent: agent)
}

func optionalPathArg(after flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), args.count > i + 1, !args[i + 1].hasPrefix("--") else { return nil }
    return args[i + 1]
}

if let code = UpdateCli.run(args) {
    exit(code)
}

if let code = SkinStoreCli.run(args) {
    exit(code)
}

if let code = CommunityCli.run(args) {
    exit(code)
}

if let code = ProblemReportCli.run(args) {
    exit(code)
}

if let code = CellScaleCli.run(args) {
    exit(code)
}

/// `--install-hooks --agent <도구> [경로]` 형식의 도구 이름과 경로. `--agent`가 없으면 nil이다.
/// `all`은 Claude Code를 뺀 도구 전부이고 경로 인자를 받지 않는다.
func agentHookArgs(flag: String) -> (agents: [AgentKind], path: String?)? {
    guard let i = args.firstIndex(of: "--agent") else { return nil }
    let value = i + 1 < args.count ? args[i + 1] : ""
    if value == "all" { return (AgentKind.others, nil) }
    guard let agent = AgentKind(rawValue: value) else {
        FileHandle.standardError.write(Data("--agent 값은 \(AgentKind.allCases.map(\.rawValue).joined(separator: ", ")), all 중 하나입니다.\n".utf8))
        exit(2)
    }
    let after = i + 2 < args.count && !args[i + 2].hasPrefix("--") ? args[i + 2] : nil
    return ([agent], optionalPathArg(after: flag) ?? after)
}

if args.contains("--install-hooks") {
    if let a = agentHookArgs(flag: "--install-hooks") {
        exit(a.agents.map { HookInstaller.install(target: AgentHookTargets.target($0, path: a.path)) }.max() ?? 0)
    }
    exit(HookInstaller.install(path: optionalPathArg(after: "--install-hooks")))
}

if args.contains("--uninstall-hooks") {
    if let a = agentHookArgs(flag: "--uninstall-hooks") {
        exit(a.agents.map { HookInstaller.uninstall(target: AgentHookTargets.target($0, path: a.path)) }.max() ?? 0)
    }
    exit(HookInstaller.uninstall(path: optionalPathArg(after: "--uninstall-hooks")))
}

if args.contains("--usage") {
    exit(UsageCli.run())
}

if args.contains("--check-motion") {
    exit(MotionCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-pat") {
    exit(PatCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-update-alert") {
    exit(MainActor.assumeIsolated { UpdateNoticeAlertCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-react") {
    exit(PetReactionCheck.run(args))
}

if UpdateKit.testHooksEnabled, args.contains("--check-pet-name") {
    exit(PetNameCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-accessibility") {
    exit(AccessibilityCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-placement") {
    exit(PetPlacementCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-pet-visibility") {
    exit(MainActor.assumeIsolated { PetVisibilityCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-pet-dock") {
    exit(PetDockCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-account") {
    exit(ClaudeAccountCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-bubble") {
    exit(MainActor.assumeIsolated { BubbleCheck.run(args) })
}

if UpdateKit.testHooksEnabled, args.contains("--check-font") {
    exit(MainActor.assumeIsolated { BubbleFontCheck.run(args) })
}

if UpdateKit.testHooksEnabled, args.contains("--check-edge-smooth") {
    exit(MainActor.assumeIsolated { EdgeSmoothCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-badge") {
    exit(MainActor.assumeIsolated { BadgeCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-menu") {
    exit(MainActor.assumeIsolated { PetMenuCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-usage-off") {
    exit(MainActor.assumeIsolated { UsageOffCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-defaults-baseline") {
    exit(MainActor.assumeIsolated { DefaultsBaselineCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-bg-jobs") {
    exit(BgJobFilterCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-update-bridge") {
    exit(BridgeUpdateCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-legacy-migration") {
    exit(MainActor.assumeIsolated { LegacyMigrationCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-agent-hooks") {
    exit(AgentHooksCheck.runHooks())
}

if UpdateKit.testHooksEnabled, args.contains("--check-agent-events") {
    exit(AgentHooksCheck.runEvents())
}

if UpdateKit.testHooksEnabled, args.contains("--check-events-tail") {
    exit(AgentHooksCheck.runEventsTail())
}

if UpdateKit.testHooksEnabled, args.contains("--check-codex-usage") {
    exit(AgentHooksCheck.runCodexUsage())
}

if UpdateKit.testHooksEnabled, args.contains("--check-usage-slot") {
    exit(AgentHooksCheck.runUsageSlot())
}

if UpdateKit.testHooksEnabled, args.contains("--check-usage-cache") {
    exit(MainActor.assumeIsolated { UsageCacheCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-accessory") {
    exit(MainActor.assumeIsolated { AccessoryCheck.run(args) })
}

if UpdateKit.testHooksEnabled, args.contains("--check-board") {
    exit(MainActor.assumeIsolated { BoardCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-skin-order") {
    exit(SkinListOrderCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-favorites") {
    exit(SkinFavoritesCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-store-tabs") {
    exit(SkinStoreTabsCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-store-nav") {
    exit(MainActor.assumeIsolated { SkinStoreNavCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-store-kinds") {
    exit(SkinStoreKindsCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-collections") {
    exit(MainActor.assumeIsolated { SkinCollectionsCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-skin-likes") {
    exit(MainActor.assumeIsolated { SkinLikesCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-community-picks") {
    exit(CommunityPicksCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-store-characters") {
    exit(SkinStoreCharactersCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-share-link") {
    exit(SkinShareCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-community-upload") {
    exit(CommunityUploadCheck.run())
}

if UpdateKit.testHooksEnabled, args.contains("--check-store-window") {
    exit(MainActor.assumeIsolated { SkinShopCheck.run() })
}

if UpdateKit.testHooksEnabled, args.contains("--check-store-open-timing") {
    exit(MainActor.assumeIsolated { StoreOpenTimingCheck.run(args) })
}

if args.contains("--diagnostics") {
    print(Diagnostics.report())
    exit(0)
}

if UpdateKit.testHooksEnabled, let i = args.firstIndex(of: "--test-terminal-access") {
    let seconds = args.count > i + 1 ? Double(args[i + 1]) ?? 10 : 10
    let scanner = SessionScanner(summarize: false)
    let end = Date().addingTimeInterval(seconds)
    let t0 = Date()
    while Date() < end {
        let started = Date()
        let rows = scanner.scan()
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        let linked = rows.filter { $0.terminal == .attached }.count
        print("\(Int(started.timeIntervalSince(t0)))초\t스캔 \(ms)ms\t행 \(rows.count)\t창 연결 \(linked)\t권한 \(TerminalAccess.label(TerminalAccess.shared.state))\t안내 \(TerminalAccess.shared.needsUserAction)")
        Thread.sleep(forTimeInterval: 1)
    }
    exit(0)
}

if UpdateKit.testHooksEnabled, args.contains("--test-claude-ax-dump") {
    guard let path = optionalPathArg(after: "--test-claude-ax-dump") else {
        FileHandle.standardError.write(Data("사용법: SessionPet --test-claude-ax-dump <출력 파일>\n".utf8))
        exit(2)
    }
    exit(ClaudeAppDump.run(path: path))
}

if UpdateKit.testHooksEnabled, let i = args.firstIndex(of: "--test-claude-ax") {
    let seconds = args.count > i + 1 ? Double(args[i + 1]) ?? 0 : 0
    let access = ClaudeAppAccess.shared
    let t0 = Date()
    repeat {
        let started = Date()
        let items = access.readNow(waitUpTo: 6)
        let s = access.stats
        print("\(Int(started.timeIntervalSince(t0)))초\t상태 \(ClaudeAppAccess.label(access.state))\t권한 \(s.trusted)\t앱 실행 \(s.running)\tAXManualAccessibility \(s.manualAccessibility.map(String.init) ?? "-")\t창 \(s.windows)\t웹 영역 \(s.webAreas)\t노드 \(s.nodes)\tChat 링크 \(s.chatLinks)\tCowork 링크 \(s.coworkLinks)\t열린 대화 \(s.openPages)\t사이드바 항목 \(s.sidebarRows)\t진행 표시 \(s.busyMarks)\t중지 버튼 \(s.stopButtons)\t허용 버튼 \(s.allowButtons)\t거부 버튼 \(s.denyButtons)\t상한 \(s.truncated)\t오류 \(s.error.map(String.init) ?? "-")\t로그 실행 \(s.logActive)\t행 \(s.rows)\t\(s.durationMs)ms")
        for item in items {
            print("  \(item.link.kind.rawValue)\t\(item.link.id.prefix(8))\t\(item.state)\t\(item.waitingKind?.chip ?? "-")\t\(item.evidence)\t\(item.isOpen ? "열린 대화" : "-")\t제목 \(item.title?.count ?? 0)자")
        }
        if Date().timeIntervalSince(t0) + ClaudeAppAccess.minInterval > seconds { break }
        Thread.sleep(forTimeInterval: ClaudeAppAccess.minInterval)
    } while true
    access.endCliRead()
    exit(0)
}

if UpdateKit.testHooksEnabled, let i = args.firstIndex(of: "--test-downloads-watch") {
    let seconds = args.count > i + 1 ? Double(args[i + 1]) ?? 10 : 10
    let watcher = DownloadsWatcher()
    let t0 = Date()
    watcher.onDenied = { print("\(Int(Date().timeIntervalSince(t0)))초\t감시 건너뜀 또는 거부") }
    watcher.onStarted = { print("\(Int(Date().timeIntervalSince(t0)))초\t감시 시작") }
    watcher.start()
    let ticker = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
        print("\(Int(Date().timeIntervalSince(t0)))초\t메인 큐 응답")
    }
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    ticker.invalidate()
    exit(0)
}

if UpdateKit.testHooksEnabled, let i = args.firstIndex(of: "--test-notify-attachment") {
    let slotArg = args.count > i + 1 ? args[i + 1] : "waiting"
    let skinArg = args.count > i + 2 ? args[i + 2] : nil
    let skin = skinArg == nil ? NotificationThumbnail.currentSkin() : (skinArg == "default" ? nil : skinArg)
    let kinds: [String: NotificationThumbnail.Kind] = ["permission": .permission, "waiting": .input, "input": .input, "answer": .answer, "done": .done]
    guard let kind = kinds[slotArg] else {
        FileHandle.standardError.write(Data("칸은 permission, waiting, answer, done 중 하나여야 합니다.\n".utf8))
        exit(2)
    }
    _ = NSApplication.shared
    let prepared = MainActor.assumeIsolated { NotificationThumbnail.prepare(kind: kind, skin: skin) }
    guard let prepared else {
        print("스킨 \(skin ?? "default") 칸 \(slotArg): 첨부하지 않음")
        exit(0)
    }
    guard let url = NotificationThumbnail.write(prepared), let rep = NSBitmapImageRep(data: (try? Data(contentsOf: url)) ?? Data()) else {
        print("스킨 \(skin ?? "default") 칸 \(slotArg): PNG를 만들지 못함")
        exit(1)
    }
    print("스킨 \(skin ?? "default")\t요청 칸 \(slotArg)\t사용 칸 \(prepared.slot.key)\t\(rep.pixelsWide)x\(rep.pixelsHigh)\t\(url.path)")
    if let again = NotificationThumbnail.write(prepared) {
        let ok = NotificationThumbnail.attachment(for: again) != nil
        print("첨부 객체 만들기 \(ok ? "성공" : "실패")")
    }
    exit(0)
}

if UpdateKit.testHooksEnabled, let i = args.firstIndex(of: "--test-telemetry") {
    exit(Telemetry.runTest(server: args.count > i + 1 ? args[i + 1] : ""))
}

if UpdateKit.testHooksEnabled, let i = args.firstIndex(of: "--test-post-notification") {
    exit(NotificationProbe.run(variant: args.count > i + 1 ? args[i + 1] : ""))
}

if UpdateKit.testHooksEnabled, args.contains("--check-bundled-skins") {
    exit(BundledSkins.runTest())
}

if UpdateKit.testHooksEnabled, args.contains("--check-source-readonly") {
    exit(MainActor.assumeIsolated { SourceReadOnlyCheck.run() })
}

if args.contains("--desktop-dump") {
    let scanner = SessionScanner(summarize: false, desktopIncludeAll: args.contains("--all"))
    let now = Date()
    for row in scanner.desktopRowsForDump(now: now) {
        let live = row.meta.live?.rawValue ?? "-"
        let kind = row.info.waitingKind?.chip ?? "-"
        let age = Int(now.timeIntervalSince(row.meta.latestActivity))
        print("\(row.info.id.prefix(8))\t\(row.meta.origin.rawValue)\t\(row.info.state)\t\(kind)\tlive=\(live)\t활동 \(age)초 전")
    }
    if ClaudeAppAccess.enabledSetting() {
        for row in scanner.claudeAppRowsForDump(waitUpTo: 4) {
            let kind = row.info.waitingKind?.chip ?? "-"
            print("\(row.info.id.prefix(8))\t\(row.info.originLabel)\t\(row.info.state)\t\(kind)\tax=\(row.item.evidence)\t\(row.item.isOpen ? "열린 대화" : "-")")
        }
        FileHandle.standardError.write(Data("Claude 앱 대화 읽기: \(ClaudeAppAccess.label(ClaudeAppAccess.shared.state))\n".utf8))
    } else {
        FileHandle.standardError.write(Data("Claude 앱 대화 상태 보기가 꺼져 있어 Chat·Cowork 화면은 읽지 않음\n".utf8))
    }
    exit(0)
}

if args.contains("--dump") {
    let scanner = SessionScanner(summarize: false)
    if scanner.includeDesktop && ClaudeAppAccess.enabledSetting() {
        _ = ClaudeAppAccess.shared.readNow(waitUpTo: 4)
    }
    _ = scanner.scan()
    let list = scanner.scan()
    for s in list {
        let kind = s.waitingKind?.chip ?? "-"
        print("\(s.id.prefix(8))\t\(s.pid)\t\(s.state)\t\(kind)\t\(s.subagents)\t\(Elapsed.long(from: s.since))\t\(s.title)\t\(s.activity)\t\(s.warning ?? "")\t\(s.originLabel)")
    }
    exit(0)
}

if let i = args.firstIndex(of: "--origin-of") {
    guard args.count > i + 1, let pid = Int32(args[i + 1]) else {
        print("사용법: SessionPet --origin-of <pid>")
        exit(2)
    }
    exit(LaunchJudge.runCli(pid: pid, sessionsDir: SessionScanner.sessionsDirectory()))
}

if let code = MainActor.assumeIsolated({ SkinCli.run(args) }) {
    exit(code)
}

if let i = args.firstIndex(of: "--snapshot-skin"), args.count > i + 2 {
    MainActor.assumeIsolated { Snapshot.skin(id: args[i + 1], path: args[i + 2]) }
    exit(0)
}

if let i = args.firstIndex(of: "--bench-memory"), args.count > i + 1, let side = Double(args[i + 1]) {
    let skin = args.count > i + 2 ? args[i + 2] : nil
    MainActor.assumeIsolated { Snapshot.benchMemory(side: CGFloat(side), skin: skin == "default" ? nil : skin) }
    exit(0)
}

if args.contains("--check-layout") {
    exit(MainActor.assumeIsolated { PetLayoutCheck.run() })
}

if let i = args.firstIndex(of: "--snapshot-sizes"), args.count > i + 1 {
    func option(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil } }
    let skins = (option("--skin") ?? "default").split(separator: ",").map { $0 == "default" ? nil : String($0) }
    let sides = (option("--sides") ?? "48,80,128,200").split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
    let scale = CGFloat(Double(option("--scale") ?? "3") ?? 3)
    MainActor.assumeIsolated { Snapshot.sizes(path: args[i + 1], skins: skins, sides: sides, scale: scale) }
    exit(0)
}

if let i = args.firstIndex(of: "--snapshot-manager"), args.count > i + 1 {
    let skin = args.firstIndex(of: "--select").flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil }
    let prefix = args.firstIndex(of: "--name").flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil } ?? ""
    let slot = args.firstIndex(of: "--slot").flatMap { args.count > $0 + 1 ? SkinSlot(key: args[$0 + 1]) : nil } ?? .idle
    MainActor.assumeIsolated { Snapshot.manager(dir: args[i + 1], select: skin, prefix: prefix, slot: slot) }
    exit(0)
}

if let i = args.firstIndex(of: "--snapshot-store"), args.count > i + 1 {
    MainActor.assumeIsolated { Snapshot.store(dir: args[i + 1]) }
    exit(0)
}

if let i = args.firstIndex(of: "--snapshot-store-detail"), args.count > i + 2 {
    MainActor.assumeIsolated { Snapshot.storeDetail(archive: args[i + 1], path: args[i + 2], reduced: args.contains("reduced")) }
    exit(0)
}

if let i = args.firstIndex(of: "--snapshot-board"), args.count > i + 1 {
    MainActor.assumeIsolated { Snapshot.board(dir: args[i + 1]) }
    exit(0)
}

if let i = args.firstIndex(of: "--snapshot-onboarding"), args.count > i + 1 {
    MainActor.assumeIsolated { Snapshot.onboarding(dir: args[i + 1]) }
    exit(0)
}

if let i = args.firstIndex(of: "--snapshot-skins-compat"), args.count > i + 2 {
    let ids = args[i + 2].split(separator: ",").map(String.init)
    MainActor.assumeIsolated { Snapshot.compat(path: args[i + 1], skins: ids) }
    exit(0)
}

if let i = args.firstIndex(of: "--snapshot-skin-states"), args.count > i + 2 {
    let accessory = args.firstIndex(of: "--accessory").flatMap { args.count > $0 + 1 ? AccessoryCheck.parse(args[$0 + 1]) : nil }
    let bundled = args.contains("--bundled")
    MainActor.assumeIsolated { Snapshot.states(id: args[i + 1], path: args[i + 2], accessory: accessory, bundled: bundled) }
    exit(0)
}

if let i = args.firstIndex(of: "--snapshot-skin-motions"), args.count > i + 2 {
    MainActor.assumeIsolated { Snapshot.motions(id: args[i + 1], path: args[i + 2]) }
    exit(0)
}

if let i = args.firstIndex(of: "--snapshot-list"), args.count > i + 1 {
    let prefix = args.firstIndex(of: "--name").flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil } ?? "list"
    let sample = args.contains("--usage-sample")
    let denied = args.contains("--usage-denied-sample")
    MainActor.assumeIsolated { Snapshot.list(dir: args[i + 1], prefix: prefix, usageSample: sample, usageDenied: denied) }
    exit(0)
}

if let i = args.firstIndex(of: "--snapshot"), args.count > i + 1 {
    let dir = args[i + 1]
    MainActor.assumeIsolated { Snapshot.run(dir: dir) }
    exit(0)
}

if args.contains("--summarize-all") {
    let scanner = SessionScanner(summarize: false)
    if scanner.includeDesktop && ClaudeAppAccess.enabledSetting() {
        _ = ClaudeAppAccess.shared.readNow(waitUpTo: 4)
    }
    _ = scanner.scan()
    let list = scanner.scan()
    let skip = args.firstIndex(of: "--exclude").flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil }
    for s in list where s.state != .working && !s.id.hasPrefix(skip ?? "\u{0}") {
        let (sum, usage) = scanner.forceSummarize(s)
        print("\(s.id.prefix(8))\t\(s.title)\t\(sum?.situation ?? "-")\t\(sum?.blocker ?? "-")\t\(sum?.next ?? "-")\t\(usage)")
    }
    exit(0)
}

if let i = args.firstIndex(of: "--summary-auto"), args.count > i + 1 {
    let seconds = Double(args[i + 1]) ?? 20
    let scanner = SessionScanner(summarize: true)
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        let list = scanner.scan()
        let line = list.map { "\($0.id.prefix(8)):\($0.summaryStatus)" }.joined(separator: " ")
        print("\(Int(end.timeIntervalSinceNow))s \(line)")
        sleep(3)
    }
    exit(0)
}

if args.contains("--bench-frames") {
    MainActor.assumeIsolated {
        for st in [SessionState.idle, .working, .waiting] {
            let t0 = Date()
            let n = PetFrames.frames(for: st, scale: 2).count
            print("\(st) frames=\(n) render=\(Int(Date().timeIntervalSince(t0) * 1000))ms")
            if let i = args.firstIndex(of: "--bench-frames"), args.count > i + 1 {
                let frames = PetFrames.frames(for: st, scale: 2)
                for k in [0, frames.count / 3, frames.count * 2 / 3] {
                    let rep = NSBitmapImageRep(cgImage: frames[k])
                    BundledSkins.writeOutput(rep.representation(using: .png, properties: [:]), toPath: "\(args[i + 1])/\(st)-\(k).png")
                }
            }
        }
    }
    exit(0)
}

if let i = args.firstIndex(of: "--export-sample-skin"), args.count > i + 1 {
    let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
    if BundledSkins.isSourcePath(dir) {
        FileHandle.standardError.write(Data("기본 포함 스킨 원본 폴더 아래에는 쓰지 않습니다: \(dir.path)\n".utf8))
        exit(2)
    }
    MainActor.assumeIsolated {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for st in [SessionState.idle, .working, .waiting] {
            let n = max(1, PetLoop.frameCount(st) / (st == .idle ? 1 : 2))
            let period = PetLoop.period(st)
            var frames: [CGImage] = []
            for k in 0..<n {
                let view = PetFrameView(state: st, t: period * Double(k) / Double(n), side: 80, plain: true)
                    .hueRotation(.degrees(140))
                let r = ImageRenderer(content: view)
                r.scale = 2
                if let img = r.cgImage { frames.append(img) }
            }
            let url = dir.appendingPathComponent(SkinStore.legacyFileName(SkinSlot(st)))
            let ok = GifDecoder.write(frames: frames, delay: period / Double(n), to: url)
            print("\(url.lastPathComponent) frames=\(frames.count) ok=\(ok)")
        }
        let manifest = SkinManifest(name: "캔디 (견본)", scale: 1, flip: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(manifest).write(to: dir.appendingPathComponent("skin.json"))
    }
    exit(0)
}

if let i = args.firstIndex(of: "--install-skin"), args.count > i + 2 {
    let name = args[i + 1]
    let urls = args[(i + 2)...].prefix(3).map { URL(fileURLWithPath: $0) }
    let src = urls.first?.deletingLastPathComponent().appendingPathComponent("skin.json")
    let manifest = src.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(SkinManifest.self, from: $0) }
    do {
        let info = try SkinStore.install(name: name, files: SkinStore.guessStates(urls), manifest: manifest)
        print("설치됨 id=\(info.id) 폴더=\(info.folder.path)")
    } catch {
        print("실패: \(error.localizedDescription)")
        exit(1)
    }
    exit(0)
}

if let i = args.firstIndex(of: "--check-skin"), args.count > i + 1 {
    MainActor.assumeIsolated {
        let info = SkinStore.skin(id: args[i + 1])
        for st in SkinSlot.allCases {
            if let a = PetFrames.skinAnimation(skin: args[i + 1], slot: st, side: 80, scale: 2) {
                let keys = a.keyTimes.map { k in
                    zip(k.dropFirst(), k).map { String(format: "%.3f", ($0.doubleValue - $1.doubleValue) * a.duration) }.prefix(8).joined(separator: ",")
                } ?? "균등"
                let used = info?.styleSlot(for: st).map(\.key) ?? "-"
                print("\(st.key) 사용칸=\(used) frames=\(a.frames.count) duration=\(String(format: "%.2f", a.duration))s px=\(a.frames[0].width) 지연=\(keys)")
            } else {
                print("\(st.key) \(st.isReaction ? "비어 있어 쓰지 않음" : "기본 캐릭터로 대체")")
            }
        }
    }
    exit(0)
}

if args.contains("--automation-status") {
    print("ghostty-running=\(TerminalNavigator.ghosttyRunning()) status=\(TerminalNavigator.automationStatus(prompt: false))")
    for app in TerminalNavigator.OtherTerminal.allCases {
        let running = TerminalNavigator.isRunning(app.bundleId)
        let status = running ? "\(TerminalNavigator.automationStatus(bundleId: app.bundleId, prompt: false))" : "-"
        print("\(app.rawValue)-running=\(running) status=\(status)")
    }
    exit(0)
}

func describe(_ r: NavigationResult) -> String {
    switch r {
    case .focused(let m): return "성공(\(m))"
    case .copied(_, let reason): return "복사 대체(\(reason.rawValue))"
    case .permissionDenied: return "권한 거부"
    }
}

if args.contains("--focus-all") || args.contains("--focus") {
    let scanner = SessionScanner(summarize: false)
    if scanner.includeDesktop && ClaudeAppAccess.enabledSetting() {
        _ = ClaudeAppAccess.shared.readNow(waitUpTo: 4)
    }
    _ = scanner.scan()
    let list = scanner.scan()
    var targets = list
    if let i = args.firstIndex(of: "--focus"), args.count > i + 1 {
        targets = list.filter { $0.id.hasPrefix(args[i + 1]) }
    }
    for s in targets {
        let r = TerminalNavigator.navigate(s)
        print("\(s.id.prefix(8))\t\(s.isBackground ? "bg" : "interactive")\t\(s.title)\t\(describe(r))")
        sleep(1)
    }
    exit(0)
}

MainActor.assumeIsolated {
    LegacyDefaults.runAtLaunch()
    DefaultsBaseline.runAtLaunch()
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
