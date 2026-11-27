import CryptoKit
import Foundation
import Security

/// 커뮤니티 상점의 주소와 서명 공개키 설정. 주소는 Info.plist `SPCommunityStoreURL`, 공개키는 `SPCommunityPublicKey`에서 읽는다.
enum CommunityStore {
    /// 서버를 배포하기 전의 자리표시 주소. Info.plist에 값이 없을 때 쓰며, 이 주소로는 올리지 않는다.
    static let placeholderURL = "https://sessionpet-community.week-ends.workers.dev/"
    static let urlPlistKey = "SPCommunityStoreURL"
    static let publicKeyPlistKey = "SPCommunityPublicKey"
    static let envKey = "SESSIONPET_COMMUNITY_STORE"

    private static func folder(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed.hasSuffix("/") ? trimmed : trimmed + "/")
    }

    /// Info.plist에 적힌 기준 주소. 없으면 자리표시 주소.
    static var configuredBase: URL {
        if let s = Bundle.main.object(forInfoDictionaryKey: urlPlistKey) as? String, let u = folder(s) { return u }
        return URL(string: placeholderURL)!
    }

    /// 실제로 쓰는 기준 주소. 환경변수 `SESSIONPET_COMMUNITY_STORE`가 있으면 그 주소를 쓴다.
    static var feedBase: URL {
        if let s = ProcessInfo.processInfo.environment[envKey], let u = folder(s) { return u }
        return configuredBase
    }

    /// 주소 허용 규칙에 더하는 호스트. Info.plist 기준 주소의 호스트 하나이며 환경변수 값은 더하지 않는다.
    static var allowedHost: String? { configuredBase.host?.lowercased() }

    /// 기준 주소가 서버 배포 전 자리표시 값이면 true.
    static var isPlaceholder: Bool { feedBase.absoluteString == placeholderURL }

    static func publicKey() throws -> Curve25519.Signing.PublicKey {
        guard let b64 = Bundle.main.object(forInfoDictionaryKey: publicKeyPlistKey) as? String,
              let raw = Data(base64Encoded: b64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
        else { throw UpdateError.noPublicKey }
        return key
    }
}

/// 스킨 상점 목록의 출처. 공식 상점과 커뮤니티 상점은 주소와 서명 공개키가 다르고 목록 형식과 설치 검사는 같다.
enum SkinStoreSource: String {
    case official
    case community

    var feedBase: URL {
        switch self {
        case .official: return SkinStoreKit.feedBase
        case .community: return CommunityStore.feedBase
        }
    }

    func publicKey() throws -> Curve25519.Signing.PublicKey {
        switch self {
        case .official: return try UpdateKit.publicKey()
        case .community: return try CommunityStore.publicKey()
        }
    }

    var indexLimit: Int {
        switch self {
        case .official: return SkinStoreKit.maxIndexBytes
        case .community: return 512 * 1024
        }
    }

    var maxEntries: Int {
        switch self {
        case .official: return SkinStoreKit.maxEntries
        case .community: return 500
        }
    }

    var label: String {
        switch self {
        case .official: return "스킨 상점"
        case .community: return "사용자 스킨 목록"
        }
    }

    /// 설치한 스킨의 `storeId`에 쓰는 값. 커뮤니티 id가 공식 id와 겹치지 않게 접두어를 붙인다.
    func storeKey(_ id: String) -> String {
        switch self {
        case .official: return id
        case .community: return "community:" + id
        }
    }

    /// 항목의 스킨 파일 주소. 커뮤니티는 `skins/` 아래에 있다.
    func skinURL(_ e: SkinStoreEntry) -> URL {
        switch self {
        case .official: return feedBase.appendingPathComponent(e.file)
        case .community: return feedBase.appendingPathComponent("skins").appendingPathComponent(e.file)
        }
    }

    /// 항목의 미리보기 주소. 커뮤니티는 `previews/` 아래에 있다.
    func previewURL(_ e: SkinStoreEntry) -> URL {
        switch self {
        case .official: return feedBase.appendingPathComponent(e.preview)
        case .community: return feedBase.appendingPathComponent("previews").appendingPathComponent(e.preview)
        }
    }

    /// 목록 항목의 `file`·`preview`가 `skins/`·`previews/` 접두어를 달고 오면 떼어 파일 이름만 남긴다. 커뮤니티에만 적용한다.
    func normalized(_ e: SkinStoreEntry) -> SkinStoreEntry {
        guard self == .community else { return e }
        var out = e
        if out.file.hasPrefix("skins/") { out.file = String(out.file.dropFirst("skins/".count)) }
        if out.preview.hasPrefix("previews/") { out.preview = String(out.preview.dropFirst("previews/".count)) }
        return out
    }
}

/// 올린 스킨의 삭제 토큰을 키체인에 둔다. 서비스는 고정이고 계정은 커뮤니티 스킨 id다.
enum CommunityKeychain {
    static let service = "SessionPet community upload"

    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id]
    }

    @discardableResult
    static func save(token: String, id: String) -> Bool {
        SecItemDelete(query(id) as CFDictionary)
        var item = query(id)
        item[kSecValueData as String] = Data(token.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func token(id: String) -> String? {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func remove(id: String) {
        SecItemDelete(query(id) as CFDictionary)
    }
}

/// 내 스킨과 커뮤니티 스킨 id의 연결, 마지막으로 쓴 닉네임, 신고한 스킨 id를 기기에 기억한다. 토큰은 여기에 두지 않는다.
enum CommunityUploads {
    private static let uploadsKey = "communityUploads"
    private static let authorKey = "communityAuthor"
    private static let reportedKey = "communityReported"

    /// 내 스킨 폴더 이름별 커뮤니티 스킨 id.
    static var all: [String: String] {
        UserDefaults.standard.dictionary(forKey: uploadsKey) as? [String: String] ?? [:]
    }

    static func link(skin: String, communityId: String) {
        var map = all
        map[skin] = communityId
        UserDefaults.standard.set(map, forKey: uploadsKey)
    }

    static func unlink(communityId: String) {
        let map = all.filter { $0.value != communityId }
        UserDefaults.standard.set(map, forKey: uploadsKey)
    }

    static var author: String {
        get { UserDefaults.standard.string(forKey: authorKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: authorKey) }
    }

    static var reported: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: reportedKey) ?? [])
    }

    static func markReported(_ id: String) {
        UserDefaults.standard.set(Array(reported.union([id])).sorted(), forKey: reportedKey)
    }
}

/// 커뮤니티 서버가 거절했거나 연결하지 못한 오류. `text`는 사용자에게 보일 문구다.
struct CommunityApiError: LocalizedError {
    var status: Int
    var code: String?
    var text: String

    var errorDescription: String? { text }
}

/// 커뮤니티 서버의 POST 요청(올리기, 내리기, 신고). 제한 시간 60초, 리다이렉트는 따르지 않는다.
enum CommunityClient {
    static let timeout: TimeInterval = 60
    static let maxUploadBytes = 16 * 1024 * 1024
    static let maxPreviewBytes = 512 * 1024
    static let maxResponseBytes = 64 * 1024

    struct UploadFields {
        var name: String
        var author: String
        var description: String
        var tags: [String]
        /// 공식 캐릭터 id. nil이면 보내지 않는다.
        var character: String? = nil
        /// 같은 캐릭터 안의 버전 이름. nil이면 보내지 않는다.
        var version: String? = nil
    }

    struct UploadResult {
        var id: String
        var deleteToken: String
    }

    /// 커뮤니티 스킨 id가 경로에 안전한 형식인지.
    static func isSafeId(_ id: String) -> Bool { SkinStoreKit.isValidId(id) }

    /// 올리기 요청의 multipart 본문. `character`와 `version`은 값이 있을 때만 넣는다.
    static func multipartBody(_ fields: UploadFields, skin: Data, preview: Data, boundary: String) -> Data {
        var body = Data()
        func text(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        func file(_ name: String, _ filename: String, _ type: String, _ data: Data) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(type)\r\n\r\n".utf8))
            body.append(data)
            body.append(Data("\r\n".utf8))
        }
        file("skin", "skin.\(SkinStore.fileExtension)", "application/octet-stream", skin)
        file("preview", "preview.png", "image/png", preview)
        text("name", fields.name)
        text("author", fields.author)
        text("description", fields.description)
        text("tags", fields.tags.joined(separator: ","))
        if let character = fields.character { text("character", character) }
        if let version = fields.version { text("version", version) }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return body
    }

    static func upload(_ fields: UploadFields, skin: Data, preview: Data, progress: @escaping @Sendable (Double) -> Void,
                       completion: @escaping @Sendable (Result<UploadResult, CommunityApiError>) -> Void) {
        let boundary = "SessionPet-\(UUID().uuidString)"
        let body = multipartBody(fields, skin: skin, preview: preview, boundary: boundary)
        send(path: "upload", body: body, contentType: "multipart/form-data; boundary=\(boundary)", bearer: nil,
             headers: [InstallKey.header: InstallKey.current()], progress: progress) { result in
            switch result {
            case .failure(let e):
                completion(.failure(e))
            case .success(let data):
                struct Reply: Decodable { var id: String; var deleteToken: String }
                guard let reply = try? JSONDecoder().decode(Reply.self, from: data), isSafeId(reply.id), !reply.deleteToken.isEmpty else {
                    completion(.failure(CommunityApiError(status: 200, code: nil, text: "서버 응답을 읽지 못했어요")))
                    return
                }
                completion(.success(UploadResult(id: reply.id, deleteToken: reply.deleteToken)))
            }
        }
    }

    static func delete(id: String, token: String, completion: @escaping @Sendable (Result<Void, CommunityApiError>) -> Void) {
        guard isSafeId(id) else {
            completion(.failure(CommunityApiError(status: 0, code: nil, text: "스킨 id 형식이 맞지 않아요")))
            return
        }
        send(path: "delete/\(id)", body: Data(), contentType: nil, bearer: token, progress: { _ in }) { result in
            completion(result.map { _ in () })
        }
    }

    static func report(id: String, completion: @escaping @Sendable (Result<Void, CommunityApiError>) -> Void) {
        guard isSafeId(id) else {
            completion(.failure(CommunityApiError(status: 0, code: nil, text: "스킨 id 형식이 맞지 않아요")))
            return
        }
        send(path: "report/\(id)", body: Data(), contentType: nil, bearer: nil, progress: { _ in }) { result in
            completion(result.map { _ in () })
        }
    }

    /// 기준 주소 아래 `path`로 POST한다. 문제 신고도 이 경로를 쓴다. `headers`는 요청에 더할 헤더다.
    static func send(path: String, body: Data, contentType: String?, bearer: String?, headers: [String: String] = [:],
                             progress: @escaping @Sendable (Double) -> Void,
                             completion: @escaping @Sendable (Result<Data, CommunityApiError>) -> Void) {
        let url = CommunityStore.feedBase.appendingPathComponent(path)
        guard OnlineUpdate.isAllowed(url) else {
            completion(.failure(CommunityApiError(status: 0, code: nil, text: "허용하지 않는 주소라 연결하지 않았어요")))
            return
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let call = CommunityCall(progress: progress, completion: completion)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: call, delegateQueue: queue)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("SessionPet/\(UpdateKit.runningVersion)", forHTTPHeaderField: "User-Agent")
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        session.uploadTask(with: request, from: body).resume()
        session.finishTasksAndInvalidate()
    }
}

/// POST 요청 한 건의 응답을 모은다. 응답 본문은 64KB까지만 받는다.
private final class CommunityCall: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let progress: @Sendable (Double) -> Void
    private let completion: @Sendable (Result<Data, CommunityApiError>) -> Void
    private var data = Data()
    private var status = 0
    private var redirected = false

    init(progress: @escaping @Sendable (Double) -> Void, completion: @escaping @Sendable (Result<Data, CommunityApiError>) -> Void) {
        self.progress = progress
        self.completion = completion
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirected = true
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        progress(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        if data.count < CommunityClient.maxResponseBytes { data.append(chunk.prefix(CommunityClient.maxResponseBytes - data.count)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if redirected {
            completion(.failure(CommunityApiError(status: status, code: nil, text: "서버가 다른 주소로 보내려 해서 중단했어요")))
        } else if let error {
            let timedOut = (error as? URLError)?.code == .timedOut
            completion(.failure(CommunityApiError(status: 0, code: nil,
                text: timedOut ? "서버 응답이 60초 안에 오지 않았어요" : "서버에 연결하지 못했어요. 네트워크를 확인해 주세요")))
        } else if (200..<300).contains(status) {
            completion(.success(data))
        } else {
            struct Reply: Decodable { var error: String?; var message: String? }
            let reply = try? JSONDecoder().decode(Reply.self, from: data)
            let message = reply?.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let text = message.isEmpty ? "서버가 요청을 받지 않았어요 (HTTP \(status))" : String(message.prefix(200))
            completion(.failure(CommunityApiError(status: status, code: reply?.error, text: text)))
        }
    }
}

/// 올릴 스킨 묶음. `skin`은 내보낸 zip, `preview`는 idle 칸 첫 프레임 PNG다.
struct CommunityPackage {
    var skin: Data
    var preview: Data
}

/// 커뮤니티 상점에 올리고 내리는 동작. 화면과 명령줄이 같이 쓴다.
enum CommunityPublisher {
    /// 올리기 전에 skin.json에서 뺄 항목. 원본 사진 경로(`originals`), 원본 URL이나 파일 경로(`sources`), 상점 연결 정보, 기본 포함 표시(`bundled`)다.
    static let privateManifestKeys = ["sources", "storeId", "storeSha256", "storeContentHash", "bundled"]
    static let previewSides = [256, 192, 128]

    /// 서버 주소가 아직 자리표시 값이면 올릴 수 없는 이유를 돌려준다.
    static var placeholderProblem: String? {
        CommunityStore.isPlaceholder ? "커뮤니티 서버 주소가 아직 정해지지 않아 올릴 수 없어요" : nil
    }

    static func sizeText(_ bytes: Int) -> String {
        bytes >= 1024 * 1024 ? String(format: "%.1fMB", Double(bytes) / 1024 / 1024) : "\(max(1, bytes / 1024))KB"
    }

    /// 스킨을 올릴 묶음으로 만든다. 디스크 읽기와 이미지 처리가 있으므로 메인 스레드 밖에서 부른다.
    /// zip은 임시 폴더에 만든 뒤 바로 읽어 지운다. skin.json의 로컬 경로와 상점 연결 정보는 뺀다.
    static func build(skinId: String) throws -> CommunityPackage {
        guard let info = SkinStore.skin(id: skinId) else { throw SkinError.notFound }
        guard !info.isEmpty else { throw SkinStoreToolError("이미지가 없는 스킨은 올릴 수 없어요") }
        guard let idle = info.resolvedFiles(for: .idle).first else { throw SkinStoreToolError("idle 칸 이미지가 없어요") }
        let prepared = NotificationThumbnail.Prepared(source: .file(idle), slot: .idle, skin: skinId)
        var preview: Data?
        for side in previewSides {
            if let png = NotificationThumbnail.pngData(prepared, maxPixel: side), png.count <= CommunityClient.maxPreviewBytes {
                preview = png
                break
            }
        }
        guard let preview else { throw SkinStoreToolError("미리보기 이미지를 512KB 이하로 만들지 못했어요") }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("sessionpet-upload-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("skin.\(SkinStore.fileExtension)")
        try SkinStore.export(skinId, to: file, compat: true, stripKeys: privateManifestKeys)
        let skin = try Data(contentsOf: file)
        do {
            _ = try SkinStore.validateArchive(data: skin, label: file.lastPathComponent)
        } catch {
            throw SkinStoreToolError("내보낸 파일 검사에 실패했어요: \(error.localizedDescription)")
        }
        return CommunityPackage(skin: skin, preview: preview)
    }

    /// 입력값이 서버 규격에 맞는지 확인하고 틀린 곳의 문구를 돌려준다. 맞으면 nil.
    /// `character`는 고른 공식 캐릭터 id, `version`은 적은 버전 이름 그대로다. `characters`를 주면 그 목록에 있는 캐릭터만 허용한다.
    static func problem(name: String, author: String, description: String, tags: [String],
                        character: String? = nil, version: String? = nil, characters: [SkinStoreCharacter]? = nil) -> String? {
        if !(1...20).contains(name.count) { return "이름은 1~20자로 적어 주세요" }
        if !(1...20).contains(author.count) { return "닉네임은 1~20자로 적어 주세요" }
        if description.count > 120 { return "설명은 120자까지 적을 수 있어요" }
        if tags.count > 3 { return "태그는 3개까지 붙일 수 있어요" }
        if let character, let characters, !characters.contains(where: { $0.id == character }) {
            return "고른 캐릭터가 공식 캐릭터 목록에 없어요. 캐릭터를 다시 고르거나 \"없음\"으로 두세요"
        }
        if let version, let v = SkinCharacterKit.normalizedVersion(version) {
            if v.count > SkinCharacterKit.maxVersionLength { return "버전은 1~\(SkinCharacterKit.maxVersionLength)자로 적어 주세요" }
            if character == nil { return "버전은 캐릭터를 고른 뒤에 적을 수 있어요" }
        }
        return nil
    }

    /// 쉼표로 나눠 앞뒤 공백을 뺀 태그 목록. 빈 항목은 뺀다.
    static func parseTags(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    struct Published {
        var id: String
        var tokenSaved: Bool
    }

    /// 스킨 파일 크기가 서버 제한(16MB)을 넘으면 안내 문구. 제한과 같은 크기까지는 nil.
    static func sizeProblem(_ bytes: Int) -> String? {
        guard bytes > CommunityClient.maxUploadBytes else { return nil }
        return "스킨 파일이 \(CommunityClient.maxUploadBytes / 1024 / 1024)MB를 넘어 올릴 수 없어요 (\(sizeText(bytes)))"
    }

    /// 올리기 실패를 올리기 창에 보일 문구로 바꾼다. 캐릭터 관련 오류는 다시 할 일을 함께 알린다. 나머지는 서버 문구를 그대로 쓴다.
    static func uploadErrorText(_ error: CommunityApiError) -> String {
        switch error.code {
        case "catalog_unavailable":
            return "공식 캐릭터 목록을 잠시 확인할 수 없어요. 잠시 뒤 다시 올리거나 캐릭터를 \"없음\"으로 두고 올려 주세요"
        case "unknown_character":
            return "고른 캐릭터가 공식 캐릭터 목록에 없어요. 상점 목록을 새로 받은 뒤 캐릭터를 다시 고르거나 \"없음\"으로 두고 올려 주세요"
        case "too_large":
            return "스킨 파일이 \(CommunityClient.maxUploadBytes / 1024 / 1024)MB를 넘어 올릴 수 없어요"
        default:
            return error.text
        }
    }

    /// 묶음을 올린다. 성공하면 삭제 토큰을 키체인에 저장하고 내 스킨과 연결한다. completion은 임의의 큐에서 불린다.
    static func send(_ package: CommunityPackage, fields: CommunityClient.UploadFields, skinId: String,
                     progress: @escaping @Sendable (Double) -> Void,
                     completion: @escaping @Sendable (Result<Published, CommunityApiError>) -> Void) {
        if let why = placeholderProblem {
            completion(.failure(CommunityApiError(status: 0, code: nil, text: why)))
            return
        }
        if let why = sizeProblem(package.skin.count) {
            completion(.failure(CommunityApiError(status: 0, code: nil, text: why)))
            return
        }
        CommunityClient.upload(fields, skin: package.skin, preview: package.preview, progress: progress) { result in
            switch result {
            case .failure(let error):
                UpdateKit.log("커뮤니티 올리기 실패: \(error.code ?? "-") HTTP \(error.status)")
                completion(.failure(error))
            case .success(let reply):
                let saved = CommunityKeychain.save(token: reply.deleteToken, id: reply.id)
                CommunityUploads.link(skin: skinId, communityId: reply.id)
                CommunityUploads.author = fields.author
                UpdateKit.log("커뮤니티 올리기 성공: \(reply.id)\(saved ? "" : " (삭제 토큰 저장 실패)")")
                completion(.success(Published(id: reply.id, tokenSaved: saved)))
            }
        }
    }

    /// 올린 스킨을 내린다. 서버에 이미 없으면(404) 기기 기록만 지운다. completion은 임의의 큐에서 불린다.
    static func unpublish(id: String, completion: @escaping @Sendable (Result<Void, CommunityApiError>) -> Void) {
        guard let token = CommunityKeychain.token(id: id) else {
            completion(.failure(CommunityApiError(status: 0, code: nil, text: "이 기기의 키체인에 삭제 토큰이 없어 내릴 수 없어요")))
            return
        }
        CommunityClient.delete(id: id, token: token) { result in
            switch result {
            case .success:
                CommunityKeychain.remove(id: id)
                CommunityUploads.unlink(communityId: id)
                UpdateKit.log("커뮤니티 내리기 성공: \(id)")
                completion(.success(()))
            case .failure(let error) where error.status == 404:
                CommunityKeychain.remove(id: id)
                CommunityUploads.unlink(communityId: id)
                UpdateKit.log("커뮤니티 내리기: \(id) 서버에 이미 없음")
                completion(.success(()))
            case .failure(let error):
                UpdateKit.log("커뮤니티 내리기 실패: \(id) \(error.code ?? "-") HTTP \(error.status)")
                completion(.failure(error))
            }
        }
    }
}
