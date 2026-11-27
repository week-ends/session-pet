import Foundation

/// 마지막 조회 성공 결과와 조회 일정을 UserDefaults에 남긴다. 퍼센트, 초기화 시각, 조회 시각, 항목 이름만 저장하고 토큰과 계정 정보는 저장하지 않는다.
enum UsageCache {
    static let snapshotKey = "usageLastSuccess"
    static let attemptKey = "usageLastAttempt"
    static let nextAllowedKey = "usageNextAllowed"
    static let allKeys = [snapshotKey, attemptKey, nextAllowedKey]
    /// 이보다 오래된 저장값은 쓰지 않는다.
    static let maxAge: TimeInterval = 7 * 86400
    /// 서버가 준 대기 시간의 상한.
    static let maxWait: TimeInterval = 6 * 3600

    private struct Record: Codable {
        struct Window: Codable {
            let percent: Double
            let resetsAt: TimeInterval?
        }

        struct Model: Codable {
            let label: String
            let window: Window
        }

        let fetchedAt: TimeInterval
        let fiveHour: Window
        let sevenDay: Window
        let models: [Model]
    }

    private static func record(_ window: UsageWindow) -> Record.Window {
        Record.Window(percent: window.percent, resetsAt: window.resetsAt?.timeIntervalSince1970)
    }

    private static func window(_ record: Record.Window) -> UsageWindow? {
        guard record.percent.isFinite else { return nil }
        return UsageWindow(percent: record.percent, resetsAt: record.resetsAt.map { Date(timeIntervalSince1970: $0) })
    }

    static func save(_ snapshot: UsageSnapshot, fetchedAt: Date, to defaults: UserDefaults) {
        let value = Record(
            fetchedAt: fetchedAt.timeIntervalSince1970,
            fiveHour: record(snapshot.fiveHour),
            sevenDay: record(snapshot.sevenDay),
            models: snapshot.models.map { Record.Model(label: $0.label, window: record($0.window)) })
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: snapshotKey)
    }

    /// 저장값을 읽는다. 없거나 형식이 다르거나 너무 오래됐거나 조회 시각이 미래면 nil이다.
    static func load(from defaults: UserDefaults, now: Date) -> (snapshot: UsageSnapshot, fetchedAt: Date)? {
        guard let data = defaults.data(forKey: snapshotKey),
              let value = try? JSONDecoder().decode(Record.self, from: data),
              let five = window(value.fiveHour), let seven = window(value.sevenDay) else { return nil }
        let fetchedAt = Date(timeIntervalSince1970: value.fetchedAt)
        let age = now.timeIntervalSince(fetchedAt)
        guard age >= -60, age <= maxAge else { return nil }
        let models = value.models.compactMap { model in
            window(model.window).map { ModelUsage(label: model.label, window: $0) }
        }
        return (UsageSnapshot(fiveHour: five, sevenDay: seven, models: models), fetchedAt)
    }

    static func saveAttempt(_ date: Date, to defaults: UserDefaults) {
        defaults.set(date.timeIntervalSince1970, forKey: attemptKey)
    }

    static func loadAttempt(from defaults: UserDefaults, now: Date) -> Date? {
        guard let seconds = defaults.object(forKey: attemptKey) as? Double, seconds > 0 else { return nil }
        return min(Date(timeIntervalSince1970: seconds), now)
    }

    static func saveNextAllowed(_ date: Date?, to defaults: UserDefaults) {
        if let date {
            defaults.set(date.timeIntervalSince1970, forKey: nextAllowedKey)
        } else {
            defaults.removeObject(forKey: nextAllowedKey)
        }
    }

    static func loadNextAllowed(from defaults: UserDefaults, now: Date) -> Date? {
        guard let seconds = defaults.object(forKey: nextAllowedKey) as? Double else { return nil }
        let date = Date(timeIntervalSince1970: seconds)
        guard date > now else { return nil }
        return min(date, now.addingTimeInterval(maxWait))
    }
}
