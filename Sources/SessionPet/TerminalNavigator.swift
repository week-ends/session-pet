import AppKit
import Foundation

/// 터미널 이동 결과.
enum NavigationResult: Sendable {
    case focused(method: String)
    case copied(command: String, reason: CopyReason)
    case permissionDenied
}

/// 명령을 클립보드로 대신한 이유. 로그와 안내 문구를 가른다.
enum CopyReason: String, Sendable {
    case background
    case noMatch
    case ghosttyNotRunning
    case focusFailed
    case scriptError
}

/// AppleScript 실행 실패.
struct OSAFailure: Error {
    var number: Int
    var message: String
    var isDenied: Bool { number == -1743 || number == -1744 }
}

/// Ghostty의 AppleScript 사전(terminal, focus)으로 세션의 터미널을 앞으로 가져온다.
/// AppleScript는 앱 프로세스 안에서 NSAppleScript로 직접 실행해 Apple Events 권한(TCC)의 주체가 SessionPet이 되게 한다.
///
/// 1. 터미널 제목(앞의 상태 글리프를 뗀 값)이 세션 제목과 한 곳만 일치하면 그 터미널에 `focus`.
/// 2. 제목이 겹치거나 못 찾으면 세션 자신의 프로세스 tty에 임시 제목(OSC 2)을 써서 어느 터미널인지 확인하고, 원래 제목으로 되돌린 뒤 `focus`.
/// 3. Ghostty가 없거나 못 찾으면 iTerm2, Terminal.app에서 세션 프로세스의 tty로 탭을 찾는다.
/// 4. 그래도 못 찾으면 `claude -r <sessionId>`를 클립보드에 복사한다.
enum TerminalNavigator {
    struct Terminal {
        var id: String
        var name: String
        var cwd: String
    }

    static let ghosttyBundleId = "com.mitchellh.ghostty"
    private static let osaLock = NSLock()

    static func go(to session: SessionInfo, completion: @escaping @MainActor (NavigationResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = navigate(session)
            DispatchQueue.main.async {
                switch result {
                case .copied(let cmd, _):
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(cmd, forType: .string)
                    if ghosttyRunning() { activateGhostty() }
                case .focused(let method) where method.hasPrefix("app-"):
                    activate(bundleId: String(method.dropFirst(4)))
                case .focused(let method):
                    if !method.hasPrefix("iterm2") && !method.hasPrefix("terminal") { activateGhostty() }
                case .permissionDenied:
                    break
                }
                MainActor.assumeIsolated { completion(result) }
            }
        }
    }

    /// Ghostty가 실행 중이면 Ghostty에서 찾고, 아니면 iTerm2와 Terminal.app을 tty로 찾는다.
    /// 앱 번들이 있는 다른 도구(Cursor) 행은 그 앱이 실행 중이면 앱을 앞으로 가져온다. 그 밖의 행은 터미널에서 찾는다.
    static func navigate(_ session: SessionInfo) -> NavigationResult {
        if let b = session.agent.bundleId, isRunning(b) { return .focused(method: "app-\(b)") }
        if ghosttyRunning() { return navigateGhostty(session) }
        let cmd = session.resumeCommand
        if let other = navigateByTTY(session) { return other }
        petLog("터미널 이동 실패 원인=no-terminal-app sid=\(session.id)")
        return .copied(command: cmd, reason: .ghosttyNotRunning)
    }

    /// 실행 중인 iTerm2, Terminal.app에서 세션 프로세스의 tty와 같은 탭을 찾아 앞으로 가져온다.
    /// 둘 다 없거나 못 찾으면 nil. 권한이 거부되면 `.permissionDenied`.
    static func navigateByTTY(_ session: SessionInfo) -> NavigationResult? {
        let running = OtherTerminal.allCases.filter { isRunning($0.bundleId) }
        guard !running.isEmpty else { return nil }
        let ttys = ([session.pid] + session.relatedPids).compactMap { tty(of: $0) }
        guard !ttys.isEmpty else { return nil }
        var denied = false
        for app in running {
            let status = automationStatus(bundleId: app.bundleId, prompt: true)
            if status == -1743 || status == -1744 {
                petLog("터미널 이동 실패 원인=automation-denied app=\(app.rawValue) status=\(status) sid=\(session.id)")
                denied = true
                continue
            }
            for t in ttys {
                switch runOSA(app.focusScript(tty: t)) {
                case .success(let out) where out == "ok":
                    return .focused(method: "\(app.rawValue)-tty")
                case .success:
                    continue
                case .failure(let e):
                    if e.isDenied { denied = true }
                    petLog("\(app.rawValue) 탭 찾기 실패(\(e.number)) sid=\(session.id): \(e.message)")
                }
            }
        }
        return denied ? .permissionDenied : nil
    }

    /// Ghostty 외에 tty로 탭을 찾을 수 있는 터미널 앱.
    enum OtherTerminal: String, CaseIterable {
        case iterm2
        case terminal

        var bundleId: String {
            switch self {
            case .iterm2: return "com.googlecode.iterm2"
            case .terminal: return "com.apple.Terminal"
            }
        }

        func focusScript(tty: String) -> String {
            let safe = tty.filter { $0.isLetter || $0.isNumber || $0 == "/" }
            switch self {
            case .iterm2:
                return """
                tell application id "com.googlecode.iterm2"
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                if tty of s is "\(safe)" then
                                    select w
                                    tell t to select
                                    tell s to select
                                    activate
                                    return "ok"
                                end if
                            end repeat
                        end repeat
                    end repeat
                    return ""
                end tell
                """
            case .terminal:
                return """
                tell application id "com.apple.Terminal"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if tty of t is "\(safe)" then
                                set selected of t to true
                                set index of w to 1
                                activate
                                return "ok"
                            end if
                        end repeat
                    end repeat
                    return ""
                end tell
                """
            }
        }
    }

    static func isRunning(_ bundleId: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).isEmpty
    }

    private static func navigateGhostty(_ session: SessionInfo) -> NavigationResult {
        let cmd = session.resumeCommand
        let access = TerminalAccess.shared
        let status = access.state == .allowed ? 0 : automationStatus(prompt: true)
        access.note(status: status)
        if status == -1743 || status == -1744 {
            petLog("터미널 이동 실패 원인=automation-denied status=\(status) sid=\(session.id)")
            return .permissionDenied
        }

        let terminals: [Terminal]
        switch listTerminals() {
        case .success(let t): terminals = t
        case .failure(let e):
            if e.isDenied {
                petLog("터미널 이동 실패 원인=automation-denied(\(e.number)) sid=\(session.id): \(e.message)")
                return .permissionDenied
            }
            petLog("터미널 이동 실패 원인=script-error(\(e.number)) sid=\(session.id): \(e.message)")
            return .copied(command: cmd, reason: .scriptError)
        }

        var focusError: OSAFailure?
        func tryFocus(_ id: String) -> Bool {
            switch focus(id) {
            case .success: return true
            case .failure(let e):
                focusError = e
                petLog("focus 실패(\(e.number)) sid=\(session.id): \(e.message)")
                return false
            }
        }

        let wanted = Set(session.titleCandidates.map(normalize))
        let exact = terminals.filter { wanted.contains(normalize(terminalTitle($0.name))) }
        if exact.count == 1, tryFocus(exact[0].id) {
            return .focused(method: "title")
        }

        let ttys = [session.pid].compactMap { tty(of: $0) }
        for t in ttys {
            if let found = probe(tty: t, among: terminals), tryFocus(found.id) {
                return .focused(method: "tty-probe")
            }
        }

        if exact.isEmpty {
            let prefixed = terminals.filter { term in
                let tt = normalize(terminalTitle(term.name))
                return tt.count >= 8 && wanted.contains { $0.hasPrefix(tt) || tt.hasPrefix($0) && $0.count >= 8 }
            }
            if prefixed.count == 1, tryFocus(prefixed[0].id) {
                return .focused(method: "title-prefix")
            }
        }

        if let e = focusError {
            if e.isDenied { return .permissionDenied }
            return .copied(command: cmd, reason: .focusFailed)
        }
        let reason: CopyReason = session.isBackground ? .background : .noMatch
        petLog("터미널 이동 실패 원인=no-match(\(reason.rawValue)) sid=\(session.id) terminals=\(terminals.count) exact=\(exact.count) ttys=\(ttys)")
        return .copied(command: cmd, reason: reason)
    }

    static func normalize(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// 터미널 제목 앞의 상태 글리프(✳, ◐ 등)와 공백을 뗀다.
    static func terminalTitle(_ s: String) -> String {
        let chars = Array(s)
        if chars.count > 2, let f = chars.first?.unicodeScalars.first,
           !CharacterSet.alphanumerics.contains(f), !"[(<".unicodeScalars.contains(f), chars[1] == " " {
            return String(chars.dropFirst(2))
        }
        return s
    }

    /// Ghostty 실행 여부. 시험 모드에서 `SESSIONPET_TEST_GHOSTTY_RUNNING`이 있으면 1일 때만 실행 중으로 본다.
    static func ghosttyRunning() -> Bool {
        if let fake = TestHooks.int("SESSIONPET_TEST_GHOSTTY_RUNNING") { return fake == 1 }
        return isRunning(ghosttyBundleId)
    }

    static func activate(bundleId: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    static func activateGhostty() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ghosttyBundleId) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    /// Ghostty 제어 권한 상태. 0이면 허용, -1743이면 거부, -1744면 아직 묻지 않음, -600이면 Ghostty 미실행.
    /// `prompt`가 true면 아직 묻지 않은 경우 권한 요청 창을 띄우고 답이 날 때까지 기다린다.
    static func automationStatus(prompt: Bool) -> Int {
        automationStatus(bundleId: ghosttyBundleId, prompt: prompt)
    }

    /// 지정한 앱의 제어 권한 상태. 값의 뜻은 `automationStatus(prompt:)`와 같다.
    /// 시험 모드에서는 `SESSIONPET_TEST_AE_DELAY`(초)만큼 늦추고, `SESSIONPET_TEST_AE_STATUS`가 있으면 실제 확인 없이 그 값을 돌려준다.
    static func automationStatus(bundleId: String, prompt: Bool) -> Int {
        TestHooks.pause("SESSIONPET_TEST_AE_DELAY")
        if let fake = TestHooks.int("SESSIONPET_TEST_AE_STATUS") { return fake }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleId)
        guard let desc = target.aeDesc else { return -1 }
        return Int(AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, prompt))
    }

    /// Ghostty 터미널 목록. `eventTimeout`이 있으면 Apple Event 하나를 그 초만큼만 기다리고 -1712로 끝낸다. 없으면 AppleScript 기본값(2분)이다.
    /// 시험 모드에서는 `SESSIONPET_TEST_LIST_DELAY`(초)만큼 늦추고, `SESSIONPET_TEST_TERMINALS`가 있으면 Ghostty에 묻지 않고 `|`로 나눈 제목을 돌려준다.
    static func listTerminals(eventTimeout: Int? = nil) -> Result<[Terminal], OSAFailure> {
        TestHooks.pause("SESSIONPET_TEST_LIST_DELAY")
        if let fake = TestHooks.string("SESSIONPET_TEST_TERMINALS") {
            let names = fake.split(separator: "|").map(String.init)
            return .success(names.enumerated().map { Terminal(id: "test-\($0.offset)", name: $0.element, cwd: "/tmp") })
        }
        let body = """
        tell application "Ghostty"
            set out to ""
            repeat with t in terminals
                set out to out & (id of t) & sep & (name of t) & sep & (working directory of t) & nl
            end repeat
            return out
        end tell
        """
        let wrapped = eventTimeout.map { "with timeout of \($0) seconds\n\(body)\nend timeout" } ?? body
        let script = "set sep to character id 31\nset nl to character id 10\n\(wrapped)"
        return runOSA(script).map { out in
            out.split(separator: "\n").compactMap { line in
                let p = line.components(separatedBy: "\u{1F}")
                guard p.count >= 3 else { return nil }
                return Terminal(id: p[0], name: p[1], cwd: p[2])
            }
        }
    }

    static func focus(_ id: String) -> Result<String, OSAFailure> {
        let escaped = id.replacingOccurrences(of: "\"", with: "")
        let script = """
        tell application "Ghostty"
            focus terminal id "\(escaped)"
            activate
        end tell
        """
        return runOSA(script)
    }

    static func tty(of pid: Int32) -> String? {
        guard let out = runProcess("/bin/ps", ["-o", "tty=", "-p", "\(pid)"])?
            .trimmingCharacters(in: .whitespacesAndNewlines), !out.isEmpty, out != "??" else { return nil }
        return out.hasPrefix("/dev/") ? out : "/dev/\(out)"
    }

    static func writeOSCTitle(_ title: String, to tty: String) -> Bool {
        let fd = open(tty, O_WRONLY | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let bytes = Array("\u{1B}]2;\(title)\u{07}".utf8)
        return write(fd, bytes, bytes.count) == bytes.count
    }

    static func probe(tty: String, among before: [Terminal]) -> Terminal? {
        let token = "SPET-\(UUID().uuidString.prefix(8))"
        guard writeOSCTitle(token, to: tty) else { return nil }
        var found: Terminal?
        for _ in 0..<10 {
            usleep(80_000)
            if case .success(let now) = listTerminals(), let hit = now.first(where: { $0.name == token }) {
                found = hit
                break
            }
        }
        if let f = found, let original = before.first(where: { $0.id == f.id })?.name {
            _ = writeOSCTitle(original, to: tty)
        }
        return found
    }

    static func runOSA(_ source: String) -> Result<String, OSAFailure> {
        osaLock.lock()
        defer { osaLock.unlock() }
        guard let script = NSAppleScript(source: source) else {
            return .failure(OSAFailure(number: -2, message: "스크립트 생성 실패"))
        }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let n = (error[NSAppleScript.errorNumber] as? Int) ?? -2
            let m = (error[NSAppleScript.errorMessage] as? String) ?? "알 수 없는 오류"
            return .failure(OSAFailure(number: n, message: m))
        }
        return .success(result.stringValue ?? "")
    }

    static func runProcess(_ path: String, _ args: [String], timeout: TimeInterval = 6) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        let err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do {
            try p.run()
        } catch {
            petLog("프로세스 실행 실패 \(path): \(error.localizedDescription)")
            return nil
        }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        guard p.terminationStatus == 0 else {
            petLog("프로세스 실패 \(path) status=\(p.terminationStatus) stderr=\(String(data: errData, encoding: .utf8) ?? "")")
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
