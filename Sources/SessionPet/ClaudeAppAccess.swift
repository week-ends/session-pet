import AppKit
import ApplicationServices
import Foundation

/// Claude 앱 대화로 가는 링크. Chat은 `/chat/<uuid>`, Cowork는 `/cowork/<id>`다.
///
/// 사이드바 항목은 화면에 대화 ID가 없어 제목으로 만든 자리표시 ID(`row~<해시>`)를 쓴다. 자리표시 링크는 열 주소가 없다.
struct ClaudeAppLink: Sendable, Hashable {
    enum Kind: String, Sendable {
        case chat
        case cowork
    }

    let kind: Kind
    let id: String

    /// 웹 주소 경로에서 링크를 만든다. `/chat/<uuid>`와 `/cowork/<id>`만 받는다.
    static func parse(path: String) -> ClaudeAppLink? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }
        let id = String(parts[1])
        switch parts[0] {
        case "chat":
            return UUID(uuidString: id) != nil ? ClaudeAppLink(kind: .chat, id: id) : nil
        case "cowork":
            return isCoworkId(id) ? ClaudeAppLink(kind: .cowork, id: id) : nil
        default:
            return nil
        }
    }

    /// claude.ai 주소에서 링크를 만든다. 다른 호스트는 받지 않는다.
    static func parse(url: URL) -> ClaudeAppLink? {
        guard let host = url.host?.lowercased(), host == "claude.ai" || host.hasSuffix(".claude.ai") else { return nil }
        return parse(path: url.path)
    }

    /// Cowork 세션 ID 형식. 영문, 숫자, `_`, `-` 1~128자이고 숫자가 하나 이상 있어야 한다. `agent`, `new` 같은 화면 이름을 거른다.
    static func isCoworkId(_ id: String) -> Bool {
        (1...128).contains(id.count)
            && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
            && id.contains { $0.isNumber }
    }

    static let placeholderPrefix = "row~"

    /// 대화 ID를 모르는 사이드바 항목의 링크. 같은 제목이면 같은 ID다.
    static func placeholder(kind: Kind, title: String) -> ClaudeAppLink {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in title.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return ClaudeAppLink(kind: kind, id: placeholderPrefix + String(hash, radix: 16))
    }

    /// 제목으로 만든 자리표시 링크인지.
    var isPlaceholder: Bool { id.hasPrefix(Self.placeholderPrefix) }

    /// Claude 앱에서 이 대화를 여는 링크. 자리표시 링크는 nil이다.
    var url: URL? { isPlaceholder ? nil : URL(string: "claude://claude.ai/\(kind.rawValue)/\(id)") }
}

/// Claude 앱 화면에서 읽은 대화 한 건.
struct ClaudeAppItem: Sendable, Equatable {
    let link: ClaudeAppLink
    var title: String?
    var state: SessionState
    var waitingKind: WaitingKind?
    /// 읽지 않음 표시가 있었는지. 상태는 완료이고 둘째 줄 문구만 바뀐다.
    var unread: Bool
    /// 지금 열려 있는 대화인지.
    var isOpen: Bool
    /// 마지막으로 상태가 바뀐 것을 본 시각. 처음 본 행은 처음 본 시각이다.
    var since: Date
    /// 상태를 정한 근거. 시험 출력과 `--desktop-dump`에 쓴다.
    var evidence: String
}

/// 화면 요소 이름을 상태 문구와 맞춰 본다. 대소문자는 가리지 않는다.
enum ClaudeAppLabels {
    /// 판정에 쓰는 이름 길이 상한. 넘으면 대화 내용일 가능성이 커 쓰지 않는다.
    static let maxLength = 60

    enum Mark: Equatable {
        case busy
        case attention
        case permission
        case unread
    }

    static func normalize(_ label: String) -> String {
        label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
    }

    /// 응답·작업 중지 버튼 이름인지.
    static func isStop(_ label: String) -> Bool {
        let l = normalize(label)
        if l.hasPrefix("stop") { return l.count <= 40 }
        return l.count <= 20 && (l.contains("중지") || l == "정지" || l == "멈추기")
    }

    /// 권한 요청의 거부 버튼 이름인지.
    static func isDeny(_ label: String) -> Bool {
        let l = normalize(label)
        if ["deny", "decline", "reject", "don't allow", "dont allow", "do not allow"].contains(where: { l.hasPrefix($0) }) { return l.count <= 40 }
        return l.count <= 20 && ["거부", "거절", "허용 안", "허용하지"].contains(where: { l.contains($0) })
    }

    /// 권한 요청의 허용 버튼 이름인지. 거부 이름은 먼저 거른다.
    static func isAllow(_ label: String) -> Bool {
        guard !isDeny(label) else { return false }
        let l = normalize(label)
        if ["allow", "always allow", "approve"].contains(where: { l.hasPrefix($0) }) { return l.count <= 40 }
        return l.count <= 20 && (l.contains("허용") || l == "승인")
    }

    /// 사이드바 항목 안 표시 요소 이름의 뜻. 맞는 것이 없으면 nil.
    static func itemMark(_ label: String) -> Mark? {
        let l = normalize(label)
        guard !l.isEmpty, l.count <= maxLength else { return nil }
        let attention = ["needs input", "needs your input", "needs attention", "needs approval", "needs permission", "awaiting",
                         "waiting for", "action required", "requires approval", "확인 필요", "입력 필요", "승인 필요", "답변 필요",
                         "권한 요청", "기다리는 중", "입력 대기", "답변 대기"]
        if attention.contains(where: { l.contains($0) }) {
            let permission = ["permission", "approval", "awaiting input", "권한", "승인", "입력 대기"]
            return permission.contains(where: { l.contains($0) }) ? .permission : .attention
        }
        if isStop(l) { return .busy }
        let busy = ["running", "in progress", "generating", "responding", "thinking", "using the browser", "실행 중", "진행 중", "작업 중",
                    "응답 중", "생성 중", "생각 중", "브라우저 사용"]
        if busy.contains(where: { l.contains($0) }) { return .busy }
        let unread = ["unread", "new message", "new response", "읽지 않음", "읽지 않은", "새 메시지", "새 응답"]
        if unread.contains(where: { l.contains($0) }) { return .unread }
        return nil
    }
}

/// 사이드바 항목과 열린 대화 화면에서 모은 표시로 상태를 정한다.
///
/// 순서는 아래와 같고, 앞에서 정해지면 뒤는 보지 않는다. 근거가 없으면 완료다.
/// 1. 열린 대화 화면(사이드바 밖)에 허용 계열 버튼과 거부 계열 버튼이 함께 있으면 확인 필요(권한 요청).
/// 2. 사이드바 항목 안 이름이 대기 문구와 맞으면 확인 필요.
/// 3. 열린 대화 화면에 중지 버튼이 있으면 작업 중.
/// 4. 사이드바 항목 안에 진행 표시(`AXElementBusy`, 진행 표시 역할, `animate-spin`)나 진행 문구가 있으면 작업 중.
/// 5. 열린 Cowork 대화이고 main.log에 최근 도구 실행 기록이 있으면 작업 중. 다른 근거를 보조하는 용도라 호출하는 쪽이 조건을 좁힌다.
/// 대화 제목과 같은 이름, 제목을 포함하는 이름은 문구 대조에서 뺀다.
enum ClaudeAppJudge {
    struct Page: Equatable, Sendable {
        var stop = false
        var allow = false
        var deny = false
    }

    struct Verdict: Equatable, Sendable {
        var state: SessionState
        var waitingKind: WaitingKind?
        var unread: Bool
        var evidence: String
    }

    static func verdict(labels: [String], busy: Bool, title: String?, page: Page?, logActive: Bool) -> Verdict {
        let t = title.map(ClaudeAppLabels.normalize) ?? ""
        let marks = labels.compactMap { label -> ClaudeAppLabels.Mark? in
            let l = ClaudeAppLabels.normalize(label)
            if !t.isEmpty && (l == t || (t.count >= 4 && l.contains(t))) { return nil }
            return ClaudeAppLabels.itemMark(l)
        }
        let unread = marks.contains(.unread)
        if let page, page.allow, page.deny {
            return Verdict(state: .waiting, waitingKind: .permission, unread: unread, evidence: "page:allow+deny")
        }
        if marks.contains(.permission) {
            return Verdict(state: .waiting, waitingKind: .permission, unread: unread, evidence: "item:permission")
        }
        if marks.contains(.attention) {
            return Verdict(state: .waiting, waitingKind: .input, unread: unread, evidence: "item:attention")
        }
        if page?.stop == true {
            return Verdict(state: .working, waitingKind: nil, unread: unread, evidence: "page:stop")
        }
        if busy {
            return Verdict(state: .working, waitingKind: nil, unread: unread, evidence: "item:busy")
        }
        if marks.contains(.busy) {
            return Verdict(state: .working, waitingKind: nil, unread: unread, evidence: "item:label")
        }
        if logActive {
            return Verdict(state: .working, waitingKind: nil, unread: unread, evidence: "log")
        }
        return Verdict(state: .idle, waitingKind: nil, unread: unread, evidence: unread ? "item:unread" : "none")
    }
}

/// 한 번 읽은 결과의 개수와 걸린 시간. 제목과 주소는 넣지 않는다.
struct ClaudeAppStats: Sendable, Equatable {
    var trusted = false
    var running = false
    var manualAccessibility: Int32?
    var windows = 0
    var webAreas = 0
    var nodes = 0
    var chatLinks = 0
    var coworkLinks = 0
    var openPages = 0
    var busyMarks = 0
    var stopButtons = 0
    var allowButtons = 0
    var denyButtons = 0
    var truncated = false
    var error: Int32?
    var durationMs = 0
    var logActive = false
    var rows = 0
    var sidebarRows = 0
}

/// Claude 앱 창의 AX 트리를 깊이·노드 수·시간 상한 안에서 한 번 읽는다. 읽을 때마다 새로 만든다.
///
/// 웹 영역 안 `AXLink`의 `AXURL`이 `/chat/<uuid>` 또는 `/cowork/<id>`면 대화 항목으로 모은다.
/// `nav` 영역과 `dframe-sidebar` class 영역을 사이드바로 본다.
/// 사이드바 안 `df-drag-shiftable` class 묶음은 링크가 없는 대화 항목이다. 제목, 상태 아이콘 이름, 열린 대화 표시(`AXARIACurrent` page)를 `rows`에 모은다.
/// 이 항목 안에서는 그림(`AXImage`), 진행 표시, 상태 묶음(`AXApplicationStatus`)의 이름만 표시 이름으로 모은다. 항목 버튼과 메뉴 버튼의 이름에는 제목이 들어 있다.
/// 항목 묶음 자신의 `AXElementBusy`는 끌어 옮기는 중이라는 뜻이라 진행 표시로 쓰지 않는다.
/// `nav` 영역 안에서 링크 하나만 담은 작은 묶음(노드 40개 이하)의 표시 요소는 그 항목의 표시로 본다.
/// `main` 영역은 다른 곳을 다 읽은 뒤 마지막 자식부터 읽는다. 입력창과 중지 버튼이 아래쪽에 있어 긴 대화에서도 상한 안에 닿게 하려는 것이다.
/// 글자 요소(`AXStaticText`)의 값은 제목이 없는 링크의 제목을 정할 때만 읽고, 판정 문구로 쓰지 않는다.
final class ClaudeAppReader {
    static let maxDepth = 40
    static let maxNodes = 3000
    /// 첫 차례(사이드바 포함)에 쓰는 노드 수 상한. 남은 수는 `main` 영역에 쓴다.
    static let firstPassNodes = 2200
    static let itemNodeLimit = 40
    static let maxWindows = 4
    static let attributes = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXHelp", "AXElementBusy", "AXDOMClassList", "AXChildren", "AXURL",
                             "AXARIACurrent"]
    static let progressRoles: Set<String> = ["AXProgressIndicator", "AXBusyIndicator"]
    static let rowLabelRoles: Set<String> = ["AXImage", "AXProgressIndicator", "AXBusyIndicator"]

    struct Sighting {
        let link: ClaudeAppLink
        var title: String?
        var inNav: Bool
        var busy = false
        var labels: [String] = []
        var page: Int?
    }

    struct Page {
        let link: ClaudeAppLink
        var title: String?
        var marks = ClaudeAppJudge.Page()
    }

    /// 링크 없는 사이드바 대화 항목. 대화 ID는 읽는 쪽이 정한다.
    struct Row {
        var title: String?
        var busy = false
        var labels: [String] = []
        var current = false
    }

    private struct Node {
        var role = ""
        var subrole = ""
        var labels: [String] = []
        var busy = false
        var classes: [String] = []
        var children: [AXUIElement] = []
        var url: URL?
        var current = false
    }

    private struct Sub {
        var links: [Int] = []
        var count = 0
        var busy = false
        var labels: [String] = []
        var firstText: AXUIElement?
        var current = false
    }

    private let deadline: Date
    private var limit = ClaudeAppReader.firstPassNodes
    private var aborted = false
    private var deferred: [(AXUIElement, Int, Int?)] = []
    private(set) var sightings: [Sighting] = []
    private(set) var pages: [Page] = []
    private(set) var rows: [Row] = []
    private(set) var stats = ClaudeAppStats()

    init(deadline: Date) {
        self.deadline = deadline
    }

    /// `pid` 앱의 창을 읽는다. 결과는 `sightings`, `pages`, `stats`에 남는다.
    func read(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(app, "AXWindows" as CFString, &value)
        var windows = Array(((err == .success ? value as? [AnyObject] : nil) ?? []).compactMap(Self.element).prefix(Self.maxWindows))
        if windows.isEmpty {
            for name in ["AXFocusedWindow", "AXMainWindow"] {
                var one: CFTypeRef?
                guard AXUIElementCopyAttributeValue(app, name as CFString, &one) == .success,
                      let object = one, let window = Self.element(object),
                      !windows.contains(where: { CFEqual($0, window) }) else { continue }
                windows.append(window)
            }
        }
        if windows.isEmpty {
            if err != .success && err != .noValue { stats.error = err.rawValue }
            return
        }
        stats.windows = windows.count
        for window in windows where !aborted {
            _ = visit(window, depth: 0, inNav: false, inRow: false, page: nil, reverse: false, deferMain: true)
        }
        limit = Self.maxNodes
        let later = deferred
        deferred = []
        for (el, depth, page) in later where !aborted {
            _ = visit(el, depth: depth, inNav: false, inRow: false, page: page, reverse: true, deferMain: false)
        }
        stats.chatLinks = sightings.filter { $0.link.kind == .chat }.count
        stats.coworkLinks = sightings.filter { $0.link.kind == .cowork }.count
        stats.openPages = pages.count
        stats.sidebarRows = rows.count
        stats.busyMarks = sightings.filter(\.busy).count + rows.filter(\.busy).count
        stats.stopButtons = pages.filter(\.marks.stop).count
        stats.allowButtons = pages.filter(\.marks.allow).count
        stats.denyButtons = pages.filter(\.marks.deny).count
    }

    private func visit(_ el: AXUIElement, depth: Int, inNav: Bool, inRow: Bool, page: Int?, reverse: Bool, deferMain: Bool) -> Sub {
        guard !aborted, depth <= Self.maxDepth else { return Sub() }
        if stats.nodes >= limit {
            stats.truncated = true
            return Sub()
        }
        guard let n = fetch(el) else { return Sub() }
        let nav = inNav || n.subrole == "AXLandmarkNavigation" || n.classes.contains("dframe-sidebar")
        let isRow = nav && !inRow && n.classes.contains("df-drag-shiftable")
        let row = inRow || isRow
        if deferMain && !nav && n.subrole == "AXLandmarkMain" {
            deferred.append((el, depth, page))
            return Sub()
        }
        var sub = Sub()
        sub.count = 1
        var pageIndex = page
        if n.role == "AXWebArea" {
            stats.webAreas += 1
            if let url = n.url, let link = ClaudeAppLink.parse(url: url) {
                pages.append(Page(link: link, title: Self.pageTitle(n.labels.first)))
                pageIndex = pages.count - 1
            }
        }
        if n.role == "AXStaticText" {
            sub.firstText = el
        } else {
            if !row || Self.rowLabelRoles.contains(n.role) || n.subrole == "AXApplicationStatus" { sub.labels = n.labels }
            if !isRow { sub.busy = n.busy }
        }
        sub.current = n.current
        if !nav, let p = pageIndex, n.role == "AXButton" {
            for label in n.labels {
                if ClaudeAppLabels.isStop(label) { pages[p].marks.stop = true }
                if ClaudeAppLabels.isDeny(label) { pages[p].marks.deny = true }
                if ClaudeAppLabels.isAllow(label) { pages[p].marks.allow = true }
            }
        }
        var linkIndex: Int?
        if n.role == "AXLink", let url = n.url, let link = ClaudeAppLink.parse(url: url) {
            sightings.append(Sighting(link: link, title: n.labels.first, inNav: nav, page: pageIndex))
            linkIndex = sightings.count - 1
        }
        for child in reverse ? n.children.reversed() : n.children {
            if aborted { break }
            let s = visit(child, depth: depth + 1, inNav: nav, inRow: row, page: pageIndex, reverse: reverse, deferMain: deferMain)
            sub.links += s.links
            sub.count += s.count
            sub.busy = sub.busy || s.busy
            sub.labels += s.labels
            if sub.firstText == nil { sub.firstText = s.firstText }
            sub.current = sub.current || s.current
        }
        if isRow, sub.links.isEmpty {
            rows.append(Row(title: sub.firstText.flatMap(stringValue), busy: sub.busy, labels: sub.labels, current: sub.current))
            return Sub(count: sub.count)
        }
        if let i = linkIndex {
            if sightings[i].title == nil, let text = sub.firstText { sightings[i].title = stringValue(text) }
            attribute(sub, to: i)
            sub.links.insert(i, at: 0)
        } else if nav, sub.links.count == 1, sub.count <= Self.itemNodeLimit {
            attribute(sub, to: sub.links[0])
        }
        if sub.count > Self.itemNodeLimit {
            sub.labels = []
            sub.busy = false
            sub.firstText = nil
        }
        return sub
    }

    private func attribute(_ sub: Sub, to index: Int) {
        sightings[index].busy = sightings[index].busy || sub.busy
        for label in sub.labels where !sightings[index].labels.contains(label) {
            sightings[index].labels.append(label)
        }
    }

    private func fetch(_ el: AXUIElement) -> Node? {
        if Date() > deadline {
            stats.truncated = true
            aborted = true
            return nil
        }
        stats.nodes += 1
        var raw: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(el, Self.attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw)
        switch err {
        case .success:
            break
        case .invalidUIElement, .noValue, .attributeUnsupported, .failure, .notImplemented:
            return nil
        default:
            stats.error = err.rawValue
            aborted = true
            return nil
        }
        guard let values = raw as? [AnyObject] else { return nil }
        func value(_ i: Int) -> AnyObject? {
            guard i < values.count else { return nil }
            let v = values[i]
            if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(unsafeBitCast(v, to: AXValue.self)) == .axError { return nil }
            return v
        }
        var n = Node()
        n.role = value(0) as? String ?? ""
        n.subrole = value(1) as? String ?? ""
        n.labels = [2, 3, 4].compactMap { value($0) as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.count <= ClaudeAppLabels.maxLength }
        n.classes = value(6) as? [String] ?? []
        n.busy = (value(5) as? Bool) == true || Self.progressRoles.contains(n.role) || n.classes.contains("animate-spin")
        n.children = (value(7) as? [AnyObject] ?? []).compactMap(Self.element)
        if let url = value(8) as? URL {
            n.url = url
        } else if let text = value(8) as? String {
            n.url = URL(string: text)
        }
        n.current = (value(9) as? String) == "page"
        return n
    }

    private func stringValue(_ el: AXUIElement) -> String? {
        guard !aborted, Date() <= deadline else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, "AXValue" as CFString, &value) == .success,
              let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return String(text.prefix(200))
    }

    /// 문서 제목에서 끝의 " - Claude"를 뗀다.
    static func pageTitle(_ raw: String?) -> String? {
        guard var t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        for suffix in [" - Claude", " | Claude", " – Claude"] where t.hasSuffix(suffix) {
            t = String(t.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        return t.isEmpty || t == "Claude" ? nil : t
    }

    private static func element(_ object: AnyObject) -> AXUIElement? {
        CFGetTypeID(object) == AXUIElementGetTypeID() ? unsafeBitCast(object, to: AXUIElement.self) : nil
    }
}

/// Claude 앱 로그(`~/Library/Logs/Claude/main.log`)에서 원격 도구 실행 시각만 읽는다.
///
/// `[remote-tools-device] served` 줄의 시각과 `[keep-awake] stopped … remote_tools released` 줄의 시각만 남긴다.
/// 도구 이름과 다른 줄은 값으로 남기지 않는다. 마지막으로 읽은 위치 뒤만 읽고, 파일이 바뀌거나 줄어들면 처음부터 읽는다.
final class ClaudeLogTail {
    static let firstReadBytes: UInt64 = 64 * 1024
    static let maxReadBytes: UInt64 = 1024 * 1024
    /// 최근 실행으로 보는 시간(초).
    static let activeWindow: TimeInterval = 20

    let path: String
    private var offset: UInt64 = 0
    private var inode: UInt64 = 0
    private(set) var lastServed: Date?
    private(set) var lastReleased: Date?
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    init(path: String = "\(NSHomeDirectory())/Library/Logs/Claude/main.log") {
        self.path = path
    }

    /// 마지막 실행 기록이 `activeWindow`초 안이고 그 뒤에 해제 기록이 없는지.
    func isActive(now: Date) -> Bool {
        guard let served = lastServed, now.timeIntervalSince(served) <= Self.activeWindow else { return false }
        if let released = lastReleased, released >= served { return false }
        return true
    }

    func poll() {
        var st = Darwin.stat()
        guard stat(path, &st) == 0 else { return }
        let size = UInt64(st.st_size)
        let ino = UInt64(st.st_ino)
        var dropPartial = false
        if inode == 0 {
            offset = size > Self.firstReadBytes ? size - Self.firstReadBytes : 0
            dropPartial = offset > 0
        } else if ino != inode || size < offset {
            offset = 0
        }
        inode = ino
        guard size > offset, let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        let count = min(size - offset, Self.maxReadBytes)
        guard (try? handle.seek(toOffset: offset)) != nil, let data = try? handle.read(upToCount: Int(count)), !data.isEmpty else { return }
        guard let lastNewline = data.lastIndex(of: 0x0A) else {
            if count == Self.maxReadBytes { offset += count }
            return
        }
        let complete = data[data.startIndex...lastNewline]
        offset += UInt64(complete.count)
        var lines = complete.split(separator: 0x0A, omittingEmptySubsequences: true)
        if dropPartial, !lines.isEmpty { lines.removeFirst() }
        for line in lines {
            guard line.count > 19, let text = String(data: Data(line), encoding: .utf8) else { continue }
            let served = text.contains("[remote-tools-device] served ")
            let released = text.contains("[keep-awake] stopped (") && text.contains("remote_tools released")
            guard served || released, let date = formatter.date(from: String(text.prefix(19))) else { continue }
            if served { lastServed = max(lastServed ?? date, date) } else { lastReleased = max(lastReleased ?? date, date) }
        }
    }
}

/// Claude 앱의 Chat·Cowork 대화 상태를 손쉬운 사용 API로 읽어 보관한다.
///
/// 읽기는 전용 큐에서 한 번에 한 건만 하고, 세션 스캔과 메인 스레드는 보관된 결과만 읽는다.
/// AX 메시지 하나는 2초, 한 번 읽기 전체는 2.5초를 넘기지 않는다. 다시 읽는 간격은 5초 이상이고, 읽기가 오래 걸리면 걸린 시간의 10배까지 늘린다.
/// 기능을 켠 사용자가 고른 경우에만 macOS 허락을 묻는다. 권한이 없거나 Claude 앱이 꺼져 있으면 행을 만들지 않는다.
/// 대화 제목은 화면 행에만 쓰고 로그에 남기지 않는다.
final class ClaudeAppAccess: @unchecked Sendable {
    enum State: Equatable, Sendable {
        case off
        case unchecked
        case notTrusted
        case notRunning
        case ready
        case failed(Int32)
    }

    static let shared = ClaudeAppAccess()
    static let defaultsKey = "showClaudeAppChats"
    static let domain = AppIdentity.defaultsDomain
    static let minInterval: TimeInterval = 5
    static let maxInterval: TimeInterval = 60
    /// 읽기 통계 줄을 남기는 최소 간격(초).
    static let statsLogInterval: TimeInterval = 30
    static let messagingTimeout: Float = 2
    static let readBudget: TimeInterval = 2.5
    /// 읽기가 실패했을 때 이전 결과를 보여 주는 시간(초).
    static let staleLimit: TimeInterval = 30
    /// 출처별 행 상한. 열린 대화는 상한과 상관없이 넣는다.
    static let maxRowsPerKind = 10
    static let settingsHint = "Chat·Cowork 상태를 보려면 손쉬운 사용에서 SessionPet 허용이 필요해요"
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "io.github.week-ends.sessionpet.claude-app-ax", qos: .utility)
    private var current: State = .unchecked
    private var cached: [ClaudeAppItem] = []
    private var cachedAt = Date.distantPast
    private var reading = false
    private var lastStart = Date.distantPast
    private var interval = ClaudeAppAccess.minInterval
    private var lastStats = ClaudeAppStats()
    private var history: [ClaudeAppLink: (state: SessionState, since: Date)] = [:]
    /// 열린 적 있는 사이드바 항목의 제목과 대화 링크. 메모리에만 두고 기록하지 않는다.
    private var knownRows: [String: ClaudeAppLink] = [:]
    static let maxKnownRows = 200
    private var manualPid: pid_t?
    private let logTail = ClaudeLogTail()
    private var lastStatsLine: String?
    private var lastStatsLogAt = Date.distantPast

    /// 저장된 켜기 설정. 값이 없으면 끔이다.
    static func enabledSetting() -> Bool {
        (CFPreferencesCopyAppValue(defaultsKey as CFString, domain as CFString) as? Bool) ?? false
    }

    var state: State {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    /// 마지막으로 읽은 결과의 개수와 걸린 시간.
    var stats: ClaudeAppStats {
        lock.lock()
        defer { lock.unlock() }
        return lastStats
    }

    /// 켜져 있는데 권한이 없어 메뉴와 진단에 설정 안내를 보일지.
    var needsUserAction: Bool { Self.enabledSetting() && state == .notTrusted }

    /// 보관된 대화 목록. 다시 읽을 때가 됐으면 백그라운드 읽기만 걸고 기다리지 않는다.
    func items(now: Date = Date()) -> [ClaudeAppItem] {
        let on = Self.enabledSetting()
        lock.lock()
        guard on else {
            let wasOn = current != .off
            current = .off
            cached = []
            history = [:]
            knownRows = [:]
            lock.unlock()
            if wasOn { queue.async { self.releaseManualAccessibility() } }
            return []
        }
        if current == .off { current = .unchecked }
        let due = !reading && now.timeIntervalSince(lastStart) >= interval
        if due {
            reading = true
            lastStart = now
        }
        var out = cached
        if case .failed = current, now.timeIntervalSince(cachedAt) > Self.staleLimit { out = [] }
        lock.unlock()
        if due { queue.async { self.refresh() } }
        return out
    }

    /// 지금 한 번 읽고 `seconds`초까지 기다린다. 명령줄 확인용이다. 메인 스레드에서 부르지 않는다.
    func readNow(waitUpTo seconds: TimeInterval) -> [ClaudeAppItem] {
        lock.lock()
        let busy = reading
        if !busy {
            reading = true
            lastStart = Date()
        }
        lock.unlock()
        let done = DispatchSemaphore(value: 0)
        queue.async {
            if !busy { self.refresh() }
            done.signal()
        }
        _ = done.wait(timeout: .now() + seconds)
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    /// 명령줄 확인이 끝났을 때 부른다. 기능이 꺼져 있으면 이번 확인에서 켠 `AXManualAccessibility`를 되돌린다.
    func endCliRead() {
        guard !Self.enabledSetting() else { return }
        queue.sync { releaseManualAccessibility() }
    }

    /// 기능을 켜거나 끈다. 켤 때 `prompt`가 true면 macOS 허락 창을 띄운다. `completion`은 메인 스레드에서 권한 여부를 받는다.
    func setEnabled(_ on: Bool, prompt: Bool, completion: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        CFPreferencesSetAppValue(Self.defaultsKey as CFString, on as CFBoolean, Self.domain as CFString)
        CFPreferencesAppSynchronize(Self.domain as CFString)
        petLog("Claude 앱 대화 상태 읽기 \(on ? "켬" : "끔")")
        queue.async {
            guard on else {
                self.releaseManualAccessibility()
                self.lock.lock()
                self.current = .off
                self.cached = []
                self.history = [:]
                self.knownRows = [:]
                self.lock.unlock()
                if let completion { DispatchQueue.main.async { completion(false) } }
                return
            }
            let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
            let trusted = AXIsProcessTrustedWithOptions(options)
            petLog("손쉬운 사용 권한 \(trusted ? "허용됨" : "허용 안 됨")\(prompt && !trusted ? ", macOS 허락 창 요청" : "")")
            self.lock.lock()
            self.current = trusted ? .unchecked : .notTrusted
            self.lastStart = .distantPast
            self.interval = Self.minInterval
            self.lock.unlock()
            if let completion { DispatchQueue.main.async { completion(trusted) } }
        }
    }

    /// 진단에 쓰는 상태 설명.
    static func label(_ state: State) -> String {
        switch state {
        case .off: return "꺼짐"
        case .unchecked: return "확인 전"
        case .notTrusted: return "손쉬운 사용 허용 안 됨"
        case .notRunning: return "Claude 앱 꺼짐"
        case .ready: return "읽는 중"
        case .failed(let code): return "읽기 실패(\(code))"
        }
    }

    private func refresh() {
        let started = Date()
        var stats = ClaudeAppStats()
        stats.trusted = AXIsProcessTrusted()
        guard stats.trusted else {
            finish(.notTrusted, items: [], stats: stats, started: started)
            return
        }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: DesktopApp.bundleId).first(where: { !$0.isTerminated }) else {
            finish(.notRunning, items: [], stats: stats, started: started)
            return
        }
        stats.running = true
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Self.messagingTimeout)
        stats.manualAccessibility = enableManualAccessibility(pid: app.processIdentifier)
        let reader = ClaudeAppReader(deadline: started.addingTimeInterval(Self.readBudget))
        reader.read(pid: app.processIdentifier)
        logTail.poll()
        let now = Date()
        stats.logActive = logTail.isActive(now: now)
        let r = reader.stats
        stats.windows = r.windows
        stats.webAreas = r.webAreas
        stats.nodes = r.nodes
        let sightings = reader.sightings + rowSightings(reader)
        let known = Set(sightings.map(\.link).filter { !$0.isPlaceholder })
        stats.chatLinks = known.filter { $0.kind == .chat }.count
        stats.coworkLinks = known.filter { $0.kind == .cowork }.count
        stats.sidebarRows = r.sidebarRows
        stats.openPages = r.openPages
        stats.busyMarks = r.busyMarks
        stats.stopButtons = r.stopButtons
        stats.allowButtons = r.allowButtons
        stats.denyButtons = r.denyButtons
        stats.truncated = r.truncated
        stats.error = r.error
        if let code = r.error, sightings.isEmpty && reader.pages.isEmpty {
            finish(.failed(code), items: nil, stats: stats, started: started)
            return
        }
        let items = compose(sightings: sightings, pages: reader.pages, logActive: stats.logActive, now: now)
        stats.rows = items.count
        finish(.ready, items: items, stats: stats, started: started)
    }

    /// 사이드바 항목에 대화 링크를 붙인다.
    ///
    /// 열린 대화 항목은 열린 화면 주소의 링크를 쓰고 제목과 함께 기억한다. 열린 화면이 둘 이상이면 어느 쪽인지 몰라 쓰지 않는다.
    /// 기억에 없는 항목은 제목으로 만든 자리표시 링크다. 이 화면에서는 Chat 대화도 `/cowork/<id>` 주소라 종류는 Cowork로 둔다.
    private func rowSightings(_ reader: ClaudeAppReader) -> [ClaudeAppReader.Sighting] {
        let openLinks = Set(reader.pages.map(\.link))
        let open = openLinks.count == 1 ? openLinks.first : nil
        lock.lock()
        defer { lock.unlock() }
        var out: [ClaudeAppReader.Sighting] = []
        for row in reader.rows {
            let link: ClaudeAppLink
            if row.current, let open {
                link = open
                if let title = row.title, knownRows[title] != open {
                    if knownRows.count >= Self.maxKnownRows { knownRows = [:] }
                    knownRows[title] = open
                }
            } else if let title = row.title {
                link = knownRows[title] ?? .placeholder(kind: .cowork, title: title)
            } else {
                continue
            }
            out.append(ClaudeAppReader.Sighting(link: link, title: row.title, inNav: true, busy: row.busy, labels: row.labels))
        }
        return out
    }

    /// 읽은 항목에 판정 규칙을 적용하고 출처별 상한을 지킨다. 같은 대화는 처음 본 항목만 쓴다.
    private func compose(sightings: [ClaudeAppReader.Sighting], pages list: [ClaudeAppReader.Page], logActive: Bool, now: Date) -> [ClaudeAppItem] {
        var pages: [ClaudeAppLink: ClaudeAppReader.Page] = [:]
        for p in list where pages[p.link] == nil { pages[p.link] = p }
        var seen = Set<ClaudeAppLink>()
        var entries: [(link: ClaudeAppLink, title: String?, verdict: ClaudeAppJudge.Verdict, isOpen: Bool)] = []
        for s in sightings where seen.insert(s.link).inserted {
            let page = pages[s.link]
            let v = ClaudeAppJudge.verdict(labels: s.labels, busy: s.busy, title: s.title, page: page?.marks, logActive: false)
            entries.append((s.link, s.title ?? page?.title, v, page != nil))
        }
        for p in pages.values where seen.insert(p.link).inserted {
            let v = ClaudeAppJudge.verdict(labels: [], busy: false, title: p.title, page: p.marks, logActive: false)
            entries.append((p.link, p.title, v, true))
        }
        let coworkBusy = entries.contains { $0.link.kind == .cowork && $0.verdict.state != .idle }
        if logActive && !coworkBusy, let i = entries.firstIndex(where: { $0.link.kind == .cowork && $0.isOpen }) {
            let e = entries[i]
            entries[i].verdict = ClaudeAppJudge.verdict(labels: [], busy: false, title: e.title, page: pages[e.link]?.marks, logActive: true)
        }
        var perKind: [ClaudeAppLink.Kind: Int] = [:]
        var items: [ClaudeAppItem] = []
        lock.lock()
        defer { lock.unlock() }
        var nextHistory: [ClaudeAppLink: (state: SessionState, since: Date)] = [:]
        for e in entries {
            let n = perKind[e.link.kind, default: 0]
            guard e.isOpen || n < Self.maxRowsPerKind else { continue }
            perKind[e.link.kind] = n + 1
            let previous = history[e.link]
            let since = previous.map { $0.state == e.verdict.state ? $0.since : now } ?? now
            nextHistory[e.link] = (e.verdict.state, since)
            items.append(ClaudeAppItem(link: e.link, title: e.title, state: e.verdict.state, waitingKind: e.verdict.waitingKind,
                                       unread: e.verdict.unread, isOpen: e.isOpen, since: since, evidence: e.verdict.evidence))
        }
        history = nextHistory
        return items
    }

    /// `items`가 nil이면 이전 결과를 그대로 둔다.
    private func finish(_ next: State, items: [ClaudeAppItem]?, stats: ClaudeAppStats, started: Date) {
        var stats = stats
        let duration = Date().timeIntervalSince(started)
        stats.durationMs = Int(duration * 1000)
        lock.lock()
        let previous = current
        reading = false
        if current != .off { current = next }
        if let items {
            cached = items
            cachedAt = Date()
            if next != .ready { history = [:] }
        }
        let emptyTree = stats.running && stats.nodes == 0
        interval = emptyTree ? Self.minInterval : min(Self.maxInterval, max(Self.minInterval, duration * 10))
        lastStats = stats
        var statsLine: String?
        if stats.running {
            let line = Self.statsLine(stats)
            let finishedAt = Date()
            if line != lastStatsLine && finishedAt.timeIntervalSince(lastStatsLogAt) >= Self.statsLogInterval {
                lastStatsLine = line
                lastStatsLogAt = finishedAt
                statsLine = "\(line) \(stats.durationMs)ms"
            }
        }
        lock.unlock()
        if previous != next && previous != .off {
            petLog("Claude 앱 대화 읽기 상태: \(Self.label(next)) (노드 \(stats.nodes), \(stats.durationMs)ms)")
        }
        if let statsLine { petLog("Claude 앱 화면 읽기 \(statsLine)") }
    }

    /// 읽기 통계 한 줄. 걸린 시간은 직전 줄과 비교하는 값에서 빼려고 넣지 않는다. 제목과 주소는 넣지 않는다.
    static func statsLine(_ s: ClaudeAppStats) -> String {
        "창 \(s.windows) 웹영역 \(s.webAreas) 노드 \(s.nodes) chat링크 \(s.chatLinks) cowork링크 \(s.coworkLinks) 열린화면 \(s.openPages) 사이드바 \(s.sidebarRows) busy \(s.busyMarks) 중지 \(s.stopButtons) 허용 \(s.allowButtons) 거부 \(s.denyButtons) 행 \(s.rows) 잘림 \(s.truncated ? 1 : 0) 오류 \(s.error.map(String.init) ?? "-")"
    }

    /// Claude 앱의 웹 내용 AX 트리를 켠다. 같은 프로세스에는 한 번만 시도하고 결과 코드를 돌려준다.
    private func enableManualAccessibility(pid: pid_t) -> Int32? {
        lock.lock()
        let done = manualPid == pid
        lock.unlock()
        guard !done else { return 0 }
        let err = AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if err == .success {
            lock.lock()
            manualPid = pid
            lock.unlock()
        }
        petLog("Claude 앱 AXManualAccessibility 설정 결과 \(err.rawValue)")
        return err.rawValue
    }

    /// 펫이 켰던 `AXManualAccessibility`를 되돌린다. 그 프로세스가 끝났으면 아무것도 하지 않는다.
    private func releaseManualAccessibility() {
        lock.lock()
        let pid = manualPid
        manualPid = nil
        lock.unlock()
        guard let pid, NSRunningApplication(processIdentifier: pid) != nil else { return }
        let err = AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanFalse)
        petLog("Claude 앱 AXManualAccessibility 되돌림 결과 \(err.rawValue)")
    }
}
