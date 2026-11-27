import AppKit
import Foundation
import UserNotifications

/// 세션이 확인 필요 상태가 되거나 작업을 마치면 알림 센터에 알린다.
///
/// 기본은 꺼짐이다. 권한 요청은 사용자가 토글을 켤 때 한 번만 한다.
/// 알림을 누르면 `onOpenSession`으로 세션 ID를 넘겨 그 세션으로 이동하게 한다.
@MainActor
final class SessionNotifier: NSObject, UNUserNotificationCenterDelegate {
    nonisolated static let defaultsKey = "notificationsEnabled"
    nonisolated static let thumbnailKey = "notificationThumbnail"
    static let doneCooldown: TimeInterval = 10

    var onOpenSession: ((String) -> Void)?

    private var previous: [String: SessionState]?
    private var announcedWaiting = Set<String>()
    private var lastDone: [String: Date] = [:]

    /// 앱 번들로 실행 중일 때만 알림 센터를 쓸 수 있다.
    private static var available: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: defaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    nonisolated static let thumbnailHelp = "켜면 알림 오른쪽에 지금 스킨이 보여요. 일부 macOS에서는 왼쪽 앱 아이콘이 비어 보일 수 있어요."

    /// 알림 오른쪽에 지금 스킨의 썸네일을 붙일지. 기본은 꺼짐이다.
    ///
    /// 일부 macOS는 첨부가 있으면 왼쪽 앱 아이콘 자리를 흰 사각형으로 그린다.
    static var thumbnailEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: thumbnailKey) }
        set { UserDefaults.standard.set(newValue, forKey: thumbnailKey) }
    }

    /// 앱을 시작할 때 한 번 부른다. 알림을 누른 응답을 받으려면 일찍 지정해야 한다.
    func activate() {
        DispatchQueue.global(qos: .utility).async { NotificationThumbnail.purgeOld() }
        guard Self.available else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    /// 토글을 바꾼다. 켤 때만 권한을 요청하고, 허용되지 않으면 켜지 않고 false를 돌려준다.
    func setEnabled(_ on: Bool, completion: @escaping @MainActor (Bool) -> Void) {
        guard on else {
            Self.enabled = false
            completion(false)
            return
        }
        guard Self.available else {
            Self.enabled = false
            completion(false)
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, error in
            if let error { petLog("알림 권한 요청 실패 code=\((error as NSError).code)") }
            Task { @MainActor in
                Self.enabled = granted
                petLog("알림 권한 \(granted ? "허용" : "허용되지 않음")")
                completion(granted)
            }
        }
    }

    /// 시스템 설정에서 알림이 꺼져 있는지 확인한다. 권한을 요청하지 않는다.
    func systemDenied(completion: @escaping @MainActor (Bool) -> Void) {
        guard Self.available else {
            completion(false)
            return
        }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let denied = settings.authorizationStatus == .denied
            Task { @MainActor in completion(denied) }
        }
    }

    /// 세션 목록이 바뀔 때마다 부른다. 첫 호출은 현재 상태를 기준으로만 삼고 알리지 않는다.
    func handle(_ list: [SessionInfo]) {
        let now = Date()
        guard let before = previous else {
            previous = Dictionary(list.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
            announcedWaiting = Set(list.filter { $0.state == .waiting }.map(Self.waitingKey))
            return
        }
        defer {
            previous = Dictionary(list.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
            lastDone = lastDone.filter { now.timeIntervalSince($0.value) < 60 }
        }
        for s in list {
            if s.state == .waiting {
                let key = Self.waitingKey(s)
                guard announcedWaiting.insert(key).inserted, Self.enabled else { continue }
                let body = s.waitingKind == .permission ? "권한 허락이 필요해요" : "확인이 필요해요"
                let thumb: NotificationThumbnail.Kind
                switch s.waitingKind {
                case .permission: thumb = .permission
                case .answer: thumb = .answer
                case .input, nil: thumb = .input
                }
                post(session: s, body: body, kind: "waiting", thumbnail: thumb)
            } else if s.state == .idle, before[s.id] == .working {
                if let last = lastDone[s.id], now.timeIntervalSince(last) < Self.doneCooldown { continue }
                lastDone[s.id] = now
                guard Self.enabled else { continue }
                post(session: s, body: "작업을 마쳤어요", kind: "done", thumbnail: .done)
            }
        }
        announcedWaiting = announcedWaiting.filter { key in list.contains { Self.waitingKey($0) == key && $0.state == .waiting } }
    }

    private static func waitingKey(_ s: SessionInfo) -> String {
        "\(s.id)@\(Int(s.since.timeIntervalSince1970))"
    }

    /// 썸네일 설정이 켜져 있을 때만 준비하고 첨부한다. 준비는 백그라운드에서 하고, 만들지 못하면 첨부 없이 보낸다.
    private func post(session: SessionInfo, body: String, kind: String, thumbnail: NotificationThumbnail.Kind) {
        guard Self.available else { return }
        let content = UNMutableNotificationContent()
        let heading = PetName.notificationTitle(session: session.title, name: PetName.current)
        content.title = heading.title
        if let subtitle = heading.subtitle { content.subtitle = subtitle }
        content.body = body
        content.threadIdentifier = session.id
        content.userInfo = ["sessionId": session.id]
        let identifier = "\(kind)-\(session.id)-\(Int(Date().timeIntervalSince1970))"
        let prepared = Self.thumbnailEnabled ? NotificationThumbnail.prepare(kind: thumbnail, skin: NotificationThumbnail.currentSkin()) : nil
        DispatchQueue.global(qos: .userInitiated).async {
            if let prepared, let url = NotificationThumbnail.write(prepared), let attachment = NotificationThumbnail.attachment(for: url) {
                content.attachments = [attachment]
            }
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { error in
                if let error { petLog("알림 등록 실패 code=\((error as NSError).code)") }
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["sessionId"] as? String
        Task { @MainActor in
            if let id { self.onOpenSession?(id) }
        }
        completionHandler()
    }
}
