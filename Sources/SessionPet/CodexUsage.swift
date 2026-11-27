import Foundation

/// 다른 도구 사용량 한 구간.
struct AgentUsageWindow: Equatable, Sendable {
    var minutes: Int
    var percent: Double
    var resetsAt: Date?

    var label: String {
        switch minutes {
        case 300: return "5시간"
        case 10080: return "주간"
        case ..<1440: return "\(max(1, minutes / 60))시간"
        default: return "\(minutes / 1440)일"
        }
    }
}

/// 다른 도구 사용량. 지금은 Codex만 있다.
struct AgentUsage: Equatable, Sendable {
    var agent: AgentKind
    var windows: [AgentUsageWindow]
    var asOf: Date

    /// 초기화 시각이 지난 구간은 뺀다.
    func current(now: Date = Date()) -> [AgentUsageWindow] {
        windows.filter { $0.resetsAt.map { $0 > now } ?? true }
    }

    /// 펫 사용량 칸 판정에 쓰는 값. 초기화 전인 구간 중 가장 높은 %다.
    func slotPercent(now: Date = Date()) -> Double? {
        current(now: now).map(\.percent).max()
    }

    /// 이 시간보다 오래된 값은 기준 시각을 붙인다.
    static let staleAfter: TimeInterval = 1800

    /// 목록 머리 한 줄. 예: "Codex 5시간 42% · 주간 13%". 30분 넘게 지난 값은 끝에 "14:05 기준"을 붙인다.
    func line(now: Date = Date()) -> String? {
        let ws = current(now: now)
        guard !ws.isEmpty else { return nil }
        var text = "\(agent.displayName) " + ws.map { "\($0.label) \(UsageFormat.percent($0.percent))" }.joined(separator: " · ")
        if now.timeIntervalSince(asOf) > Self.staleAfter {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "HH:mm"
            text += " · \(f.string(from: asOf)) 기준"
        }
        return text
    }
}

/// Codex 사용량. 가장 최근 rollout 파일 끝 256KB에서 마지막 `token_count` 이벤트의 `rate_limits`만 읽는다.
/// 로그인 토큰, 네트워크, Codex 실행은 쓰지 않는다.
enum CodexUsageSource {
    static let tailBytes = 262_144

    static func sessionsDir(home: String) -> String { "\(home)/.codex/sessions" }

    /// `sessions/YYYY/MM/DD/rollout-*.jsonl` 중 수정 시각이 가장 늦은 파일. 최근 날짜 폴더 두 곳만 본다.
    static func newestRollout(home: String) -> String? {
        let fm = FileManager.default
        func numbered(_ dir: String) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { Int($0) != nil }.sorted { Int($0)! > Int($1)! }.map { "\(dir)/\($0)" }
        }
        var best: (path: String, mtime: Date)?
        var dayDirs = 0
        outer: for y in numbered(sessionsDir(home: home)) {
            for m in numbered(y) {
                for d in numbered(m) {
                    let files = ((try? fm.contentsOfDirectory(atPath: d)) ?? []).filter { $0.hasPrefix("rollout-") && $0.hasSuffix(".jsonl") }
                    guard !files.isEmpty else { continue }
                    for f in files {
                        let p = "\(d)/\(f)"
                        if let t = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date, t > (best?.mtime ?? .distantPast) {
                            best = (p, t)
                        }
                    }
                    dayDirs += 1
                    if dayDirs >= 2 { break outer }
                }
            }
        }
        return best?.path
    }

    /// 파일 끝 조각에서 마지막 `rate_limits`가 있는 `token_count` 줄을 찾는다. 구간 값만 꺼낸다.
    static func parse(tail: Data, asOf: Date) -> [AgentUsageWindow]? {
        let lines = tail.split(separator: 0x0A)
        for raw in lines.reversed() {
            guard raw.count < 65_536, let s = String(data: Data(raw), encoding: .utf8),
                  s.contains("\"token_count\""), s.contains("\"rate_limits\""),
                  let o = (try? JSONSerialization.jsonObject(with: Data(raw))) as? [String: Any],
                  let payload = o["payload"] as? [String: Any], payload["type"] as? String == "token_count",
                  let limits = payload["rate_limits"] as? [String: Any] else { continue }
            let ws = ["primary", "secondary"].compactMap { key -> AgentUsageWindow? in
                guard let w = limits[key] as? [String: Any], let pct = (w["used_percent"] as? NSNumber)?.doubleValue,
                      let mins = (w["window_minutes"] as? NSNumber)?.intValue, mins > 0 else { return nil }
                var reset: Date?
                if let at = (w["resets_at"] as? NSNumber)?.doubleValue {
                    reset = Date(timeIntervalSince1970: at)
                } else if let after = (w["resets_in_seconds"] as? NSNumber)?.doubleValue {
                    reset = asOf.addingTimeInterval(after)
                }
                return AgentUsageWindow(minutes: mins, percent: min(max(pct, 0), 100), resetsAt: reset)
            }
            if !ws.isEmpty { return ws }
        }
        return nil
    }

    static func read(home: String = NSHomeDirectory()) -> AgentUsage? {
        guard let path = newestRollout(home: home),
              let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        try? h.seek(toOffset: start)
        guard let data = try? h.readToEnd() else { return nil }
        let asOf = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? Date()
        guard let ws = parse(tail: data, asOf: asOf) else { return nil }
        return AgentUsage(agent: .codex, windows: ws, asOf: asOf)
    }
}

/// 펫 사용량 칸 판정. 켜진 도구 중 가장 높은 %가 90 이상이면 켠다.
enum UsageSlot {
    static let threshold = 90.0

    static func isHigh(claude: Double?, agents: [AgentUsage], now: Date = Date()) -> Bool {
        let values = [claude] + agents.map { $0.slotPercent(now: now) }
        return values.compactMap { $0 }.contains { $0 >= threshold }
    }
}

/// 켜진 도구의 사용량을 1분마다 다시 읽는다. Codex 토글이 꺼져 있으면 비운다.
@MainActor
final class AgentUsageMonitor: ObservableObject {
    @Published private(set) var items: [AgentUsage] = []
    private var timer: Timer?

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func refresh() {
        guard UserDefaults.standard.bool(forKey: AgentKind.codex.enabledKey) else {
            if !items.isEmpty { items = [] }
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let u = CodexUsageSource.read()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    let next = u.map { [$0] } ?? []
                    if self?.items != next { self?.items = next }
                }
            }
        }
    }
}
