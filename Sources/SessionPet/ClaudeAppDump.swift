import AppKit
import ApplicationServices
import Foundation

/// Claude 앱 화면의 AX 트리 모양을 파일로 남기는 시험 도구다.
///
/// 노드마다 역할, class, DOM id, 가린 주소, 이름 글자 수, 진행·선택·초점 값을 깊이 우선으로 쓴다.
/// 제목·설명·값·도움말은 글자 수만 쓴다. 버튼·아이콘·제목 요소의 이름은 30자 이하이면서 화면 문구 낱말로만 이뤄졌거나
/// 화면 어디에도 글자로 보이지 않는 이름일 때만 원문으로 쓴다. 대화 제목과 본문이 섞이지 않게 하려는 것이다.
enum ClaudeAppDump {
    static let maxNodes = 5000
    static let maxDepth = 60
    static let buttonLabelLimit = 30
    static let budget: TimeInterval = 30
    static let attributes = ["AXRole", "AXSubrole", "AXRoleDescription", "AXDOMClassList", "AXDOMIdentifier", "AXURL",
                             "AXTitle", "AXDescription", "AXValue", "AXHelp", "AXElementBusy", "AXSelected", "AXFocused",
                             "AXARIACurrent", "AXChildren"]
    static let textNames = ["title", "desc", "value", "help"]
    /// 화면에 글자로 보이지 않는 이름도 원문으로 쓰는 조작 요소 역할. 나머지 역할은 화면 문구 낱말로만 된 이름만 쓴다.
    static let controlRoles: Set<String> = ["AXButton", "AXPopUpButton", "AXMenuButton", "AXCheckBox", "AXRadioButton"]
    /// 이름을 원문으로 쓸 수 있는 역할. 버튼 계열, 아이콘, 진행 표시, 제목 요소다. 같은 거르기 규칙을 거친다.
    static let labelRoles: Set<String> = ["AXButton", "AXPopUpButton", "AXMenuButton", "AXCheckBox", "AXRadioButton", "AXImage",
                                          "AXProgressIndicator", "AXBusyIndicator", "AXHeading"]

    /// 화면 문구로 보는 낱말. 버튼 이름의 모든 낱말이 여기 있으면 원문으로 쓴다.
    static let vocabulary: Set<String> = [
        "stop", "response", "responding", "generating", "cancel", "allow", "always", "once", "deny", "reject", "decline",
        "approve", "dont", "don't", "do", "not", "for", "this", "the", "a", "an", "to", "of", "in", "on", "all", "and", "or",
        "chat", "chats", "conversation", "conversations", "session", "sessions", "task", "tasks", "new", "more", "options",
        "option", "menu", "open", "close", "toggle", "sidebar", "search", "settings", "send", "message", "copy", "retry",
        "edit", "share", "star", "starred", "rename", "delete", "archive", "expand", "collapse", "show", "hide", "model",
        "attach", "upload", "file", "files", "voice", "back", "forward", "home", "recents", "recent", "projects", "project",
        "artifacts", "artifact", "cowork", "code", "help", "account", "profile", "view", "sources", "tools", "tool", "tab",
        "tabs", "scroll", "bottom", "top", "previous", "next", "skip", "done", "continue", "accept", "keep", "undo", "redo",
        "pause", "resume", "run", "running", "permission", "permissions", "approval", "start", "use", "enable", "disable",
        "user", "claude", "mode", "plan", "add", "remove", "select", "dismiss", "got", "it", "ok", "yes", "no", "learn",
        "feedback", "good", "bad", "thumbs", "up", "down", "pin", "unpin", "minimize", "maximize", "zoom", "full", "screen",
        "window", "notifications", "notification", "connect", "connectors", "extensions", "customize", "research",
        "extended", "thinking", "web", "style", "styles", "incognito", "private", "temporary", "actions", "action",
        "interrupt", "queue", "queued", "steer", "dispatch", "agent", "agents", "local", "remote", "cloud", "environment",
        "branch", "diff", "review", "terminal", "preview", "details", "logs", "output", "input", "reply", "answer",
        "submit", "confirm", "here", "now", "later", "today", "yesterday", "earlier", "older",
        "중지", "정지", "멈추기", "멈춤", "중단", "응답", "생성", "취소", "허용", "항상", "이번", "거부", "거절", "허용하지",
        "않음", "않기", "승인", "대화", "채팅", "새로운", "보기", "옵션", "메뉴", "열기", "닫기", "사이드바", "검색", "설정",
        "보내기", "전송", "메시지", "복사", "다시", "시도", "편집", "수정", "공유", "즐겨찾기", "이름", "바꾸기", "변경",
        "삭제", "보관", "펼치기", "접기", "표시", "숨기기", "모델", "첨부", "파일", "업로드", "음성", "뒤로", "앞으로", "최근",
        "항목", "프로젝트", "아티팩트", "코드", "도움말", "계정", "프로필", "도구", "아래로", "위로", "스크롤", "이전", "다음",
        "건너뛰기", "완료", "계속", "수락", "유지", "실행", "권한", "시작", "사용", "켜기", "끄기", "모드", "계획", "추가",
        "제거", "선택", "확인", "아니요", "작업", "세션", "진행", "일시", "재개", "대기", "연결", "커넥터", "확장", "사용자",
        "맞춤", "좋아요", "싫어요", "피드백", "알림", "최소화", "전체", "화면", "확대", "리서치", "생각", "스타일", "비공개",
        "임시", "에이전트", "로컬", "원격", "클라우드", "환경", "브랜치", "검토", "터미널", "미리보기", "상세", "로그", "답변",
        "입력", "제출", "오늘", "어제", "지금", "나중에", "더보기", "고정", "예약", "실패", "오류", "읽지", "않은", "만들기", "모두",
        "지정", "코워크", "일정", "요청", "필요", "질문", "pinned", "scheduled", "failed", "error", "unread", "completed",
        "complete", "needs", "waiting", "working", "idle", "progress", "새", "한", "번", "중", "더", "홈", "탭", "창", "예", "만",
    ]

    private struct Entry {
        var depth = 0
        var role = ""
        var subrole = ""
        var roleDescription = ""
        var classes: [String] = []
        var domId: String?
        var url: String?
        var texts: [String?] = [nil, nil, nil, nil]
        var numbers: [String?] = [nil, nil, nil, nil]
        var busy: Bool?
        var selected: Bool?
        var focused: Bool?
        var current: String?
        var attributeNames: [String]?
        var buttonIndex: Int?
    }

    /// 덤프를 `path`에 쓴다. 성공하면 0이다.
    static func run(path: String) -> Int32 {
        let started = Date()
        var header: [String] = []
        let trusted = AXIsProcessTrusted()
        header.append("권한 \(trusted)")
        guard trusted else { return write(header + ["손쉬운 사용 허용 안 됨"], to: path) ? 1 : 2 }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: DesktopApp.bundleId).first(where: { !$0.isTerminated }) else {
            return write(header + ["Claude 앱이 실행 중이 아님"], to: path) ? 1 : 2
        }
        let pid = app.processIdentifier
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 2)
        let appElement = AXUIElementCreateApplication(pid)
        let manual = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        header.append("AXManualAccessibility \(manual.rawValue)")
        let windows = windowsOf(appElement)
        header.append("창 \(windows.count)")
        var entries: [Entry] = []
        var buttons: [(label: [String?], ownTexts: Set<String>)] = []
        var sensitive = Set<String>()
        var truncated = false
        let deadline = started.addingTimeInterval(budget)

        func visit(_ el: AXUIElement, depth: Int) -> [String] {
            if entries.count >= maxNodes || Date() > deadline {
                truncated = true
                return []
            }
            guard depth <= maxDepth else {
                truncated = true
                return []
            }
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
                  let values = raw as? [AnyObject] else { return [] }
            func value(_ i: Int) -> AnyObject? {
                guard i < values.count else { return nil }
                let v = values[i]
                if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(unsafeBitCast(v, to: AXValue.self)) == .axError { return nil }
                return v
            }
            var e = Entry()
            e.depth = depth
            e.role = value(0) as? String ?? ""
            e.subrole = value(1) as? String ?? ""
            e.roleDescription = value(2) as? String ?? ""
            e.classes = (value(3) as? [String]) ?? []
            e.domId = (value(4) as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let url = value(5) as? URL {
                e.url = maskURL(url)
            } else if let text = value(5) as? String, let url = URL(string: text) {
                e.url = maskURL(url)
            }
            for k in 0..<4 {
                let v = value(6 + k)
                if let s = v as? String {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    e.texts[k] = t.isEmpty ? nil : t
                } else if let n = v as? NSNumber {
                    e.numbers[k] = n.stringValue
                }
            }
            e.busy = value(10) as? Bool
            e.selected = value(11) as? Bool
            e.focused = value(12) as? Bool
            if let cur = value(13) as? String, !cur.isEmpty { e.current = cur } else if let n = value(13) as? NSNumber { e.current = n.stringValue }
            if e.role == "AXLink" || e.role == "AXWebArea" || e.classes.contains("hit-row-main") {
                var names: CFArray?
                if AXUIElementCopyAttributeNames(el, &names) == .success, let list = names as? [String] {
                    e.attributeNames = list
                }
            }
            let index = entries.count
            if labelRoles.contains(e.role) {
                e.buttonIndex = buttons.count
                buttons.append((e.texts, []))
            }
            entries.append(e)
            var shown: [String] = []
            if e.role == "AXStaticText", let v = e.texts[2] { shown.append(normalize(v)) }
            if e.role == "AXLink" || e.role == "AXHeading" {
                shown += [e.texts[0], e.texts[1]].compactMap { $0.map(normalize) }
            }
            if e.role == "AXWebArea", let t = ClaudeAppReader.pageTitle(e.texts[0]) { shown.append(normalize(t)) }
            for s in shown where s.count >= 2 { sensitive.insert(s) }
            let children = (value(14) as? [AnyObject] ?? []).compactMap { object -> AXUIElement? in
                CFGetTypeID(object) == AXUIElementGetTypeID() ? unsafeBitCast(object, to: AXUIElement.self) : nil
            }
            var below: [String] = []
            for child in children {
                below += visit(child, depth: depth + 1)
            }
            if let b = entries[index].buttonIndex {
                buttons[b].ownTexts.formUnion(below)
            }
            return shown + below
        }

        for window in windows {
            _ = visit(window, depth: 0)
        }

        var lines = header
        lines.append("노드 \(entries.count) 잘림 \(truncated ? 1 : 0) \(Int(Date().timeIntervalSince(started) * 1000))ms")
        lines.append("형식: 깊이 역할 [보조역할] [역할설명] [class=] [id=] [url=] [title= desc= value= help=(글자 수, 버튼은 원문 가능)] [busy sel foc cur] [attrs=]")
        for e in entries {
            var parts: [String] = [String(repeating: " ", count: min(e.depth, 40)) + "\(e.depth)", e.role]
            if !e.subrole.isEmpty { parts.append(e.subrole) }
            if !e.roleDescription.isEmpty { parts.append("「\(maskToken(e.roleDescription))」") }
            if !e.classes.isEmpty { parts.append("class=" + e.classes.map(maskToken).joined(separator: " ")) }
            if let id = e.domId { parts.append("id=" + maskToken(id)) }
            if let url = e.url { parts.append("url=" + url) }
            for k in 0..<4 {
                if let t = e.texts[k] {
                    if let b = e.buttonIndex, k != 2,
                       let label = buttonLabel(t, ownTexts: buttons[b].ownTexts, sensitive: sensitive, vocabularyOnly: !controlRoles.contains(e.role)) {
                        parts.append("\(textNames[k])=\"\(label)\"")
                    } else if e.buttonIndex != nil, k != 2 {
                        parts.append("\(textNames[k])=\(t.count)자(\(shape(t)))")
                    } else {
                        parts.append("\(textNames[k])=\(t.count)자")
                    }
                } else if let n = e.numbers[k] {
                    parts.append("\(textNames[k])#\(n)")
                }
            }
            if e.busy == true { parts.append("busy") }
            if e.selected == true { parts.append("sel") }
            if e.focused == true { parts.append("foc") }
            if let cur = e.current, cur != "false", cur != "0" { parts.append("cur=\(maskToken(cur))") }
            if let names = e.attributeNames { parts.append("attrs=" + names.joined(separator: ",")) }
            lines.append(parts.joined(separator: "\t"))
        }
        if !ClaudeAppAccess.enabledSetting() {
            _ = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanFalse)
        }
        return write(lines, to: path) ? 0 : 2
    }

    /// 이름을 원문으로 쓸 수 있으면 돌려준다. 30자를 넘으면 nil이다. 화면 문구 낱말 밖의 말이 있으면
    /// `vocabularyOnly`이거나 화면 글자와 겹칠 때 nil이다.
    static func buttonLabel(_ label: String, ownTexts: Set<String>, sensitive: Set<String>, vocabularyOnly: Bool) -> String? {
        guard label.count <= buttonLabelLimit else { return nil }
        let l = normalize(label)
        if isVocabulary(l) { return label }
        if vocabularyOnly { return nil }
        let shown = sensitive.union(ownTexts)
        if shown.contains(where: { l == $0 || ($0.count >= 3 && l.contains($0)) }) { return nil }
        return label
    }

    static func isVocabulary(_ label: String) -> Bool {
        let tokens = label.split { !($0.isLetter || $0.isNumber || $0 == "'") }.map(String.init)
        guard !tokens.isEmpty else { return false }
        return tokens.allSatisfy { token in
            if token.allSatisfy(\.isNumber) { return true }
            if vocabulary.contains(token) { return true }
            return vocabulary.contains { $0.count >= 2 && !$0.first!.isASCII && token.hasPrefix($0) && token.count - $0.count <= 2 }
        }
    }

    /// 글자 종류별 개수. 한글, 영문, 숫자, 공백, 그 밖의 글자 순이다. 원문 대신 이름 모양만 보려는 것이다.
    static func shape(_ s: String) -> String {
        var counts = [0, 0, 0, 0, 0]
        for ch in s {
            if ch.unicodeScalars.contains(where: { (0xAC00...0xD7A3).contains($0.value) || (0x3131...0x318E).contains($0.value) }) {
                counts[0] += 1
            } else if ch.isASCII && ch.isLetter {
                counts[1] += 1
            } else if ch.isNumber {
                counts[2] += 1
            } else if ch.isWhitespace {
                counts[3] += 1
            } else {
                counts[4] += 1
            }
        }
        return zip(["한", "영", "숫", "공", "기"], counts).filter { $0.1 > 0 }.map { "\($0.0)\($0.1)" }.joined(separator: " ")
    }

    static func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 주소에서 쿼리와 조각을 버리고, 경로 조각 중 UUID·긴 영숫자 ID는 `<id>`, 영숫자 밖 글자가 든 조각은 `<x>`로 바꾼다.
    static func maskURL(_ url: URL) -> String {
        let scheme = url.scheme ?? ""
        let host = url.host ?? ""
        let segments = url.path.split(separator: "/", omittingEmptySubsequences: true).map { maskSegment(String($0)) }
        return "\(scheme)://\(host)/" + segments.joined(separator: "/")
    }

    static func maskSegment(_ s: String) -> String {
        if UUID(uuidString: s) != nil { return "<id>" }
        let plain = s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
        guard plain else { return "<x>" }
        if s.count > 24 || (s.count >= 8 && s.contains { $0.isNumber }) { return "<id>" }
        return s
    }

    /// class·id 같은 낱말에서 UUID와 숫자가 든 긴 영숫자 조각을 `<id>`로 바꾸고, ASCII 밖 글자가 있으면 글자 수만 남긴다.
    static func maskToken(_ s: String) -> String {
        guard s.allSatisfy(\.isASCII) else { return "<\(s.count)자>" }
        var out = s
        if let re = try? NSRegularExpression(pattern: "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}") {
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "<id>")
        }
        if let re = try? NSRegularExpression(pattern: "[A-Za-z0-9_]{16,}") {
            let matches = re.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed()
            for m in matches {
                guard let r = Range(m.range, in: out), out[r].contains(where: \.isNumber) else { continue }
                out.replaceSubrange(r, with: "<id>")
            }
        }
        return out
    }

    private static func windowsOf(_ app: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        var windows: [AXUIElement] = []
        if AXUIElementCopyAttributeValue(app, "AXWindows" as CFString, &value) == .success, let list = value as? [AnyObject] {
            windows = list.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? unsafeBitCast($0, to: AXUIElement.self) : nil }
        }
        if windows.isEmpty {
            for name in ["AXFocusedWindow", "AXMainWindow"] {
                var one: CFTypeRef?
                guard AXUIElementCopyAttributeValue(app, name as CFString, &one) == .success, let object = one,
                      CFGetTypeID(object) == AXUIElementGetTypeID() else { continue }
                let window = unsafeBitCast(object, to: AXUIElement.self)
                if !windows.contains(where: { CFEqual($0, window) }) { windows.append(window) }
            }
        }
        return windows
    }

    private static func write(_ lines: [String], to path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)) != nil
    }
}
