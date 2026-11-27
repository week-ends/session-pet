import Foundation

/// 리다이렉트를 따르지 않게 막는 세션 대리자. 3xx 응답은 오류로 처리한다.
private final class BoardRedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// 커뮤니티 서버 호출. 기준 주소는 커뮤니티 서버 주소(`CommunityStore.feedBase`)를 그대로 쓴다.
/// 쓰기와 내 좋아요 표시는 `X-Board-Key` 헤더(설치 키)로 구분한다. 오류는 `CommunityApiError`로 던지고 `text`는 사용자에게 보일 문구다.
enum BoardClient {
    static let timeout: TimeInterval = 30
    static let maxJSONBytes = 2 * 1024 * 1024
    static let maxImageBytes = BoardLimits.imageBytes + 256 * 1024
    static let keyHeader = "X-Board-Key"

    /// 서버 주소가 아직 자리표시 값이면 호출할 수 없는 이유를 돌려준다.
    static var unavailableProblem: String? {
        CommunityStore.isPlaceholder ? "커뮤니티 서버 주소가 아직 정해지지 않았어요" : nil
    }

    /// 요청을 만든다. 경로는 기준 주소 아래 상대 경로다(`board/posts`).
    static func request(method: String, path: String, query: [URLQueryItem] = [], key: String) -> URLRequest? {
        let base = CommunityStore.feedBase.appendingPathComponent(path)
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("SessionPet/\(UpdateKit.runningVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue(key, forHTTPHeaderField: keyHeader)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// 서버가 운영 이름과 헷갈리는 별칭을 거절할 때 주는 errorCode.
    static let reservedNameCode = "reserved_name"
    static let reservedNameText = "이 이름은 쓸 수 없어요"

    /// 서버가 돌려준 오류 본문(`{"error","message"}`)을 문구로 바꾼다. `reserved_name`은 서버 문구 대신 앱 문구를 쓴다.
    static func apiError(status: Int, data: Data) -> CommunityApiError {
        if (300..<400).contains(status) {
            return CommunityApiError(status: status, code: nil, text: "서버가 다른 주소로 보내려 해서 중단했어요")
        }
        struct Reply: Decodable { var error: String?; var message: String? }
        let reply = try? JSONDecoder().decode(Reply.self, from: data.prefix(64 * 1024))
        let message = reply?.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let text = message.isEmpty ? "서버가 요청을 받지 않았어요 (HTTP \(status))" : String(message.prefix(200))
        if reply?.error == reservedNameCode { return CommunityApiError(status: status, code: reservedNameCode, text: reservedNameText) }
        return CommunityApiError(status: status, code: reply?.error, text: text)
    }

    private static func connectionError(_ error: URLError) -> CommunityApiError {
        switch error.code {
        case .timedOut:
            return CommunityApiError(status: 0, code: "timeout", text: "서버 응답이 \(Int(timeout))초 안에 오지 않았어요")
        case .cancelled:
            return CommunityApiError(status: 0, code: "cancelled", text: "요청을 취소했어요")
        default:
            return CommunityApiError(status: 0, code: "offline", text: "서버에 연결하지 못했어요. 네트워크를 확인해 주세요")
        }
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 2
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }

    private static func guardAddress(_ request: URLRequest) throws {
        if let why = unavailableProblem { throw CommunityApiError(status: 0, code: "unavailable", text: why) }
        guard OnlineUpdate.isAllowed(request.url) else {
            throw CommunityApiError(status: 0, code: nil, text: "허용하지 않는 주소라 연결하지 않았어요")
        }
    }

    private static func run(_ request: URLRequest, body: Data? = nil) async throws -> Data {
        try guardAddress(request)
        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        do {
            let result: (Data, URLResponse)
            if let body {
                result = try await session.upload(for: request, from: body, delegate: BoardRedirectBlocker())
            } else {
                result = try await session.data(for: request, delegate: BoardRedirectBlocker())
            }
            let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw apiError(status: status, data: result.0) }
            guard result.0.count <= maxJSONBytes else {
                throw CommunityApiError(status: status, code: nil, text: "서버 응답이 너무 커서 읽지 않았어요")
            }
            return result.0
        } catch let error as CommunityApiError {
            throw error
        } catch let error as URLError {
            throw connectionError(error)
        } catch {
            throw CommunityApiError(status: 0, code: nil, text: "서버와 통신하지 못했어요")
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw CommunityApiError(status: 200, code: nil, text: "서버 응답을 읽지 못했어요")
        }
    }

    static func get<T: Decodable>(_ type: T.Type, path: String, query: [URLQueryItem] = [], key: String) async throws -> T {
        guard let request = request(method: "GET", path: path, query: query, key: key) else {
            throw CommunityApiError(status: 0, code: nil, text: "요청 주소를 만들지 못했어요")
        }
        return try decode(type, try await run(request))
    }

    static func feed(tags: [String], cursor: String?, key: String) async throws -> BoardFeedPage {
        try await get(BoardFeedPage.self, path: "board/posts", query: BoardQuery.feed(tags: tags, cursor: cursor), key: key)
    }

    static func thread(id: Int, after: String?, key: String) async throws -> BoardThreadPage {
        try await get(BoardThreadPage.self, path: "board/posts/\(id)", query: BoardQuery.thread(after: after), key: key)
    }

    static func count(tags: [String], after: Int, key: String) async throws -> BoardCount {
        try await get(BoardCount.self, path: "board/posts/count", query: BoardQuery.count(tags: tags, after: after), key: key)
    }

    static func tagList(key: String) async throws -> BoardTagList {
        try await get(BoardTagList.self, path: "board/tags", key: key)
    }

    /// 글 작성 본문. `authorName`, `body`, `tags`(쉼표 구분), `image`(여러 번) 필드를 담은 multipart다.
    static func multipartBody(boundary: String, alias: String, body: String, tags: [String], images: [BoardPreparedImage]) -> Data {
        var out = Data()
        func text(_ name: String, _ value: String) {
            out.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        text("authorName", alias)
        text("body", body)
        text("tags", tags.joined(separator: ","))
        for (index, image) in images.enumerated() {
            out.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"image-\(index + 1).\(image.kind.fileExtension)\"\r\nContent-Type: \(image.kind.mime)\r\n\r\n".utf8))
            out.append(image.data)
            out.append(Data("\r\n".utf8))
        }
        out.append(Data("--\(boundary)--\r\n".utf8))
        return out
    }

    static func createPost(alias: String, body: String, tags: [String], images: [BoardPreparedImage], key: String) async throws -> BoardPost {
        guard var request = request(method: "POST", path: "board/posts", key: key) else {
            throw CommunityApiError(status: 0, code: nil, text: "요청 주소를 만들지 못했어요")
        }
        let boundary = "SessionPet-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let payload = multipartBody(boundary: boundary, alias: alias, body: body, tags: tags, images: images)
        return try decode(BoardPostEnvelope.self, try await run(request, body: payload)).post
    }

    static func postJSON(path: String, object: [String: Any], key: String) async throws -> Data {
        guard var request = request(method: "POST", path: path, key: key),
              let payload = try? JSONSerialization.data(withJSONObject: object)
        else { throw CommunityApiError(status: 0, code: nil, text: "요청을 만들지 못했어요") }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await run(request, body: payload)
    }

    static func reply(postId: Int, alias: String, body: String, key: String) async throws -> BoardReply {
        let data = try await postJSON(path: "board/posts/\(postId)/replies", object: ["authorName": alias, "body": body], key: key)
        return try decode(BoardReplyEnvelope.self, data).reply
    }

    static func like(postId: Int, liked: Bool, key: String) async throws -> BoardLikeResult {
        let data = try await postJSON(path: "board/posts/\(postId)/like", object: ["liked": liked], key: key)
        return try decode(BoardLikeResult.self, data)
    }

    /// 글(`posts`) 또는 답글(`replies`) 신고. 설치마다 한 번만 센다.
    static func report(replyKind: Bool, id: Int, key: String) async throws -> BoardReportResult {
        let data = try await postJSON(path: "board/\(replyKind ? "replies" : "posts")/\(id)/report", object: [:], key: key)
        return try decode(BoardReportResult.self, data)
    }

    /// 이미지 한 장을 받는다. 경로 형식이 맞지 않으면 받지 않는다. 6MB를 넘으면 버린다.
    static func imageData(path: String) async throws -> Data {
        guard let url = BoardImagePath.url(path, base: CommunityStore.feedBase) else {
            throw CommunityApiError(status: 0, code: nil, text: "이미지 주소가 올바르지 않아요")
        }
        var request = URLRequest(url: url)
        request.setValue("SessionPet/\(UpdateKit.runningVersion)", forHTTPHeaderField: "User-Agent")
        try guardAddress(request)
        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        do {
            let (file, response) = try await session.download(for: request, delegate: BoardRedirectBlocker())
            defer { try? FileManager.default.removeItem(at: file) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw apiError(status: status, data: Data()) }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size > 0, size <= maxImageBytes else {
                throw CommunityApiError(status: status, code: nil, text: "이미지 크기가 맞지 않아 표시하지 않았어요")
            }
            return try Data(contentsOf: file)
        } catch let error as CommunityApiError {
            throw error
        } catch let error as URLError {
            throw connectionError(error)
        } catch {
            throw CommunityApiError(status: 0, code: nil, text: "이미지를 받지 못했어요")
        }
    }
}
