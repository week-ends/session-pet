import Foundation

/// 스킨 검색. 대소문자와 한글 자모 결합 방식 차이를 무시하고, 초성만 적어도 찾는다.
enum SkinSearch {
    /// 한글 음절의 초성(첫 자음) 19자.
    private static let initialTable: [Character] = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ")
    private static let compatJamoRange: ClosedRange<UInt32> = 0x3131...0x314E
    private static let conjoiningInitialRange: ClosedRange<UInt32> = 0x1100...0x1112
    static let maxTags = 10

    /// 검색어를 NFC로 맞추고 공백으로 나눈다. 단어를 모두 포함해야 찾은 것으로 본다. 조합용 초성 자모는 호환 자모로 바꿔 초성 검색과 같게 다룬다.
    static func terms(_ query: String) -> [String] {
        let nfc = query.precomposedStringWithCanonicalMapping.map { c -> Character in
            guard c.unicodeScalars.count == 1, let s = c.unicodeScalars.first, conjoiningInitialRange.contains(s.value) else { return c }
            return initialTable[Int(s.value - conjoiningInitialRange.lowerBound)]
        }
        return String(nfc).split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static func isInitialJamo(_ c: Character) -> Bool {
        guard c.unicodeScalars.count == 1, let s = c.unicodeScalars.first else { return false }
        return compatJamoRange.contains(s.value) && initialTable.contains(c)
    }

    /// 한글 음절이면 그 초성, 아니면 nil.
    static func initial(of c: Character) -> Character? {
        guard c.unicodeScalars.count == 1, let s = c.unicodeScalars.first, (0xAC00...0xD7A3).contains(s.value) else { return nil }
        return initialTable[Int((s.value - 0xAC00) / 588)]
    }

    /// 단어에 초성 낱자가 하나라도 있으면 true.
    static func hasInitial(_ term: String) -> Bool {
        term.contains(where: isInitialJamo)
    }

    /// `term`의 글자마다 `field`와 연속으로 맞는 자리가 있으면 true. 초성 낱자는 그 초성을 가진 음절과 맞는다.
    static func initialMatch(_ term: String, in field: String) -> Bool {
        let t = Array(term.precomposedStringWithCanonicalMapping.lowercased())
        let f = Array(field.precomposedStringWithCanonicalMapping.lowercased())
        guard !t.isEmpty, f.count >= t.count else { return false }
        for start in 0...(f.count - t.count) {
            var ok = true
            for i in 0..<t.count {
                let want = t[i]
                let have = f[start + i]
                if isInitialJamo(want) {
                    if initial(of: have) != want && have != want { ok = false; break }
                } else if want != have {
                    ok = false
                    break
                }
            }
            if ok { return true }
        }
        return false
    }

    /// 검색어가 비어 있거나, 모든 단어가 어느 한 칸에서 맞으면 true.
    /// `names`는 이름·제작자·태그처럼 초성 검색도 허용하는 칸이고, `texts`는 설명처럼 글자 그대로만 찾는 칸이다.
    static func matches(_ query: String, names: [String], texts: [String] = []) -> Bool {
        let all = terms(query)
        if all.isEmpty { return true }
        return all.allSatisfy { term in
            if hasInitial(term) {
                return names.contains { initialMatch(term, in: $0) }
            }
            let needle = term.precomposedStringWithCanonicalMapping
            return (names + texts).contains { $0.precomposedStringWithCanonicalMapping.localizedStandardContains(needle) }
        }
    }

    /// 스킨 항목이 검색어에 맞는지. 이름, 제작자, 태그, 버전 이름과 `characters`에서 찾은 캐릭터 이름을 초성 검색 칸으로 본다.
    static func matches(_ query: String, entry e: SkinStoreEntry, characters: [SkinStoreCharacter] = []) -> Bool {
        if terms(query).isEmpty { return true }
        let extra = [SkinCharacterKit.name(e.character, in: characters), e.version].compactMap { $0 }
        return matches(query, names: [e.name, e.author] + e.tags + extra, texts: [e.description])
    }

    static func tagKey(_ tag: String) -> String {
        tag.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// 자주 쓰인 순서로 태그 최대 `limit`개. 같은 횟수면 목록에서 먼저 나온 순서다. 대소문자와 결합 방식이 달라도 같은 태그로 센다.
    static func topTags(_ entries: [SkinStoreEntry], limit: Int = maxTags) -> [String] {
        var count: [String: Int] = [:]
        var label: [String: String] = [:]
        var order: [String] = []
        for e in entries {
            var seen = Set<String>()
            for raw in e.tags.map({ $0.trimmingCharacters(in: .whitespaces) }) where !raw.isEmpty {
                let key = tagKey(raw)
                guard seen.insert(key).inserted else { continue }
                if label[key] == nil {
                    label[key] = raw.precomposedStringWithCanonicalMapping
                    order.append(key)
                }
                count[key, default: 0] += 1
            }
        }
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        return order
            .sorted { a, b in
                let ca = count[a] ?? 0
                let cb = count[b] ?? 0
                return ca != cb ? ca > cb : (rank[a] ?? 0) < (rank[b] ?? 0)
            }
            .prefix(limit)
            .compactMap { label[$0] }
    }

    /// 검색어와 태그로 거른 목록. 순서는 그대로다.
    static func filter(_ entries: [SkinStoreEntry], query: String, tag: String?) -> [SkinStoreEntry] {
        let key = tag.map(tagKey)
        return entries.filter { e in
            (key == nil || e.tags.contains { tagKey($0) == key }) && matches(query, entry: e)
        }
    }
}
