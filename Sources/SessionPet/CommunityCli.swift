import Foundation

/// 커뮤니티 상점 올리기·내리기 명령줄 모드. 해당 인자가 없으면 nil을 돌려준다.
enum CommunityCli {
    static func run(_ args: [String]) -> Int32? {
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), args.count > i + 1, !args[i + 1].hasPrefix("--") else { return nil }
            return args[i + 1]
        }
        if args.contains("--upload-skin") {
            guard let name = value("--upload-skin") else { return fail("스킨 이름을 지정해 주세요. 예: --upload-skin 내스킨 --author 닉네임 [--character 캐릭터id [--skin-version 버전이름]]") }
            return upload(skinName: name, author: value("--author"), description: value("--description"),
                          character: value("--character"), version: value("--skin-version"))
        }
        if args.contains("--unpublish-skin") {
            guard let id = value("--unpublish-skin") else { return fail("상점 스킨 id를 지정해 주세요. 예: --unpublish-skin <id>") }
            return unpublish(id: id)
        }
        return nil
    }

    private static func upload(skinName: String, author: String?, description: String?, character: String?, version: String?) -> Int32 {
        if let why = CommunityPublisher.placeholderProblem {
            print("실패: \(why)")
            print("서버를 배포한 뒤 Info.plist의 SPCommunityStoreURL을 실제 주소로 넣어 다시 빌드하거나, 시험할 때는 환경변수 \(CommunityStore.envKey)로 주소를 지정해 주세요")
            return 1
        }
        guard let info = SkinStore.skin(id: skinName) ?? SkinStore.list(includeEmpty: true).first(where: { $0.name == skinName }) else {
            return fail("스킨을 찾지 못했어요: \(skinName)")
        }
        if CommunityUploads.all[info.id] != nil {
            return fail("이미 상점에 올린 스킨이에요. 먼저 --unpublish-skin <id> 로 내려 주세요 (id=\(CommunityUploads.all[info.id] ?? "-"))")
        }
        let fields = CommunityClient.UploadFields(
            name: String(info.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20)),
            author: (author ?? CommunityUploads.author).trimmingCharacters(in: .whitespacesAndNewlines),
            description: (description ?? "").trimmingCharacters(in: .whitespacesAndNewlines), tags: [],
            character: character?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            version: version.flatMap(SkinCharacterKit.normalizedVersion))
        if let character = fields.character, !SkinStoreKit.isValidId(character) {
            return fail("--character 값이 캐릭터 id 형식(소문자 영문, 숫자, 하이픈)이 아니에요: \(character)")
        }
        if let why = CommunityPublisher.problem(name: fields.name, author: fields.author, description: fields.description, tags: fields.tags,
                                                character: fields.character, version: fields.version) {
            return fail(fields.author.isEmpty ? "닉네임이 필요해요. --author <닉네임> 을 붙여 주세요" : why)
        }
        let package: CommunityPackage
        do {
            package = try CommunityPublisher.build(skinId: info.id)
        } catch {
            return fail(error.localizedDescription)
        }
        print("올릴 스킨: \(info.name) (스킨 파일 \(CommunityPublisher.sizeText(package.skin.count)), 미리보기 \(CommunityPublisher.sizeText(package.preview.count)))")
        print("서버: \(CommunityStore.feedBase.absoluteString)")
        if let character = fields.character { print("캐릭터: \(character)\(fields.version.map { " 버전: \($0)" } ?? "")") }
        print("공개 상점에 올라가 누구나 받을 수 있어요. 다른 사람의 사진이나 개인정보가 담긴 이미지는 올리지 마세요.")
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox<CommunityPublisher.Published>()
        CommunityPublisher.send(package, fields: fields, skinId: info.id, progress: { _ in }) { result in
            box.set(result)
            done.signal()
        }
        done.wait()
        switch box.value {
        case .success(let published):
            print("올림 id=\(published.id) 이름=\(fields.name) 닉네임=\(fields.author)")
            print(published.tokenSaved ? "삭제 토큰은 키체인(\(CommunityKeychain.service))에 저장했어요. 내릴 때: --unpublish-skin \(published.id)"
                  : "경고: 삭제 토큰을 키체인에 저장하지 못했어요. 이 기기에서는 내릴 수 없어요")
            return 0
        case .failure(let error):
            return fail(CommunityPublisher.uploadErrorText(error))
        case nil:
            return fail("응답 없음")
        }
    }

    private static func unpublish(id: String) -> Int32 {
        guard CommunityClient.isSafeId(id) else { return fail("상점 스킨 id 형식이 맞지 않아요: \(id)") }
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox<Void>()
        CommunityPublisher.unpublish(id: id) { result in
            box.set(result)
            done.signal()
        }
        done.wait()
        switch box.value {
        case .success:
            print("내림 id=\(id)")
            return 0
        case .failure(let error):
            return fail(error.text)
        case nil:
            return fail("응답 없음")
        }
    }

    private static func fail(_ text: String) -> Int32 {
        print("실패: \(text)")
        return 1
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// 다른 큐에서 온 결과를 명령줄 흐름으로 넘기는 상자.
final class ResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<T, CommunityApiError>?

    func set(_ result: Result<T, CommunityApiError>) {
        lock.lock()
        stored = result
        lock.unlock()
    }

    var value: Result<T, CommunityApiError>? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
