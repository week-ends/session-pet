import Foundation

/// 공식 스킨이 가리키는 인물·캐릭터. 서명한 `index.json`의 `characters` 키에 들어 있다.
struct SkinStoreCharacter: Codable, Equatable, Hashable, Identifiable {
    var id: String
    var name: String
}

/// 캐릭터를 원소별로 읽는다. 형식이 틀리거나 id·이름 규칙에 맞지 않는 원소는 `value`가 nil이다.
struct SkinStoreLenientCharacter: Decodable {
    let value: SkinStoreCharacter?

    init(from decoder: Decoder) throws {
        guard let c = try? SkinStoreCharacter(from: decoder),
              SkinStoreKit.isValidId(c.id) else {
            value = nil
            return
        }
        let name = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
        value = name.isEmpty || name.count > SkinCharacterKit.maxNameLength ? nil : SkinStoreCharacter(id: c.id, name: name)
    }
}

enum SkinCharacterKit {
    static let maxCharacters = 300
    static let maxNameLength = 40
    static let maxVersionLength = 20

    /// 앱이 읽은 캐릭터 목록을 정리한다. 같은 id는 처음 것만 남기고 상한을 넘는 뒤쪽은 버린다.
    static func sanitize(_ list: [SkinStoreCharacter]) -> [SkinStoreCharacter] {
        var seen: Set<String> = []
        return Array(list.filter { seen.insert($0.id).inserted }.prefix(maxCharacters))
    }

    /// id로 찾은 캐릭터 이름. 목록에 없으면 nil.
    static func name(_ id: String?, in list: [SkinStoreCharacter]) -> String? {
        guard let id else { return nil }
        return list.first { $0.id == id }?.name
    }

    /// 버전 이름을 서버와 같은 규칙으로 고친다. 공백 여러 개는 하나로 줄이고 앞뒤 공백을 지운다. 비면 nil.
    static func normalizedVersion(_ raw: String) -> String? {
        let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    /// 상세 화면의 "캐릭터 · 버전" 줄. 목록에서 찾은 캐릭터 이름과 버전 이름을 " · "로 잇는다. 둘 다 없으면 nil.
    static func caption(for entry: SkinStoreEntry, in list: [SkinStoreCharacter]) -> String? {
        let parts = [name(entry.character, in: list), entry.version].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 같은 캐릭터를 가리키는 다른 스킨. 공식과 커뮤니티를 함께 보고, 자기 자신(출처와 id가 같은 항목)은 뺀다. 순서는 `all`을 따른다.
    static func otherVersions(of listing: SkinStoreListing, in all: [SkinStoreListing]) -> [SkinStoreListing] {
        guard let character = listing.entry.character else { return [] }
        return all.filter { $0.entry.character == character && $0.id != listing.id }
    }

    /// 다른 버전 칩에 쓰는 이름. 버전 이름이 없으면 "기본", 커뮤니티 스킨은 제작자를 붙인다.
    static func chipLabel(_ listing: SkinStoreListing) -> String {
        let base = listing.entry.version ?? "기본"
        return listing.source == .community ? "\(base) · \(listing.entry.author)" : base
    }

    /// 상점 도구용 엄격한 검사. 빈 목록, 형식 오류, id 규칙 위반, 중복 id, 빈 이름, 긴 이름이면 실패한다.
    static func validated(_ data: Data) throws -> [SkinStoreCharacter] {
        let list: [SkinStoreCharacter]
        do {
            list = try JSONDecoder().decode([SkinStoreCharacter].self, from: data)
        } catch {
            throw SkinStoreToolError("characters.json은 id, name이 있는 객체의 배열이어야 합니다 (\(error.localizedDescription))")
        }
        guard !list.isEmpty else { throw SkinStoreToolError("characters.json에 캐릭터가 없습니다") }
        guard list.count <= maxCharacters else { throw SkinStoreToolError("캐릭터 \(list.count)개가 상한 \(maxCharacters)개를 넘습니다") }
        var seen: Set<String> = []
        for (i, c) in list.enumerated() {
            let at = "characters.json \(i + 1)번째 캐릭터"
            guard SkinStoreKit.isValidId(c.id) else { throw SkinStoreToolError("\(at)의 id '\(c.id)'가 id 규칙(소문자 영문, 숫자, 하이픈, 40자 이하)에 맞지 않습니다") }
            guard seen.insert(c.id).inserted else { throw SkinStoreToolError("캐릭터 id '\(c.id)'가 두 번 나옵니다") }
            let name = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw SkinStoreToolError("캐릭터 '\(c.id)'의 이름이 비어 있습니다") }
            guard name.count <= maxNameLength else { throw SkinStoreToolError("캐릭터 '\(c.id)'의 이름이 \(maxNameLength)자를 넘습니다") }
        }
        return list
    }

    /// meta.json 한 항목의 `character`와 `version`을 엄격하게 읽는다. 캐릭터는 목록에 있어야 하고, 버전은 캐릭터가 있을 때만 1~20자로 쓴다.
    static func metaFields(id: String, character: Any?, version: Any?, characters: [SkinStoreCharacter]?) throws -> (String?, String?) {
        var outCharacter: String?
        if let character {
            guard let text = character as? String else { throw SkinStoreToolError("\(id)의 character는 문자열이어야 합니다") }
            guard let characters else { throw SkinStoreToolError("\(id)에 character가 있는데 characters.json을 주지 않았습니다") }
            guard characters.contains(where: { $0.id == text }) else { throw SkinStoreToolError("\(id)의 character '\(text)'가 characters.json에 없습니다") }
            outCharacter = text
        }
        var outVersion: String?
        if let version {
            guard let text = version as? String, let v = normalizedVersion(text) else { throw SkinStoreToolError("\(id)의 version은 비어 있지 않은 문자열이어야 합니다") }
            guard v.count <= maxVersionLength else { throw SkinStoreToolError("\(id)의 version '\(v)'가 \(maxVersionLength)자를 넘습니다") }
            guard outCharacter != nil else { throw SkinStoreToolError("\(id)에 version만 있고 character가 없습니다") }
            outVersion = v
        }
        return (outCharacter, outVersion)
    }
}
