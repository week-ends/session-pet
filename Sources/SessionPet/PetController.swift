import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Combine

private final class FloatingPanel: NSPanel {
    var allowsKey = false
    var allowsOffscreen = false
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        allowsOffscreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

/// 펫 패널에서 드래그, 클릭, 우클릭을 직접 처리하는 호스팅 뷰.
private final class PetHostView: NSHostingView<PetRootView> {
    var onClick: (() -> Void)?
    var onPat: (() -> Void)?
    var onMoved: (() -> Void)?
    var constrainDrag: ((NSPoint) -> NSPoint)?
    var menuProvider: (() -> NSMenu)?
    var toolTipProvider: (() -> String)?
    var accessibilityLabelProvider: (() -> String)?
    var onDropFiles: (([URL]) -> Void)?
    var onOptionScroll: ((Int) -> Void)?
    private var scrollRemainder: CGFloat = 0
    private var downMouse: NSPoint = .zero
    private var downOrigin: NSPoint = .zero
    private var dragged = false
    private var patted = false
    private var patWork: DispatchWorkItem?

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        downMouse = NSEvent.mouseLocation
        downOrigin = window?.frame.origin ?? .zero
        dragged = false
        patted = false
        patWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.dragged else { return }
                self.patted = true
                self.onPat?()
            }
        }
        patWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + PatTiming.holdSeconds, execute: work)
    }

    override func mouseDragged(with event: NSEvent) {
        let now = NSEvent.mouseLocation
        let dx = now.x - downMouse.x
        let dy = now.y - downMouse.y
        if !dragged && PatTiming.isHold(movedBy: hypot(dx, dy)) { return }
        dragged = true
        patWork?.cancel()
        let proposed = NSPoint(x: downOrigin.x + dx, y: downOrigin.y + dy)
        window?.setFrameOrigin(constrainDrag?(proposed) ?? proposed)
    }

    override func mouseUp(with event: NSEvent) {
        patWork?.cancel()
        if dragged { onMoved?() } else if !patted { onClick?() }
    }

    /// Option을 누른 채 스크롤하면 크기 조절 눈금으로 바꿔 알린다. 위로 밀면 커진다.
    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.option) else {
            super.scrollWheel(with: event)
            return
        }
        if event.phase == .began || event.phase == .mayBegin { scrollRemainder = 0 }
        let unit: CGFloat = event.hasPreciseScrollingDeltas ? 12 : 1
        scrollRemainder += event.scrollingDeltaY / unit
        let notches = Int(scrollRemainder.rounded(.towardZero))
        guard notches != 0 else { return }
        scrollRemainder -= CGFloat(notches)
        onOptionScroll?(notches)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menuProvider?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityLabel() -> String? { accessibilityLabelProvider?() }

    /// 누르기는 세션 목록 열기다.
    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        onClick()
        return true
    }

    /// 메뉴 보기는 우클릭 메뉴를 뷰 가운데에 연다.
    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = menuProvider?() else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.midX, y: bounds.midY), in: self)
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshToolTipArea()
        registerForDraggedTypes([.fileURL])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedFiles(sender).isEmpty ? [] : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedFiles(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedFiles(sender)
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }

    private func droppedFiles(_ sender: NSDraggingInfo) -> [URL] {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { SkinImageKit.looksLikeImage($0) || $0.pathExtension == SkinStore.fileExtension || $0.pathExtension == UpdateKit.fileExtension || $0.pathExtension.lowercased() == "zip" }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        refreshToolTipArea()
    }

    /// 툴팁 영역을 현재 크기로 다시 건다. 문구는 표시 시점에 만든다.
    func refreshToolTipArea() {
        removeAllToolTips()
        addToolTip(bounds, owner: self, userData: nil)
    }
}

extension PetHostView: NSViewToolTipOwner {
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        toolTipProvider?() ?? ""
    }
}

/// 펫, 말풍선, 목록 패널을 소유하고 배치한다.
@MainActor
final class PetController: NSObject {
    private let store: SessionStore
    private let petPanel: FloatingPanel
    private let bubblePanel: FloatingPanel
    private let listPanel: FloatingPanel
    private let bubbleModel = BubbleModel()
    private let patEffect = PatEffect()
    private let reactionEffect = PetReactionEffect()
    private var bubbleHost: NSHostingView<BubbleView>?
    private var listHost: NSHostingView<SessionListView>?
    private var cancellables = Set<AnyCancellable>()
    private var outsideMonitor: Any?
    private var keyMonitor: Any?

    private var queue: [BubbleItem] = []
    private var current: BubbleItem?
    private var updating = false
    private let downloads = DownloadsWatcher()
    private var downloadsDenied = false
    private var pendingUpdate: URL?
    private let online = OnlineUpdateChecker()
    private var pendingRelease: OnlineRelease?
    private var dismissWork: DispatchWorkItem?
    private var announced = Set<String>()
    private var firstLoad = true
    private var skinManager: SkinManagerWindow?
    private var shopWindow: SkinShopWindow?
    private lazy var shop = SkinShopModel(store: store)
    private let usage = UsageMonitor()
    private let agentUsage = AgentUsageMonitor()
    private let notifier = SessionNotifier()
    private var onboarding: OnboardingWindow?
    private var statusItem: PetStatusItem?
    private var dockApplied = false
    private var dockGapRatio: CGFloat = 0
    private var dockGap: CGFloat { dockGapRatio * petPanel.frame.width }
    private var settings: SettingsWindow?
    private var pendingUpdateVersion: String?

    /// UserDefaults `hubURL`에 http(s) 주소가 있을 때만 허브 메뉴를 보인다.
    private static var hubURL: URL? {
        guard let raw = UserDefaults.standard.string(forKey: "hubURL")?.trimmingCharacters(in: .whitespaces), !raw.isEmpty,
              let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    private var petSize: NSSize { NSSize(width: CGFloat(store.petSide), height: CGFloat(store.petSide)) }
    private var positionSaveWork: DispatchWorkItem?
    private var placementScreenID: String?

    private static weak var running: PetController?

    /// 다른 창에서 스킨 상점 창을 연다. 앱이 펫을 띄우기 전이면 아무것도 하지 않는다.
    static func openSkinStore() {
        running?.skinShop().show()
    }

    /// 다른 창에서 스킨 관리 창을 연다. 앱이 펫을 띄우기 전이면 아무것도 하지 않는다.
    static func openSkinManager() {
        running?.manager().show()
    }

    init(store: SessionStore) {
        self.store = store
        petPanel = Self.makePanel(size: NSSize(width: CGFloat(store.petSide), height: CGFloat(store.petSide)))
        petPanel.allowsToolTipsWhenApplicationIsInactive = true
        bubblePanel = Self.makePanel(size: NSSize(width: 300, height: 80))
        listPanel = Self.makePanel(size: NSSize(width: ListMetrics.width + ListMetrics.margin * 2, height: 200))
        listPanel.allowsKey = true
        listPanel.allowsToolTipsWhenApplicationIsInactive = true
        super.init()
        Self.running = self
        if !UserDefaults.standard.bool(forKey: SkinFavorites.migratedKey) {
            SkinFavorites.migrateIfNeeded(applied: store.skin, existing: Set(SkinStore.list().map(\.id)))
        }
        buildPet()
        buildStatusItem()
        store.objectWillChange
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshDockGap() }
            .store(in: &cancellables)
        buildBubble()
        notifier.activate()
        BoardWatcher.shared.start()
        MotionSettings.shared.$reduced
            .receive(on: DispatchQueue.main)
            .sink { [weak self] reduced in self?.applyMotion(reduced) }
            .store(in: &cancellables)
        notifier.onOpenSession = { [weak self] sid in
            guard let self, let s = self.store.sessions.first(where: { $0.id == sid }) else { return }
            self.navigate(s)
        }
        store.$loaded
            .filter { $0 }
            .first()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.notifier.handle(self.store.sessions)
            }
            .store(in: &cancellables)

        store.$sessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] list in self?.sessionsChanged(list) }
            .store(in: &cancellables)
        DistributedNotificationCenter.default().observeAliases(SkinStore.changedNotification.rawValue, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.skinsChangedOutside() }
        }
        DistributedNotificationCenter.default().observeAliases(PetSize.changedNotification, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.store.reloadPetSideFromDefaults() }
        }
        store.$petSide
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] side in self?.applySide(side) }
            .store(in: &cancellables)
        store.$showDesktop
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.resizeList() } }
            .store(in: &cancellables)
        store.$hideIdle
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.resizeList() } }
            .store(in: &cancellables)
        usage.$state
            .map { $0.line != nil }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, self.listPanel.isVisible else { return }
                    self.resizeList()
                }
            }
            .store(in: &cancellables)
        usage.$account
            .map { $0 != nil }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, self.listPanel.isVisible else { return }
                    self.resizeList()
                }
            }
            .store(in: &cancellables)
        usage.onAlert = { [weak self] text in self?.notify(text, seconds: 8) }
        usage.onGuide = { [weak self] text in self?.notify(text, seconds: 8) }
        agentUsage.$items
            .receive(on: DispatchQueue.main)
            .sink { [weak self] items in
                guard let self else { return }
                self.store.agentUsage = items
                if self.listPanel.isVisible { self.resizeList() }
            }
            .store(in: &cancellables)
        usage.$state
            .combineLatest(agentUsage.$items)
            .map { state, items -> Bool in
                var claude: Double?
                if case .ready(let snap) = state { claude = snap.currentFiveHourPercent() }
                return UsageSlot.isHigh(claude: claude, agents: items)
            }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] high in self?.store.usageHigh = high }
            .store(in: &cancellables)
        store.$skin
            .combineLatest(store.$skinRevision)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] skin, _ in
                DispatchQueue.main.async { self?.bubbleModel.accent = SkinStore.skin(id: skin ?? "")?.manifest.accentColor }
            }
            .store(in: &cancellables)
        DistributedNotificationCenter.default().observeAliases(SkinStore.previewNotification, queue: .main) { [weak self] note in
            let key = note.userInfo?["slot"] as? String ?? ""
            let seconds = (note.userInfo?["seconds"] as? NSNumber)?.doubleValue ?? 5
            MainActor.assumeIsolated {
                guard let slot = SkinSlot(key: key) else {
                    petLog("미리 보기 요청 무시: 알 수 없는 상태 \(key)")
                    return
                }
                self?.store.showPreview(slot, seconds: seconds)
            }
        }
    }

    /// 애니메이션을 끄면 패널이 나타나고 사라질 때의 효과도 끈다.
    private func applyMotion(_ reduced: Bool) {
        let behavior: NSWindow.AnimationBehavior = reduced ? .none : .default
        for panel in [petPanel, bubblePanel, listPanel] { panel.animationBehavior = behavior }
    }

    func show() {
        petPanel.orderFrontRegardless()
        downloads.onFound = { [weak self] url, version in
            MainActor.assumeIsolated {
                self?.pendingUpdate = url
                self?.pendingUpdateVersion = version
                self?.postNotice("새 버전 \(version)이 있어요. 눌러서 업데이트", action: .openUpdate, seconds: 15)
            }
        }
        downloads.onDenied = { [weak self] in
            MainActor.assumeIsolated { self?.downloadsDenied = true }
        }
        downloads.onStarted = { [weak self] in
            MainActor.assumeIsolated { self?.downloadsDenied = false }
        }
        online.onNewer = { [weak self] release in
            MainActor.assumeIsolated { self?.announceRelease(release, bubble: OnlineUpdate.bubbleEnabled()) }
        }
        if DownloadsWatcher.enabled {
            downloads.start()
            online.start()
        }
        if OnboardingModel.isDone() || !OnboardingModel.isFreshInstall() { usage.start() }
        agentUsage.start()
        introduceIfNeeded()
    }

    /// 새로 설치한 Mac이면 처음 설정 창을 열고, 업데이트한 Mac이면 새 기능을 말풍선으로 한 번만 알린다.
    private func introduceIfNeeded() {
        guard !OnboardingModel.isDone() else { return }
        if OnboardingModel.isFreshInstall() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                MainActor.assumeIsolated { self?.onboardingWindow().show() }
            }
            return
        }
        OnboardingModel.markDone()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            MainActor.assumeIsolated {
                self?.notify("새 기능: Claude 앱 대화 상태 표시와 알림이 생겼어요. 펫을 우클릭하고 '설정…'에서 켤 수 있어요", seconds: 12)
            }
        }
    }

    private func onboardingWindow() -> OnboardingWindow {
        if let o = onboarding { return o }
        let o = OnboardingWindow(store: store, usage: usage, notifier: notifier)
        onboarding = o
        return o
    }

    private static func makePanel(size: NSSize) -> FloatingPanel {
        let p = FloatingPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isFloatingPanel = true
        p.isReleasedWhenClosed = false
        return p
    }

    private func buildPet() {
        let host = PetHostView(rootView: PetRootView(store: store, pat: patEffect, reaction: reactionEffect))
        host.frame = NSRect(origin: .zero, size: petSize)
        host.onClick = { [weak self] in self?.toggleList() }
        host.onPat = { [weak self] in self?.patPet() }
        host.onMoved = { [weak self] in self?.petDropped() }
        host.constrainDrag = { [weak self] proposed in self?.dragOrigin(proposed) ?? proposed }
        host.menuProvider = { [weak self] in self?.makeMenu() ?? NSMenu() }
        host.toolTipProvider = { [weak self] in self?.toolTipText() ?? "" }
        host.accessibilityLabelProvider = { [weak self] in self?.accessibilityText() ?? "" }
        host.onDropFiles = { [weak self] urls in self?.openSkinFiles(urls) }
        host.onOptionScroll = { [weak self] notches in
            guard let self else { return }
            self.store.setPetSide(PetSize.scrolled(from: self.store.petSide, notches: notches))
        }
        petPanel.contentView = host
        petPanel.setFrameOrigin(restoredOrigin())
        dockApplied = PetDock.currentlyEnabled
        if dockApplied {
            applyDockWindowState(true)
            dockGapRatio = measureDockGapRatio()
            DockMetrics.shared.badgeLift = dockGap
            petPanel.setFrameOrigin(PetDock.snapped(pet: petPanel.frame, screens: PetPlacement.liveScreens(), gap: dockGap))
        }
        placementScreenID = PetPlacement.screenID(containing: petPanel.frame, in: PetPlacement.liveScreens())
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { self?.keepPetVisible(reason: "잠자기 해제") }
            }
        }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncDockMode() }
        }
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.dock.prefchanged"), object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                MainActor.assumeIsolated { self?.keepPetVisible(reason: "Dock 설정 변경") }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepPetVisible(reason: "Space 전환") }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: petPanel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.layoutBubble()
                self?.layoutList()
            }
        }
    }

    private func buildStatusItem() {
        statusItem = PetStatusItem(
            reveal: { [weak self] in self?.callPet() },
            manageSkins: { [weak self] in self?.manager().show() },
            showSettings: { [weak self] in self?.settingsWindow().show() },
            quit: { NSApp.terminate(nil) }
        )
    }

    private func buildBubble() {
        let host = NSHostingView(rootView: bubbleRoot(tailX: 0, tailOnBottom: true))
        bubbleHost = host
        bubblePanel.contentView = host
    }

    private func bubbleRoot(tailX: CGFloat, tailOnBottom: Bool) -> BubbleView {
        BubbleView(model: bubbleModel, tailX: tailX, tailOnBottom: tailOnBottom) { [weak self] in self?.bubbleTapped() }
    }

    private func buildList() {
        let host = NSHostingView(rootView: SessionListView(store: store, usage: usage) { [weak self] s in self?.navigate(s) })
        listHost = host
        listPanel.contentView = host
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let optionHeld = NSEvent.modifierFlags.contains(.option)
        for info in PetMenuInfo.items(counts: store.countsLine, usage: usage.state, usageEnabled: usage.enabled, showVersion: optionHeld) {
            menu.addItem(info)
        }
        addAttentionItems(to: menu)
        for line in PetMenuInfo.layout(optionHeld: optionHeld, hub: Self.hubURL != nil) {
            menu.addItem(menuItem(line))
        }
        return menu
    }

    private func menuItem(_ line: PetMenuLine) -> NSMenuItem {
        switch line {
        case .separator: return .separator()
        case .skin: return skinMenuItem()
        case .size: return sizeMenuItem()
        case .notify: return notifyMenuItem()
        case .dock: return dockMenuItem()
        case .settings:
            let item = actionItem(SettingLabel.settings, "gearshape", #selector(menuShowSettings))
            item.keyEquivalent = ","
            return item
        case .shop: return actionItem(BoardWatcher.shared.menuTitle, "bag", #selector(menuOpenShop))
        case .refresh: return actionItem(PetMenuInfo.refreshTitle, "arrow.clockwise", #selector(menuRefresh))
        case .callPet: return actionItem(PetMenuInfo.callPetTitle, "scope", #selector(menuCallPet))
        case .hub: return actionItem(PetMenuInfo.hubTitle, "safari", #selector(menuOpenHub))
        case .reportProblem: return actionItem(SettingLabel.reportProblem, "exclamationmark.bubble", #selector(menuReportProblem))
        case .quit: return actionItem(PetMenuInfo.quitTitle, "power", #selector(menuQuit))
        }
    }

    private func actionItem(_ title: String, _ symbol: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    /// 지금 사용자가 할 일이 있을 때만 보이는 항목. 새 버전 설치와 권한 허용 안내다.
    private func addAttentionItems(to menu: NSMenu) {
        if let version = pendingUpdateVersion ?? pendingRelease?.version {
            let install = NSMenuItem(title: "새 버전 \(version) 설치", action: #selector(menuInstallNewVersion), keyEquivalent: "")
            install.target = self
            install.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
            menu.addItem(install)
        }
        if usage.state == .needsPermission, let line = usage.state.line {
            let usageItem = NSMenuItem(title: line, action: #selector(menuRetryUsage), keyEquivalent: "")
            usageItem.target = self
            menu.addItem(usageItem)
        }
        if TerminalAccess.shared.needsUserAction {
            let hint = NSMenuItem(title: TerminalAccess.settingsHint, action: nil, keyEquivalent: "")
            hint.isEnabled = false
            menu.addItem(hint)
            let open = NSMenuItem(title: "자동화 설정 열기…", action: #selector(menuOpenAutomationSettings), keyEquivalent: "")
            open.target = self
            menu.addItem(open)
        }
        if ClaudeAppAccess.shared.needsUserAction {
            let hint = NSMenuItem(title: ClaudeAppAccess.settingsHint, action: nil, keyEquivalent: "")
            hint.isEnabled = false
            menu.addItem(hint)
            let open = NSMenuItem(title: "손쉬운 사용 설정 열기…", action: #selector(menuOpenAccessibilitySettings), keyEquivalent: "")
            open.target = self
            menu.addItem(open)
        }
    }

    private func dockMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: PetDock.title, action: #selector(menuToggleDock), keyEquivalent: "")
        item.target = self
        item.state = PetDock.currentlyEnabled ? .on : .off
        item.image = NSImage(systemSymbolName: "dock.rectangle", accessibilityDescription: nil)
        return item
    }

    @objc private func menuToggleDock() { PetDock.toggle() }

    private func sizeMenuItem() -> NSMenuItem {
        let sizeMenu = NSMenu()
        if PetSize.title(for: store.petSide) == nil {
            let current = NSMenuItem(title: "현재 \(store.petSide)", action: nil, keyEquivalent: "")
            current.isEnabled = false
            sizeMenu.addItem(current)
            sizeMenu.addItem(.separator())
        }
        for option in PetSize.menuSteps {
            let item = NSMenuItem(title: option.title, action: #selector(menuSize(_:)), keyEquivalent: "")
            item.target = self
            item.tag = option.side
            item.state = option.side == store.petSide ? .on : .off
            sizeMenu.addItem(item)
        }
        let size = NSMenuItem(title: SettingLabel.petSize, action: nil, keyEquivalent: "")
        size.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)
        size.submenu = sizeMenu
        return size
    }

    private func notifyMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: SettingLabel.notify, action: #selector(menuToggleNotify), keyEquivalent: "")
        item.target = self
        item.state = SessionNotifier.enabled ? .on : .off
        item.image = NSImage(systemSymbolName: "bell", accessibilityDescription: nil)
        return item
    }

    @objc private func menuToggleNotify() {
        let next = !SessionNotifier.enabled
        notifier.setEnabled(next) { [weak self] granted in
            guard next, !granted else { return }
            self?.notify("알림이 허용되지 않았어요. 시스템 설정의 알림에서 이 앱을 허용해 주세요", seconds: 8)
        }
    }

    @objc private func menuShowSettings() {
        settingsWindow().show()
    }

    private func settingsWindow() -> SettingsWindow {
        if let s = settings { return s }
        let actions = SettingsActions(
            setAutoUpdate: { [weak self] on in self?.setAutoUpdate(on) },
            downloadsDenied: { [weak self] in self?.downloadsDenied ?? false },
            checkUpdate: { [weak self] done in self?.checkOnlineUpdate(done: done) },
            installFile: { [weak self] in self?.chooseUpdateFile() },
            showOnboarding: { [weak self] in self?.onboardingWindow().show() },
            reportProblem: { ProblemReportWindow.shared.show() },
            openFilesSettings: { [weak self] in self?.menuOpenFilesSettings() }
        )
        let w = SettingsWindow(store: store, usage: usage, notifier: notifier, actions: actions)
        settings = w
        return w
    }

    @objc private func menuOpenShop() {
        skinShop().show(page: PetMenuInfo.shopPage(unseen: BoardWatcher.shared.shownUnseen))
    }

    /// 문제 신고 창을 연다. 진단 정보는 창이 백그라운드에서 모은다.
    @objc private func menuReportProblem() {
        ProblemReportWindow.shared.show()
    }

    private func skinMenuItem() -> NSMenuItem {
        let skins = SkinStore.list().map { (id: $0.id, name: $0.name) }
        return PetMenuInfo.skinItem(
            skins: skins,
            applied: store.skin,
            favorites: SkinFavorites.load(),
            target: self,
            select: #selector(menuSkin(_:)),
            manage: #selector(menuManageSkins)
        )
    }

    @objc private func menuSkin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        store.skin = id.isEmpty ? nil : id
        store.reloadSkin()
        skinManager?.model.reload()
    }

    @objc private func menuManageSkins() {
        manager().show()
    }

    private func manager() -> SkinManagerWindow {
        if let m = skinManager { return m }
        let m = SkinManagerWindow(store: store, shop: shop)
        m.model.notify = { [weak self] text in self?.postNotice(text, action: .none, seconds: 8) }
        skinManager = m
        return m
    }

    /// 펫에 놓거나 Finder에서 연 파일을 처리한다. 업데이트 파일은 업데이트 흐름으로, 스킨 파일은 가져오기로, 이미지는 새 스킨 만들기 흐름으로 보낸다.
    func openSkinFiles(_ urls: [URL]) {
        let isUpdate = { (u: URL) in u.pathExtension == UpdateKit.fileExtension || u.pathExtension.lowercased() == "zip" }
        if let update = urls.first(where: isUpdate) {
            openUpdateFile(update)
        }
        let rest = urls.filter { !isUpdate($0) }
        guard !rest.isEmpty else { return }
        let m = manager()
        m.show()
        m.model.handle(urls: rest, data: [], state: nil)
    }

    private func skinShop() -> SkinShopWindow {
        if let w = shopWindow { return w }
        let w = SkinShopWindow(shop: shop)
        w.openManager = { [weak self] in self?.manager().show() }
        shopWindow = w
        return w
    }

    /// 공유 링크(`sessionpet://skin/<id>`, `sessionpet://pack/<id>`)를 스킨 상점 창 홈에서 연다.
    func openShareLink(_ link: SkinShareLink) {
        Telemetry.track("feature_used", feature: "store.link.open")
        skinShop().show(link: link)
    }

    /// 업데이트 파일을 백그라운드에서 검증한 뒤 확인 창을 띄운다.
    func openUpdateFile(_ url: URL) {
        guard !updating else { return }
        updating = true
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Result { try UpdateKit.verify(url) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.updating = false
                    self.confirmUpdate(outcome)
                }
            }
        }
    }

    private func confirmUpdate(_ outcome: Result<UpdateCandidate, Error>) {
        let c: UpdateCandidate
        switch outcome {
        case .failure(let error):
            UpdateKit.log("검증 실패: \(error.localizedDescription)")
            notify(error.localizedDescription, seconds: 8)
            return
        case .success(let value):
            c = value
        }
        if c.relation == 0 {
            notify("이미 최신이에요 (\(c.current))", seconds: 6)
            return
        }
        var info = "\(c.current) → \(c.manifest.version)"
        if c.relation < 0 { info += "\n이전 버전으로 되돌리려면 Option을 누른 채 업데이트를 누르세요." }
        let alert = UpdateNoticeAlert.make(
            title: c.relation > 0 ? "SessionPet 업데이트" : "더 낮은 버전이에요",
            header: info, notes: c.manifest.notes, buttons: ["업데이트", "취소"],
            screenHeight: UpdateNoticeAlert.currentScreenHeight)
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        let option = NSEvent.modifierFlags.contains(.option)
        guard response == .alertFirstButtonReturn else {
            DownloadsWatcher.decline(c.manifest.version)
            return
        }
        if c.relation < 0 && !option {
            notify("더 낮은 버전이에요. 되돌리려면 Option을 누른 채 업데이트를 누르세요", seconds: 8)
            return
        }
        install(c)
    }

    /// 교체 스크립트를 띄우고 앱을 끝낸다. 앱을 디스크에 푸는 일은 스크립트가 한다.
    private func install(_ c: UpdateCandidate) {
        do {
            try UpdateKit.launchInstaller(c, waitPid: ProcessInfo.processInfo.processIdentifier)
            petLog("업데이트 교체 스크립트를 띄우고 종료 \(c.current) -> \(c.manifest.version)")
            NSApp.terminate(nil)
        } catch {
            notify(error.localizedDescription, seconds: 8)
        }
    }

    /// 시험용 진입점. 확인 창 없이 펫 프로세스에서 검증하고 교체한다. `SESSIONPET_TEST_HOOKS=1`일 때만 불린다.
    func applyUpdateForTest(_ url: URL) {
        guard UpdateKit.testHooksEnabled, !updating else { return }
        updating = true
        UpdateKit.log("시험 진입점: \(url.lastPathComponent) 적용 요청")
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Result { try UpdateKit.verify(url) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.updating = false
                    switch outcome {
                    case .failure(let error):
                        UpdateKit.log("시험 진입점: 검증 실패 \(error.localizedDescription)")
                        self.notify(error.localizedDescription, seconds: 8)
                    case .success(let c) where c.relation <= 0:
                        UpdateKit.log("시험 진입점: \(c.manifest.version)이 현재 \(c.current)보다 높지 않아 중단")
                    case .success(let c):
                        self.install(c)
                    }
                }
            }
        }
    }

    /// 업데이트 자동 확인을 켜고 끈다. 다운로드 폴더 감지와 온라인 확인을 함께 시작하거나 멈춘다.
    private func setAutoUpdate(_ on: Bool) {
        guard DownloadsWatcher.enabled != on else { return }
        DownloadsWatcher.enabled = on
        downloadsDenied = false
        if DownloadsWatcher.enabled {
            downloads.start()
            online.start()
        } else {
            downloads.stop()
            online.stop()
        }
    }

    /// 설정 창의 "지금 확인". 취소한 버전이어도 새 버전이면 말풍선을 띄우고, 결과 문구를 설정 창에도 돌려준다.
    private func checkOnlineUpdate(done: @escaping @MainActor (String) -> Void) {
        OnlineUpdate.check { report in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    OnlineUpdate.log(report, trigger: "설정", declined: DownloadsWatcher.declined())
                    if report.error != nil {
                        self.notify("업데이트 정보를 받지 못했어요", seconds: 6)
                        done("업데이트 정보를 받지 못했어요")
                    } else if let r = report.release, report.relation > 0 {
                        self.announceRelease(r)
                        done("새 버전 \(r.version)이 있어요. 펫을 우클릭하면 설치할 수 있어요")
                    } else {
                        self.notify("최신 버전이에요", seconds: 6)
                        done("최신 버전이에요")
                    }
                }
            }
        }
    }

    /// 우클릭 메뉴의 "새 버전 x.y.z 설치". 받아 둔 업데이트 파일이 있으면 그 파일로, 없으면 온라인 새 버전 확인 창으로 이어진다.
    @objc private func menuInstallNewVersion() {
        if let url = pendingUpdate {
            openUpdateFile(url)
        } else if let r = pendingRelease {
            confirmOnlineUpdate(r)
        }
    }

    /// 우클릭 메뉴에 새 버전 설치 줄을 만들고, `bubble`이 참이면 말풍선으로도 알린다.
    private func announceRelease(_ release: OnlineRelease, bubble: Bool = true) {
        pendingRelease = release
        guard bubble else { return }
        postNotice("새 버전 \(release.version)이 있어요 · 눌러서 받기", action: .openOnlineUpdate, seconds: 15)
    }

    /// 새 버전 확인 창. "받기"는 브라우저로 설치 zip 주소를 연다. 받은 zip은 다운로드 폴더 감지나 끌어다 놓기로 설치한다.
    private func confirmOnlineUpdate(_ r: OnlineRelease) {
        guard let url = OnlineUpdate.downloadURL(r) else {
            UpdateKit.log("온라인 받기 중단: 허용하지 않는 주소 (\(r.zipName))")
            return
        }
        let alert = UpdateNoticeAlert.make(
            title: "SessionPet 새 버전", header: "\(UpdateKit.currentVersion()) → \(r.version)",
            notes: r.notes, buttons: ["받기", "나중에"], screenHeight: UpdateNoticeAlert.currentScreenHeight)
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            DownloadsWatcher.decline(r.version)
            UpdateKit.log("온라인 확인: \(r.version) 나중에")
            return
        }
        DownloadsWatcher.undecline(r.version)
        UpdateKit.log("온라인 받기: 브라우저로 \(url.absoluteString)")
        NSWorkspace.shared.open(url)
        if !DownloadsWatcher.enabled || downloadsDenied {
            notify("다운로드한 zip을 펫에 끌어다 놓으면 업데이트돼요", seconds: 10)
        }
    }

    @objc private func menuOpenAutomationSettings() {
        if let url = TerminalAccess.settingsURL { NSWorkspace.shared.open(url) }
    }

    @objc private func menuOpenFilesSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 설정 창 고급 탭의 "업데이트 파일로 설치…". 파일을 고르면 업데이트 흐름으로 이어진다.
    private func chooseUpdateFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip] + [UTType(filenameExtension: UpdateKit.fileExtension)].compactMap { $0 }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openUpdateFile(url)
    }

    /// 펫 위에 안내 말풍선을 띄운다. `action`은 말풍선을 눌렀을 때의 동작이다.
    func notify(_ text: String, action: BubbleAction = .none, seconds: Double) {
        postNotice(text, action: action, seconds: seconds)
    }

    /// 명령줄에서 스킨을 바꾸면 설정을 다시 읽고 프레임을 새로 그린다.
    private func skinsChangedOutside() {
        let saved = UserDefaults.standard.string(forKey: "skin")
        let next = saved?.isEmpty == false ? saved : nil
        if store.skin != next { store.skin = next }
        store.reloadSkin()
        petLog("스킨 변경 반영 skin=\(next ?? "default")")
        skinManager?.model.reload()
    }

    @objc private func menuSize(_ sender: NSMenuItem) {
        store.setPetSide(sender.tag, settle: true)
    }

    @objc private func menuOpenHub() {
        guard let url = Self.hubURL else { return }
        NSWorkspace.shared.open(url)
    }

    /// 펫 패널을 새 크기로 맞춘다. 발 아래 가운데를 기준점으로 유지하고 화면 밖이면 안으로 들여온 뒤 말풍선과 목록을 다시 배치한다.
    private func applySide(_ side: Int) {
        let vf = screenFrame
        let fit = PetLayout.fitSide(in: vf)
        if side > fit, fit >= PetSize.minimum {
            store.setPetSide(fit)
            return
        }
        let s = CGFloat(side)
        let old = petPanel.frame
        guard old.width != s || old.height != s else { return }
        petPanel.setFrame(PetLayout.resizedPetFrame(old: old, side: s, in: vf), display: true)
        if PetDock.currentlyEnabled { petPanel.setFrameOrigin(PetDock.snapped(pet: petPanel.frame, screens: PetPlacement.liveScreens(), gap: dockGap)) }
        (petPanel.contentView as? PetHostView)?.refreshToolTipArea()
        schedulePositionSave()
        layoutBubble()
        if listPanel.isVisible { layoutList() }
    }

    private func schedulePositionSave() {
        positionSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.savePosition() }
        }
        positionSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// 펫 툴팁 문구. 집계와 가장 오래 기다린 대기 세션을 보여 준다.
    private func toolTipText() -> String {
        var lines = [store.countsLine]
        if let line = usage.state.line { lines.append(line) }
        if let s = store.longestWaiting {
            let kind = s.waitingKind?.chip ?? "확인 필요"
            lines.append("가장 오래 기다림: \(s.title)")
            let e = Elapsed.short(from: s.since)
            lines.append("\(kind) · \(e == "방금" ? "방금 시작" : "\(e)째")")
        }
        return PetName.tooltipLines(lines, name: PetName.current).joined(separator: "\n")
    }

    /// VoiceOver가 읽는 펫 라벨. 툴팁과 같은 집계와 가장 오래 기다린 세션을 한 문장으로 만든다.
    private func accessibilityText() -> String {
        AccessibilityText.petLabel(name: PetName.current, waiting: store.waitingCount, working: store.workingCount,
                                   idle: store.idleCount, longestWaiting: store.longestWaiting?.title)
    }

    @objc private func menuRefresh() { store.refresh() }

    @objc private func menuOpenAccessibilitySettings() {
        if let url = ClaudeAppAccess.settingsURL { NSWorkspace.shared.open(url) }
    }
    @objc private func menuRetryUsage() { usage.retryPermission() }

    @objc private func menuQuit() { NSApp.terminate(nil) }

    /// 주 화면 오른쪽 아래, 처음 실행할 때의 기본 위치.
    private func defaultOrigin() -> NSPoint {
        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: vf.maxX - petSize.width - 24, y: vf.minY + 24)
    }


    /// 앱을 다시 실행했을 때 호출한다. 펫이 마우스가 있는 화면 안에 통째로 있지 않으면 그 화면 가운데 아래로 옮기고, 앞으로 가져와 반짝이며 말풍선으로 알린다.
    func revealPet() {
        bringPet(force: false, source: "다시 실행")
    }

    /// 메뉴 막대 아이콘의 "펫 불러오기". 펫이 어디에 있든 마우스가 있는 화면 가운데 아래로 옮긴다.
    private func callPet() {
        bringPet(force: true, source: "메뉴 막대")
    }

    /// 우클릭 메뉴 Option 줄의 "펫 불러오기". 메뉴 막대 아이콘과 같은 동작이다.
    @objc private func menuCallPet() {
        bringPet(force: true, source: "우클릭 메뉴")
    }

    private func bringPet(force: Bool, source: String) {
        let screens = PetPlacement.liveScreens()
        let frame = petPanel.frame
        var origin = PetVisibility.revealOrigin(pet: frame, screens: screens, mouse: NSEvent.mouseLocation, force: force)
        if PetDock.currentlyEnabled {
            origin = PetDock.snapped(pet: NSRect(origin: origin, size: frame.size), screens: screens, gap: dockGap)
        }
        let moved = origin != frame.origin
        petLog("펫 불러오기(\(source)) \(moved ? "옮김" : "제자리")")
        if moved {
            petPanel.setFrameOrigin(origin)
            savePosition()
            layoutBubble()
            if listPanel.isVisible { layoutList() }
        }
        petPanel.orderFrontRegardless()
        flashPet()
        notify("여기 있어요", seconds: 4)
    }

    /// 드래그를 끝냈을 때 펫이 80% 이상 보이게 보정하고 위치를 저장한다.
    private func petDropped() {
        keepPetVisible(reason: "드래그 끝")
        savePosition()
    }

    /// 드래그 중 펫 원점. 화면 아래에 붙기가 켜 있으면 마우스가 있는 화면의 바닥에 붙고 가로만 따라간다.
    private func dragOrigin(_ proposed: NSPoint) -> NSPoint {
        guard PetDock.currentlyEnabled else { return proposed }
        return PetDock.dragOrigin(proposed: proposed, side: petPanel.frame.width, gap: dockGap, mouse: NSEvent.mouseLocation, screens: PetPlacement.liveScreens())
    }

    /// "화면 아래에 붙기" 설정이 바뀌었을 때만 펫을 바닥에 붙이거나 마지막 자유 위치로 돌려놓는다.
    private func syncDockMode() {
        let on = PetDock.currentlyEnabled
        guard on != dockApplied else { return }
        dockApplied = on
        applyDockWindowState(on)
        if on {
            dockGapRatio = measureDockGapRatio()
            DockMetrics.shared.badgeLift = dockGap
            keepPetVisible(reason: "화면 아래에 붙기 켬")
        } else {
            dockGapRatio = 0
            DockMetrics.shared.badgeLift = 0
            petPanel.setFrameOrigin(restoredOrigin())
            keepPetVisible(reason: "화면 아래에 붙기 끔")
            savePosition()
        }
        petLog("화면 아래에 붙기 \(on ? "켬" : "끔")")
    }

    /// 켜 있으면 펫 창을 Dock보다 위 레벨로 올리고 화면 아래로 걸치는 것을 허용한다. 말풍선과 목록도 같은 레벨에 둔다.
    private func applyDockWindowState(_ on: Bool) {
        let level: NSWindow.Level = on ? PetDock.windowLevel : .floating
        petPanel.allowsOffscreen = on
        petPanel.level = level
        bubblePanel.level = level
        listPanel.level = level
    }

    /// 지금 보이는 칸의 창 높이 대비 바닥 투명 여백 비율. 스킨 설정으로 계산하고, 계산하지 못하면 첫 프레임에서 잰다.
    private func measureDockGapRatio() -> CGFloat {
        let side = CGFloat(store.petSide)
        guard side > 0 else { return 0 }
        let skin = store.shownSkin
        let slot = PetFrames.resolve(store.petSlots, skin: skin)
        let reduced = MotionSettings.shared.reduced
        let scale = petPanel.backingScaleFactor
        let gap = PetDock.bottomGap(info: PetFrames.info(skin), slot: slot, side: side) {
            let anim = PetFrames.animation(for: slot, side: side, scale: scale, skin: skin, reduced: reduced)
            guard let first = anim.frames.first else { return 0 }
            let look = PetFrames.info(skin)?.manifest.hashValue ?? 0
            let key = "dock|\(skin ?? "-")|\(slot.key)|\(Int(side))|\(store.skinRevision)|\(look)|\(reduced)|\(scale)"
            return PetDock.bottomGap(bounds: AccessoryBounds.bounds(key: key, image: first), side: side)
        }
        return gap / side
    }

    /// 칸, 스킨, 크기가 바뀌어 바닥 여백이 달라졌으면 그림 바닥이 다시 화면 맨 아래에 닿게 맞춘다. 0.25pt 미만 차이는 무시해 떨리지 않게 한다.
    private func refreshDockGap() {
        guard PetDock.currentlyEnabled, dockApplied else { return }
        let ratio = measureDockGapRatio()
        guard abs(ratio - dockGapRatio) * petPanel.frame.width >= 0.25 else { return }
        dockGapRatio = ratio
        DockMetrics.shared.badgeLift = dockGap
        keepPetVisible(reason: "바닥 여백 변경")
    }

    /// 펫이 어느 화면 보이는 영역에서도 80% 미만으로 보이면 가장 가까운 화면 안으로 들이고 저장한다. 창이 가려져 있으면 앞으로 가져온다.
    private func keepPetVisible(reason: String) {
        let screens = PetPlacement.liveScreens()
        guard !screens.isEmpty else { return }
        if !petPanel.isVisible { petPanel.orderFrontRegardless() }
        let frame = petPanel.frame
        let docked = PetDock.currentlyEnabled
        let origin = docked ? PetDock.snapped(pet: frame, screens: screens, gap: dockGap) : PetVisibility.corrected(pet: frame, screens: screens)
        guard origin != frame.origin else { return }
        petPanel.setFrameOrigin(origin)
        savePosition()
        layoutBubble()
        if listPanel.isVisible { layoutList() }
        petLog("펫 위치 보정(\(reason))")
    }

    private func patPet() {
        reactionEffect.cancel()
        patEffect.trigger(reduced: MotionSettings.shared.reduced)
        Telemetry.track("feature_used", feature: "pet.pat")
    }

    private func flashPet() {
        guard !MotionSettings.shared.reduced else { return }
        let steps: [(delay: Double, alpha: CGFloat)] = [(0, 0.25), (0.18, 1), (0.36, 0.25), (0.54, 1)]
        for step in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + step.delay) { [weak self] in
                MainActor.assumeIsolated { self?.petPanel.alphaValue = step.alpha }
            }
        }
    }

    private var legacySavedOrigin: NSPoint? {
        let d = UserDefaults.standard
        guard d.object(forKey: "petX") != nil else { return nil }
        return NSPoint(x: d.double(forKey: "petX"), y: d.double(forKey: "petY"))
    }

    private func restoredOrigin() -> NSPoint {
        let screens = PetPlacement.liveScreens()
        let legacy = legacySavedOrigin
        let pet = NSRect(origin: legacy ?? defaultOrigin(), size: petSize)
        return PetPlacement.resolve(screens: screens, pet: pet, previousScreenID: nil,
                                    records: PetPlacement.loadRecords(), legacyOrigin: legacy)
    }

    private func savePosition() {
        guard !PetDock.currentlyEnabled else { return }
        let o = petPanel.frame.origin
        UserDefaults.standard.set(o.x, forKey: "petX")
        UserDefaults.standard.set(o.y, forKey: "petY")
        rememberPlacement()
    }

    /// 현재 화면 구성에서 펫이 있는 화면과 그 안의 상대 위치를 기록한다.
    private func rememberPlacement() {
        let screens = PetPlacement.liveScreens()
        let frame = petPanel.frame
        guard let id = PetPlacement.screenID(containing: frame, in: screens),
              let screen = screens.first(where: { $0.id == id }) else { return }
        placementScreenID = id
        let ratio = PetPlacement.ratio(origin: frame.origin, side: frame.width, in: screen.visibleFrame)
        let record = PlacementRecord(screenID: id, rx: ratio.rx, ry: ratio.ry, updated: Date().timeIntervalSince1970)
        let next = PetPlacement.remembering(PetPlacement.loadRecords(), key: PetPlacement.configurationKey(screens), record: record)
        PetPlacement.saveRecords(next)
    }

    /// 화면 구성이 바뀌면 기억한 위치나 주 화면 안으로 펫을 옮기고 말풍선과 목록을 다시 놓는다.
    private func screensChanged() {
        let screens = PetPlacement.liveScreens()
        guard !screens.isEmpty else { return }
        let origin = PetPlacement.resolve(screens: screens, pet: petPanel.frame, previousScreenID: placementScreenID,
                                          records: PetPlacement.loadRecords(), legacyOrigin: legacySavedOrigin)
        let moved = origin != petPanel.frame.origin
        if moved { petPanel.setFrameOrigin(origin) }
        if PetDock.currentlyEnabled { petPanel.setFrameOrigin(PetDock.snapped(pet: petPanel.frame, screens: screens, gap: dockGap)) }
        savePosition()
        layoutBubble()
        if listPanel.isVisible { layoutList() }
        petLog("화면 구성 변경 \(screens.count)개, 펫 위치 \(moved ? "옮김" : "유지")")
    }

    private var petCenterScreen: NSPoint {
        NSPoint(x: petPanel.frame.midX, y: petPanel.frame.midY)
    }

    private var screenFrame: NSRect {
        let c = petCenterScreen
        let screens = PetPlacement.liveScreens()
        if let found = screens.first(where: { $0.frame.contains(c) }) ?? PetVisibility.nearestScreen(to: petPanel.frame, in: screens) {
            return found.visibleFrame
        }
        return NSScreen.main?.visibleFrame ?? .zero
    }

    private func sessionsChanged(_ list: [SessionInfo]) {
        if store.loaded { notifier.handle(list) }
        let waiting = list.filter { $0.state == .waiting }
        let ids = Set(waiting.map(\.id))
        queue.removeAll { !ids.contains($0.sessionId ?? "") }
        if let c = current, !c.notice, let sid = c.sessionId, !ids.contains(sid) {
            dismissBubble()
        }
        for s in waiting {
            let key = "\(s.id)@\(Int(s.since.timeIntervalSince1970))"
            guard announced.insert(key).inserted else { continue }
            if firstLoad && Date().timeIntervalSince(s.since) > 600 { continue }
            queue.append(BubbleItem(sessionId: s.id, title: s.title, phrase: s.waitingKind?.bubblePhrase ?? "답 기다려요", since: s.since, notice: false, next: s.summary?.next))
        }
        if !list.isEmpty || !firstLoad { firstLoad = false }
        if listPanel.isVisible { resizeList() }
        pump()
    }

    private func pump() {
        guard current == nil, !queue.isEmpty, !listPanel.isVisible else { return }
        var item = queue.removeFirst()
        if !item.notice, let sid = item.sessionId, let next = store.sessions.first(where: { $0.id == sid })?.summary?.next {
            item.next = next
        }
        showBubble(item, seconds: item.notice ? 5 : 8)
    }

    private func showBubble(_ shown: BubbleItem, seconds: Double) {
        let item = shown.spoken(as: PetName.current)
        current = item
        bubbleModel.item = item
        layoutBubble()
        bubblePanel.orderFrontRegardless()
        dismissWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.dismissBubble()
            }
        }
        dismissWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    private func dismissBubble() {
        dismissWork?.cancel()
        dismissWork = nil
        bubblePanel.orderOut(nil)
        bubbleModel.item = nil
        current = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            Task { @MainActor in self?.pump() }
        }
    }

    private func layoutBubble() {
        guard current != nil, let host = bubbleHost else { return }
        let pet = petPanel.frame
        let vf = screenFrame
        host.rootView = bubbleRoot(tailX: 0, tailOnBottom: true)
        host.layoutSubtreeIfNeeded()
        let fit = host.fittingSize
        let size = NSSize(width: BubbleView.width + BubbleView.margin * 2, height: max(48, fit.height))
        let placed = PetLayout.bubbleFrame(pet: pet, vf: vf, size: size)
        host.rootView = bubbleRoot(tailX: pet.midX - placed.frame.minX, tailOnBottom: placed.tailOnBottom)
        bubblePanel.setFrame(placed.frame, display: true)
    }

    private func bubbleTapped() {
        guard let c = current else { return }
        dismissBubble()
        switch c.action {
        case .none:
            break
        case .openAutomationSettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                NSWorkspace.shared.open(url)
            }
        case .openAccessibilitySettings:
            if let url = ClaudeAppAccess.settingsURL { NSWorkspace.shared.open(url) }
        case .openUpdate:
            if let url = pendingUpdate { openUpdateFile(url) }
        case .openOnlineUpdate:
            if let r = pendingRelease { confirmOnlineUpdate(r) }
        case .openSession:
            if let sid = c.sessionId, let s = store.sessions.first(where: { $0.id == sid }) {
                navigate(s)
            }
        }
    }

    private func toggleList() {
        if listPanel.isVisible { closeList() } else { openList() }
    }

    private func openList() {
        dismissBubble()
        queue.removeAll { $0.notice }
        buildList()
        resizeList()
        listPanel.makeKeyAndOrderFront(nil)
        usage.refreshIfStale()
        agentUsage.refresh()
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.closeList() }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53 {
                self?.closeList()
                return nil
            }
            return e
        }
    }

    private func closeList() {
        listPanel.orderOut(nil)
        listPanel.contentView = nil
        listHost = nil
        if let m = outsideMonitor { NSEvent.removeMonitor(m) }
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        outsideMonitor = nil
        keyMonitor = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            Task { @MainActor in self?.pump() }
        }
    }

    private func resizeList() {
        let visible = store.hideIdle ? store.sessions.filter { $0.state != .idle } : store.sessions
        let groups = [SessionState.waiting, .working, .idle].compactMap { s -> (SessionState, Int)? in
            let n = visible.filter { $0.state == s }.count
            return n == 0 ? nil : (s, n)
        }
        let h = ListMetrics.contentHeight(groups: groups, usageLine: usage.state.line != nil, accountLine: usage.account != nil,
                                          agentLines: store.agentUsage.compactMap { $0.line() }.count) + ListMetrics.margin * 2
        var f = listPanel.frame
        f.size = NSSize(width: ListMetrics.width + ListMetrics.margin * 2, height: h)
        listPanel.setFrame(f, display: true)
        layoutList()
    }

    private func layoutList() {
        guard listPanel.isVisible || listPanel.frame.height > 0 else { return }
        let f = PetLayout.listFrame(pet: petPanel.frame, vf: screenFrame, size: listPanel.frame.size, margin: ListMetrics.margin)
        if f != listPanel.frame { listPanel.setFrame(f, display: true) }
    }

    private func navigate(_ session: SessionInfo) {
        closeList()
        if session.opensInDesktop {
            if !DesktopApp.open(session) {
                postNotice("Claude 앱을 찾지 못했어요", action: .none, seconds: 6)
            }
            return
        }
        TerminalNavigator.go(to: session) { [weak self] result in
            guard let self else { return }
            switch result {
            case .focused:
                break
            case .permissionDenied:
                self.postNotice("터미널 제어 권한이 필요해요 · 클릭하면 설정 열기", action: .openAutomationSettings, seconds: 10)
            case .copied(let cmd, let reason):
                self.postNotice(Self.copiedMessage(cmd, reason), action: .none, seconds: 6)
            }
        }
    }

    private func postNotice(_ text: String, action: BubbleAction, seconds: Double) {
        let item = BubbleItem(sessionId: nil, title: text, phrase: "", since: nil, notice: true, action: action)
        dismissBubble()
        queue.insert(item, at: 0)
        showNextNotice(seconds: seconds)
    }

    private func showNextNotice(seconds: Double) {
        guard !queue.isEmpty, queue[0].notice else { return }
        let item = queue.removeFirst()
        showBubble(item, seconds: seconds)
    }

    private static func copiedMessage(_ cmd: String, _ reason: CopyReason) -> String {
        switch reason {
        case .background:
            return "연결된 터미널이 없어서 이어서 열 명령을 복사했어요. 새 터미널에 붙여 넣으세요 (\(cmd))"
        case .noMatch:
            return "이 세션의 터미널 탭을 찾지 못해 명령을 복사했어요 (\(cmd))"
        case .ghosttyNotRunning:
            return "실행 중인 터미널(Ghostty, iTerm2, Terminal)에서 세션을 찾지 못해 명령을 복사했어요 (\(cmd))"
        case .focusFailed, .scriptError:
            return "터미널 이동에 실패해 명령을 복사했어요 (\(cmd))"
        }
    }
}
