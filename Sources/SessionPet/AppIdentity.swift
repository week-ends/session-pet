import AppKit
import Foundation

/// 앱 식별자. 번들 ID 하나가 UserDefaults 도메인, LaunchAgent 라벨, 파일 형식 ID, 분산 알림 이름의 접두어를 겸한다.
/// build.sh는 이 파일의 `bundleId` 줄을 읽어 Info.plist를 만든다.
enum AppIdentity {
    static let bundleId = "io.github.week-ends.sessionpet"
    /// 2.4.x까지 쓴 번들 ID. 설정·LaunchAgent 이전, 업데이트 허용, 2.4.x가 보내는 분산 알림 받기에만 쓴다.
    static let legacyBundleId = "com.placen.sessionpet"
    /// 업데이트 파일과 분산 알림에서 같은 앱으로 보는 번들 ID.
    static let knownBundleIds: Set<String> = [bundleId, legacyBundleId]
    static let defaultsDomain = bundleId
    static let launchAgentLabel = bundleId

    /// 이 앱이 보내는 분산 알림 이름.
    static func notificationName(_ suffix: String) -> String {
        "\(bundleId).\(suffix)"
    }

    static func launchAgentPath(_ label: String, home: String = NSHomeDirectory()) -> String {
        "\(home)/Library/LaunchAgents/\(label).plist"
    }

    /// 지금 쓰는 LaunchAgent 라벨. 새 라벨 등록 파일이 없고 옛 라벨 파일만 있으면 옛 라벨이다.
    static func activeLaunchAgentLabel(home: String = NSHomeDirectory()) -> String {
        let fm = FileManager.default
        if !fm.fileExists(atPath: launchAgentPath(launchAgentLabel, home: home)),
           fm.fileExists(atPath: launchAgentPath(legacyBundleId, home: home)) {
            return legacyBundleId
        }
        return launchAgentLabel
    }

    /// 이 프로세스를 뺀, 실행 중인 SessionPet. 옛 번들 ID(2.4.x) 앱도 센다.
    static func otherRunningInstances() -> [NSRunningApplication] {
        knownBundleIds.sorted()
            .flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .filter { $0 != NSRunningApplication.current }
    }
}
