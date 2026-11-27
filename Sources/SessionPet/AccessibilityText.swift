import Foundation

/// VoiceOver가 읽는 문구를 만드는 순수 함수 모음. 화면 문구와 같은 단어를 쓴다.
enum AccessibilityText {
    static let petFallbackName = "세션 펫"
    static let noSessions = "실행 중인 세션이 없어요"

    /// 펫 뷰 라벨. 이름(없으면 "세션 펫"), 0이 아닌 상태별 개수, 가장 오래 기다린 세션 제목을 쉼표로 잇는다.
    static func petLabel(name: String?, waiting: Int, working: Int, idle: Int, longestWaiting: String?) -> String {
        var parts = [PetName.nonEmpty(name) ?? petFallbackName]
        var counts: [String] = []
        if waiting > 0 { counts.append("\(SessionState.waiting.groupTitle) \(waiting)개") }
        if working > 0 { counts.append("\(SessionState.working.groupTitle) \(working)개") }
        if idle > 0 { counts.append("\(SessionState.idle.groupTitle) \(idle)개") }
        parts.append(contentsOf: counts.isEmpty ? [noSessions] : counts)
        if let title = longestWaiting, !title.isEmpty { parts.append("가장 오래 기다림 \(title)") }
        return parts.joined(separator: ", ")
    }

    /// 세션 목록 행 라벨. 제목, 상태, 경과 시간을 쉼표로 잇는다.
    static func sessionRowLabel(title: String, state: SessionState, elapsed: String) -> String {
        "\(title), \(state.groupTitle), \(elapsed)"
    }

    /// 세션 목록의 사용량 줄 라벨. 화면에 줄여 보이는 항목까지 모두 쉼표로 잇는다.
    static func usageLineLabel(items: [String]) -> String {
        "Claude 사용량, " + items.joined(separator: ", ")
    }

    /// 세션 목록의 계정 줄 라벨. 이메일, 조직 이름 순이다.
    static func accountLabel(_ account: ClaudeAccount) -> String {
        guard let organization = account.organization else { return "Claude 계정 \(account.email)" }
        return "Claude 계정 \(account.email), \(organization)"
    }

    /// 스킨 상점 카드 라벨. 스킨 이름, 제작자, 받은 여부를 쉼표로 잇는다.
    static func skinCardLabel(name: String, author: String, installed: Bool) -> String {
        "\(name), 제작자 \(author), \(installed ? "받음" : "안 받음")"
    }

    /// 스킨 상세 시트의 상태 미리보기 칸 라벨. 쓰지 않는 칸이면 그렇다고 덧붙인다.
    static func skinStateCellLabel(slot: SkinSlot, used: Bool) -> String {
        "\(slot.label) 상태 미리보기" + (used ? "" : ", 쓰지 않음")
    }
}

/// 접근성 문구 점검(`--check-accessibility`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 창을 띄우지 않고 문구 생성 함수만 확인한다.
enum AccessibilityCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ actual: String, _ expected: String) {
            if actual != expected {
                failures += 1
                print("실패: \(name)\n  기대: \(expected)\n  실제: \(actual)")
            }
        }

        expect("이름 있고 세 상태 모두",
               AccessibilityText.petLabel(name: "노노카", waiting: 1, working: 2, idle: 7, longestWaiting: "결제 취소 API 리뷰 반영"),
               "노노카, 확인 필요 1개, 작업 중 2개, 완료 7개, 가장 오래 기다림 결제 취소 API 리뷰 반영")
        expect("이름 없으면 세션 펫",
               AccessibilityText.petLabel(name: nil, waiting: 0, working: 3, idle: 0, longestWaiting: nil),
               "세션 펫, 작업 중 3개")
        expect("이름이 공백뿐이면 세션 펫",
               AccessibilityText.petLabel(name: "  \n ", waiting: 0, working: 1, idle: 0, longestWaiting: nil),
               "세션 펫, 작업 중 1개")
        expect("이름은 정규화해서 읽음",
               AccessibilityText.petLabel(name: " 노노카 ", waiting: 2, working: 0, idle: 0, longestWaiting: nil),
               "노노카, 확인 필요 2개")
        expect("세션이 없으면 안내 문구",
               AccessibilityText.petLabel(name: nil, waiting: 0, working: 0, idle: 0, longestWaiting: nil),
               "세션 펫, 실행 중인 세션이 없어요")
        expect("대기 세션 제목이 비면 붙이지 않음",
               AccessibilityText.petLabel(name: "노노카", waiting: 1, working: 0, idle: 0, longestWaiting: ""),
               "노노카, 확인 필요 1개")

        expect("확인 필요 행",
               AccessibilityText.sessionRowLabel(title: "결제 취소 API 리뷰 반영", state: .waiting, elapsed: "3분 전"),
               "결제 취소 API 리뷰 반영, 확인 필요, 3분 전")
        expect("작업 중 행",
               AccessibilityText.sessionRowLabel(title: "배포 점검", state: .working, elapsed: "방금"),
               "배포 점검, 작업 중, 방금")
        expect("완료 행",
               AccessibilityText.sessionRowLabel(title: "문서 정리", state: .idle, elapsed: "2시간 전"),
               "문서 정리, 완료, 2시간 전")

        expect("설치된 스킨 카드",
               AccessibilityText.skinCardLabel(name: "노노카", author: "week-ends", installed: true),
               "노노카, 제작자 week-ends, 받음")
        expect("설치 전 스킨 카드",
               AccessibilityText.skinCardLabel(name: "노노카", author: "week-ends", installed: false),
               "노노카, 제작자 week-ends, 안 받음")
        expect("상태 미리보기 칸",
               AccessibilityText.skinStateCellLabel(slot: .working, used: true),
               "작업 상태 미리보기")
        expect("쓰지 않는 상태 미리보기 칸",
               AccessibilityText.skinStateCellLabel(slot: .usage, used: false),
               "사용량 경고 상태 미리보기, 쓰지 않음")

        let slotLabels = SkinSlot.allCases.map { AccessibilityText.skinStateCellLabel(slot: $0, used: true) }
        if Set(slotLabels).count != SkinSlot.allCases.count {
            failures += 1
            print("실패: 상태 미리보기 칸 라벨이 서로 달라야 함")
        }

        print(failures == 0 ? "통과: 접근성 문구" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
