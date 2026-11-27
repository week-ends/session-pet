import Foundation

/// 스킨 관리 창 "내 스킨" 목록의 행 순서. 적용 중인 스킨이 맨 위, 이어서 즐겨찾기한 스킨이 즐겨찾기한 순서대로 오고 나머지는 받은 순서를 지킨다.
enum SkinListOrder {
    /// 기본 스킨 행의 id.
    static let baseId = ""

    /// 검색어에 맞는 행 id를 순서대로 돌려준다. 기본 스킨은 `baseId`이고 스킨 목록 앞에 둔다.
    /// 즐겨찾기(`favorites`, 먼저 한 것이 앞)에 든 행은 적용 중인 행 바로 아래에 즐겨찾기 순서대로 두고, 나머지는 기존 순서를 지킨다.
    /// 적용 중인 행(`applied`가 빈 문자열이면 기본 스킨)이 결과에 있으면 맨 앞에 한 번만 두고, 없으면 즐겨찾기부터 시작한다.
    static func rowIds(skins: [(id: String, name: String)], query: String, applied: String, favorites: [String] = []) -> [String] {
        var ids: [String] = []
        if SkinSearch.matches(query, names: ["기본 스킨"]) { ids.append(baseId) }
        ids += skins.filter { SkinSearch.matches(query, names: [$0.name, $0.id]) }.map(\.id)
        let present = Set(ids)
        var top: [String] = []
        if present.contains(applied) { top.append(applied) }
        for id in favorites where present.contains(id) && !top.contains(id) { top.append(id) }
        return top + ids.filter { !top.contains($0) }
    }
}

/// 스킨 목록 순서 점검(`--check-skin-order`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 저장소를 읽거나 쓰지 않고 가짜 목록으로만 확인한다. 즐겨찾기 정렬 규칙도 여기서 본다.
enum SkinListOrderCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ actual: Bool) {
            if !actual {
                failures += 1
                print("실패: \(name)")
            }
        }

        let skins: [(id: String, name: String)] = [
            (id: "cat", name: "고양이"), (id: "dog", name: "강아지"), (id: "fox", name: "여우"), (id: "bear", name: "고양이곰"),
        ]

        expect("기본 스킨 적용 시 기본 스킨이 첫 행", SkinListOrder.rowIds(skins: skins, query: "", applied: "") == ["", "cat", "dog", "fox", "bear"])
        expect("적용 스킨이 첫 행, 나머지는 기존 순서", SkinListOrder.rowIds(skins: skins, query: "", applied: "fox") == ["fox", "", "cat", "dog", "bear"])
        expect("이미 첫 스킨이어도 기본 스킨이 앞서지 않음", SkinListOrder.rowIds(skins: skins, query: "", applied: "cat") == ["cat", "", "dog", "fox", "bear"])
        expect("마지막 스킨도 첫 행", SkinListOrder.rowIds(skins: skins, query: "", applied: "bear").first == "bear")

        let before = SkinListOrder.rowIds(skins: skins, query: "", applied: "cat")
        let after = SkinListOrder.rowIds(skins: skins, query: "", applied: "dog")
        expect("적용을 바꾸면 이전 스킨은 원래 자리로 돌아감", before.first == "cat" && after == ["dog", "", "cat", "fox", "bear"])
        expect("적용을 바꾸면 새 스킨이 첫 행", after.first == "dog")
        expect("행 수와 구성은 그대로", Set(before) == Set(after) && before.count == after.count)

        expect("필터 결과에 적용 스킨이 있으면 첫 행", SkinListOrder.rowIds(skins: skins, query: "고양이", applied: "bear") == ["bear", "cat"])
        expect("초성 필터에서도 적용 스킨이 첫 행", SkinListOrder.rowIds(skins: skins, query: "ㄱㅇㅇ", applied: "bear") == ["bear", "cat"])
        expect("필터 결과에 적용 스킨이 없으면 기존 순서", SkinListOrder.rowIds(skins: skins, query: "고양이", applied: "fox") == ["cat", "bear"])
        expect("필터 결과가 없으면 빈 목록", SkinListOrder.rowIds(skins: skins, query: "없는이름", applied: "fox").isEmpty)
        expect("기본 스킨 적용 중 필터에서 기본 스킨이 걸리면 첫 행", SkinListOrder.rowIds(skins: skins, query: "기본", applied: "") == [""])
        expect("기본 스킨이 필터에서 빠지면 나머지는 기존 순서", SkinListOrder.rowIds(skins: skins, query: "여우", applied: "") == ["fox"])
        expect("목록에 없는 적용 id는 순서를 바꾸지 않음", SkinListOrder.rowIds(skins: skins, query: "", applied: "gone") == ["", "cat", "dog", "fox", "bear"])

        expect("즐겨찾기는 적용 스킨 아래에 즐겨찾기 순서대로", SkinListOrder.rowIds(skins: skins, query: "", applied: "fox", favorites: ["bear", "dog"]) == ["fox", "bear", "dog", "", "cat"])
        expect("적용 스킨이 즐겨찾기여도 한 번만 맨 위", SkinListOrder.rowIds(skins: skins, query: "", applied: "dog", favorites: ["bear", "dog"]) == ["dog", "bear", "", "cat", "fox"])
        expect("기본 스킨 적용 중이면 기본 스킨이 맨 위, 즐겨찾기가 그 아래", SkinListOrder.rowIds(skins: skins, query: "", applied: "", favorites: ["fox", "cat"]) == ["", "fox", "cat", "dog", "bear"])
        expect("즐겨찾기를 하나 더 하면 맨 뒤에 붙음", SkinListOrder.rowIds(skins: skins, query: "", applied: "fox", favorites: ["bear", "dog", "cat"]) == ["fox", "bear", "dog", "cat", ""])
        expect("해제하면 원래 자리로 돌아감", SkinListOrder.rowIds(skins: skins, query: "", applied: "fox", favorites: ["bear"]) == ["fox", "bear", "", "cat", "dog"])
        expect("즐겨찾기를 모두 해제하면 즐겨찾기 없을 때 순서와 같음", SkinListOrder.rowIds(skins: skins, query: "", applied: "fox", favorites: []) == ["fox", "", "cat", "dog", "bear"])
        expect("목록에 없는 즐겨찾기 id는 무시", SkinListOrder.rowIds(skins: skins, query: "", applied: "fox", favorites: ["ghost", "dog"]) == ["fox", "dog", "", "cat", "bear"])
        expect("필터 결과 안에서도 적용, 즐겨찾기 순서", SkinListOrder.rowIds(skins: skins, query: "고양이", applied: "cat", favorites: ["bear"]) == ["cat", "bear"])
        expect("필터에 걸리지 않은 즐겨찾기는 나오지 않음", SkinListOrder.rowIds(skins: skins, query: "고양이", applied: "fox", favorites: ["dog", "bear"]) == ["bear", "cat"])
        expect("기본 스킨을 즐겨찾기하면 즐겨찾기 순서에 따름", SkinListOrder.rowIds(skins: skins, query: "", applied: "fox", favorites: ["dog", ""]) == ["fox", "dog", "", "cat", "bear"])
        expect("즐겨찾기가 있어도 행 수와 구성은 그대로", Set(SkinListOrder.rowIds(skins: skins, query: "", applied: "fox", favorites: ["bear", "dog"])) == Set(before) && SkinListOrder.rowIds(skins: skins, query: "", applied: "fox", favorites: ["bear", "dog"]).count == before.count)

        print(failures == 0 ? "스킨 목록 순서 점검 통과" : "스킨 목록 순서 점검 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
