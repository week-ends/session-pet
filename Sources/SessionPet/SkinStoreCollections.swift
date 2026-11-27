import Foundation

/// 상점 목록의 묶음 한 건. 여러 스킨을 한 번에 보여 주고 함께 받는 단위다.
struct SkinStoreCollection: Codable, Equatable, Hashable, Identifiable {
    var id: String
    var name: String
    var description: String
    /// 묶음에 든 스킨 id. 화면에 보이는 순서다.
    var skinIds: [String]
    /// 카드 맨 앞에 보일 스킨 id. 없거나 묶음에 없으면 첫 스킨을 쓴다.
    var coverSkinId: String?
}

extension SkinStoreCollection {
    private enum CodingKeys: String, CodingKey {
        case id, name, description, skinIds, coverSkinId
    }

    /// `description`과 `coverSkinId`가 없어도 읽는다.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        skinIds = try c.decode([String].self, forKey: .skinIds)
        coverSkinId = try c.decodeIfPresent(String.self, forKey: .coverSkinId)
    }
}

/// 목록의 묶음 배열을 원소 하나씩 읽는다. 형식이 틀린 원소는 nil로 남겨 나머지 묶음과 스킨 목록을 지킨다.
struct SkinStoreLenientCollection: Decodable {
    let value: SkinStoreCollection?

    init(from decoder: Decoder) throws {
        value = try? SkinStoreCollection(from: decoder)
    }
}

/// 묶음 하나의 받은 상태.
struct SkinCollectionProgress: Equatable {
    /// 목록에 있는 묶음 스킨 수.
    var total: Int
    /// 받은 스킨 수. 새 버전이 있는 스킨도 받은 것으로 센다.
    var received: Int
    /// 받을 수 있는데 아직 받지 않은 스킨 id. 묶음 순서다.
    var remaining: [String]
    /// 받지 않았고 앱 업데이트가 필요한 스킨 수.
    var needsNewerApp: Int

    var isComplete: Bool { total > 0 && received == total }
}

/// 묶음 정리, 검사, 받은 개수 계산. 화면, 상점 자산 만들기, 시험이 같은 함수를 쓴다.
enum SkinCollectionKit {
    static let maxCollections = 50
    static let maxSkinsPerCollection = 100
    /// 카드에 겹쳐 보일 미리보기 수 상한.
    static let coverCount = 4

    /// 앱이 목록에서 읽은 묶음을 정리한다.
    /// id 형식이 틀리거나 이름이 없거나 id가 겹치는 묶음은 빼고, 목록에 없는 스킨 id와 한 묶음 안에서 겹친 id는 지우고 경고를 남긴다.
    /// 남은 스킨이 없는 묶음은 빼고, 대표 스킨이 남은 스킨에 없으면 nil로 바꾼다.
    static func sanitize(_ raw: [SkinStoreCollection], skinIds: Set<String>) -> (kept: [SkinStoreCollection], warnings: [String]) {
        var kept: [SkinStoreCollection] = []
        var warnings: [String] = []
        var seen: Set<String> = []
        for (i, c) in raw.enumerated() {
            let label = c.id.isEmpty ? "#\(i + 1)" : c.id
            guard SkinStoreKit.isValidId(c.id) else { warnings.append("묶음 \(label): id 형식"); continue }
            guard !c.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { warnings.append("묶음 \(label): 이름 없음"); continue }
            guard seen.insert(c.id).inserted else { warnings.append("묶음 \(label): id 중복"); continue }
            guard kept.count < maxCollections else { warnings.append("묶음 \(label): 상한 \(maxCollections)개 초과"); continue }
            var ids: [String] = []
            for id in c.skinIds {
                if !skinIds.contains(id) {
                    warnings.append("묶음 \(label): 목록에 없는 스킨 \(id)")
                } else if ids.contains(id) {
                    warnings.append("묶음 \(label): 스킨 \(id) 중복")
                } else if ids.count < maxSkinsPerCollection {
                    ids.append(id)
                }
            }
            guard !ids.isEmpty else { warnings.append("묶음 \(label): 남은 스킨 없음"); continue }
            var out = c
            out.skinIds = ids
            if let cover = out.coverSkinId, !ids.contains(cover) { out.coverSkinId = nil }
            kept.append(out)
        }
        return (kept, warnings)
    }

    /// 상점 자산을 만들 때 쓰는 엄격한 검사. `skinIds`는 상점에 올릴 스킨 id다.
    /// 빈 id, 형식이 틀린 id, 겹치는 묶음 id, 빈 이름, 빈 스킨 목록, 한 묶음 안에서 겹친 스킨, 상점에 없는 스킨, 묶음에 없는 대표 스킨이면 오류다.
    static func validated(_ data: Data, skinIds: Set<String>) throws -> [SkinStoreCollection] {
        let list: [SkinStoreCollection]
        do {
            list = try JSONDecoder().decode([SkinStoreCollection].self, from: data)
        } catch {
            throw SkinStoreToolError("collections.json은 id, name, skinIds가 있는 객체의 배열이어야 합니다 (\(error.localizedDescription))")
        }
        guard list.count <= maxCollections else { throw SkinStoreToolError("묶음 \(list.count)개가 상한 \(maxCollections)개를 넘습니다") }
        var seen: Set<String> = []
        for (i, c) in list.enumerated() {
            let at = "collections.json \(i + 1)번째 묶음"
            guard !c.id.isEmpty else { throw SkinStoreToolError("\(at)의 id가 비어 있습니다") }
            guard SkinStoreKit.isValidId(c.id) else { throw SkinStoreToolError("\(at)의 id '\(c.id)'가 id 규칙(소문자 영문, 숫자, 하이픈, 40자 이하)에 맞지 않습니다") }
            guard seen.insert(c.id).inserted else { throw SkinStoreToolError("묶음 id '\(c.id)'가 두 번 나옵니다") }
            guard !c.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SkinStoreToolError("묶음 '\(c.id)'의 이름이 비어 있습니다") }
            guard !c.skinIds.isEmpty else { throw SkinStoreToolError("묶음 '\(c.id)'에 스킨이 없습니다") }
            guard c.skinIds.count <= maxSkinsPerCollection else { throw SkinStoreToolError("묶음 '\(c.id)'의 스킨 \(c.skinIds.count)개가 상한 \(maxSkinsPerCollection)개를 넘습니다") }
            var inCollection: Set<String> = []
            for id in c.skinIds {
                guard !id.isEmpty else { throw SkinStoreToolError("묶음 '\(c.id)'에 빈 스킨 id가 있습니다") }
                guard inCollection.insert(id).inserted else { throw SkinStoreToolError("묶음 '\(c.id)'에 스킨 '\(id)'가 두 번 나옵니다") }
                guard skinIds.contains(id) else { throw SkinStoreToolError("묶음 '\(c.id)'의 스킨 '\(id)'가 상점 스킨 파일에 없습니다") }
            }
            if let cover = c.coverSkinId, !c.skinIds.contains(cover) {
                throw SkinStoreToolError("묶음 '\(c.id)'의 대표 스킨 '\(cover)'가 skinIds에 없습니다")
            }
        }
        return list
    }

    /// 묶음에 든 스킨 항목. 묶음 순서를 따르고 목록에 없는 id는 건너뛴다.
    static func entries(of c: SkinStoreCollection, in entries: [SkinStoreEntry]) -> [SkinStoreEntry] {
        let byId = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return c.skinIds.compactMap { byId[$0] }
    }

    /// 카드에 겹쳐 보일 스킨. 대표 스킨이 맨 앞이고 나머지는 묶음 순서로 `coverCount`개까지다.
    static func coverEntries(of c: SkinStoreCollection, in entries: [SkinStoreEntry]) -> [SkinStoreEntry] {
        let list = self.entries(of: c, in: entries)
        guard let cover = c.coverSkinId, let first = list.first(where: { $0.id == cover }) else {
            return Array(list.prefix(coverCount))
        }
        return Array(([first] + list.filter { $0.id != cover }).prefix(coverCount))
    }

    /// 설치된 스킨으로 묶음의 받은 개수와 남은 스킨을 센다.
    static func progress(of c: SkinStoreCollection, entries: [SkinStoreEntry], installed: [SkinInfo],
                         source: SkinStoreSource = .official) -> SkinCollectionProgress {
        let list = self.entries(of: c, in: entries)
        var received = 0
        var remaining: [String] = []
        var tooNew = 0
        for e in list {
            let st = SkinStoreKit.status(of: e, installed: installed, source: source)
            if st.kind != .notInstalled {
                received += 1
            } else if st.needsNewerApp {
                tooNew += 1
            } else {
                remaining.append(e.id)
            }
        }
        return SkinCollectionProgress(total: list.count, received: received, remaining: remaining, needsNewerApp: tooNew)
    }

    /// 스킨 하나가 들어 있는 묶음. 목록 순서를 따른다.
    static func containing(_ skinId: String, in collections: [SkinStoreCollection]) -> [SkinStoreCollection] {
        collections.filter { $0.skinIds.contains(skinId) }
    }
}

/// 묶음 "모두 받기" 대기열. 대기열이 시작한 받기와 대기열 밖 받기를 합쳐 `maxConcurrent`개를 넘기지 않는다.
/// 네트워크와 디스크를 쓰지 않고 상태만 다룬다.
struct SkinBundleQueue: Equatable {
    static let maxConcurrent = 2

    /// 묶음 하나의 이번 받기 진행.
    struct Run: Equatable {
        var total: Int
        var done: Int
        var failed: [String]
        var active: Bool
    }

    private(set) var pending: [String] = []
    private(set) var running: Set<String> = []
    private(set) var failed: Set<String> = []
    private(set) var succeeded: Set<String> = []
    /// 묶음 id별 이번 받기 대상 스킨 id.
    private(set) var targets: [String: [String]] = [:]

    /// 기다리거나 받는 중이면 true.
    func contains(_ id: String) -> Bool { pending.contains(id) || running.contains(id) }

    /// 묶음의 대상 중 기다리거나 받는 중인 스킨이 있으면 true.
    func isActive(_ collection: String) -> Bool {
        (targets[collection] ?? []).contains { contains($0) }
    }

    /// 받는 중인 묶음 id.
    var activeCollections: Set<String> {
        Set(targets.keys.filter { isActive($0) })
    }

    /// 묶음의 남은 스킨을 대기열 끝에 넣는다. 이미 기다리거나 받는 중인 id는 다시 넣지 않는다.
    /// 그 묶음이 받는 중이 아니면 대상을 새로 정하고, 받는 중이면 대상에 더한다.
    mutating func enqueue(_ ids: [String], for collection: String) {
        var target = isActive(collection) ? (targets[collection] ?? []) : []
        for id in ids where !target.contains(id) { target.append(id) }
        targets[collection] = target
        for id in ids {
            failed.remove(id)
            succeeded.remove(id)
            if !contains(id) { pending.append(id) }
        }
    }

    /// 지금 시작할 스킨 id를 꺼낸다. `otherInFlight`는 대기열 밖에서 받는 중인 수다.
    mutating func next(otherInFlight: Int = 0) -> [String] {
        var out: [String] = []
        while !pending.isEmpty && running.count + otherInFlight < Self.maxConcurrent {
            let id = pending.removeFirst()
            running.insert(id)
            out.append(id)
        }
        return out
    }

    /// 받기가 끝난 스킨을 기록한다. 기다리던 스킨이 다른 경로로 먼저 끝나도 대기열에서 뺀다.
    /// 실패로 남은 스킨을 다른 경로로 받으면 실패에서 빼고 받은 것으로 센다. 그 밖의 id는 무시한다.
    mutating func finish(_ id: String, ok: Bool) {
        guard contains(id) else {
            if ok, failed.remove(id) != nil { succeeded.insert(id) }
            return
        }
        running.remove(id)
        pending.removeAll { $0 == id }
        if ok { succeeded.insert(id) } else { failed.insert(id) }
    }

    /// 묶음에서 실패한 스킨만 다시 대기열에 넣는다. 넣은 수를 돌려준다.
    @discardableResult
    mutating func retryFailed(for collection: String) -> Int {
        let ids = (targets[collection] ?? []).filter { failed.contains($0) }
        for id in ids {
            failed.remove(id)
            if !contains(id) { pending.append(id) }
        }
        return ids.count
    }

    /// 묶음의 이번 받기 진행. 받기를 시작한 적이 없으면 nil이다.
    func run(for collection: String) -> Run? {
        guard let target = targets[collection], !target.isEmpty else { return nil }
        return Run(total: target.count,
                   done: target.filter { succeeded.contains($0) }.count,
                   failed: target.filter { failed.contains($0) },
                   active: isActive(collection))
    }
}
