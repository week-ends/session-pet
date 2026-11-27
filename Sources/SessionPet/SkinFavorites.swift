import Foundation

/// 스킨 즐겨찾기. 스킨 id(폴더 이름)를 즐겨찾기한 순서대로 UserDefaults에 저장한다.
/// 기본 스킨은 `SkinListOrder.baseId`(빈 문자열)로 넣을 수 있다.
enum SkinFavorites {
    static let key = "skinFavorites"
    static let migratedKey = "skinFavoritesMigrated"

    /// 즐겨찾기한 id를 먼저 한 순서대로 돌려준다. 같은 id는 한 번만 담는다.
    static func load(_ defaults: UserDefaults = .standard) -> [String] {
        var seen = Set<String>()
        return (defaults.stringArray(forKey: key) ?? []).filter { seen.insert($0).inserted }
    }

    static func contains(_ id: String, defaults: UserDefaults = .standard) -> Bool {
        load(defaults).contains(id)
    }

    /// 목록 맨 뒤에 넣는다. 이미 있으면 순서를 바꾸지 않는다.
    static func add(_ id: String, defaults: UserDefaults = .standard) {
        var list = load(defaults)
        guard !list.contains(id) else { return }
        list.append(id)
        defaults.set(list, forKey: key)
    }

    /// 목록에서 뺀다. 없으면 아무것도 하지 않는다.
    static func remove(_ id: String, defaults: UserDefaults = .standard) {
        let list = load(defaults)
        guard list.contains(id) else { return }
        defaults.set(list.filter { $0 != id }, forKey: key)
    }

    /// 있으면 빼고 없으면 맨 뒤에 넣는다. 바꾼 뒤 즐겨찾기 여부를 돌려준다.
    @discardableResult
    static func toggle(_ id: String, defaults: UserDefaults = .standard) -> Bool {
        if contains(id, defaults: defaults) {
            remove(id, defaults: defaults)
            return false
        }
        add(id, defaults: defaults)
        return true
    }

    /// `existing`에 없는 id를 저장 목록에서 뺀다.
    static func prune(existing: Set<String>, defaults: UserDefaults = .standard) {
        let list = load(defaults)
        let kept = list.filter { existing.contains($0) }
        if kept.count != list.count { defaults.set(kept, forKey: key) }
    }

    /// 처음 한 번만 도는 이전 규칙. 즐겨찾기가 비어 있고 적용 중인 스킨이 실제로 있으면 그 스킨을 즐겨찾기에 넣어 우클릭 메뉴가 비지 않게 한다.
    /// 우클릭 메뉴가 종전에는 설치된 스킨을 모두 보여 줬으므로 옮길 즐겨찾기 슬롯은 없다. 한 번 돈 뒤에는 다시 채우지 않는다.
    /// 넣은 id를 돌려준다. 이미 돌았거나 넣을 것이 없으면 nil이다.
    @discardableResult
    static func migrateIfNeeded(applied: String?, existing: Set<String>, defaults: UserDefaults = .standard) -> String? {
        guard !defaults.bool(forKey: migratedKey) else { return nil }
        defaults.set(true, forKey: migratedKey)
        guard load(defaults).isEmpty, let applied, !applied.isEmpty, existing.contains(applied) else { return nil }
        add(applied, defaults: defaults)
        return applied
    }
}

/// 펫 우클릭 메뉴 "스킨" 하위 목록의 스킨 줄.
struct SkinMenuEntry: Equatable {
    let id: String
    let name: String
    let checked: Bool
}

extension SkinFavorites {
    static let baseName = "기본 스킨"
    /// 즐겨찾기가 없을 때 하위 메뉴에 보이는 스킨 줄 수 상한. 나머지는 스킨 관리 창에서 고른다.
    static let menuLimit = 8

    /// 우클릭 메뉴에 보일 줄. 적용 중인 스킨(없으면 기본 스킨)이 맨 위에서 체크된다.
    /// 설치된 즐겨찾기가 있으면 그 아래에 즐겨찾기 순서대로 즐겨찾기한 스킨만 온다.
    /// 없으면 스킨 관리 창 목록과 같은 순서로 설치된 스킨을 `menuLimit`개까지 보인다.
    /// 설치돼 있지 않은 즐겨찾기 id는 뺀다. 적용 id가 목록에 없으면 기본 스킨이 적용된 것으로 본다.
    static func menuEntries(skins: [(id: String, name: String)], applied: String?, favorites: [String]) -> [SkinMenuEntry] {
        let names = Dictionary(skins.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var current = applied ?? SkinListOrder.baseId
        if !current.isEmpty && names[current] == nil { current = SkinListOrder.baseId }
        func name(_ id: String) -> String? { id.isEmpty ? baseName : names[id] }
        let installed = favorites.filter { name($0) != nil }
        let ids = installed.isEmpty
            ? Array(SkinListOrder.rowIds(skins: skins, query: "", applied: current).prefix(menuLimit))
            : [current] + installed.filter { $0 != current }
        return ids.compactMap { id in name(id).map { SkinMenuEntry(id: id, name: $0, checked: id == current) } }
    }
}

/// 즐겨찾기 점검(`--check-favorites`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 전용 UserDefaults 영역만 쓰고 끝나면 지운다. 사용자 설정과 스킨 폴더는 건드리지 않는다.
enum SkinFavoritesCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        let suite = "io.github.week-ends.sessionpet.check-favorites"
        func fresh() -> UserDefaults {
            UserDefaults().removePersistentDomain(forName: suite)
            return UserDefaults(suiteName: suite) ?? .standard
        }
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let skins: [(id: String, name: String)] = [
            (id: "cat", name: "고양이"), (id: "dog", name: "강아지"), (id: "fox", name: "여우"), (id: "bear", name: "곰"),
        ]

        var d = fresh()
        expect("처음에는 비어 있음", SkinFavorites.load(d).isEmpty)
        SkinFavorites.add("fox", defaults: d)
        SkinFavorites.add("cat", defaults: d)
        SkinFavorites.add("fox", defaults: d)
        expect("즐겨찾기한 순서대로 저장하고 중복은 넣지 않음", SkinFavorites.load(d) == ["fox", "cat"])
        expect("다시 읽어도 같은 순서", SkinFavorites.load(UserDefaults(suiteName: suite) ?? .standard) == ["fox", "cat"])
        expect("toggle은 없으면 켜고 켜진 값을 돌려줌", SkinFavorites.toggle("dog", defaults: d) && SkinFavorites.load(d) == ["fox", "cat", "dog"])
        expect("toggle은 있으면 끄고 나머지 순서를 지킴", !SkinFavorites.toggle("cat", defaults: d) && SkinFavorites.load(d) == ["fox", "dog"])
        SkinFavorites.add("cat", defaults: d)
        expect("해제했다가 다시 하면 맨 뒤", SkinFavorites.load(d) == ["fox", "dog", "cat"])

        SkinFavorites.remove("dog", defaults: d)
        expect("삭제한 스킨은 목록에서 빠지고 나머지 순서는 그대로", SkinFavorites.load(d) == ["fox", "cat"])
        SkinFavorites.remove("none", defaults: d)
        expect("없는 id를 빼도 목록은 그대로", SkinFavorites.load(d) == ["fox", "cat"])
        SkinFavorites.prune(existing: ["cat", "bear"], defaults: d)
        expect("없어진 스킨은 정리", SkinFavorites.load(d) == ["cat"])

        d = fresh()
        SkinFavorites.add("cat", defaults: d)
        SkinFavorites.add("dog", defaults: d)
        SkinFavorites.add("bear", defaults: d)
        let favs = SkinFavorites.load(d)
        let list = SkinFavorites.menuEntries(skins: skins, applied: "fox", favorites: favs)
        expect("메뉴는 적용 스킨 체크가 맨 위, 이어서 즐겨찾기만 즐겨찾기 순서",
               list.map(\.id) == ["fox", "cat", "dog", "bear"] && list.map(\.checked) == [true, false, false, false])
        expect("즐겨찾기가 아닌 스킨은 메뉴에 없음", !list.contains { $0.id == "" })
        let applyFav = SkinFavorites.menuEntries(skins: skins, applied: "dog", favorites: favs)
        expect("적용 스킨이 즐겨찾기여도 한 번만, 맨 위에서 체크", applyFav.map(\.id) == ["dog", "cat", "bear"] && applyFav.first?.checked == true)
        let baseApplied = SkinFavorites.menuEntries(skins: skins, applied: nil, favorites: favs)
        expect("기본 스킨 적용 중이면 기본 스킨이 맨 위에서 체크", baseApplied.first == SkinMenuEntry(id: "", name: "기본 스킨", checked: true) && baseApplied.count == 4)
        let gone = SkinFavorites.menuEntries(skins: skins, applied: "gone", favorites: favs)
        expect("없는 적용 id는 기본 스킨으로 봄", gone.first?.id == "" && gone.first?.checked == true)
        let missing = SkinFavorites.menuEntries(skins: skins, applied: "cat", favorites: ["ghost", "dog"])
        expect("설치돼 있지 않은 즐겨찾기는 메뉴에서 뺌", missing.map(\.id) == ["cat", "dog"])
        let baseFav = SkinFavorites.menuEntries(skins: skins, applied: "cat", favorites: ["", "dog"])
        expect("기본 스킨도 즐겨찾기하면 순서대로 보임", baseFav.map(\.id) == ["cat", "", "dog"])
        expect("적용 스킨 이름이 줄에 보임", list.first?.name == "여우")

        let noFav = SkinFavorites.menuEntries(skins: skins, applied: "fox", favorites: [])
        expect("즐겨찾기가 없으면 적용 스킨, 기본 스킨, 설치 순서로 모두 보임", noFav.map(\.id) == ["fox", "", "cat", "dog", "bear"] && noFav.map(\.checked) == [true, false, false, false, false])
        let ghostOnly = SkinFavorites.menuEntries(skins: skins, applied: "fox", favorites: ["ghost"])
        expect("설치돼 있지 않은 즐겨찾기만 있으면 즐겨찾기가 없는 것으로 봄", ghostOnly.map(\.id) == noFav.map(\.id))
        let many = (1...12).map { (id: "s\($0)", name: "스킨\($0)") }
        let capped = SkinFavorites.menuEntries(skins: many, applied: "s10", favorites: [])
        expect("즐겨찾기가 없을 때 줄은 \(SkinFavorites.menuLimit)개까지, 적용 스킨은 맨 위", capped.count == SkinFavorites.menuLimit && capped.first == SkinMenuEntry(id: "s10", name: "스킨10", checked: true))
        let manyFav = SkinFavorites.menuEntries(skins: many, applied: "s1", favorites: many.map(\.id))
        expect("즐겨찾기가 있으면 상한 없이 즐겨찾기를 모두 보임", manyFav.count == many.count)

        d = fresh()
        let moved = SkinFavorites.migrateIfNeeded(applied: "fox", existing: Set(skins.map(\.id)), defaults: d)
        expect("이전: 비어 있으면 적용 스킨 하나를 즐겨찾기로 넣음", moved == "fox" && SkinFavorites.load(d) == ["fox"])
        SkinFavorites.remove("fox", defaults: d)
        expect("이전은 한 번만 돌아 비운 뒤 다시 채우지 않음", SkinFavorites.migrateIfNeeded(applied: "fox", existing: ["fox"], defaults: d) == nil && SkinFavorites.load(d).isEmpty)

        d = fresh()
        SkinFavorites.add("cat", defaults: d)
        expect("이전: 이미 즐겨찾기가 있으면 건드리지 않음", SkinFavorites.migrateIfNeeded(applied: "fox", existing: ["fox", "cat"], defaults: d) == nil && SkinFavorites.load(d) == ["cat"])

        d = fresh()
        expect("이전: 기본 스킨 적용 중이면 넣지 않음", SkinFavorites.migrateIfNeeded(applied: nil, existing: ["fox"], defaults: d) == nil && SkinFavorites.load(d).isEmpty)

        d = fresh()
        expect("이전: 적용 스킨이 없어졌으면 넣지 않음", SkinFavorites.migrateIfNeeded(applied: "gone", existing: ["fox"], defaults: d) == nil && SkinFavorites.load(d).isEmpty)

        print(failures == 0 ? "즐겨찾기 점검 통과" : "즐겨찾기 점검 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
