import Foundation

/// 상점 종류 한 건. 필터 메뉴의 "종류" 한 줄이며, 대상 태그 중 하나라도 가진 스킨이 그 종류에 속한다.
struct SkinStoreKind: Codable, Equatable, Hashable, Identifiable {
    var id: String
    var name: String
    /// 종류에 속하는 스킨의 태그. 목록에서 앞쪽이 대표 태그다.
    var tags: [String]
}

/// 목록의 종류 배열을 원소 하나씩 읽는다. 형식이 틀린 원소는 nil로 남겨 나머지 종류와 스킨 목록을 지킨다.
struct SkinStoreLenientKind: Decodable {
    let value: SkinStoreKind?

    init(from decoder: Decoder) throws {
        value = try? SkinStoreKind(from: decoder)
    }
}

/// 종류 정리, 검사, 판정. 화면, 상점 자산 만들기, 시험이 같은 함수를 쓴다.
enum SkinKindKit {
    static let maxKinds = 30
    static let maxTagsPerKind = 10
    static let maxNameLength = 20
    /// 지금 보이는 목록에서 이 수 이상의 스킨이 속해야 메뉴에 나온다.
    static let minUses = 3

    /// 목록에 종류가 없거나 읽지 못할 때 쓰는 기본 종류. `store-src/kinds.json`과 같은 내용이다.
    static let fallback: [SkinStoreKind] = [
        SkinStoreKind(id: "character", name: "캐릭터", tags: ["캐릭터"]),
        SkinStoreKind(id: "sanrio", name: "산리오", tags: ["산리오"]),
        SkinStoreKind(id: "baseball", name: "야구 마스코트", tags: ["야구", "KBO"]),
        SkinStoreKind(id: "celebrity", name: "연예인", tags: ["연예인"]),
        SkinStoreKind(id: "infinite-challenge", name: "무한도전", tags: ["무한도전"]),
        SkinStoreKind(id: "idol", name: "아이돌", tags: ["아이돌"]),
        SkinStoreKind(id: "broadcaster", name: "방송인", tags: ["방송인"]),
        SkinStoreKind(id: "animal", name: "동물", tags: ["동물"]),
        SkinStoreKind(id: "meme", name: "밈", tags: ["밈"]),
    ]

    private static func key(_ tag: String) -> String {
        SkinSearch.tagKey(tag.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 앱이 목록에서 읽은 종류를 정리한다.
    /// id 형식이 틀리거나 id가 겹치거나 이름이 비었거나 태그가 없는 종류는 빼고, 이름과 태그 길이·수는 상한까지만 남긴다.
    static func sanitize(_ raw: [SkinStoreKind]) -> [SkinStoreKind] {
        var seen: Set<String> = []
        var out: [SkinStoreKind] = []
        for kind in raw {
            guard out.count < maxKinds, SkinStoreKit.isValidId(kind.id), seen.insert(kind.id).inserted else { continue }
            let name = kind.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            var tagKeys: Set<String> = []
            var tags: [String] = []
            for tag in kind.tags {
                let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || !tagKeys.insert(SkinSearch.tagKey(trimmed)).inserted || tags.count >= maxTagsPerKind { continue }
                tags.append(trimmed)
            }
            guard !tags.isEmpty else { continue }
            out.append(SkinStoreKind(id: kind.id, name: String(name.prefix(maxNameLength)), tags: tags))
        }
        return out
    }

    /// 화면이 쓸 종류 목록. 목록에 종류가 없거나 정리 뒤 비면 기본 종류다.
    static func catalog(from kinds: [SkinStoreKind]?) -> [SkinStoreKind] {
        guard let kinds, !kinds.isEmpty else { return fallback }
        return kinds
    }

    /// 상점 자산을 만들 때 쓰는 엄격한 검사. 형식이 틀린 종류가 하나라도 있으면 오류다.
    static func validated(_ data: Data) throws -> [SkinStoreKind] {
        let list: [SkinStoreKind]
        do {
            list = try JSONDecoder().decode([SkinStoreKind].self, from: data)
        } catch {
            throw SkinStoreToolError("kinds.json은 id, name, tags가 있는 객체의 배열이어야 합니다 (\(error.localizedDescription))")
        }
        guard !list.isEmpty else { throw SkinStoreToolError("kinds.json에 종류가 없습니다") }
        guard list.count <= maxKinds else { throw SkinStoreToolError("종류 \(list.count)개가 상한 \(maxKinds)개를 넘습니다") }
        var seen: Set<String> = []
        for (i, kind) in list.enumerated() {
            let at = "kinds.json \(i + 1)번째 종류"
            guard !kind.id.isEmpty else { throw SkinStoreToolError("\(at)의 id가 비어 있습니다") }
            guard SkinStoreKit.isValidId(kind.id) else { throw SkinStoreToolError("\(at)의 id '\(kind.id)'가 id 규칙(소문자 영문, 숫자, 하이픈, 40자 이하)에 맞지 않습니다") }
            guard seen.insert(kind.id).inserted else { throw SkinStoreToolError("종류 id '\(kind.id)'가 두 번 나옵니다") }
            let name = kind.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw SkinStoreToolError("종류 '\(kind.id)'의 이름이 비어 있습니다") }
            guard name.count <= maxNameLength else { throw SkinStoreToolError("종류 '\(kind.id)'의 이름이 \(maxNameLength)자를 넘습니다") }
            guard !kind.tags.isEmpty else { throw SkinStoreToolError("종류 '\(kind.id)'에 태그가 없습니다") }
            guard kind.tags.count <= maxTagsPerKind else { throw SkinStoreToolError("종류 '\(kind.id)'의 태그 \(kind.tags.count)개가 상한 \(maxTagsPerKind)개를 넘습니다") }
            var tagKeys: Set<String> = []
            for tag in kind.tags {
                guard !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SkinStoreToolError("종류 '\(kind.id)'에 빈 태그가 있습니다") }
                guard tagKeys.insert(key(tag)).inserted else { throw SkinStoreToolError("종류 '\(kind.id)'에 태그 '\(tag)'가 두 번 나옵니다") }
            }
        }
        return list
    }

    /// 스킨이 그 종류에 속하면 true. 종류의 태그 중 하나라도 스킨 태그에 있으면 속한다.
    static func matches(_ entry: SkinStoreEntry, kind: SkinStoreKind) -> Bool {
        let wanted = Set(kind.tags.map(key))
        return entry.tags.contains { wanted.contains(key($0)) }
    }

    /// `entries` 중 `minUses`개 이상 스킨이 속한 종류. `catalog` 순서를 따른다.
    static func available(in entries: [SkinStoreEntry], catalog: [SkinStoreKind]) -> [SkinStoreKind] {
        catalog.filter { kind in entries.filter { matches($0, kind: kind) }.count >= minUses }
    }

    /// 저장된 선택값으로 종류를 찾는다. id를 먼저 보고, 없으면 이름으로 본다(이전 앱이 이름을 저장했다).
    static func resolve(_ stored: String?, in catalog: [SkinStoreKind]) -> SkinStoreKind? {
        guard let stored else { return nil }
        return catalog.first { $0.id == stored } ?? catalog.first { $0.name == stored }
    }

    /// 태그 칩 하나를 눌렀을 때 함께 맞는 것으로 보는 태그 키. 태그가 둘 이상인 종류에 든 태그는 그 종류의 태그 전부다.
    static func tagKeys(for tag: String, in catalog: [SkinStoreKind]) -> Set<String> {
        let own = key(tag)
        var keys: Set<String> = [own]
        for kind in catalog where kind.tags.count > 1 && kind.tags.contains(where: { key($0) == own }) {
            keys.formUnion(kind.tags.map(key))
        }
        return keys
    }

    /// 태그 칩 목록. 종류 하나에 속한 같은 뜻의 태그는 그 종류의 대표 태그 칩 하나로 합친다.
    static func chips(_ entries: [SkinStoreEntry], catalog: [SkinStoreKind], limit: Int = SkinSearch.maxTags) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for tag in SkinSearch.topTags(entries, limit: Int.max) {
            let own = key(tag)
            let lead = catalog.first { $0.tags.count > 1 && $0.tags.contains(where: { key($0) == own }) }?.tags.first
            let shown = lead.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping } ?? tag
            guard seen.insert(key(shown)).inserted else { continue }
            out.append(shown)
            if out.count == limit { break }
        }
        return out
    }
}
