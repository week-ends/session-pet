import Foundation

/// 상점 목록의 `characters` 키와 스킨 항목의 `character`·`version`을 확인한다. `SESSIONPET_TEST_HOOKS=1 SessionPet --check-store-characters`.
enum SkinStoreCharactersCheck {
    private struct Legacy240Entry: Decodable {
        var id: String
        var name: String
        var author: String
        var description: String
        var file: String
        var sha256: String
        var size: Int
        var preview: String
        var previewSha256: String
        var tags: [String]
        var minAppVersion: String
        var animated: Bool?
    }

    private struct Legacy240Index: Decodable {
        var version: Int
        var publishedAt: String
        var skins: [Legacy240Entry]
        var kinds: [SkinStoreKind]?
    }

    static func run() -> Int32 {
        var failures = 0
        func expect(_ ok: Bool, _ name: String) {
            print("\(ok ? "통과" : "실패"): \(name)")
            if !ok { failures += 1 }
        }
        func entryJSON(_ id: String, extra: String = "") -> String {
            """
            {"id":"\(id)","name":"\(id)","author":"SessionPet","description":"","file":"\(id).zip","sha256":"00","size":1,"preview":"\(id).png","previewSha256":"00","tags":[],"minAppVersion":"2.2.0"\(extra)}
            """
        }
        func index(_ skins: [String], characters: String?) -> SkinStoreIndex? {
            let chars = characters.map { ",\"characters\":\($0)" } ?? ""
            let json = "{\"version\":1,\"publishedAt\":\"2026-11-21T00:00:00Z\",\"skins\":[\(skins.joined(separator: ","))]\(chars)}"
            return try? JSONDecoder().decode(SkinStoreIndex.self, from: Data(json.utf8))
        }

        print("== 캐릭터 목록 읽기 ==")
        let good = index([entryJSON("yoo-jaesuk", extra: ",\"character\":\"yoo-jaesuk\""),
                          entryJSON("muhan-sangsa-yoo", extra: ",\"character\":\"yoo-jaesuk\",\"version\":\"  무한상사 \"")],
                         characters: "[{\"id\":\"yoo-jaesuk\",\"name\":\"유재석\"},{\"id\":\"gil\",\"name\":\"길\"}]")
        expect(good?.characters?.map(\.id) == ["yoo-jaesuk", "gil"], "characters를 배열 순서대로 읽음")
        expect(good?.unreadableCharacters == 0, "읽지 못한 캐릭터 0개")
        expect(good?.skins.map(\.character) == ["yoo-jaesuk", "yoo-jaesuk"], "스킨 항목의 character를 읽음")
        expect(good?.skins.map(\.version) == [nil, "무한상사"], "기본 버전은 nil, 버전 이름은 앞뒤 공백을 지워 읽음")
        expect(SkinCharacterKit.name("yoo-jaesuk", in: good?.characters ?? []) == "유재석", "id로 캐릭터 이름을 찾음")
        let none = index([entryJSON("a")], characters: nil)
        expect(none != nil && none?.characters == nil && none?.skins.first?.character == nil, "characters 키가 없는 목록도 읽음")

        print("== 깨진 데이터 ==")
        let mixed = index([entryJSON("a")], characters: "[{\"id\":\"ok\",\"name\":\"좋음\"},{\"id\":\"Bad Id\",\"name\":\"x\"},{\"id\":\"no-name\"},7,{\"id\":\"ok\",\"name\":\"중복\"},{\"id\":\"blank\",\"name\":\"  \"}]")
        expect(mixed?.characters?.map(\.id) == ["ok"], "형식이 틀린 원소와 중복 id를 버리고 나머지를 읽음")
        expect(mixed?.unreadableCharacters == 4, "읽지 못한 원소 4개를 셈(중복은 셈에서 뺌): \(mixed?.unreadableCharacters ?? -1)")
        let wrongType = index([entryJSON("a")], characters: "{\"id\":\"ok\"}")
        expect(wrongType?.skins.count == 1 && wrongType?.characters == [] && wrongType?.unreadableCharacters == 1, "characters가 배열이 아니면 빈 목록으로 두고 스킨은 읽음")
        let badFields = index([entryJSON("a", extra: ",\"character\":5,\"version\":[1]"),
                               entryJSON("b", extra: ",\"character\":\"Not Valid\",\"version\":\"123456789012345678901\""),
                               entryJSON("c", extra: ",\"character\":\"c\",\"version\":\"   \"")], characters: nil)
        expect(badFields?.skins.count == 3, "character·version 형식이 틀려도 항목은 읽음")
        expect(badFields?.skins.allSatisfy { $0.character == nil || $0.character == "c" } == true, "숫자나 id 규칙에 맞지 않는 character는 nil")
        expect(badFields?.skins.allSatisfy { $0.version == nil } == true, "배열, 21자, 공백뿐인 version은 nil")

        print("== 검색 ==")
        let names = [SkinStoreCharacter(id: "yoo-jaesuk", name: "유재석"), SkinStoreCharacter(id: "gil", name: "길")]
        func entry(_ id: String, name: String, character: String?, version: String? = nil, tags: [String] = [], description: String = "") -> SkinStoreEntry {
            SkinStoreEntry(id: id, name: name, author: "SessionPet", description: description, file: "\(id).zip", sha256: "00", size: 1,
                           preview: "\(id).png", previewSha256: "00", tags: tags, minAppVersion: "2.2.0", character: character, version: version)
        }
        let yoo = entry("muhan-sangsa-yoo", name: "무한상사 대리", character: "yoo-jaesuk", version: "무한상사")
        let alias = entry("meme", name: "메기", character: nil)
        expect(SkinSearch.matches("유재석", entry: yoo, characters: names), "스킨 이름에 없어도 캐릭터 이름 '유재석'으로 찾음")
        expect(!SkinSearch.matches("유재석", entry: yoo), "캐릭터 목록이 없으면 이름에 없는 캐릭터 이름으로는 찾지 못함")
        expect(SkinSearch.matches("ㅇㅈㅅ", entry: yoo, characters: names), "캐릭터 이름 초성 'ㅇㅈㅅ'으로 찾음")
        expect(SkinSearch.matches("무한상사 유재석", entry: yoo, characters: names), "버전 이름과 캐릭터 이름을 함께 적어도 찾음")
        expect(SkinSearch.matches("무한상사", entry: entry("x", name: "엑스", character: "yoo-jaesuk", version: "무한상사"), characters: []), "버전 이름으로 찾음")
        expect(!SkinSearch.matches("유재석", entry: alias, characters: names), "캐릭터가 없는 스킨은 캐릭터 이름으로 걸리지 않음")
        expect(SkinSearch.matches("", entry: alias, characters: names), "빈 검색어는 모두 맞음")
        let browseSample = [yoo, alias].map { SkinStoreListing(source: .official, entry: $0) }
        let gotBrowse = MainActor.assumeIsolated { () -> [String] in
            let browse = SkinStoreBrowse()
            browse.setCharacters(names)
            browse.query = "유재석"
            return browse.visible(browseSample).map(\.entry.id)
        }
        expect(gotBrowse == ["muhan-sangsa-yoo"], "상점 목록 거르기가 캐릭터 이름 검색을 따름: \(gotBrowse)")

        print("== 다른 버전 묶기 ==")
        let base = entry("yoo-jaesuk", name: "유재석", character: "yoo-jaesuk")
        let gil = entry("gil", name: "길", character: "gil")
        let community = entry("yoo-fan", name: "유재석 팬메이드", character: "yoo-jaesuk", version: "팬메이드")
        let sameIdCommunity = entry("yoo-jaesuk", name: "내 유재석", character: "yoo-jaesuk", version: "내 버전")
        let all = [base, yoo, gil, alias].map { SkinStoreListing(source: .official, entry: $0) }
            + [community, sameIdCommunity].map { SkinStoreListing(source: .community, entry: $0) }
        func others(_ source: SkinStoreSource, _ e: SkinStoreEntry) -> [String] {
            SkinCharacterKit.otherVersions(of: SkinStoreListing(source: source, entry: e), in: all).map(\.id)
        }
        expect(others(.official, yoo) == ["official:yoo-jaesuk", "community:yoo-fan", "community:yoo-jaesuk"], "무한상사 유재석의 다른 버전은 공식 기본, 커뮤니티 둘: \(others(.official, yoo))")
        expect(others(.official, base) == ["official:muhan-sangsa-yoo", "community:yoo-fan", "community:yoo-jaesuk"], "공식 유재석의 다른 버전은 무한상사와 커뮤니티 둘, 자기 자신은 뺌: \(others(.official, base))")
        expect(others(.community, sameIdCommunity) == ["official:yoo-jaesuk", "official:muhan-sangsa-yoo", "community:yoo-fan"], "id가 같아도 출처가 다르면 다른 스킨으로 보고 자기 자신만 뺌: \(others(.community, sameIdCommunity))")
        expect(others(.official, gil).isEmpty, "같은 캐릭터 스킨이 자기뿐이면 비어 있어 줄을 숨김")
        expect(others(.official, alias).isEmpty, "캐릭터가 없는 스킨은 다른 버전이 없음")
        expect(SkinCharacterKit.caption(for: yoo, in: names) == "유재석 · 무한상사", "캐릭터 · 버전 줄: \(SkinCharacterKit.caption(for: yoo, in: names) ?? "-")")
        expect(SkinCharacterKit.caption(for: base, in: names) == "유재석", "기본 버전은 캐릭터 이름만 보임")
        expect(SkinCharacterKit.caption(for: alias, in: names) == nil, "캐릭터와 버전이 없으면 줄을 숨김")
        expect(SkinCharacterKit.caption(for: yoo, in: []) == "무한상사", "캐릭터 목록이 없으면 버전만 보임")
        expect(SkinCharacterKit.chipLabel(SkinStoreListing(source: .official, entry: base)) == "기본" && SkinCharacterKit.chipLabel(SkinStoreListing(source: .official, entry: yoo)) == "무한상사", "공식 칩 이름은 버전, 버전이 없으면 기본")
        expect(SkinCharacterKit.chipLabel(SkinStoreListing(source: .community, entry: community)) == "팬메이드 · SessionPet", "커뮤니티 칩 이름에는 제작자를 붙임")

        print("== 이전 앱 호환 ==")
        var made = SkinStoreIndex(version: 1, publishedAt: "2026-11-21T00:00:00Z", skins: [
            SkinStoreEntry(id: "muhan-sangsa-yoo", name: "유재석 (무한상사)", author: "SessionPet", description: "", file: "m.zip", sha256: "00", size: 1,
                           preview: "m.png", previewSha256: "00", tags: ["무한도전"], minAppVersion: "2.2.0", animated: true,
                           character: "yoo-jaesuk", version: "무한상사"),
            SkinStoreEntry(id: "pikachu", name: "피카츄", author: "SessionPet", description: "", file: "p.zip", sha256: "00", size: 1,
                           preview: "p.png", previewSha256: "00", tags: [], minAppVersion: "2.2.0")])
        made.characters = [SkinStoreCharacter(id: "yoo-jaesuk", name: "유재석")]
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let data = (try? enc.encode(made)) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        expect(text.contains("\"characters\":[") && text.contains("\"version\":\"무한상사\"") && text.contains("\"character\":\"yoo-jaesuk\""), "새 목록에 characters와 항목의 character·version을 씀")
        expect(!text.contains("unreadableCharacters"), "읽지 못한 수는 목록에 쓰지 않음")
        let pikachuJSON = text.components(separatedBy: "\"id\":\"pikachu\"").first.map { _ in true } ?? false
        expect(pikachuJSON && text.components(separatedBy: "\"character\"").count == 2, "character가 없는 항목에는 키를 쓰지 않음")
        expect(made.version == 1, "목록 형식 버전은 1 그대로")
        let legacy = try? JSONDecoder().decode(Legacy240Index.self, from: data)
        expect(legacy?.skins.map(\.id) == ["muhan-sangsa-yoo", "pikachu"] && legacy?.skins.first?.animated == true, "2.4.0 구조로 읽어도 모르는 키를 무시하고 스킨을 모두 읽음")
        let back = try? JSONDecoder().decode(SkinStoreIndex.self, from: data)
        expect(back?.characters == made.characters && back?.skins == made.skins, "새 앱이 다시 읽으면 같은 값")

        print("== 상점 도구 검사 ==")
        func throwsTool(_ body: () throws -> Void) -> Bool { (try? body()) == nil }
        expect(!throwsTool { _ = try SkinCharacterKit.validated(Data("[{\"id\":\"yoo-jaesuk\",\"name\":\"유재석\"}]".utf8)) }, "올바른 characters.json은 통과")
        expect(throwsTool { _ = try SkinCharacterKit.validated(Data("[]".utf8)) }, "빈 목록은 실패")
        expect(throwsTool { _ = try SkinCharacterKit.validated(Data("[{\"id\":\"a\",\"name\":\"가\"},{\"id\":\"a\",\"name\":\"나\"}]".utf8)) }, "중복 id는 실패")
        expect(throwsTool { _ = try SkinCharacterKit.validated(Data("[{\"id\":\"A b\",\"name\":\"가\"}]".utf8)) }, "id 규칙 위반은 실패")
        expect(throwsTool { _ = try SkinCharacterKit.validated(Data("[{\"id\":\"a\",\"name\":\" \"}]".utf8)) }, "빈 이름은 실패")
        let list = [SkinStoreCharacter(id: "yoo-jaesuk", name: "유재석")]
        expect((try? SkinCharacterKit.metaFields(id: "s", character: "yoo-jaesuk", version: " 무한  상사 ", characters: list)).map { $0.0 == "yoo-jaesuk" && $0.1 == "무한 상사" } == true, "meta의 character·version을 읽고 공백을 줄임")
        expect(throwsTool { _ = try SkinCharacterKit.metaFields(id: "s", character: "nobody", version: nil, characters: list) }, "목록에 없는 character는 실패")
        expect(throwsTool { _ = try SkinCharacterKit.metaFields(id: "s", character: "yoo-jaesuk", version: nil, characters: nil) }, "characters.json 없이 character를 쓰면 실패")
        expect(throwsTool { _ = try SkinCharacterKit.metaFields(id: "s", character: "yoo-jaesuk", version: String(repeating: "가", count: 21), characters: list) }, "21자 version은 실패")
        expect(throwsTool { _ = try SkinCharacterKit.metaFields(id: "s", character: nil, version: "무한상사", characters: list) }, "character 없이 version만 있으면 실패")
        expect((try? SkinCharacterKit.metaFields(id: "s", character: nil, version: nil, characters: nil)).map { $0.0 == nil && $0.1 == nil } == true, "둘 다 없으면 통과")

        print(failures == 0 ? "통과: 상점 캐릭터 점검" : "실패: \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
