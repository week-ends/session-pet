import Foundation

/// 이미지 URL 받기에서 사람이 읽을 실패 사유.
enum DownloadError: LocalizedError {
    case invalid
    case notHttps
    case redirectNotHttps
    case tooLarge
    case http(Int)
    case network(String)
    case notImage

    var errorDescription: String? {
        switch self {
        case .invalid: return "주소 형식이 올바르지 않아요. https://로 시작하는 이미지 주소를 넣어 주세요"
        case .notHttps: return "https 주소만 받을 수 있어요. http는 받는 도중 내용이 바뀔 수 있어 막았어요"
        case .redirectNotHttps: return "주소가 https가 아닌 곳으로 넘어가려 해서 받지 않았어요"
        case .tooLarge: return "파일이 30MB보다 커서 받지 않았어요"
        case .http(let code): return "서버가 이미지를 주지 않았어요(HTTP \(code))"
        case .network(let why): return "이미지를 받지 못했어요: \(why)"
        case .notImage: return "받은 내용이 이미지가 아니에요. 웹 페이지 주소가 아니라 이미지 파일 주소인지 확인해 주세요"
        }
    }
}

/// https 이미지 주소를 받아 스킨용 이미지로 만든다. 타임아웃 15초, 크기 상한 30MB, https 리다이렉트만 따른다.
/// Content-Type은 보지 않고 받은 데이터를 ImageIO로 직접 열어 이미지인지 판정한다.
final class SkinDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit = SkinStore.maxFileBytes
    private var buffer = Data()
    private var failure: DownloadError?
    private var completion: ((Result<Data, DownloadError>) -> Void)?
    private var session: URLSession?

    /// 주소 문자열을 검사한다. https가 아니면 이유와 함께 실패한다.
    static func validate(_ text: String) -> Result<URL, DownloadError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), url.host?.isEmpty == false else { return .failure(.invalid) }
        guard scheme == "https" else { return .failure(scheme == "http" ? .notHttps : .invalid) }
        return .success(url)
    }

    /// 받은 뒤 이미지로 정규화한다. 완료 콜백은 메인 스레드에서 부른다.
    static func fetchImage(_ text: String, sheet: Bool = false, completion: @escaping @Sendable (Result<[PreparedImage], Error>) -> Void) {
        switch validate(text) {
        case .failure(let e):
            DispatchQueue.main.async { completion(.failure(e)) }
        case .success(let url):
            let d = SkinDownloader()
            d.start(url) { result in
                let out: Result<[PreparedImage], Error>
                switch result {
                case .failure(let e): out = .failure(e)
                case .success(let data):
                    do {
                        let label = url.lastPathComponent.isEmpty ? (url.host ?? "이미지") : url.lastPathComponent
                        if sheet {
                            out = .success(try SkinImageKit.prepareSheet(data: data, label: label, source: url.absoluteString))
                        } else {
                            out = .success([try SkinImageKit.prepare(data: data, label: label, source: url.absoluteString)])
                        }
                    } catch SkinError.notImage {
                        out = .failure(DownloadError.notImage)
                    } catch {
                        out = .failure(error)
                    }
                }
                DispatchQueue.main.async { completion(out) }
            }
        }
    }

    private func start(_ url: URL, completion: @escaping (Result<Data, DownloadError>) -> Void) {
        self.completion = completion
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        config.httpAdditionalHeaders = ["User-Agent": "SessionPet/1.3", "Accept": "image/*"]
        let s = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session = s
        s.dataTask(with: url).resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if request.url?.scheme?.lowercased() == "https" {
            completionHandler(request)
        } else {
            failure = .redirectNotHttps
            completionHandler(nil)
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            failure = .http(http.statusCode)
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > Int64(limit) {
            failure = .tooLarge
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        if buffer.count > limit {
            failure = .tooLarge
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let done = completion
        completion = nil
        session.finishTasksAndInvalidate()
        self.session = nil
        if let failure {
            done?(.failure(failure))
        } else if let e = error as? URLError {
            done?(.failure(.network(Self.reason(e))))
        } else if let error {
            done?(.failure(.network(error.localizedDescription)))
        } else if buffer.isEmpty {
            done?(.failure(.notImage))
        } else {
            done?(.success(buffer))
        }
    }

    private static func reason(_ e: URLError) -> String {
        switch e.code {
        case .cannotFindHost, .dnsLookupFailed: return "서버 주소를 찾을 수 없어요"
        case .timedOut: return "15초 안에 응답이 없었어요"
        case .notConnectedToInternet, .networkConnectionLost: return "인터넷에 연결돼 있지 않아요"
        case .cannotConnectToHost: return "서버에 연결할 수 없어요"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return "서버의 보안 인증서를 믿을 수 없어요"
        default: return e.localizedDescription
        }
    }
}
