import AppKit
import CryptoKit
import Foundation

/// 스킨 상점 목록의 스킨 한 건.
struct SkinStoreEntry: Codable, Equatable, Identifiable {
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
    /// 움직이는 스킨이면 true. 목록에 없으면 nil이다. 이 필드가 없는 이전 앱도 같은 목록을 읽는다.
    var animated: Bool? = nil
    /// 이 스킨이 가리키는 캐릭터 id(`SkinStoreIndex.characters`). 없거나 형식이 틀리면 nil이다.
    var character: String? = nil
    /// 같은 캐릭터의 다른 스킨과 구별하는 버전 이름(예: 무한상사). 기본 버전이면 nil이다.
    var version: String? = nil
    /// 커뮤니티 스킨을 올린 시각(ISO 8601, UTC). 공식 목록과 이 키가 없는 목록은 nil이다.
    var createdAt: String? = nil

    private enum CodingKeys: String, CodingKey {
        case id, name, author, description, file, sha256, size, preview, previewSha256, tags, minAppVersion, animated, character, version, createdAt
    }
}

extension SkinStoreEntry {
    /// `character`와 `version`은 형식이 틀려도 그 필드만 버리고 항목은 읽는다.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        author = try c.decode(String.self, forKey: .author)
        description = try c.decode(String.self, forKey: .description)
        file = try c.decode(String.self, forKey: .file)
        sha256 = try c.decode(String.self, forKey: .sha256)
        size = try c.decode(Int.self, forKey: .size)
        preview = try c.decode(String.self, forKey: .preview)
        previewSha256 = try c.decode(String.self, forKey: .previewSha256)
        tags = try c.decode([String].self, forKey: .tags)
        minAppVersion = try c.decode(String.self, forKey: .minAppVersion)
        animated = try c.decodeIfPresent(Bool.self, forKey: .animated)
        let ch = (try? c.decodeIfPresent(String.self, forKey: .character)) ?? nil
        character = ch.flatMap { SkinStoreKit.isValidId($0) ? $0 : nil }
        let v = ((try? c.decodeIfPresent(String.self, forKey: .version)) ?? nil).flatMap(SkinCharacterKit.normalizedVersion)
        version = v.flatMap { $0.count <= SkinCharacterKit.maxVersionLength ? $0 : nil }
        createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? nil
    }
}

/// 스킨 상점 `index.json` 형식. 바이트 그대로 Ed25519 서명한 `index.json.sig`(base64)가 짝이다.
struct SkinStoreIndex: Codable {
    var version: Int
    var publishedAt: String
    var skins: [SkinStoreEntry]
    /// 묶음. 이 키가 없는 목록도 읽고, 이 키를 모르는 이전 앱은 무시한다.
    var collections: [SkinStoreCollection]? = nil
    /// 형식이 틀려 읽지 못한 묶음 수. 목록 파일에 쓰지 않는다.
    var unreadableCollections = 0
    /// 필터 메뉴의 종류 정의. 이 키가 없는 목록도 읽고, 이 키를 모르는 이전 앱은 무시한다.
    var kinds: [SkinStoreKind]? = nil
    /// 형식이 틀려 읽지 못한 종류 수. 목록 파일에 쓰지 않는다.
    var unreadableKinds = 0
    /// 공식 스킨이 가리키는 캐릭터 목록. 이 키가 없는 목록도 읽고, 이 키를 모르는 이전 앱은 무시한다.
    var characters: [SkinStoreCharacter]? = nil
    /// 형식이 틀려 읽지 못한 캐릭터 수. 목록 파일에 쓰지 않는다.
    var unreadableCharacters = 0
    /// 운영자가 추천한 커뮤니티 스킨 id. 최근 추천 순이다. 이 키가 없는 목록도 읽고, 이 키를 모르는 이전 앱은 무시한다.
    var featured: [String]? = nil

    private enum CodingKeys: String, CodingKey {
        case version, publishedAt, skins, collections, kinds, characters, featured
    }
}

extension SkinStoreIndex {
    /// 묶음과 종류는 원소별로 읽어, 형식이 틀린 원소가 있어도 스킨 목록과 나머지를 읽는다.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        publishedAt = try c.decode(String.self, forKey: .publishedAt)
        skins = try c.decode([SkinStoreEntry].self, forKey: .skins)
        featured = (try? c.decodeIfPresent([String].self, forKey: .featured)) ?? nil
        if c.contains(.characters) {
            if let items = try? c.decode([SkinStoreLenientCharacter].self, forKey: .characters) {
                let read = items.compactMap(\.value)
                characters = SkinCharacterKit.sanitize(read)
                unreadableCharacters = items.count - read.count
            } else {
                characters = []
                unreadableCharacters = 1
            }
        }
        if c.contains(.kinds) {
            if let items = try? c.decode([SkinStoreLenientKind].self, forKey: .kinds) {
                let read = items.compactMap(\.value)
                kinds = read
                unreadableKinds = items.count - read.count
            } else {
                kinds = []
                unreadableKinds = 1
            }
        }
        guard c.contains(.collections) else { return }
        if let items = try? c.decode([SkinStoreLenientCollection].self, forKey: .collections) {
            let read = items.compactMap(\.value)
            collections = read
            unreadableCollections = items.count - read.count
        } else {
            collections = []
            unreadableCollections = 1
        }
    }
}

/// 목록을 한 번 받은 결과.
struct SkinStoreReport {
    var feed: URL
    /// 서명 검증 결과. 서명을 확인하기 전에 실패했으면 nil이다.
    var signatureValid: Bool?
    var index: SkinStoreIndex?
    /// 형식이 맞지 않아 뺀 스킨의 id 또는 위치.
    var skipped: [String] = []
    /// 묶음을 정리하며 빼거나 고친 내용.
    var collectionWarnings: [String] = []
    var error: OnlineCheckError?
    /// 서명을 확인한 출처. `index.json` 응답 헤더면 "헤더", 별도 요청이면 ".sig"다. 서명을 확인하기 전에 실패했으면 nil이다.
    var signatureSource: String?
    /// 서명이 맞지 않아 한 번 다시 받았으면 true.
    var retried = false
    /// 서명이 끝내 맞지 않을 때 대신 보여 줄 직전 검증 통과 목록. 없으면 nil이다.
    var lastVerified: SkinStoreIndex?
    /// 서명 검증을 통과한 목록 원문. 디스크 캐시에 저장할 때 쓴다.
    var rawIndex: Data?
    /// `rawIndex`의 서명(base64).
    var rawSignature: String?
}

/// 출처별로 마지막에 서명 검증을 통과한 목록. 메모리에만 둔다.
private final class VerifiedIndexCache: @unchecked Sendable {
    private let lock = NSLock()
    private var indexes: [SkinStoreSource: SkinStoreIndex] = [:]

    func get(_ source: SkinStoreSource) -> SkinStoreIndex? {
        lock.lock()
        defer { lock.unlock() }
        return indexes[source]
    }

    func set(_ index: SkinStoreIndex, for source: SkinStoreSource) {
        lock.lock()
        defer { lock.unlock() }
        indexes[source] = index
    }
}

/// 상점 스킨의 설치 상태.
struct SkinStoreStatus: Equatable {
    enum Kind: Equatable {
        case notInstalled
        case installed
        case updatable
    }

    var kind: Kind
    /// 설치된 스킨 폴더 이름.
    var installedId: String?
    /// 이 앱 버전으로는 받을 수 없는 스킨이면 true.
    var needsNewerApp: Bool
}

/// 스킨 상점 목록과 스킨 파일을 받아 검증한다. 주소 허용 규칙과 서명 키는 앱 업데이트와 같다.
enum SkinStoreKit {
    static let defaultFeed = "https://github.com/week-ends/session-pet-skins/releases/download/skins/"
    static let indexVersion = 1
    static let maxSkinBytes = 20 * 1024 * 1024
    static let maxPreviewBytes = 2 * 1024 * 1024
    static let maxEntries = 500
    static let maxIndexBytes = 1024 * 1024
    static let skinTimeout: TimeInterval = 120
    /// `index.json` 응답에 같은 본문의 서명(base64)을 싣는 헤더. 커뮤니티 서버가 보낸다.
    static let signatureHeader = "X-SessionPet-Signature"
    /// 커뮤니티 목록의 서명이 맞지 않을 때 다시 받기 전에 기다리는 시간.
    static let signatureRetryDelay: TimeInterval = 3
    private static let verifiedCache = VerifiedIndexCache()
    static let skinExtension = SkinStore.fileExtension
    static let previewExtension = "png"

    /// 목록 주소의 기준 폴더. 환경변수 `SESSIONPET_SKIN_STORE`가 있으면 그 주소를 쓴다.
    static var feedBase: URL {
        if let s = ProcessInfo.processInfo.environment["SESSIONPET_SKIN_STORE"], !s.isEmpty,
           let u = URL(string: s.hasSuffix("/") ? s : s + "/") {
            return u
        }
        return URL(string: defaultFeed)!
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 소문자 영문, 숫자, 하이픈으로 된 id.
    static func isValidId(_ id: String) -> Bool {
        id.range(of: #"^[a-z0-9]+(-[a-z0-9]+)*$"#, options: .regularExpression) != nil && id.count <= 40
    }

    /// 경로 구분자 없는 ASCII 파일 이름이고 확장자가 맞으면 true. 받을 주소가 다른 경로를 가리키지 못하게 막는다.
    static func isValidAssetName(_ name: String, ext: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
            && name.count <= 80 && name.hasSuffix("." + ext) && !name.contains("..")
    }

    static func isValidSha256(_ s: String) -> Bool {
        s.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil
    }

    static func isValidVersion(_ s: String) -> Bool {
        s.range(of: #"^[0-9]+(\.[0-9]+){0,3}$"#, options: .regularExpression) != nil
    }

    /// 항목이 규격에 맞지 않으면 그 이유. 맞으면 nil.
    static func problem(_ e: SkinStoreEntry) -> String? {
        if !isValidId(e.id) { return "id 형식" }
        if e.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "이름 없음" }
        if !isValidAssetName(e.file, ext: skinExtension) { return "file 이름" }
        if !isValidAssetName(e.preview, ext: previewExtension) { return "preview 이름" }
        if !isValidSha256(e.sha256) || !isValidSha256(e.previewSha256) { return "sha256 형식" }
        if e.size <= 0 { return "size 값" }
        if e.size > maxSkinBytes { return "size \(e.size)가 상한 \(maxSkinBytes / 1024 / 1024)MB 초과" }
        if !isValidVersion(e.minAppVersion) { return "minAppVersion 형식" }
        return nil
    }

    /// 목록 JSON을 읽고 규격에 맞는 항목만 남긴다.
    static func parse(index json: Data, source: SkinStoreSource = .official, into report: inout SkinStoreReport) {
        guard let index = try? JSONDecoder().decode(SkinStoreIndex.self, from: json) else {
            report.error = .badFormat("index.json을 읽지 못함")
            return
        }
        guard index.version == indexVersion else {
            report.error = .badFormat("index.json 형식 버전 \(index.version)은 이 앱이 읽지 못함. 앱을 업데이트해 주세요")
            return
        }
        guard index.skins.count <= source.maxEntries else {
            report.error = .badFormat("스킨 \(index.skins.count)개가 상한 \(source.maxEntries)개 초과")
            return
        }
        var seen: Set<String> = []
        var kept: [SkinStoreEntry] = []
        for (i, raw) in index.skins.enumerated() {
            let e = source.normalized(raw)
            if let why = problem(e) {
                report.skipped.append("\(e.id.isEmpty ? "#\(i + 1)" : e.id) (\(why))")
            } else if !seen.insert(e.id).inserted {
                report.skipped.append("\(e.id) (id 중복)")
            } else {
                kept.append(e)
            }
        }
        var out = index
        out.skins = kept
        if let raw = index.kinds {
            out.kinds = SkinKindKit.sanitize(raw)
        }
        if let raw = index.collections {
            let tidy = SkinCollectionKit.sanitize(raw, skinIds: Set(kept.map(\.id)))
            out.collections = tidy.kept
            report.collectionWarnings = tidy.warnings
            if index.unreadableCollections > 0 {
                report.collectionWarnings.insert("읽지 못한 묶음 \(index.unreadableCollections)개", at: 0)
            }
        }
        if source == .community, let picks = CommunityPicksKit.featuredCollection(index.featured, kept: Set(kept.map(\.id))) {
            out.collections = (out.collections ?? []) + [picks]
        }
        report.index = out
    }

    /// `index.json`을 받아 서명을 확인한다. 응답 헤더 `X-SessionPet-Signature`가 있으면 그 서명으로, 없으면 `index.json.sig`를 받아 확인한다.
    /// 커뮤니티 목록은 서명이 맞지 않으면 3초 뒤 한 번 다시 받고, 그래도 맞지 않으면 직전에 검증 통과한 목록을 `lastVerified`에 담는다.
    /// completion은 임의의 큐에서 불린다.
    static func fetchIndex(source: SkinStoreSource = .official, completion: @escaping (SkinStoreReport) -> Void) {
        attemptIndex(source: source, retried: false) { report in
            var out = report
            if case .badSignature = report.error, source == .community {
                out.lastVerified = verifiedCache.get(source)
            }
            completion(out)
        }
    }

    private static func attemptIndex(source: SkinStoreSource, retried: Bool, completion: @escaping (SkinStoreReport) -> Void) {
        let base = source.feedBase
        var report = SkinStoreReport(feed: base)
        report.retried = retried
        let finish: (SkinStoreReport) -> Void = { done in
            if case .badSignature = done.error, source == .community, !retried {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + signatureRetryDelay) {
                    attemptIndex(source: source, retried: true, completion: completion)
                }
                return
            }
            if done.signatureValid == true, done.error == nil, let index = done.index {
                verifiedCache.set(index, for: source)
            }
            completion(done)
        }
        FeedFetcher.fetch(base.appendingPathComponent("index.json"), limit: source.indexLimit, header: signatureHeader) { jsonResult, headerSig in
            switch jsonResult {
            case .failure(let e):
                report.error = e
                completion(report)
            case .success(let json):
                if let headerSig {
                    report.signatureSource = "헤더"
                    evaluate(json: json, sig: headerSig, source: source, into: &report)
                    finish(report)
                    return
                }
                FeedFetcher.fetch(base.appendingPathComponent("index.json.sig")) { sigResult in
                    switch sigResult {
                    case .failure(let e):
                        report.error = e
                    case .success(let sig):
                        report.signatureSource = ".sig"
                        evaluate(json: json, sig: String(decoding: sig, as: UTF8.self), source: source, into: &report)
                    }
                    finish(report)
                }
            }
        }
    }

    private static func evaluate(json: Data, sig: String, source: SkinStoreSource, into report: inout SkinStoreReport) {
        guard let key = try? source.publicKey() else {
            report.error = .noPublicKey
            return
        }
        guard let raw = Data(base64Encoded: sig.trimmingCharacters(in: .whitespacesAndNewlines)),
              key.isValidSignature(raw, for: json) else {
            report.signatureValid = false
            report.error = .badSignature
            return
        }
        report.signatureValid = true
        report.rawIndex = json
        report.rawSignature = sig
        parse(index: json, source: source, into: &report)
    }

    /// 목록 원문이 출처 공개키로 만든 서명과 맞는지.
    static func isValid(json: Data, sig: String, source: SkinStoreSource) -> Bool {
        guard let key = try? source.publicKey(),
              let raw = Data(base64Encoded: sig.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return key.isValidSignature(raw, for: json)
    }

    /// 상점 파일 하나를 받아 크기 상한과 sha256을 대조한다. 통과한 바이트만 돌려준다. `headers`는 요청에 더 싣는 헤더다.
    static func fetchAsset(_ url: URL, sha256: String, limit: Int, exactSize: Int? = nil, headers: [String: String] = [:],
                           completion: @escaping (Result<Data, OnlineCheckError>) -> Void) {
        FeedFetcher.fetch(url, limit: limit, resourceTimeout: skinTimeout, requestHeaders: headers) { result in
            switch result {
            case .failure(let e):
                completion(.failure(e))
            case .success(let data):
                if let exactSize, data.count != exactSize {
                    completion(.failure(.hashMismatch("\(url.absoluteString) (크기 \(data.count), 목록 \(exactSize))")))
                } else if sha256Hex(data) != sha256 {
                    completion(.failure(.hashMismatch(url.absoluteString)))
                } else {
                    completion(.success(data))
                }
            }
        }
    }

    /// 스킨 파일을 받는다. `purpose`는 커뮤니티 서버가 받기 수로 셀지 가르는 용도다.
    static func fetchSkin(_ e: SkinStoreEntry, source: SkinStoreSource = .official, purpose: SkinFetchPurpose = .install,
                          completion: @escaping (Result<Data, OnlineCheckError>) -> Void) {
        fetchAsset(source.skinURL(e), sha256: e.sha256, limit: min(e.size, maxSkinBytes), exactSize: e.size,
                   headers: source.skinRequestHeaders(e, purpose: purpose), completion: completion)
    }

    static func fetchPreview(_ e: SkinStoreEntry, source: SkinStoreSource = .official,
                             completion: @escaping (Result<Data, OnlineCheckError>) -> Void) {
        fetchAsset(source.previewURL(e), sha256: e.previewSha256, limit: maxPreviewBytes, completion: completion)
    }

    /// 탭 한 줄 안내와 명령줄 출력에 쓰는 사유 문구.
    static func message(for error: OnlineCheckError, source: SkinStoreSource = .official) -> String {
        let name = source.label
        switch error {
        case .badSignature: return "\(source == .community ? "사용자 스킨" : "상점") 목록의 서명이 맞지 않아 표시하지 않았어요"
        case .noPublicKey: return "이 빌드에는 \(source == .community ? "사용자 스킨 목록 " : "")공개키가 없어 \(name)을 \(source == .community ? "확인하지 못했어요" : "쓸 수 없어요")"
        case .notFound: return "\(name)에 아직 올라온 스킨이 없어요"
        case .network: return "\(name)에 연결하지 못했어요. 네트워크를 확인한 뒤 새로고침해 주세요"
        case .http(let code, _): return "\(name)이 응답하지 않아요 (HTTP \(code))"
        case .tooLarge: return "\(name) 파일이 허용 크기를 넘어 받지 않았어요"
        case .hashMismatch: return "받은 파일이 목록의 sha256과 달라 쓰지 않았어요"
        case .disallowedURL: return "허용하지 않는 주소라 \(name)에 연결하지 않았어요"
        case .badFormat(let m): return "\(name) 목록을 읽지 못했어요 (\(m))"
        }
    }

    /// 설치된 스킨 중 상점 id가 같은 것을 찾아 상태를 낸다.
    static func status(of e: SkinStoreEntry, installed: [SkinInfo], source: SkinStoreSource = .official) -> SkinStoreStatus {
        let tooNew = UpdateKit.compare(e.minAppVersion, UpdateKit.runningVersion) > 0
        let key = source.storeKey(e.id)
        guard let mine = installed.first(where: { $0.manifest.storeId == key }) else {
            return SkinStoreStatus(kind: .notInstalled, installedId: nil, needsNewerApp: tooNew)
        }
        let same = mine.manifest.storeSha256 == e.sha256
        return SkinStoreStatus(kind: same ? .installed : .updatable, installedId: mine.id, needsNewerApp: tooNew)
    }

    /// 설치 결과. `keptEdited`는 받은 뒤 고친 흔적이 있어 휴지통 대신 새 스킨으로 남긴 기존 스킨이다.
    struct InstallResult {
        var info: SkinInfo
        var replaced: Bool
        var keptEdited: SkinInfo?
    }

    static let editedSuffix = " (내가 고친 것)"

    /// 검증을 통과한 스킨 파일 바이트를 가져와 설치한다.
    /// 같은 출처·같은 상점 id의 스킨이 이미 있고 받은 뒤 고친 적이 없으면 그 폴더 이름을 유지하고 이전 폴더는 휴지통으로 옮긴다.
    /// 고쳤거나 고침 여부를 알 수 없으면(`storeContentHash` 없음) 기존 스킨을 이름 뒤에 `(내가 고친 것)`을 붙여 새 스킨으로 남기고 상점 연결을 끊는다.
    static func install(_ e: SkinStoreEntry, data: Data, source: SkinStoreSource = .official) throws -> InstallResult {
        let fresh = try SkinStore.importArchive(data: data, label: e.file, fallbackName: e.name)
        let key = source.storeKey(e.id)
        var m = fresh.manifest
        m.storeId = key
        m.storeSha256 = e.sha256
        m.storeContentHash = nil
        try SkinStore.writeManifest(m, folder: fresh.folder)
        m.storeContentHash = SkinStore.contentHash(folder: fresh.folder)
        try SkinStore.writeManifest(m, folder: fresh.folder)
        let old = SkinStore.list(includeEmpty: true).first { $0.manifest.storeId == key && $0.id != fresh.id }
        guard let old else { return InstallResult(info: SkinStore.skin(id: fresh.id) ?? fresh, replaced: false, keptEdited: nil) }
        let untouched = old.manifest.storeContentHash != nil
            && SkinStore.contentHash(folder: old.folder) == old.manifest.storeContentHash
        if untouched {
            try FileManager.default.trashItem(at: old.folder, resultingItemURL: nil)
            try FileManager.default.moveItem(at: fresh.folder, to: old.folder)
            return InstallResult(info: SkinStore.skin(id: old.id) ?? fresh, replaced: true, keptEdited: nil)
        }
        var kept = old.manifest
        let base = (kept.name ?? old.name)
        kept.name = String(base.prefix(max(1, 60 - editedSuffix.count))) + editedSuffix
        kept.storeId = nil
        kept.storeSha256 = nil
        kept.storeContentHash = nil
        try SkinStore.writeManifest(kept, folder: old.folder)
        return InstallResult(info: SkinStore.skin(id: fresh.id) ?? fresh, replaced: false, keptEdited: SkinStore.skin(id: old.id))
    }

    /// 목록 받기 결과를 로그에 한 줄로 남긴다.
    static func log(_ report: SkinStoreReport, trigger: String, source: SkinStoreSource = .official) {
        UpdateKit.log(logLine(report, trigger: trigger, source: source))
    }

    /// 목록 받기 결과를 기록 한 줄로 만든다.
    static func logLine(_ report: SkinStoreReport, trigger: String, source: SkinStoreSource = .official) -> String {
        let sig = (report.signatureValid.map { $0 ? "통과" : "실패" } ?? "확인 못 함")
            + (report.signatureSource.map { "(출처 \($0)\(report.retried ? ", 재시도" : ""))" } ?? "")
        let name = source == .community ? "커뮤니티 상점" : "스킨 상점"
        if let error = report.error {
            return "\(name) 확인(\(trigger)): 서명 \(sig), 실패 \(error.localizedDescription)\(report.lastVerified == nil ? "" : ", 직전 검증 목록 사용")"
        }
        let skipped = report.skipped.isEmpty ? "" : ", 뺀 항목 \(report.skipped.count)개"
        let collections = report.index?.collections.map { ", 묶음 \($0.count)개" } ?? ""
        let warned = report.collectionWarnings.isEmpty ? "" : " (묶음 경고: \(report.collectionWarnings.joined(separator: ", ")))"
        let kinds = report.index?.kinds.map { ", 종류 \($0.count)개" + ((report.index?.unreadableKinds ?? 0) > 0 ? "(읽지 못함 \(report.index?.unreadableKinds ?? 0)개)" : "") } ?? ""
        return "\(name) 확인(\(trigger)): 서명 \(sig), 스킨 \(report.index?.skins.count ?? 0)개\(skipped)\(collections)\(kinds)\(warned)"
    }
}

extension SkinStoreKit {
    /// 폴더의 스킨 파일과 미리보기로 `index.json`과 `index.json.sig`를 만든다.
    /// 이름, 제작자, 설명, 태그, 최소 앱 버전은 meta.json의 id별 값을 쓰고, 없으면 skin.json의 이름을 쓴다.
    /// `collections`가 있으면 그 파일의 묶음을 검사해 `collections` 키로, `kinds`가 있으면 그 파일의 종류를 검사해 `kinds` 키로 함께 서명한다.
    static func makeIndex(folder: URL, out: URL, meta: URL?, keyPath: String, collections: URL? = nil, kinds: URL? = nil, characters: URL? = nil) throws -> SkinStoreIndex {
        let characterList: [SkinStoreCharacter]? = try characters.map { url in
            guard let data = try? Data(contentsOf: url) else { throw SkinStoreToolError("characters.json을 읽지 못했습니다: \(url.path)") }
            return try SkinCharacterKit.validated(data)
        }
        let key = try UpdateKit.privateKey(path: keyPath)
        let fm = FileManager.default
        let names = try fm.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix("." + skinExtension) }
            .sorted()
        guard !names.isEmpty else { throw SkinStoreToolError("\(folder.path)에 .\(skinExtension) 파일이 없습니다") }
        let (metaById, order) = try readMeta(meta)
        var ids = names.map { String($0.dropLast(skinExtension.count + 1)) }
        for id in metaById.keys where !ids.contains(id) {
            throw SkinStoreToolError("meta.json에 있는 id '\(id)'의 스킨 파일이 없습니다")
        }
        ids.sort { a, b in
            let ia = order.firstIndex(of: a) ?? Int.max
            let ib = order.firstIndex(of: b) ?? Int.max
            return ia == ib ? a < b : ia < ib
        }
        var entries: [SkinStoreEntry] = []
        for id in ids {
            guard isValidId(id) else { throw SkinStoreToolError("스킨 파일 이름 '\(id)'은 id 규칙(소문자 영문, 숫자, 하이픈)에 맞지 않습니다") }
            let fileName = "\(id).\(skinExtension)"
            let previewName = "\(id).\(previewExtension)"
            let skinData = try Data(contentsOf: folder.appendingPathComponent(fileName))
            guard skinData.count <= maxSkinBytes else { throw SkinStoreToolError("\(fileName)이 \(maxSkinBytes / 1024 / 1024)MB를 넘습니다") }
            let previewURL = folder.appendingPathComponent(previewName)
            guard fm.fileExists(atPath: previewURL.path) else { throw SkinStoreToolError("\(previewName) 미리보기가 없습니다") }
            let previewData = try Data(contentsOf: previewURL)
            guard previewData.count <= maxPreviewBytes else { throw SkinStoreToolError("\(previewName)이 \(maxPreviewBytes / 1024 / 1024)MB를 넘습니다") }
            guard NSImage(data: previewData) != nil, previewData.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]) else {
                throw SkinStoreToolError("\(previewName)이 PNG 이미지가 아닙니다")
            }
            let manifest: SkinManifest?
            do {
                manifest = try SkinStore.validateArchive(data: skinData, label: fileName)
            } catch {
                throw SkinStoreToolError("\(fileName) 검사 실패: \(error.localizedDescription)")
            }
            let m = metaById[id] ?? [:]
            let (character, version) = try SkinCharacterKit.metaFields(id: id, character: m["character"], version: m["version"], characters: characterList)
            let name = (m["name"] as? String) ?? manifest?.name ?? ""
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SkinStoreToolError("\(id)의 이름이 meta.json과 skin.json 어디에도 없습니다")
            }
            let entry = SkinStoreEntry(
                id: id, name: name,
                author: (m["author"] as? String) ?? "SessionPet",
                description: (m["description"] as? String) ?? "",
                file: fileName, sha256: sha256Hex(skinData), size: skinData.count,
                preview: previewName, previewSha256: sha256Hex(previewData),
                tags: (m["tags"] as? [String]) ?? [],
                minAppVersion: (m["minAppVersion"] as? String) ?? UpdateKit.runningVersion,
                animated: try SkinStore.isAnimatedArchive(data: skinData, label: fileName),
                character: character, version: version)
            if let why = problem(entry) { throw SkinStoreToolError("\(id) 항목이 규격에 맞지 않습니다: \(why)") }
            entries.append(entry)
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        var index = SkinStoreIndex(version: indexVersion, publishedAt: f.string(from: Date()), skins: entries)
        if let collections {
            index.collections = try validatedCollections(collections, folder: folder)
        }
        if let kinds {
            index.kinds = try validatedKinds(kinds, entries: entries)
        }
        index.characters = characterList
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let json = try enc.encode(index)
        try json.write(to: out, options: .atomic)
        let sig = try key.signature(for: json)
        try (sig.base64EncodedString() + "\n").write(to: URL(fileURLWithPath: out.path + ".sig"), atomically: true, encoding: .utf8)
        return index
    }

    /// 묶음 파일을 읽어 폴더의 스킨 파일 이름과 대조한다.
    static func validatedCollections(_ url: URL, folder: URL) throws -> [SkinStoreCollection] {
        guard let data = try? Data(contentsOf: url) else { throw SkinStoreToolError("collections.json을 읽지 못했습니다: \(url.path)") }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix("." + skinExtension) }
        let ids = Set(names.map { String($0.dropLast(skinExtension.count + 1)) })
        return try SkinCollectionKit.validated(data, skinIds: ids)
    }

    /// 종류 파일을 읽어 검사하고, 어떤 스킨에도 속하지 않는 종류(태그 오타)는 오류로 한다.
    static func validatedKinds(_ url: URL, entries: [SkinStoreEntry]) throws -> [SkinStoreKind] {
        guard let data = try? Data(contentsOf: url) else { throw SkinStoreToolError("kinds.json을 읽지 못했습니다: \(url.path)") }
        let list = try SkinKindKit.validated(data)
        for kind in list where !entries.contains(where: { SkinKindKit.matches($0, kind: kind) }) {
            throw SkinStoreToolError("종류 '\(kind.id)'의 태그 \(kind.tags.joined(separator: ", "))를 가진 스킨이 없습니다")
        }
        return list
    }

    /// meta.json을 읽는다. 최상위가 id별 객체이거나, `skins` 아래에 id별 객체 또는 `id`가 있는 객체 배열이다. 배열이면 순서를 목록 순서로 쓴다.
    private static func readMeta(_ url: URL?) throws -> ([String: [String: Any]], [String]) {
        guard let url else { return ([:], []) }
        guard let data = try? Data(contentsOf: url), let obj = try? JSONSerialization.jsonObject(with: data) else {
            throw SkinStoreToolError("meta.json을 읽지 못했습니다: \(url.path)")
        }
        var root = obj
        if let dict = obj as? [String: Any], let inner = dict["skins"] { root = inner }
        if let array = root as? [[String: Any]] {
            var byId: [String: [String: Any]] = [:]
            var order: [String] = []
            for item in array {
                guard let id = item["id"] as? String else { throw SkinStoreToolError("meta.json 배열 항목에 id가 없습니다") }
                byId[id] = item
                order.append(id)
            }
            return (byId, order)
        }
        if let dict = root as? [String: [String: Any]] { return (dict, []) }
        throw SkinStoreToolError("meta.json은 id별 객체이거나 id가 있는 객체 배열이어야 합니다")
    }
}

struct SkinStoreToolError: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

/// 스킨 상점 명령줄 모드. 해당 인자가 없으면 nil을 돌려준다.
enum SkinStoreCli {
    static func run(_ args: [String]) -> Int32? {
        func value(_ flag: String, _ offset: Int = 1) -> String? {
            guard let i = args.firstIndex(of: flag), args.count > i + offset else { return nil }
            return args[i + offset]
        }
        if args.contains("--make-skin-index"), let folder = value("--make-skin-index"), let out = value("--make-skin-index", 2) {
            let keyPath = value("--key").map { ($0 as NSString).expandingTildeInPath } ?? UpdateKit.defaultKeyPath
            do {
                let index = try SkinStoreKit.makeIndex(
                    folder: URL(fileURLWithPath: folder, isDirectory: true), out: URL(fileURLWithPath: out),
                    meta: value("--meta").map { URL(fileURLWithPath: $0) }, keyPath: keyPath,
                    collections: value("--collections").map { URL(fileURLWithPath: $0) },
                    kinds: value("--kinds").map { URL(fileURLWithPath: $0) },
                    characters: value("--characters").map { URL(fileURLWithPath: $0) })
                print("index.json: \(out) (스킨 \(index.skins.count)개, 묶음 \(index.collections?.count ?? 0)개, 종류 \(index.kinds?.count ?? 0)개, 캐릭터 \(index.characters?.count ?? 0)개)")
                print("서명: \(out).sig")
                for e in index.skins { print("  \(e.id)\t\(e.name)\t\(e.size)바이트\tsha256 \(e.sha256.prefix(12))") }
                for c in index.collections ?? [] { print("  묶음 \(c.id)\t\(c.name)\t스킨 \(c.skinIds.count)개") }
                for k in index.kinds ?? [] { print("  종류 \(k.id)\t\(k.name)\t태그 \(k.tags.joined(separator: ","))") }
                for c in index.characters ?? [] {
                    let skins = index.skins.filter { $0.character == c.id }.map { $0.id + ($0.version.map { "(\($0))" } ?? "") }
                    print("  캐릭터 \(c.id)\t\(c.name)\t스킨 \(skins.joined(separator: ","))")
                }
                return 0
            } catch {
                return fail(error)
            }
        }
        if args.contains("--validate-skin-collections"), let file = value("--validate-skin-collections"), let folder = value("--validate-skin-collections", 2) {
            do {
                let list = try SkinStoreKit.validatedCollections(URL(fileURLWithPath: file), folder: URL(fileURLWithPath: folder, isDirectory: true))
                print("묶음 \(list.count)개 확인")
                for c in list { print("  \(c.id)\t\(c.name)\t스킨 \(c.skinIds.count)개") }
                return 0
            } catch {
                return fail(error)
            }
        }
        if args.contains("--check-skin-store") {
            return checkStore(verifyFiles: args.contains("--verify-files"), source: .official, search: value("--search"), sort: value("--sort"))
        }
        if args.contains("--check-community-store") {
            return checkStore(verifyFiles: args.contains("--verify-files"), source: .community, search: value("--search"), sort: value("--sort"))
        }
        if args.contains("--install-store-skin"), let id = value("--install-store-skin") {
            return installStoreSkin(id: id, allowUpdate: args.contains("--yes"))
        }
        return nil
    }

    private static func fetchReport(source: SkinStoreSource = .official) -> SkinStoreReport {
        let done = DispatchSemaphore(value: 0)
        var result: SkinStoreReport?
        SkinStoreKit.fetchIndex(source: source) { report in
            result = report
            done.signal()
        }
        done.wait()
        return result ?? SkinStoreReport(feed: source.feedBase)
    }

    private static func blocking(_ start: (@escaping (Result<Data, OnlineCheckError>) -> Void) -> Void) -> Result<Data, OnlineCheckError> {
        let done = DispatchSemaphore(value: 0)
        var result: Result<Data, OnlineCheckError> = .failure(.network("응답 없음"))
        start { r in
            result = r
            done.signal()
        }
        done.wait()
        return result
    }

    /// 내려받기 집계를 받아 돌려준다. 받지 못하면 nil이다.
    private static func blockingStats() -> SkinStoreStats? {
        let done = DispatchSemaphore(value: 0)
        var result: SkinStoreStats?
        SkinStoreStatsKit.fetch { stats in
            result = stats
            done.signal()
        }
        done.wait()
        return result
    }

    /// 시험용 `--sort week|total`. 집계로 정렬한 id 목록을 `정렬 결과(week): a,b,c` 한 줄로 출력한다. `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
    private static func printSorted(_ items: [SkinStoreListing], argument: String) -> (ok: Bool, items: [SkinStoreListing]) {
        guard UpdateKit.testHooksEnabled else {
            print("--sort는 시험용이라 SESSIONPET_TEST_HOOKS=1이 있어야 해요")
            return (false, items)
        }
        guard let mode = SkinStoreSort(argument: argument) else {
            print("--sort 값은 week 또는 total 이어야 해요")
            return (false, items)
        }
        guard let stats = blockingStats() else {
            print("집계: 받지 못함 (\(SkinStoreStatsKit.url?.absoluteString ?? "주소 없음"))")
            return (false, items)
        }
        let sorted = SkinStoreOrder.sorted(items, by: mode, stats: stats)
        print("집계: 발행 \(stats.generatedAt)")
        for (i, item) in sorted.enumerated() {
            let c = stats.count(source: item.source, id: item.entry.id)
            print("  \(i + 1)\t\(item.entry.id)\t누적 \(c.map { String($0.total) } ?? "-")\t최근 7일 \(c.map { String($0.week) } ?? "-")")
        }
        print("정렬 결과(\(argument)): \(sorted.map(\.entry.id).joined(separator: ","))")
        return (true, sorted)
    }

    private static func checkStore(verifyFiles: Bool, source: SkinStoreSource, search: String? = nil, sort: String? = nil) -> Int32 {
        let report = fetchReport(source: source)
        SkinStoreKit.log(report, trigger: "명령줄", source: source)
        print("확인 주소: \(report.feed.appendingPathComponent("index.json").absoluteString)")
        let sigSource = report.signatureSource.map { " (출처 \($0)\(report.retried ? ", 3초 뒤 재시도" : ""))" } ?? ""
        print("서명: \(report.signatureValid.map { $0 ? "통과" : "실패" } ?? "확인 못 함")\(sigSource)")
        if let error = report.error {
            print("판정: 실패 (\(error.localizedDescription))")
            return 1
        }
        guard let index = report.index else { return 1 }
        print("발행: \(index.publishedAt), 형식 버전 \(index.version), 스킨 \(index.skins.count)개")
        if !report.skipped.isEmpty { print("뺀 항목: \(report.skipped.joined(separator: ", "))") }
        if let list = index.collections {
            print("묶음 \(list.count)개: \(list.map { "\($0.id)(\($0.skinIds.count))" }.joined(separator: ", "))")
        }
        if let list = index.kinds {
            print("종류 \(list.count)개: \(list.map(\.name).joined(separator: ", "))")
        }
        if !report.collectionWarnings.isEmpty { print("묶음 경고: \(report.collectionWarnings.joined(separator: ", "))") }
        let installed = SkinStore.list(includeEmpty: true)
        var failed = 0
        var shown = index.skins
        if let search {
            shown = SkinSearch.filter(index.skins, query: search, tag: nil)
            print("검색 '\(search)': \(shown.count)개 찾음")
            let tags = SkinSearch.topTags(index.skins)
            if !tags.isEmpty { print("자주 쓰인 태그: \(tags.joined(separator: ", "))") }
        }
        if let sort {
            let outcome = printSorted(shown.map { SkinStoreListing(source: source, entry: $0) }, argument: sort)
            guard outcome.ok else { return 2 }
            shown = outcome.items.map(\.entry)
        }
        for e in shown {
            let st = SkinStoreKit.status(of: e, installed: installed, source: source)
            let state: String
            switch st.kind {
            case .notInstalled: state = "미설치"
            case .installed: state = "설치됨"
            case .updatable: state = "업데이트"
            }
            var line = "  \(e.id)\t\(e.name)\t\(e.author)\t\(e.size)바이트\t최소 \(e.minAppVersion)\(st.needsNewerApp ? "(앱 업데이트 필요)" : "")\t\(state)"
            if verifyFiles {
                let preview = blocking { SkinStoreKit.fetchPreview(e, source: source, completion: $0) }
                let skin = blocking { SkinStoreKit.fetchSkin(e, source: source, purpose: .detail, completion: $0) }
                var notes: [String] = []
                switch preview {
                case .success: notes.append("미리보기 통과")
                case .failure(let err): notes.append("미리보기 실패(\(err.localizedDescription))"); failed += 1
                }
                switch skin {
                case .success(let data):
                    do {
                        _ = try SkinStore.validateArchive(data: data, label: e.file)
                        notes.append("스킨 파일 통과")
                    } catch {
                        notes.append("스킨 파일 검사 실패(\(error.localizedDescription))")
                        failed += 1
                    }
                case .failure(let err): notes.append("스킨 파일 실패(\(err.localizedDescription))"); failed += 1
                }
                line += "\t" + notes.joined(separator: ", ")
            }
            print(line)
        }
        if verifyFiles { print("파일 검증: \(failed == 0 ? "전부 통과" : "실패 \(failed)건")") }
        print("판정: \(failed == 0 ? "통과" : "실패")")
        return failed == 0 ? 0 : 1
    }

    private static func installStoreSkin(id: String, allowUpdate: Bool) -> Int32 {
        let report = fetchReport()
        SkinStoreKit.log(report, trigger: "명령줄 설치")
        if let error = report.error {
            print("실패: \(SkinStoreKit.message(for: error)) (\(error.localizedDescription))")
            return 1
        }
        guard let entry = report.index?.skins.first(where: { $0.id == id }) else {
            print("실패: 상점 목록에 '\(id)'가 없어요")
            return 1
        }
        let st = SkinStoreKit.status(of: entry, installed: SkinStore.list(includeEmpty: true))
        if st.needsNewerApp {
            print("실패: 이 스킨은 앱 \(entry.minAppVersion) 이상이 필요해요 (현재 \(UpdateKit.runningVersion))")
            return 1
        }
        switch st.kind {
        case .installed:
            print("이미 설치돼 있어요 id=\(st.installedId ?? "-")")
            return 0
        case .updatable where !allowUpdate:
            print("새 버전이 있어요. 설치된 스킨을 바꾸려면 --yes 를 붙여 주세요 id=\(st.installedId ?? "-")")
            return 2
        default:
            break
        }
        switch blocking({ SkinStoreKit.fetchSkin(entry, completion: $0) }) {
        case .failure(let error):
            UpdateKit.log("스킨 상점 설치 실패(명령줄): \(entry.id) \(error.localizedDescription)")
            print("실패: \(SkinStoreKit.message(for: error)) (\(error.localizedDescription))")
            return 1
        case .success(let data):
            do {
                let result = try SkinStoreKit.install(entry, data: data)
                SkinStore.broadcastChange()
                UpdateKit.log("스킨 상점 설치 성공(명령줄): \(entry.id) -> \(result.info.id)\(result.replaced ? " (교체)" : "")\(result.keptEdited.map { " (고친 스킨 \($0.id) 보존)" } ?? "")")
                print("설치됨 id=\(result.info.id) 이름=\(result.info.name)\(result.replaced ? " (이전 폴더는 휴지통)" : "")")
                if let kept = result.keptEdited { print("직접 고친 스킨은 지우지 않고 '\(kept.name)'(id=\(kept.id))로 남겼어요") }
                return 0
            } catch {
                UpdateKit.log("스킨 상점 설치 실패(명령줄): \(entry.id) \(error.localizedDescription)")
                print("실패: \(error.localizedDescription)")
                return 1
            }
        }
    }

    private static func fail(_ error: Error) -> Int32 {
        FileHandle.standardError.write(Data("실패: \(error.localizedDescription)\n".utf8))
        return 1
    }
}
