import Foundation

/// 사용자가 지어 준 펫 이름. 말풍선 화자, 알림 제목, 펫 툴팁 첫 줄에 쓴다.
/// 기본은 빈 값이고, 비어 있으면 이름을 쓰는 모든 곳이 이름 기능이 없을 때와 같다.
enum PetName {
    static let defaultsKey = "petName"
    static let maxLength = 12

    /// 줄바꿈을 모두 지우고, 앞뒤 공백을 자르고, 12자까지만 남긴다. 자른 뒤 끝에 남은 공백도 지운다.
    static func normalize(_ raw: String) -> String {
        let trimmed = withoutNewlines(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(maxLength)).trimmingCharacters(in: .whitespaces)
    }

    /// 입력란에 남겨 둘 글자. 줄바꿈과 앞쪽 공백을 지우고 12자로 자른다. 이름 사이와 끝의 공백은 타이핑 중이라 남긴다.
    static func draft(_ raw: String) -> String {
        String(withoutNewlines(raw).drop(while: \.isWhitespace).prefix(maxLength))
    }

    /// 저장된 값을 읽어 정규화한 이름. 비어 있으면 nil이다.
    static var current: String? {
        nonEmpty(UserDefaults.standard.string(forKey: defaultsKey))
    }

    /// 입력값을 정규화해 저장한다. 비면 키를 지운다. 저장한 이름을 돌려준다.
    @discardableResult
    static func save(_ raw: String) -> String {
        let name = normalize(raw)
        if name.isEmpty {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        } else {
            UserDefaults.standard.set(name, forKey: defaultsKey)
        }
        return name
    }

    /// 저장된 문자열이 쓸 수 있는 이름이면 정규화한 값을, 아니면 nil을 돌려준다.
    static func nonEmpty(_ stored: String?) -> String? {
        guard let stored else { return nil }
        let name = normalize(stored)
        return name.isEmpty ? nil : name
    }

    /// 알림의 제목과 부제. 이름이 있으면 이름이 제목이 되고 세션 제목은 부제로 내려간다. 없으면 세션 제목이 제목이고 부제는 없다.
    static func notificationTitle(session: String, name: String?) -> (title: String, subtitle: String?) {
        guard let name = nonEmpty(name) else { return (session, nil) }
        return (name, session)
    }

    /// 툴팁 줄 목록. 이름이 있으면 맨 앞에 한 줄을 더한다.
    static func tooltipLines(_ lines: [String], name: String?) -> [String] {
        guard let name = nonEmpty(name) else { return lines }
        return [name] + lines
    }

    /// 진단 정보의 설정 줄에 넣는 문구. 이름 값은 적지 않고 설정 여부만 적는다.
    static func diagnosticsLine(stored: String?) -> String {
        "펫 이름: \(nonEmpty(stored) == nil ? "없음" : "설정됨")"
    }

    private static func withoutNewlines(_ raw: String) -> String {
        String(String.UnicodeScalarView(raw.unicodeScalars.filter { !CharacterSet.newlines.contains($0) }))
    }
}

/// 펫 이름 점검(`--check-pet-name`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 저장소를 읽거나 쓰지 않고 메모리 안에서만 확인한다.
enum PetNameCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ actual: Bool) {
            if !actual {
                failures += 1
                print("실패: \(name)")
            }
        }

        expect("앞뒤 공백 제거", PetName.normalize("  노노카  ") == "노노카")
        expect("가운데 공백은 유지", PetName.normalize(" 노 노카 ") == "노 노카")
        expect("줄바꿈 제거", PetName.normalize("노노\n카") == "노노카")
        expect("CRLF와 탭 줄 제거", PetName.normalize("\r\n노노카\r\n\t") == "노노카")
        expect("유니코드 줄바꿈 제거", PetName.normalize("노노\u{2028}카\u{2029}") == "노노카")
        expect("공백만 있으면 빈 값", PetName.normalize("   \n  ").isEmpty)
        expect("빈 문자열은 빈 값", PetName.normalize("").isEmpty)
        expect("12자는 그대로", PetName.normalize("가나다라마바사아자차카타") == "가나다라마바사아자차카타")
        expect("13자는 12자로 자름", PetName.normalize("가나다라마바사아자차카타파") == "가나다라마바사아자차카타")
        expect("자른 끝이 공백이면 그 공백도 지움", PetName.normalize("가나다라마바사아자차카 타") == "가나다라마바사아자차카")
        expect("이모지는 한 글자로 셈", PetName.normalize(String(repeating: "🐱", count: 13)) == String(repeating: "🐱", count: 12))
        expect("결합 이모지도 한 글자로 셈", PetName.normalize(String(repeating: "👨‍👩‍👧", count: 13)).count == 12)
        expect("정규화는 반복해도 같음", PetName.normalize(PetName.normalize(" 가나다라마바사아자차카타파 ")) == "가나다라마바사아자차카타")

        expect("입력란은 앞쪽 공백을 지움", PetName.draft("   노노") == "노노")
        expect("입력란은 타이핑 중인 끝 공백을 남김", PetName.draft("노노 ") == "노노 ")
        expect("입력란은 줄바꿈을 지움", PetName.draft("노\n노") == "노노")
        expect("입력란은 12자로 자름", PetName.draft("가나다라마바사아자차카타파").count == 12)
        expect("입력란 끝 공백이 저장 때 지워짐", PetName.normalize(PetName.draft("노노 ")) == "노노")

        expect("저장값이 없으면 nil", PetName.nonEmpty(nil) == nil)
        expect("저장값이 공백뿐이면 nil", PetName.nonEmpty(" \n ") == nil)
        expect("저장값은 정규화해서 돌려줌", PetName.nonEmpty(" 노노카 ") == "노노카")

        let legacy = PetName.notificationTitle(session: "결제 취소 API 리뷰 반영", name: nil)
        expect("이름이 없으면 알림 제목은 세션 제목 그대로", legacy.title == "결제 취소 API 리뷰 반영" && legacy.subtitle == nil)
        let blank = PetName.notificationTitle(session: "결제 취소 API 리뷰 반영", name: "  ")
        expect("이름이 공백뿐이어도 알림 제목은 종전과 같음", blank.title == legacy.title && blank.subtitle == nil)
        let named = PetName.notificationTitle(session: "결제 취소 API 리뷰 반영", name: "노노카")
        expect("이름이 있으면 알림 제목은 이름, 부제는 세션 제목", named.title == "노노카" && named.subtitle == "결제 취소 API 리뷰 반영")

        let since = Date().addingTimeInterval(-180)
        let waiting = BubbleItem(sessionId: "s1", title: "결제 취소 API 리뷰 반영", phrase: "답 기다려요", since: since, notice: false)
        let legacyText = "결제 취소 API 리뷰 반영 · 답 기다려요 (\(Elapsed.short(from: since)))"
        expect("이름이 없으면 말풍선 문구는 종전과 같음", waiting.plainText == legacyText)
        expect("이름이 없으면 화자 없음", waiting.spoken(as: nil).speaker == nil)
        expect("이름이 공백뿐이면 말풍선이 그대로", waiting.spoken(as: "  \n ") == waiting)
        expect("이름이 없으면 말풍선 항목이 종전과 같음", waiting.spoken(as: nil) == waiting)
        expect("이름이 있으면 화자로 앞에 붙음", waiting.spoken(as: "노노카").plainText == "노노카: " + legacyText)
        expect("이름은 정규화해서 붙음", waiting.spoken(as: " 노노카 ").speaker == "노노카")
        let notice = BubbleItem(sessionId: nil, title: "이미 최신이에요", phrase: "", since: nil, notice: true, action: .none)
        expect("이름이 없으면 안내 말풍선도 종전과 같음", notice.plainText == "이미 최신이에요" && notice.spoken(as: nil) == notice)
        expect("이름이 있으면 안내 말풍선에도 화자", notice.spoken(as: "노노카").plainText == "노노카: 이미 최신이에요")

        let base = ["대기 2 · 작업 1", "5시간 사용량 31%"]
        expect("이름이 없으면 툴팁 줄이 그대로", PetName.tooltipLines(base, name: nil) == base)
        expect("이름이 공백뿐이면 툴팁 줄이 그대로", PetName.tooltipLines(base, name: " ") == base)
        expect("이름이 있으면 툴팁 첫 줄", PetName.tooltipLines(base, name: "노노카") == ["노노카"] + base)

        expect("진단 줄 이름 없음", PetName.diagnosticsLine(stored: nil) == "펫 이름: 없음")
        expect("진단 줄 공백뿐이면 없음", PetName.diagnosticsLine(stored: "  ") == "펫 이름: 없음")
        let diagnostics = PetName.diagnosticsLine(stored: "노노카")
        expect("진단 줄 이름 설정됨", diagnostics == "펫 이름: 설정됨")
        expect("진단 줄에 이름 값이 없음", !diagnostics.contains("노노카"))

        let secret = "노노카"
        let off: [String: String] = [PetName.defaultsKey: ""]
        let on: [String: String] = [PetName.defaultsKey: secret]
        expect("설정 키 목록에 petName", Telemetry.settingKeys.contains(PetName.defaultsKey))
        expect("기능 이름은 pet-name", Telemetry.featureName(forSetting: PetName.defaultsKey) == "pet-name")
        let events = Telemetry.settingChangeEvents(old: off, new: on, ts: 1)
        expect("이름을 바꾸면 setting_changed pet-name 한 건", events.count == 1 && events[0].name == "setting_changed" && events[0].feature == "pet-name")
        expect("값이 같으면 이벤트 없음", Telemetry.settingChangeEvents(old: on, new: on, ts: 1).isEmpty)
        expect("이름을 지워도 pet-name 한 건", Telemetry.settingChangeEvents(old: on, new: off, ts: 1).map(\.feature) == ["pet-name"])
        if let body = Telemetry.settingChangeBody(old: off, new: on, ts: 1), let text = String(data: body, encoding: .utf8) {
            expect("페이로드에 이름 값이 없음", !text.contains(secret))
            expect("페이로드에 키 이름 pet-name이 있음", text.contains("\"pet-name\""))
            expect("페이로드에 설정 키 원문 petName이 없음", !text.contains(PetName.defaultsKey))
        } else {
            expect("페이로드 생성", false)
        }

        print(failures == 0 ? "통과: 펫 이름" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
