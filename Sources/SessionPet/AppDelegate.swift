import AppKit

/// 이미 실행 중인 펫을 화면 앞으로 불러내는 분산 알림 이름.
enum PetReveal {
    static let notification = AppIdentity.notificationName("reveal")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = SessionStore()
    private var controller: PetController?
    private var pendingLink: SkinShareLink?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !AppIdentity.otherRunningInstances().isEmpty {
            petLog("이미 실행 중이라 실행 중인 펫에 신호를 보내고 종료")
            DistributedNotificationCenter.default().postNotificationName(
                NSNotification.Name(PetReveal.notification), object: nil, userInfo: nil, deliverImmediately: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
            return
        }
        SkinSavedMigration.run(existing: Set(SkinStore.list().map(\.id)))
        controller = PetController(store: store)
        DispatchQueue.global(qos: .utility).async { BundledSkins.installIfNeeded() }
        store.start()
        controller?.show()
        Telemetry.start()
        Telemetry.track("app_launch")
        if let link = pendingLink {
            pendingLink = nil
            controller?.openShareLink(link)
        }
        DistributedNotificationCenter.default().observeAliases(UpdateKit.quitNotification, queue: .main) { note in
            guard let target = (note.object as? String).flatMap({ Int32($0) }),
                  target == ProcessInfo.processInfo.processIdentifier else { return }
            petLog("업데이트 교체를 위해 종료")
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
        DistributedNotificationCenter.default().observeAliases(PetReveal.notification, queue: .main) { [weak self] _ in
            petLog("다시 실행 신호 수신")
            MainActor.assumeIsolated { self?.controller?.revealPet() }
        }
        if UpdateKit.testHooksEnabled {
            UpdateKit.log("시험 진입점 켜짐 (pid \(ProcessInfo.processInfo.processIdentifier))")
            DistributedNotificationCenter.default().observeAliases(UpdateKit.testApplyNotification, queue: .main) { [weak self] note in
                guard let path = note.object as? String, path.hasPrefix("/") else { return }
                MainActor.assumeIsolated { self?.controller?.applyUpdateForTest(URL(fileURLWithPath: path)) }
            }
        }
        if let message = UpdateKit.takeResultMessage() {
            UpdateKit.log("실행 후 안내: \(message) (pid \(ProcessInfo.processInfo.processIdentifier))")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                MainActor.assumeIsolated { self?.controller?.notify(message, seconds: 8) }
            }
        }
        LegacyAgent.switchIfNeeded()
        if PermissionReminder.takePending() {
            DispatchQueue.main.asyncAfter(deadline: .now() + PermissionReminder.delay) {
                PermissionReminder.evaluate { [weak self] needs in
                    guard let notice = PermissionReminder.notice(needs) else { return }
                    petLog("번들 ID 이전 뒤 권한 안내: 손쉬운 사용 \(needs.accessibility), 터미널 제어 \(needs.automation)")
                    self?.controller?.notify(notice.text, action: notice.action, seconds: 12)
                }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        petLog("다시 실행 신호 수신(reopen)")
        controller?.revealPet()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        Telemetry.shutdown()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let isLink = { (u: URL) in u.scheme?.lowercased() == SkinShareLink.scheme }
        if let link = urls.filter(isLink).compactMap(SkinShareLink.parse).last {
            if let controller { controller.openShareLink(link) } else { pendingLink = link }
        }
        controller?.openSkinFiles(urls.filter { !isLink($0) })
    }
}
