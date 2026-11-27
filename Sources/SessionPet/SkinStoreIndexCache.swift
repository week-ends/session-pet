import Foundation

/// 서명 검증을 통과한 상점 목록 원문과 서명을 디스크에 둔다. 다음에 창을 열 때 네트워크를 기다리지 않고 먼저 보이는 데 쓴다.
/// 읽을 때마다 서명을 다시 확인하고, 맞지 않거나 읽지 못하면 두 파일을 지운다.
struct SkinStoreIndexCache {
    /// 출처별 폴더를 담는 폴더.
    let root: URL
    /// 원문과 서명이 맞는지 확인하는 함수. 시험에서만 바꾼다.
    var verify: (SkinStoreSource, Data, String) -> Bool = { source, json, sig in
        SkinStoreKit.isValid(json: json, sig: sig, source: source)
    }

    static var live: SkinStoreIndexCache { SkinStoreIndexCache(root: root(environment: ProcessInfo.processInfo.environment)) }

    /// 캐시 폴더. 보통은 `Application Support/SessionPet/store-cache`이고,
    /// `SESSIONPET_TEST_HOOKS=1`과 `SESSIONPET_STORE_INDEX_CACHE`가 함께 있으면 그 경로다.
    static func root(environment: [String: String]) -> URL {
        if environment["SESSIONPET_TEST_HOOKS"] == "1", let path = environment["SESSIONPET_STORE_INDEX_CACHE"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SessionPet/store-cache", isDirectory: true)
    }

    func indexURL(_ source: SkinStoreSource) -> URL {
        root.appendingPathComponent(source.rawValue, isDirectory: true).appendingPathComponent("index.json")
    }

    func signatureURL(_ source: SkinStoreSource) -> URL {
        root.appendingPathComponent(source.rawValue, isDirectory: true).appendingPathComponent("index.json.sig")
    }

    /// 검증을 통과한 원문과 서명을 저장한다. 저장하지 못하면 false.
    @discardableResult
    func save(_ json: Data, signature: String, source: SkinStoreSource) -> Bool {
        do {
            try FileManager.default.createDirectory(at: indexURL(source).deletingLastPathComponent(), withIntermediateDirectories: true)
            try json.write(to: indexURL(source), options: .atomic)
            try Data(signature.utf8).write(to: signatureURL(source), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// 저장한 목록을 읽어 서명을 다시 확인하고 규격에 맞는 항목만 남겨 돌려준다.
    /// 파일이 없으면 nil이고, 크기 상한을 넘거나 서명이 맞지 않거나 읽지 못하면 두 파일을 지우고 nil이다.
    func load(_ source: SkinStoreSource) -> SkinStoreIndex? {
        let path = indexURL(source).path
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let size = attributes?[.size] as? Int ?? Int.max
        guard size <= source.indexLimit,
              let json = try? Data(contentsOf: indexURL(source)),
              let sig = try? String(contentsOf: signatureURL(source), encoding: .utf8),
              verify(source, json, sig) else {
            discard(source)
            return nil
        }
        var report = SkinStoreReport(feed: source.feedBase)
        SkinStoreKit.parse(index: json, source: source, into: &report)
        guard report.error == nil, let index = report.index else {
            discard(source)
            return nil
        }
        return index
    }

    /// 출처의 캐시 파일 두 개를 지운다.
    func discard(_ source: SkinStoreSource) {
        try? FileManager.default.removeItem(at: indexURL(source))
        try? FileManager.default.removeItem(at: signatureURL(source))
    }
}
