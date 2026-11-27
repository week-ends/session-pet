import Foundation

/// 다른 도구의 훅 설정 파일 위치와 연결할 이벤트. 결정 이벤트(PreToolUse, BeforeTool, beforeShellExecution 등)에는 걸지 않는다.
enum AgentHookTargets {
    /// 도구가 훅을 읽는 사용자 설정 파일.
    static func defaultPath(_ agent: AgentKind, home: String = NSHomeDirectory()) -> String {
        switch agent {
        case .claude: return "\(home)/.claude/settings.json"
        case .codex: return "\(home)/.codex/hooks.json"
        case .gemini: return "\(home)/.gemini/settings.json"
        case .cursor: return "\(home)/.cursor/hooks.json"
        }
    }

    /// 도구 이벤트 이름과 SessionPet 내부 이벤트의 대응.
    /// Codex `SubagentStart`는 stdout 평문을 서브에이전트 문맥에 넣지만 SessionPet은 stdout에 쓰지 않는다.
    /// Cursor `subagentStart`는 권한 훅이라 빈 출력이 서브에이전트를 막을 수 있어 걸지 않는다.
    static func events(_ agent: AgentKind) -> [(name: String, ev: String)] {
        switch agent {
        case .claude:
            return HookInstaller.hookEvents
        case .codex:
            return [("SessionStart", "session_start"), ("UserPromptSubmit", "busy"), ("PostToolUse", "busy"),
                    ("PermissionRequest", "waiting"), ("SubagentStart", "subagent_invoke"), ("SubagentStop", "subagent_stop"),
                    ("Stop", "stop"), ("Interrupt", "stop"), ("SessionEnd", "session_end")]
        case .gemini:
            return [("SessionStart", "session_start"), ("BeforeAgent", "busy"), ("AfterTool", "busy"),
                    ("Notification", "waiting"), ("AfterAgent", "stop"), ("SessionEnd", "session_end")]
        case .cursor:
            return [("sessionStart", "session_start"), ("beforeSubmitPrompt", "busy"), ("postToolUse", "busy"),
                    ("stop", "stop"), ("sessionEnd", "session_end")]
        }
    }

    static func target(_ agent: AgentKind, path: String? = nil, home: String = NSHomeDirectory()) -> HookTarget {
        if agent == .claude { return .claude(path: path) }
        return HookTarget(path: path ?? defaultPath(agent, home: home),
                          format: agent == .cursor ? .cursor : .claudeLike,
                          events: events(agent), agent: agent,
                          keepEmptyHooks: agent != .gemini)
    }

    /// 도구가 이 Mac에 있는지. 실행하지 않고 설정 폴더, 앱 번들, 알려진 실행 파일 위치만 본다.
    static func isPresent(_ agent: AgentKind, home: String = NSHomeDirectory()) -> Bool {
        let fm = FileManager.default
        let bins = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin"]
        switch agent {
        case .claude:
            return true
        case .codex:
            return fm.fileExists(atPath: "\(home)/.codex") || bins.contains { fm.isExecutableFile(atPath: "\($0)/codex") }
                || fm.fileExists(atPath: "/Applications/Codex.app")
        case .gemini:
            return fm.fileExists(atPath: "\(home)/.gemini") || bins.contains { fm.isExecutableFile(atPath: "\($0)/gemini") }
        case .cursor:
            return fm.fileExists(atPath: "/Applications/Cursor.app") || fm.fileExists(atPath: "\(home)/Applications/Cursor.app")
                || fm.fileExists(atPath: "\(home)/.cursor")
        }
    }
}
