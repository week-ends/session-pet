import Foundation
import Darwin

/// 세션 프로세스를 띄운 쪽을 판정한 결과와 근거.
///
/// `reason`은 `entrypoint`, `ancestor`, 또는 조상에서 찾은 앱 이름(`ghostty`, `iterm2`, `terminal`, `none`)이다.
struct LaunchJudgment: Equatable, Sendable {
    var origin: SessionOrigin
    var reason: String

    /// `--dump` 출처 열에 쓰는 문구. 예: `desktop(entrypoint)`, `cli(ghostty)`.
    var label: String { "\(origin.rawValue)(\(reason))" }
}

/// 프로세스 조상에서 찾은 앱.
enum AncestorApp: String, Sendable {
    case claudeDesktop = "claude-desktop"
    case ghostty
    case iterm2
    case terminal
    case none

    /// 번들 ID로 앱을 고른다. 판정 대상이 아니면 nil.
    static func from(bundleId: String) -> AncestorApp? {
        switch bundleId {
        case DesktopApp.bundleId: return .claudeDesktop
        case TerminalNavigator.ghosttyBundleId: return .ghostty
        case TerminalNavigator.OtherTerminal.iterm2.bundleId: return .iterm2
        case TerminalNavigator.OtherTerminal.terminal.bundleId: return .terminal
        default: return nil
        }
    }
}

/// `~/.claude/sessions` 항목이 터미널에서 왔는지 Claude Desktop에서 왔는지 판정한다.
///
/// 1. `entrypoint`가 `claude-desktop`으로 시작하면 desktop, `local-agent`로 시작하면 cowork다.
/// 2. `entrypoint`가 `sdk-ts`이거나 비어 있으면 부모 프로세스를 최대 8단계 거슬러 올라간다. Claude Desktop(`com.anthropic.claudefordesktop`)이 있으면 desktop이다.
/// 3. 그 밖은 cli다. 조상에서 찾은 터미널 앱(Ghostty, iTerm2, Terminal)을 근거로 남긴다.
///
/// 결과는 pid와 세션 ID 쌍으로 캐시한다. 같은 pid라도 세션 ID가 바뀌면 다시 판정한다.
final class LaunchJudge: @unchecked Sendable {
    static let maxDepth = 8

    private let lock = NSLock()
    private var cache: [Int32: (sessionId: String, judgment: LaunchJudgment)] = [:]
    private var bundleIds: [String: String] = [:]

    /// 세션 한 건을 판정한다. 캐시에 있으면 그대로 돌려준다.
    func judge(pid: Int32, sessionId: String, entrypoint: String?) -> LaunchJudgment {
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[pid], hit.sessionId == sessionId { return hit.judgment }
        let result = Self.classify(entrypoint: entrypoint) { ancestorAppLocked(of: pid) }
        cache[pid] = (sessionId, result)
        return result
    }

    /// 살아 있는 pid만 캐시에 남긴다.
    func prune(keeping alive: Set<Int32>) {
        lock.lock()
        cache = cache.filter { alive.contains($0.key) }
        lock.unlock()
    }

    /// `entrypoint`와 조상 판정 함수로 출처를 정한다. 조상 판정은 필요할 때만 부른다.
    static func classify(entrypoint: String?, ancestor: () -> AncestorApp) -> LaunchJudgment {
        let ep = (entrypoint ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if ep.hasPrefix("claude-desktop") { return LaunchJudgment(origin: .desktop, reason: "entrypoint") }
        if ep.hasPrefix("local-agent") { return LaunchJudgment(origin: .cowork, reason: "entrypoint") }
        let app = ancestor()
        if (ep.isEmpty || ep == "sdk-ts") && app == .claudeDesktop {
            return LaunchJudgment(origin: .desktop, reason: "ancestor")
        }
        return LaunchJudgment(origin: .cli, reason: app.rawValue)
    }

    /// 부모 프로세스를 최대 8단계 올라가며 처음 만난 판정 대상 앱.
    func ancestorApp(of pid: Int32) -> AncestorApp {
        lock.lock()
        defer { lock.unlock() }
        return ancestorAppLocked(of: pid)
    }

    private func ancestorAppLocked(of pid: Int32) -> AncestorApp {
        for step in Self.ancestors(of: pid) {
            guard let app = Self.outerAppPath(step.path), let id = bundleIdLocked(app) else { continue }
            if let found = AncestorApp.from(bundleId: id) { return found }
        }
        return .none
    }

    private func bundleIdLocked(_ appPath: String) -> String? {
        if let hit = bundleIds[appPath] { return hit.isEmpty ? nil : hit }
        let id = Bundle(path: appPath)?.bundleIdentifier ?? ""
        bundleIds[appPath] = id
        return id.isEmpty ? nil : id
    }

    /// 부모 쪽으로 최대 8단계의 pid와 실행 파일 경로. launchd(1)에 닿으면 멈춘다.
    static func ancestors(of pid: Int32) -> [(pid: Int32, path: String)] {
        var out: [(Int32, String)] = []
        var current = pid
        for _ in 0..<maxDepth {
            let parent = parentPid(of: current)
            guard parent > 1, parent != current else { break }
            out.append((parent, executablePath(of: parent) ?? ""))
            current = parent
        }
        return out
    }

    /// sysctl `KERN_PROC_PID`로 읽은 부모 pid. 읽지 못하면 0.
    static func parentPid(of pid: Int32) -> Int32 {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }

    /// `proc_pidpath`로 읽은 실행 파일 경로.
    static func executablePath(of pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    /// 경로에서 가장 바깥 `.app` 번들 경로. 도우미 앱(`Claude Helper.app`) 안의 프로세스도 본 앱으로 묶는다.
    static func outerAppPath(_ path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }

    /// `--origin-of <pid>`: 세션 파일의 `entrypoint`와 조상 경로, 판정 결과를 출력한다.
    static func runCli(pid: Int32, sessionsDir: String) -> Int32 {
        guard pid > 0, kill(pid, 0) == 0 || errno == EPERM else {
            print("pid \(pid): 실행 중이 아닙니다")
            return 1
        }
        var entrypoint: String?
        let file = "\(sessionsDir)/\(pid).json"
        if let data = FileManager.default.contents(atPath: file),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            entrypoint = obj["entrypoint"] as? String
        }
        print("pid \(pid) entrypoint=\(entrypoint ?? "(없음)") 세션 파일=\(FileManager.default.fileExists(atPath: file) ? file : "(없음)")")
        let judge = LaunchJudge()
        for step in ancestors(of: pid) {
            let id = outerAppPath(step.path).flatMap { judge.bundleIdLocked($0) }
            print("  \(step.pid)\t\(step.path.isEmpty ? "(경로 없음)" : step.path)\(id.map { "\t[\($0)]" } ?? "")")
        }
        print("판정: \(judge.judge(pid: pid, sessionId: "", entrypoint: entrypoint).label)")
        return 0
    }
}
