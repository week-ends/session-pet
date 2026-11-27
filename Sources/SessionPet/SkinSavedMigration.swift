import Foundation

/// 스킨 상점의 저장(책갈피)을 없애면서 남은 기기 저장값 `skinSavedIds`를 정리하는 일회성 이전.
/// 저장값은 지우지 않고 더 읽지도 않는다. 이전은 한 번만 돈다.
enum SkinSavedMigration {
    static let legacyKey = "skinSavedIds"
    static let doneKey = "skinSavedMigrated"

    /// 저장해 둔 스킨 중 이 Mac에 설치된 것만 즐겨찾기에 더한다. 저장한 순서(오래된 것부터)로 맨 뒤에 붙이고 이미 즐겨찾기인 스킨은 건드리지 않는다.
    /// 설치되지 않은 스킨은 즐겨찾기로 옮기지 않고 좋아요로도 바꾸지 않는다. 저장값에 그대로 남는다.
    /// 더한 id를 돌려준다. 이미 돌았으면 빈 배열이다.
    @discardableResult
    static func run(existing: Set<String>, defaults: UserDefaults = .standard) -> [String] {
        guard !defaults.bool(forKey: doneKey) else { return [] }
        defaults.set(true, forKey: doneKey)
        let saved = defaults.stringArray(forKey: legacyKey) ?? []
        var added: [String] = []
        for id in saved.reversed() where existing.contains(id) && !SkinFavorites.contains(id, defaults: defaults) {
            SkinFavorites.add(id, defaults: defaults)
            added.append(id)
        }
        return added
    }
}
