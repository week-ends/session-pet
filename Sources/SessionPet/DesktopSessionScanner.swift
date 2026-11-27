import AppKit
import Foundation

/// Claude Desktop이 남긴 세션 메타데이터 한 건. 대화 본문은 읽지 않는다.
struct DesktopSessionMeta: Sendable, Equatable {
    let origin: SessionOrigin
    let sessionId: String
    let cliSessionId: String?
    let cwd: String
    let title: String?
    let model: String?
    let lastActivity: Date
    /// Cowork 세션 폴더 안 대화 기록 파일의 수정 시각. 내용은 읽지 않는다.
    var transcriptModified: Date?
    let filePath: String
    /// Cowork 세션의 현재 상태. 판정 근거가 없으면 nil.
    var live: DesktopLive?
    /// 상태를 정한 기록 파일의 수정 시각.
    var liveSince: Date?
    /// 메타데이터에서 보관한 세션이면 true.
    var isArchived = false
    /// 메타데이터의 `sessionType`. 예약 실행 세션은 `scheduled`이다.
    var sessionType: String?

    /// 목록에 쓰는 세션 ID. Code 탭은 CLI 세션 ID, Cowork는 Desktop 세션 ID다.
    var rowId: String {
        if origin == .desktop, let cli = cliSessionId, !cli.isEmpty { return cli }
        return sessionId
    }

    /// 메타데이터와 대화 기록 파일 중 늦은 쪽의 활동 시각.
    var latestActivity: Date { max(lastActivity, transcriptModified ?? .distantPast) }
}

/// 밀리초 숫자와 숫자 문자열을 모두 읽는다.
private struct Millis: Decodable {
    let value: Double

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let d = try? c.decode(Double.self) {
            value = d
        } else if let s = try? c.decode(String.self), let d = Double(s) {
            value = d
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "밀리초 값이 아님")
        }
    }
}

/// 세션 메타데이터 파일에서 쓰는 필드만 읽는다. 계정 정보와 프롬프트 필드는 선언하지 않아 값으로 남기지 않는다.
private struct RawDesktopSession: Decodable {
    var sessionId: String
    var cliSessionId: String?
    var cwd: String?
    var title: String?
    var model: String?
    var lastActivityAt: Millis?
    var createdAt: Millis?
    var isArchived: Bool?
    var sessionType: String?
    var userSelectedFolders: [String]?

    enum CodingKeys: String, CodingKey {
        case sessionId, cliSessionId, cwd, title, model, lastActivityAt, createdAt, isArchived, sessionType, userSelectedFolders
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        cliSessionId = try? c.decodeIfPresent(String.self, forKey: .cliSessionId)
        cwd = try? c.decodeIfPresent(String.self, forKey: .cwd)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        model = try? c.decodeIfPresent(String.self, forKey: .model)
        lastActivityAt = try? c.decodeIfPresent(Millis.self, forKey: .lastActivityAt)
        createdAt = try? c.decodeIfPresent(Millis.self, forKey: .createdAt)
        isArchived = try? c.decodeIfPresent(Bool.self, forKey: .isArchived)
        sessionType = try? c.decodeIfPresent(String.self, forKey: .sessionType)
        userSelectedFolders = try? c.decodeIfPresent([String].self, forKey: .userSelectedFolders)
    }
}

/// Claude Desktop의 Code 탭(`claude-code-sessions`)과 Cowork(`local-agent-mode-sessions`) 세션 메타데이터를 읽는다.
///
/// 폴더 구조는 `<루트>/<계정 ID>/<조직 ID>/local_*.json`이다. `deleted_` 항목과 `skills-plugin` 폴더는 건너뛴다.
/// 보관하지 않았고 마지막 활동이 24시간 이내인 세션만 최근 순으로 20개까지 돌려준다.
/// Cowork 세션은 메타데이터 파일이 오래됐어도 `audit.jsonl`이 24시간 이내에 바뀌었으면 후보에 넣고,
/// 보관한 예약 실행(`scheduled`) 세션도 그 조건이면 보여 준다.
/// 폴더 전체 목록은 감시 이벤트가 오거나 30초가 지났을 때만 다시 읽고, 그 사이에는 고른 세션 파일의 수정 시각만 확인한다.
final class DesktopSessionScanner: @unchecked Sendable {
    static let recentWindow: TimeInterval = 86_400
    static let maxSessions = 20
    static let fullScanInterval: TimeInterval = 30
    static let defaultsKey = "showDesktopSessions"

    private struct CacheEntry {
        let mtime: TimeInterval
        let size: Int
        let meta: DesktopSessionMeta?
    }

    private struct AuditEntry {
        let mtime: TimeInterval
        let size: Int
        let phase: CoworkPhase?
    }

    let base: String
    private let roots: [(SessionOrigin, String)]
    private let lock = NSLock()
    private var dirty = true
    private var lastFull = Date.distantPast
    private var candidates: [String: SessionOrigin] = [:]
    private var cache: [String: CacheEntry] = [:]
    private var audits: [String: AuditEntry] = [:]
    private let includeAll: Bool

    /// `includeAll`이 true면 24시간 제한과 보관 여부를 보지 않는다. 진단과 시험용이다.
    init(home: String = NSHomeDirectory(), includeAll: Bool = false) {
        self.includeAll = includeAll
        let env = ProcessInfo.processInfo.environment["SESSIONPET_DESKTOP_DIR"]
        base = env ?? "\(home)/Library/Application Support/Claude"
        roots = [(.desktop, "\(base)/claude-code-sessions"), (.cowork, "\(base)/local-agent-mode-sessions")]
    }

    /// 저장된 표시 설정. 값이 없으면 켬이다.
    static func enabledSetting(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) as? Bool ?? true
    }

    /// 다음 `scan`에서 폴더 목록을 다시 읽게 한다.
    func markDirty() {
        lock.lock()
        dirty = true
        lock.unlock()
    }

    /// 감시할 폴더. 두 루트와 그 아래 조직 폴더다. 없는 폴더는 뺀다.
    func watchPaths() -> [String] {
        var out: [String] = []
        for (_, root) in roots where Self.isDirectory(root) {
            out.append(root)
            out.append(contentsOf: orgDirs(root))
        }
        return out
    }

    func scan(now: Date = Date()) -> [DesktopSessionMeta] {
        lock.lock()
        defer { lock.unlock() }
        if dirty || now.timeIntervalSince(lastFull) >= Self.fullScanInterval {
            dirty = false
            lastFull = now
            rebuildCandidates(now: now)
        }
        let floor = includeAll ? 0 : now.timeIntervalSince1970 - Self.recentWindow
        let launch = DesktopApp.launchDate
        var metas: [DesktopSessionMeta] = []
        for (path, origin) in candidates {
            guard var meta = load(path, origin: origin) else { continue }
            if origin == .cowork {
                let audit = Self.fileStat(Self.auditPath(meta.filePath))
                guard Self.isVisible(isArchived: meta.isArchived, sessionType: meta.sessionType,
                                     auditModified: audit?.mtime, floor: floor, includeAll: includeAll) else { continue }
                meta.transcriptModified = Self.coworkTranscriptModified(meta, auditModified: audit?.mtime)
                applyAudit(to: &meta, stat: audit, appLaunch: launch, now: now)
            } else if meta.isArchived && !includeAll {
                continue
            }
            guard meta.latestActivity.timeIntervalSince1970 >= floor else { continue }
            metas.append(meta)
        }
        metas.sort { $0.latestActivity > $1.latestActivity }
        var seen = Set<String>()
        return Array(metas.filter { seen.insert($0.rowId).inserted }.prefix(includeAll ? Int.max : Self.maxSessions))
    }

    /// 수정 시각이 24시간 안인 `local_*.json`만 후보로 남긴다. 메타데이터는 파일이 다시 쓰일 때 바뀌므로 오래된 파일은 열지 않는다.
    /// Cowork는 json이 오래됐어도 `audit.jsonl`이 24시간 안이면 남긴다. 오래된 json마다 `audit.jsonl`을 한 번만 확인한다.
    private func rebuildCandidates(now: Date) {
        let floor = includeAll ? 0 : now.timeIntervalSince1970 - Self.recentWindow
        var next: [String: SessionOrigin] = [:]
        for (origin, root) in roots {
            for dir in orgDirs(root) {
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
                for name in names where name.hasPrefix("local_") && name.hasSuffix(".json") {
                    let path = "\(dir)/\(name)"
                    guard let st = Self.fileStat(path) else { continue }
                    var auditModified: TimeInterval?
                    if st.mtime < floor, origin == .cowork { auditModified = Self.fileStat(Self.auditPath(path))?.mtime }
                    guard Self.isCandidate(origin: origin, jsonModified: st.mtime, auditModified: auditModified, floor: floor) else { continue }
                    next[path] = origin
                }
            }
        }
        candidates = next
        cache = cache.filter { next[$0.key] != nil }
        audits = audits.filter { next[String($0.key.dropLast("/audit.jsonl".count)) + ".json"] != nil }
    }

    /// Cowork 세션 폴더의 `audit.jsonl`로 현재 상태를 정한다. 수정 시각과 크기가 같으면 이전 판정을 쓴다.
    private func applyAudit(to meta: inout DesktopSessionMeta, stat: (mtime: TimeInterval, size: Int)?, appLaunch: Date?, now: Date) {
        let audit = Self.auditPath(meta.filePath)
        guard let st = stat else { return }
        let entry: AuditEntry
        if let hit = audits[audit], hit.mtime == st.mtime, hit.size == st.size {
            entry = hit
        } else {
            entry = AuditEntry(mtime: st.mtime, size: st.size, phase: CoworkAudit.phase(atPath: audit))
            audits[audit] = entry
        }
        guard let phase = entry.phase else { return }
        let modified = Date(timeIntervalSince1970: st.mtime)
        meta.live = CoworkAudit.live(phase: phase, modified: modified, appLaunch: appLaunch, now: now)
        meta.liveSince = modified
    }

    private func orgDirs(_ root: String) -> [String] {
        guard let accounts = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }
        var out: [String] = []
        for account in accounts where account != "skills-plugin" && !account.hasPrefix(".") {
            let accountDir = "\(root)/\(account)"
            guard let orgs = try? FileManager.default.contentsOfDirectory(atPath: accountDir) else { continue }
            for org in orgs where !org.hasPrefix(".") && Self.isDirectory("\(accountDir)/\(org)") {
                out.append("\(accountDir)/\(org)")
            }
        }
        return out
    }

    private func load(_ path: String, origin: SessionOrigin) -> DesktopSessionMeta? {
        guard let st = Self.fileStat(path) else { return nil }
        if let hit = cache[path], hit.mtime == st.mtime, hit.size == st.size { return hit.meta }
        var meta: DesktopSessionMeta?
        if st.size <= 8 * 1024 * 1024,
           let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let raw = try? JSONDecoder().decode(RawDesktopSession.self, from: data),
           let last = raw.lastActivityAt ?? raw.createdAt {
            let folders = raw.userSelectedFolders ?? []
            let cwd = origin == .cowork ? (folders.first ?? raw.cwd ?? "") : (raw.cwd ?? "")
            meta = DesktopSessionMeta(
                origin: origin, sessionId: raw.sessionId, cliSessionId: raw.cliSessionId, cwd: cwd,
                title: raw.title?.trimmingCharacters(in: .whitespacesAndNewlines), model: raw.model,
                lastActivity: Date(timeIntervalSince1970: last.value / 1000), transcriptModified: nil, filePath: path,
                isArchived: raw.isArchived == true, sessionType: raw.sessionType)
        }
        cache[path] = CacheEntry(mtime: st.mtime, size: st.size, meta: meta)
        return meta
    }

    /// Cowork 세션 폴더(`local_xxx/`)의 대화 기록 파일 수정 시각. 파일 내용은 열지 않는다.
    private static func coworkTranscriptModified(_ meta: DesktopSessionMeta, auditModified: TimeInterval?) -> Date? {
        let folder = String(meta.filePath.dropLast(".json".count))
        var latest: TimeInterval = auditModified ?? 0
        if let cli = meta.cliSessionId, !cli.isEmpty,
           let dirs = try? FileManager.default.contentsOfDirectory(atPath: "\(folder)/.claude/projects") {
            for d in dirs {
                if let st = fileStat("\(folder)/.claude/projects/\(d)/\(cli).jsonl") { latest = max(latest, st.mtime) }
            }
        }
        return latest > 0 ? Date(timeIntervalSince1970: latest) : nil
    }

    /// 세션 메타데이터 파일(`local_x.json`)에 딸린 `audit.jsonl` 경로.
    static func auditPath(_ metaPath: String) -> String {
        String(metaPath.dropLast(".json".count)) + "/audit.jsonl"
    }

    /// 메타데이터 파일 수정 시각이나 Cowork의 `audit.jsonl` 수정 시각이 `floor` 이후면 후보다.
    static func isCandidate(origin: SessionOrigin, jsonModified: TimeInterval, auditModified: TimeInterval?, floor: TimeInterval) -> Bool {
        if jsonModified >= floor { return true }
        guard origin == .cowork, let auditModified else { return false }
        return auditModified >= floor
    }

    /// 보관하지 않은 Cowork 세션이거나, 보관했어도 예약 실행이면서 `audit.jsonl`이 `floor` 이후에 바뀌었으면 보여 준다.
    static func isVisible(isArchived: Bool, sessionType: String?, auditModified: TimeInterval?, floor: TimeInterval, includeAll: Bool) -> Bool {
        if includeAll || !isArchived { return true }
        guard sessionType == "scheduled", let auditModified else { return false }
        return auditModified >= floor
    }

    private static func fileStat(_ path: String) -> (mtime: TimeInterval, size: Int)? {
        var st = Darwin.stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        let m = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9
        return (m, Int(st.st_size))
    }

    private static func isDirectory(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }
}

/// Claude Desktop 앱을 앞으로 가져온다.
///
/// Code 탭 세션은 `claude://code/continue?session=local_<id>`로 그 세션을 연다. Claude Desktop은 `session` 값이
/// `^local_[A-Za-z0-9-]{1,64}$`일 때만 받고, 보관되지 않은 Code 세션 중 같은 ID를 찾아 이동한다. 찾지 못하면 Code 첫 화면으로 간다.
/// 화면에서 읽은 Chat·Cowork 대화는 `claude://claude.ai/chat/<uuid>`, `claude://claude.ai/cowork/<id>`로 그 대화를 연다.
/// 파일로 읽은 Cowork 세션, 대화 ID를 모르는 사이드바 항목, Desktop 세션 ID가 없는 행은 앱만 활성화한다.
enum DesktopApp {
    static let bundleId = "com.anthropic.claudefordesktop"

    /// 세션을 Claude Desktop에서 연다. 세션 링크를 열 수 없으면 앱만 활성화한다. 앱을 찾지 못하면 false.
    @discardableResult
    static func open(_ session: SessionInfo) -> Bool {
        if let url = session.appLink?.url ?? continueURL(for: session), handlesURL(url), NSWorkspace.shared.open(url) {
            return true
        }
        return activate()
    }

    /// Code 탭 세션으로 바로 가는 링크. Desktop 메타데이터의 출처가 Code 탭이고 세션 ID 형식이 맞을 때만 만든다.
    static func continueURL(for session: SessionInfo) -> URL? {
        guard session.origin == .desktop, let id = session.desktopSessionId, isDesktopSessionId(id) else { return nil }
        var c = URLComponents()
        c.scheme = "claude"
        c.host = "code"
        c.path = "/continue"
        c.queryItems = [URLQueryItem(name: "session", value: id)]
        return c.url
    }

    /// Claude Desktop이 `session` 값으로 받는 형식인지.
    static func isDesktopSessionId(_ id: String) -> Bool {
        guard id.hasPrefix("local_") else { return false }
        let rest = id.dropFirst(6)
        return (1...64).contains(rest.count) && rest.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// 링크를 여는 기본 앱이 Claude Desktop인지.
    private static func handlesURL(_ url: URL) -> Bool {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return false }
        return Bundle(url: app)?.bundleIdentifier == bundleId
    }

    static var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) != nil
    }

    /// 실행 중인 Claude Desktop이 켜진 시각. 꺼져 있으면 nil.
    static var launchDate: Date? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first?.launchDate
    }

    /// 설치된 Claude Desktop 버전. 앱을 찾지 못하면 nil.
    static var installedVersion: String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return nil }
        return Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// 실행 중이면 활성화하고, 아니면 실행한다. 앱을 찾지 못하면 false.
    @discardableResult
    static func activate() -> Bool {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first {
            return app.activate()
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            if let error { petLog("Claude Desktop 실행 실패: \(error.localizedDescription)") }
        }
        return true
    }
}
