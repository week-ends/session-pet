import AppKit
import ApplicationServices
import Foundation

/// 지원용 진단 정보. 메뉴의 "문제 신고…" 창과 `--diagnostics`가 같은 내용을 쓴다.
///
/// 세션 제목, 대화 내용, 토큰, 이메일은 넣지 않는다. 경로의 사용자 이름은 `~`로 바꾼다.
/// 문제 신고는 보내기 직전에 `ProblemReport.scrub`으로 한 번 더 가린다.
enum Diagnostics {
    static let domain = AppIdentity.defaultsDomain
    static let logLines = 20

    static func report(home: String = NSHomeDirectory(), now: Date = Date()) -> String {
        let env = EnvironmentProbe.scan(home: home)
        var out: [String] = []
        out.append("SessionPet 진단 정보 (\(stamp(now)))")
        out.append("")
        out.append("앱 버전: \(UpdateKit.runningVersion) (실행 중), 설치된 앱 \(UpdateKit.plistValue(UpdateKit.installedApp, "CFBundleShortVersionString") ?? "없음")")
        out.append("macOS: \(osVersion())")
        out.append("CPU: \(cpuLine())")
        out.append("설치 위치: \(installLine(home: home))")
        out.append("LaunchAgent: \(launchAgentLine(home: home))")
        out.append("마지막 업데이트 확인: \(lastUpdateCheck(home: home))")
        out.append("")
        out.append("Claude 앱: \(desktopLine(env))")
        out.append("Claude Code: \(env.claudeCodePath.map { "설치됨 (\(sanitize($0, home: home)))" } ?? "설치 안 됨")")
        out.append("Claude Code 로그인 항목: \(env.claudeCodeLogin.map { $0 ? "있음" : "없음" } ?? "확인 안 함(사용량 표시 꺼짐)")")
        out.append("Claude Code 계정: \(ClaudeAccount.diagnosticsLine(ClaudeAccountCache(path: home + "/.claude.json").load()))")
        out.append("Claude 앱 세션: \(desktopSessionLine(home: home, now: now))")
        out.append("Claude 앱 Chat·Cowork 상태: \(claudeAppLine())")
        if ClaudeAppAccess.enabledSetting() && !AXIsProcessTrusted() {
            out.append("  \(ClaudeAppAccess.settingsHint)")
        }
        out.append("터미널 제어 권한(Ghostty): \(TerminalAccess.label(TerminalAccess.shared.settledState(waitUpTo: 4)))")
        if TerminalAccess.shared.needsUserAction {
            out.append("  \(TerminalAccess.settingsHint)")
        }
        out.append("")
        out.append("설정: \(settingsLine(home: home))")
        out.append("")
        out.append("최근 로그 \(logLines)줄:")
        out.append(contentsOf: recentLog(home: home))
        return out.joined(separator: "\n")
    }

    private static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    static func osVersion() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }

    /// 하드웨어 아키텍처. Rosetta로 돌아도 이 Mac의 CPU 기준이다.
    static func hardwareArch() -> String {
        sysctlInt("hw.optional.arm64") == 1 ? "arm64" : "x86_64"
    }

    /// 하드웨어 종류와 지금 실행 중인 형식. Rosetta로 돌면 따로 적는다.
    static func cpuLine() -> String {
        let hardware = sysctlInt("hw.optional.arm64") == 1 ? "Apple Silicon" : "Intel"
        #if arch(arm64)
        let slice = "arm64"
        #elseif arch(x86_64)
        let slice = "x86_64"
        #else
        let slice = "알 수 없음"
        #endif
        let translated = sysctlInt("sysctl.proc_translated") == 1 ? ", Rosetta로 실행 중" : ""
        return "\(hardware), 실행 형식 \(slice)\(translated)"
    }

    private static func installLine(home: String) -> String {
        let path = Bundle.main.bundlePath
        let standard = "\(home)/Applications/SessionPet.app"
        let shown = sanitize(path, home: home)
        if path == standard { return "\(shown) (표준 위치)" }
        return path.hasSuffix(".app") ? "\(shown) (표준 위치가 아님)" : "\(shown) (앱 묶음 밖에서 실행)"
    }

    private static func launchAgentLine(home: String) -> String {
        let label = AppIdentity.activeLaunchAgentLabel(home: home)
        let plist = "\(home)/Library/LaunchAgents/\(label).plist"
        let file = FileManager.default.fileExists(atPath: plist) ? "등록 파일 있음" : "등록 파일 없음"
        let out = run("/bin/launchctl", ["print", "gui/\(getuid())/\(label)"], timeout: 3)
        guard let text = out else { return "\(file), 상태 확인 실패" }
        guard text.status == 0 else { return "\(file), 로드되지 않음" }
        func value(_ key: String) -> String? {
            text.output.split(separator: "\n").lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { $0.hasPrefix("\(key) = ") }
                .map { String($0.dropFirst(key.count + 3)) }
        }
        let state = value("state") ?? "알 수 없음"
        let pid = value("pid").map { ", pid \($0)" } ?? ""
        let exit = value("last exit code").map { ", 마지막 종료 코드 \($0)" } ?? ""
        return "\(file), 상태 \(state)\(pid)\(exit)"
    }

    private static func lastUpdateCheck(home: String) -> String {
        let path = "\(home)/Library/Logs/SessionPet-update.log"
        guard let tail = readTail(path, bytes: 256 * 1024) else { return "기록 없음" }
        let line = tail.split(separator: "\n").last { $0.contains("온라인 확인") }
        return line.map { sanitize(String($0), home: home) } ?? "기록 없음"
    }

    private static func desktopLine(_ env: EnvironmentReport) -> String {
        guard env.desktopInstalled else { return "설치되어 있지 않음" }
        let version = env.desktopVersion.map { "버전 \($0)" } ?? "버전 확인 못 함"
        return "설치됨 (\(version)), \(env.desktopRunning ? "실행 중" : "꺼져 있음")"
    }

    /// 켜기 설정, 이 프로세스의 손쉬운 사용 권한, 마지막 읽기 결과의 개수. 제목과 주소는 넣지 않는다.
    private static func claudeAppLine() -> String {
        guard ClaudeAppAccess.enabledSetting() else { return "꺼짐" }
        let access = ClaudeAppAccess.shared
        let trusted = AXIsProcessTrusted() ? "허용됨" : "허용 안 됨"
        var line = "켬, 손쉬운 사용 \(trusted), 읽기 \(ClaudeAppAccess.label(access.state))"
        let s = access.stats
        if s.nodes > 0 {
            line += ", 마지막 읽기 대화 \(s.rows)개(Chat 링크 \(s.chatLinks), Cowork 링크 \(s.coworkLinks), 열린 대화 \(s.openPages)), 노드 \(s.nodes), \(s.durationMs)ms"
            if s.truncated { line += ", 상한에서 멈춤" }
        }
        return line
    }

    private static func desktopSessionLine(home: String, now: Date) -> String {
        let scanner = DesktopSessionScanner(home: home)
        let metas = scanner.scan(now: now)
        if metas.isEmpty { return "24시간 이내 세션 없음" }
        let code = metas.filter { $0.origin == .desktop }.count
        let cowork = metas.filter { $0.origin == .cowork }.count
        let waiting = metas.filter { $0.live == .waitingPermission }.count
        let working = metas.filter { $0.live == .working }.count
        return "24시간 이내 Code 탭 \(code)개, Cowork \(cowork)개 (Cowork 확인 필요 \(waiting), 작업 중 \(working))"
    }

    private static func pref(_ key: String) -> Any? {
        CFPreferencesCopyAppValue(key as CFString, domain as CFString)
    }

    private static func flag(_ key: String, default value: Bool) -> String {
        let on = (pref(key) as? Bool) ?? value
        return on ? "켬" : "끔"
    }

    private static func settingsLine(home: String) -> String {
        let size = (pref(PetSize.defaultsKey) as? NSNumber)?.intValue.description ?? "기본"
        let skin = (pref("skin") as? String).flatMap { $0.isEmpty ? nil : $0 } == nil ? "기본 캐릭터" : "사용자 지정 스킨"
        let hooks = HookInstaller.isInstalled() ? "연결됨" : "연결 안 됨"
        let agents = AgentKind.others.map { a in
            "\(a.displayName) \(flag(a.enabledKey, default: false))(\(HookInstaller.isInstalled(target: AgentHookTargets.target(a, home: home)) ? "연결됨" : "연결 안 됨"))"
        }.joined(separator: ", ")
        let motion = MotionPreference.diagnosticsLine(stored: pref(MotionPreference.defaultsKey) as? String, system: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        return "Claude 앱 대화 보기 \(flag(DesktopSessionScanner.defaultsKey, default: true)), 사용량 표시 \(flag(UsageMonitor.enabledKey, default: false)), 알림 \(flag(SessionNotifier.defaultsKey, default: false)), 알림 썸네일 \(flag(SessionNotifier.thumbnailKey, default: false)), 펫 크기 \(size), 캐릭터 \(skin), \(motion), \(PetName.diagnosticsLine(stored: pref(PetName.defaultsKey) as? String)), \(BubbleStyle.diagnosticsLine(stored: pref(BubbleStyle.defaultsKey) as? String)), Claude Code 알림 연결 \(hooks), 다른 에이전트 \(agents)"
    }

    private static func recentLog(home: String) -> [String] {
        let path = "\(home)/Library/Logs/SessionPet.log"
        guard let tail = readTail(path, bytes: 64 * 1024) else { return ["  (로그 파일 없음)"] }
        let lines = tail.split(separator: "\n").suffix(logLines)
        if lines.isEmpty { return ["  (로그가 비어 있음)"] }
        return lines.map { "  " + sanitize(String($0), home: home) }
    }

    private static func readTail(_ path: String, bytes: UInt64) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > bytes ? size - bytes : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private struct RunResult {
        let status: Int32
        let output: String
    }

    private static func run(_ path: String, _ args: [String], timeout: TimeInterval) -> RunResult? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return nil }
        var data = Data()
        let reader = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            reader.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            _ = reader.wait(timeout: .now() + 1)
            return nil
        }
        _ = reader.wait(timeout: .now() + 1)
        return RunResult(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    private static let rules: [(NSRegularExpression, String)] = {
        let patterns: [(String, String)] = [
            ("/Users/[^/\\s\"']+", "~"),
            ("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", "<이메일>"),
            ("sk-[A-Za-z0-9_\\-]{16,}", "<가림>"),
            ("(?i)bearer\\s+[A-Za-z0-9._\\-]+", "<가림>"),
            ("eyJ[A-Za-z0-9_\\-.]{20,}", "<가림>"),
            ("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}", "<ID>"),
            ("[A-Za-z0-9_\\-]{40,}", "<가림>")
        ]
        return patterns.compactMap { p in (try? NSRegularExpression(pattern: p.0)).map { ($0, p.1) } }
    }()

    /// 홈 경로를 `~`로 바꾸고 이메일, 토큰처럼 보이는 문자열, 세션 ID를 가린다.
    static func sanitize(_ text: String, home: String = NSHomeDirectory()) -> String {
        var out = text.replacingOccurrences(of: home, with: "~")
        for (regex, template) in rules {
            let range = NSRange(out.startIndex..., in: out)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: NSRegularExpression.escapedTemplate(for: template))
        }
        return out
    }
}
