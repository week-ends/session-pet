import Foundation

/// 커뮤니티 올리기의 크기 제한과 오류 문구를 확인한다. `SESSIONPET_TEST_HOOKS=1 SessionPet --check-community-upload`.
enum CommunityUploadCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ ok: Bool, _ name: String) {
            print("\(ok ? "통과" : "실패"): \(name)")
            if !ok { failures += 1 }
        }

        print("== 크기 제한 ==")
        let limit = 16 * 1024 * 1024
        expect(CommunityClient.maxUploadBytes == limit, "올리기 제한은 서버와 같은 16MB")
        expect(CommunityPublisher.sizeProblem(limit) == nil, "16MB 정확히는 올릴 수 있음")
        expect(CommunityPublisher.sizeProblem(limit - 1) == nil, "16MB보다 1바이트 작으면 올릴 수 있음")
        let over = CommunityPublisher.sizeProblem(limit + 1)
        expect(over != nil, "16MB보다 1바이트 크면 막음")
        expect(over?.contains("16MB") == true, "막는 문구에 16MB를 보임: \(over ?? "-")")
        expect(CommunityPublisher.sizeProblem(10 * 1024 * 1024 + 1) == nil, "10MB를 조금 넘는 파일도 이제 올릴 수 있음")

        print("== 올리기 오류 문구 ==")
        let unavailable = CommunityPublisher.uploadErrorText(CommunityApiError(status: 503, code: "catalog_unavailable",
                                                                               text: "공식 목록을 잠시 확인할 수 없어요. 잠시 뒤 다시 올려 주세요"))
        expect(unavailable.contains("잠시 뒤") && unavailable.contains("없음"), "503 catalog_unavailable은 잠시 뒤 다시 하거나 캐릭터 없음으로 올리라고 안내: \(unavailable)")
        let unknown = CommunityPublisher.uploadErrorText(CommunityApiError(status: 400, code: "unknown_character",
                                                                           text: "공식 캐릭터 목록에 없는 character입니다"))
        expect(unknown.contains("캐릭터") && !unknown.contains("character"), "400 unknown_character는 영문 필드 이름 없이 다시 고르라고 안내: \(unknown)")
        let large = CommunityPublisher.uploadErrorText(CommunityApiError(status: 413, code: "too_large", text: "스킨 파일은 16MB까지입니다"))
        expect(large.contains("16MB"), "413 too_large는 16MB 제한을 보임: \(large)")
        let other = CommunityPublisher.uploadErrorText(CommunityApiError(status: 429, code: "rate_limited", text: "잠시 뒤 다시 시도해 주세요"))
        expect(other == "잠시 뒤 다시 시도해 주세요", "그 밖의 오류는 서버 문구를 그대로 보임")

        print("== 캐릭터와 버전 ==")
        func body(_ fields: CommunityClient.UploadFields) -> String {
            String(decoding: CommunityClient.multipartBody(fields, skin: Data([1]), preview: Data([2]), boundary: "B"), as: UTF8.self)
        }
        func fieldValue(_ text: String, _ name: String) -> String? {
            guard let r = text.range(of: "name=\"\(name)\"\r\n\r\n") else { return nil }
            return text[r.upperBound...].components(separatedBy: "\r\n").first
        }
        let plain = body(CommunityClient.UploadFields(name: "이름", author: "닉", description: "", tags: []))
        expect(!plain.contains("name=\"character\"") && !plain.contains("name=\"version\""), "캐릭터를 안 고르면 character와 version 필드를 보내지 않음")
        expect(fieldValue(plain, "name") == "이름" && fieldValue(plain, "author") == "닉", "기존 필드는 그대로 보냄")
        let withCharacter = body(CommunityClient.UploadFields(name: "이름", author: "닉", description: "", tags: [], character: "yoo-jaesuk"))
        expect(fieldValue(withCharacter, "character") == "yoo-jaesuk" && !withCharacter.contains("name=\"version\""), "캐릭터만 고르면 character 필드만 보냄")
        let withBoth = body(CommunityClient.UploadFields(name: "이름", author: "닉", description: "", tags: [], character: "yoo-jaesuk", version: "무한상사"))
        expect(fieldValue(withBoth, "character") == "yoo-jaesuk" && fieldValue(withBoth, "version") == "무한상사", "character와 version 필드를 함께 보냄")
        expect(withBoth.hasSuffix("--B--\r\n"), "본문이 닫는 경계로 끝남")

        let official = [SkinStoreCharacter(id: "yoo-jaesuk", name: "유재석")]
        func problem(character: String?, version: String?, characters: [SkinStoreCharacter]? = official) -> String? {
            CommunityPublisher.problem(name: "이름", author: "닉", description: "", tags: [], character: character, version: version, characters: characters)
        }
        expect(problem(character: nil, version: nil) == nil, "캐릭터와 버전이 없으면 통과")
        expect(problem(character: "yoo-jaesuk", version: nil) == nil, "캐릭터만 있으면 통과")
        expect(problem(character: "yoo-jaesuk", version: "무한상사") == nil, "캐릭터와 버전이 있으면 통과")
        expect(problem(character: "yoo-jaesuk", version: "  ") == nil, "공백뿐인 버전은 없는 것으로 봄")
        expect(problem(character: nil, version: "무한상사")?.contains("캐릭터를 고른 뒤") == true, "캐릭터 없이 버전만 있으면 막음")
        expect(problem(character: nil, version: "   ") == nil, "캐릭터 없이 공백뿐인 버전은 막지 않음")
        expect(problem(character: "yoo-jaesuk", version: String(repeating: "가", count: 20)) == nil, "버전 20자는 통과")
        expect(problem(character: "yoo-jaesuk", version: String(repeating: "가", count: 21))?.contains("1~20자") == true, "버전 21자는 막음")
        expect(problem(character: "yoo-jaesuk", version: " 무한   상사 ") == nil, "공백을 정리하면 20자 이내인 버전은 통과")
        expect(problem(character: "nobody", version: nil)?.contains("공식 캐릭터 목록에 없어요") == true, "공식 목록에 없는 캐릭터는 막음")
        expect(problem(character: "nobody", version: nil, characters: nil) == nil, "목록을 주지 않으면 서버가 확인함")

        let model = MainActor.assumeIsolated { () -> (Bool, Bool, Bool, Bool) in
            let skin = SkinInfo(id: "check-upload-nonexistent", name: "x", manifest: SkinManifest(), folder: URL(fileURLWithPath: "/tmp/sessionpet-check-nonexistent"))
            let form = CommunityUploadModel(skin: skin)
            form.name = "이름"
            form.author = "닉"
            form.setCharacters(official)
            form.character = "yoo-jaesuk"
            form.versionText = " 무한   상사 "
            let normalized = form.version == "무한 상사" && form.inputProblem == nil
            form.setCharacters([])
            let reset = form.character == nil
            form.versionText = "무한상사"
            let blocked = form.inputProblem != nil
            form.versionText = ""
            return (normalized, reset, blocked, form.inputProblem == nil)
        }
        expect(model.0, "올리기 창이 버전 공백을 정리해 보냄")
        expect(model.1, "목록이 비면 고른 캐릭터를 없음으로 돌림")
        expect(model.2, "캐릭터가 없어진 뒤 버전이 남아 있으면 막음")
        expect(model.3, "버전을 지우면 다시 올릴 수 있음")

        print(failures == 0 ? "통과: 커뮤니티 올리기 점검" : "실패: \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
