import AppKit
import Foundation

/// 터미널용 Claude Code 실행 파일을 찾는다.
///
/// 앱은 로그인 셸의 PATH를 쓰지 않으므로 알려진 설치 위치만 확인한다. 셸을 띄우지 않는다.
enum ClaudeCodeLocator {
    static func candidates(home: String) -> [String] {
        var list = [
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(home)/.npm-global/bin/claude",
            "\(home)/.volta/bin/claude",
            "\(home)/.bun/bin/claude",
            "\(home)/.local/share/mise/shims/claude",
            "\(home)/.asdf/shims/claude"
        ]
        let nvm = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
            list.append(contentsOf: versions.sorted(by: >).map { "\(nvm)/\($0)/bin/claude" })
        }
        return list
    }

    static func find(home: String = NSHomeDirectory()) -> String? {
        candidates(home: home).first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// 이 Mac에서 감지한 Claude 앱과 Claude Code 상태.
struct EnvironmentReport: Sendable, Equatable {
    var desktopInstalled: Bool
    var desktopVersion: String?
    var desktopRunning: Bool
    var claudeCodePath: String?
    /// 로그인 항목이 있는지. 사용량 표시가 꺼져 있어 키체인을 확인하지 않았으면 nil이다.
    var claudeCodeLogin: Bool?

    var claudeCodeInstalled: Bool { claudeCodePath != nil }
}

enum EnvironmentProbe {
    /// 설치 여부와 로그인 항목 유무를 확인한다. 키체인은 사용량 표시가 켜져 있을 때만 항목이 있는지 보고 비밀 값은 읽지 않는다.
    static func scan(home: String = NSHomeDirectory()) -> EnvironmentReport {
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: DesktopApp.bundleId).isEmpty
        return EnvironmentReport(
            desktopInstalled: DesktopApp.isInstalled, desktopVersion: DesktopApp.installedVersion, desktopRunning: running,
            claudeCodePath: ClaudeCodeLocator.find(home: home), claudeCodeLogin: UsageKeychain.exists())
    }
}
