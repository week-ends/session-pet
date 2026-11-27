import Foundation

/// 훅을 넣을 설정 파일 하나와 그 형식.
struct HookTarget {
    /// `claudeLike`는 `hooks.<Event>[] = {matcher?, hooks:[{type, command}]}`(Claude Code, Codex, Gemini CLI),
    /// `cursor`는 `{"version": 1, "hooks": {"<event>": [{command}]}}`다.
    enum Format {
        case claudeLike
        case cursor
    }

    var path: String
    var format: Format
    var events: [(name: String, ev: String)]
    /// nil이면 Claude Code 훅 명령을 쓴다.
    var agent: AgentKind?
    /// 우리 항목을 빼서 `hooks`가 비었을 때 빈 객체로 남길지. 훅 전용 파일은 남기고, 다른 설정이 섞인 파일은 키를 지운다.
    var keepEmptyHooks: Bool

    /// Claude Code settings.json.
    static func claude(path: String? = nil) -> HookTarget {
        HookTarget(path: path ?? HookInstaller.defaultSettingsPath(), format: .claudeLike,
                   events: HookInstaller.hookEvents, agent: nil, keepEmptyHooks: false)
    }

    func command(for ev: String) -> String {
        HookInstaller.command(for: ev, agent: agent)
    }
}

/// `--install-hooks`, `--uninstall-hooks` 모드와 설정 화면 토글. 설정 파일의 hooks에 SessionPet 항목을 넣고 뺀다.
/// 파일은 바꾸기 전에 같은 권한으로 백업하고, JSON이 깨져 있으면 손대지 않는다. 다른 키와 다른 훅은 그대로 둔다.
enum HookInstaller {
    static let hookEvents: [(name: String, ev: String)] = [
        ("Notification", "waiting"), ("Stop", "stop"), ("SessionStart", "session_start"), ("SessionEnd", "session_end")
    ]

    static func defaultSettingsPath() -> String {
        "\(NSHomeDirectory())/.claude/settings.json"
    }

    /// 앱이 지워진 뒤에도 훅이 실패하지 않도록 실행 파일이 있을 때만 호출한다.
    static func command(for ev: String, agent: AgentKind? = nil) -> String {
        let suffix = agent.map { $0 == .claude ? "" : " --agent \($0.rawValue)" } ?? ""
        return "X=\"$HOME/Applications/SessionPet.app/Contents/MacOS/SessionPet\"; [ -x \"$X\" ] && \"$X\" --hook-event \(ev)\(suffix); true"
    }

    static func isOurs(_ command: String) -> Bool {
        command.contains("SessionPet.app") && command.contains("--hook-event")
    }

    private static func itemIsOurs(_ item: Any) -> Bool {
        (item as? [String: Any])?["command"].flatMap { $0 as? String }.map(isOurs) ?? false
    }

    private static func entryHasOurs(_ entry: Any, format: HookTarget.Format) -> Bool {
        switch format {
        case .cursor:
            return itemIsOurs(entry)
        case .claudeLike:
            guard let e = entry as? [String: Any], let hs = e["hooks"] as? [Any] else { return false }
            return hs.contains(where: itemIsOurs)
        }
    }

    private enum Loaded {
        case missing
        case ok([String: Any])
        case broken(String)
    }

    private static func load(_ path: String) -> Loaded {
        guard FileManager.default.fileExists(atPath: path) else { return .missing }
        guard let data = FileManager.default.contents(atPath: path) else { return .broken("읽을 수 없습니다") }
        if data.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) { return .ok([:]) }
        do {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .broken("최상위 값이 JSON 객체가 아닙니다")
            }
            return .ok(obj)
        } catch {
            return .broken("JSON 해석 실패: \(error.localizedDescription)")
        }
    }

    private static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    private static func permissions(of path: String) -> mode_t? {
        var st = stat()
        return stat(path, &st) == 0 ? st.st_mode & 0o7777 : nil
    }

    /// 원본 권한을 그대로 가진 백업을 만든다. 쓰기 전에 권한을 맞춰 잠시라도 더 열린 사본이 생기지 않게 한다.
    private static func backup(_ path: String) -> String? {
        guard FileManager.default.fileExists(atPath: path), let data = FileManager.default.contents(atPath: path) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMddHHmmss"
        let base = "\(path).bak-sessionpet-\(f.string(from: Date()))"
        var dest = base
        var n = 1
        while FileManager.default.fileExists(atPath: dest) { n += 1; dest = "\(base)-\(n)" }
        return writeFile(data, to: dest, mode: permissions(of: path) ?? 0o600, exclusive: true) ? dest : nil
    }

    private static func writeFile(_ data: Data, to path: String, mode: mode_t, exclusive: Bool) -> Bool {
        let fd = open(path, O_WRONLY | O_CREAT | (exclusive ? O_EXCL : O_TRUNC), mode)
        guard fd >= 0 else { return false }
        var ok = fchmod(fd, mode) == 0
        data.withUnsafeBytes { raw in
            var off = 0
            while ok, off < raw.count {
                let w = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                if w <= 0 { ok = false } else { off += w }
            }
        }
        if ok { ok = fsync(fd) == 0 }
        close(fd)
        return ok
    }

    /// 새 파일 권한. 기존 동작과 같게 umask를 따른다.
    private static func defaultMode() -> mode_t {
        let m = umask(0)
        umask(m)
        return 0o666 & ~m
    }

    /// 같은 폴더의 임시 파일에 원본 권한으로 쓴 뒤 이름을 바꾼다. 새 파일은 umask를 따른다.
    private static func write(_ root: [String: Any], to path: String) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return false }
        var out = data
        out.append(0x0A)
        let mode = permissions(of: path) ?? defaultMode()
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let tmp = "\(dir)/.\((path as NSString).lastPathComponent).sessionpet-\(getpid())-\(UInt32.random(in: 0...UInt32.max))"
        guard writeFile(out, to: tmp, mode: mode, exclusive: true) else {
            unlink(tmp)
            return false
        }
        guard rename(tmp, path) == 0 else {
            unlink(tmp)
            return false
        }
        return true
    }

    private static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        return 1
    }

    /// 설정 파일에 SessionPet 항목 네 개가 모두 들어 있는지. 파일을 읽기만 한다.
    static func isInstalled(path given: String? = nil) -> Bool {
        isInstalled(target: .claude(path: given))
    }

    /// 대상 파일에 그 도구의 SessionPet 항목이 모두 들어 있는지. 파일을 읽기만 한다.
    static func isInstalled(target: HookTarget) -> Bool {
        guard case .ok(let root) = load(resolved(target.path)),
              let hooks = root["hooks"] as? [String: Any] else { return false }
        return target.events.allSatisfy { e in
            (hooks[e.name] as? [Any])?.contains { entryHasOurs($0, format: target.format) } ?? false
        }
    }

    static func install(path given: String?) -> Int32 {
        install(target: .claude(path: given))
    }

    static func uninstall(path given: String?) -> Int32 {
        uninstall(target: .claude(path: given))
    }

    static func install(target: HookTarget) -> Int32 {
        let path = resolved(target.path)
        var root: [String: Any]
        switch load(path) {
        case .missing: root = [:]
        case .ok(let r): root = r
        case .broken(let why): return fail("\(path): \(why). 파일을 바꾸지 않았습니다.")
        }
        var hooks: [String: Any] = [:]
        if let h = root["hooks"] {
            guard let d = h as? [String: Any] else { return fail("\(path): hooks 가 객체가 아닙니다. 파일을 바꾸지 않았습니다.") }
            hooks = d
        }
        var added: [String] = []
        for (name, ev) in target.events {
            var arr: [Any] = []
            if let v = hooks[name] {
                guard let a = v as? [Any] else { return fail("\(path): hooks.\(name) 가 배열이 아닙니다. 파일을 바꾸지 않았습니다.") }
                arr = a
            }
            if arr.contains(where: { entryHasOurs($0, format: target.format) }) { continue }
            switch target.format {
            case .claudeLike: arr.append(["hooks": [["type": "command", "command": target.command(for: ev)]]])
            case .cursor: arr.append(["command": target.command(for: ev)])
            }
            hooks[name] = arr
            added.append(name)
        }
        if added.isEmpty {
            print("이미 설치돼 있습니다: \(path)")
            return 0
        }
        root["hooks"] = hooks
        if target.format == .cursor, root["version"] == nil { root["version"] = 1 }
        let bak = backup(path)
        if FileManager.default.fileExists(atPath: path), bak == nil { return fail("백업에 실패해 파일을 바꾸지 않았습니다: \(path)") }
        guard write(root, to: path) else { return fail("쓰기에 실패했습니다: \(path)") }
        print("훅 \(added.count)개를 추가했습니다(\(added.joined(separator: ", "))): \(path)")
        if let bak { print("백업: \(bak)") }
        return 0
    }

    static func uninstall(target: HookTarget) -> Int32 {
        let path = resolved(target.path)
        var root: [String: Any]
        switch load(path) {
        case .missing:
            print("설정 파일이 없어 제거할 훅이 없습니다: \(path)")
            return 0
        case .ok(let r): root = r
        case .broken(let why): return fail("\(path): \(why). 파일을 바꾸지 않았습니다.")
        }
        guard var hooks = root["hooks"] as? [String: Any] else {
            print("제거할 SessionPet 훅이 없습니다: \(path)")
            return 0
        }
        var removed = 0
        for (name, value) in hooks {
            guard let arr = value as? [Any] else { continue }
            var kept: [Any] = []
            var changed = false
            for entry in arr {
                if target.format == .cursor {
                    if itemIsOurs(entry) { removed += 1; changed = true } else { kept.append(entry) }
                    continue
                }
                guard var e = entry as? [String: Any], let hs = e["hooks"] as? [Any] else { kept.append(entry); continue }
                let rest = hs.filter { !itemIsOurs($0) }
                if rest.count == hs.count { kept.append(entry); continue }
                removed += hs.count - rest.count
                changed = true
                if rest.isEmpty { continue }
                e["hooks"] = rest
                kept.append(e)
            }
            if changed { hooks[name] = kept.isEmpty ? nil : kept }
        }
        if removed == 0 {
            print("제거할 SessionPet 훅이 없습니다: \(path)")
            return 0
        }
        root["hooks"] = hooks.isEmpty && !target.keepEmptyHooks ? nil : hooks
        let bak = backup(path)
        if bak == nil { return fail("백업에 실패해 파일을 바꾸지 않았습니다: \(path)") }
        guard write(root, to: path) else { return fail("쓰기에 실패했습니다: \(path)") }
        print("훅 \(removed)개를 제거했습니다: \(path)")
        if let bak { print("백업: \(bak)") }
        return 0
    }
}
