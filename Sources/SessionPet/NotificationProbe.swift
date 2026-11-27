import AppKit
import Foundation
import UserNotifications

/// 알림 배너의 앱 아이콘 자리가 비는 원인을 가르려고 변형별 알림을 한 건 보내는 시험 명령.
enum NotificationProbe {
    static let variants = ["plain", "thread", "thumb", "thumb-opaque"]

    /// 변형 이름에 맞는 알림을 한 건 보내고 3초 뒤 끝낸다. 종료 코드를 돌려준다.
    static func run(variant: String) -> Int32 {
        guard variants.contains(variant) else {
            FileHandle.standardError.write(Data("변형은 \(variants.joined(separator: ", ")) 중 하나여야 합니다.\n".utf8))
            return 2
        }
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            print("앱 번들 안 실행 파일로 실행해야 합니다. 현재 \(Bundle.main.bundleURL.path)")
            return 1
        }
        _ = NSApplication.shared
        let center = UNUserNotificationCenter.current()

        var status: UNAuthorizationStatus = .notDetermined
        let settingsDone = DispatchSemaphore(value: 0)
        center.getNotificationSettings { settings in
            status = settings.authorizationStatus
            settingsDone.signal()
        }
        settingsDone.wait()
        guard status == .authorized || status == .provisional else {
            print("알림 권한 없음 authorizationStatus=\(status.rawValue)")
            return 1
        }

        let content = UNMutableNotificationContent()
        content.title = "시험 \(variant)"
        let time = DateFormatter()
        time.dateFormat = "HH:mm:ss"
        content.body = time.string(from: Date())
        if variant != "plain" {
            content.threadIdentifier = "probe-\(variant)"
        }
        if variant == "thumb" || variant == "thumb-opaque" {
            let prepared = MainActor.assumeIsolated { NotificationThumbnail.prepare(kind: .done, skin: NotificationThumbnail.currentSkin()) }
            guard let prepared else {
                print("첨부할 이미지를 고르지 못함")
                return 1
            }
            let written = variant == "thumb" ? NotificationThumbnail.write(prepared) : NotificationThumbnail.writeOpaque(prepared)
            guard let url = written, let attachment = NotificationThumbnail.attachment(for: url) else {
                print("첨부 객체를 만들지 못함")
                return 1
            }
            if let info = NotificationThumbnail.imageInfo(at: url) {
                print("첨부 \(info.width)x\(info.height) 알파 \(info.hasAlpha) 칸 \(prepared.slot.key)")
            }
            content.attachments = [attachment]
        }

        var failed = false
        let added = DispatchSemaphore(value: 0)
        let request = UNNotificationRequest(identifier: "probe-\(variant)-\(Int(Date().timeIntervalSince1970))", content: content, trigger: nil)
        center.add(request) { error in
            if let error {
                print("알림 등록 실패 code=\((error as NSError).code)")
                failed = true
            }
            added.signal()
        }
        added.wait()
        if failed { return 1 }
        print("보냄 \(variant)")
        Thread.sleep(forTimeInterval: 3)
        return 0
    }
}
