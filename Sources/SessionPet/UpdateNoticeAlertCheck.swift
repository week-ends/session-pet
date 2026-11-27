import AppKit

/// 업데이트 확인 창 점검(`--check-update-alert`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 본문 길이(없음, 짧음, 2.4.2 `latest.json`과 같은 약 1만 2천 자, 저장소 CHANGELOG.md에서 가장 긴 절)와 화면 높이(800, 600)를 바꿔 가며
/// 창을 화면에 놓지 않고 크기만 계산해, 창 높이가 화면 높이 안에 들고 버튼이 창 안에 있는지 확인한다.
/// 창을 화면에 놓지 않고 앱을 앞으로 가져오지 않으며 설정은 읽지도 쓰지도 않는다.
@MainActor
enum UpdateNoticeAlertCheck {
    private struct Case {
        let name: String
        let notes: String
        let screenHeight: CGFloat
    }

    /// 2.4.2 `latest.json` 본문과 비슷한 길이(약 1만 2천 자, 25줄)의 가짜 본문.
    static func longSample() -> String {
        let line = "커뮤니티 글에 운영자가 반영됨을 표시하면 글 머리에 초록 라벨이 붙고 운영자 답글은 이름 옆에 운영자 배지가 붙습니다. 서버는 마이그레이션으로 두 열을 더하고 관리자 API를 더했습니다. "
        return (1...25).map { "- \($0). " + String(repeating: line, count: 2) }.joined(separator: "\n")
    }

    private static func longestChangelogSection() -> String? {
        let bundle = Bundle.main.bundleURL
        let roots = [bundle.deletingLastPathComponent().deletingLastPathComponent(), bundle.deletingLastPathComponent()]
        for root in roots {
            guard let text = try? String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8) else { continue }
            var sections: [[String]] = []
            for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let l = String(raw)
                if l.hasPrefix("## ") {
                    sections.append([])
                } else if !sections.isEmpty, !l.trimmingCharacters(in: .whitespaces).isEmpty {
                    sections[sections.count - 1].append(l)
                }
            }
            if let longest = sections.map({ $0.joined(separator: "\n") }).max(by: { $0.count < $1.count }), !longest.isEmpty { return longest }
        }
        return nil
    }

    static func run() -> Int32 {
        _ = NSApplication.shared
        var cases: [Case] = []
        let long = longSample()
        for h: CGFloat in [800, 600] {
            cases.append(Case(name: "none-\(Int(h))", notes: "", screenHeight: h))
            cases.append(Case(name: "short-\(Int(h))", notes: "- 팝업 본문이 길면 스크롤됩니다.\n- 전체 변경 사항은 릴리스 페이지에서 볼 수 있습니다.", screenHeight: h))
            cases.append(Case(name: "long-\(Int(h))", notes: long, screenHeight: h))
            if let top = longestChangelogSection() { cases.append(Case(name: "changelog-\(Int(h))", notes: top, screenHeight: h)) }
        }
        var failures = 0
        for c in cases {
            let alert = UpdateNoticeAlert.make(title: "SessionPet 새 버전", header: "2.4.2 → 2.4.3", notes: c.notes,
                                               buttons: ["받기", "나중에"], screenHeight: c.screenHeight)
            let window = alert.window
            let height = window.frame.height
            let limit = UpdateNoticeAlert.notesHeightLimit(screenHeight: c.screenHeight)
            let scrollHeight = (alert.accessoryView as? NSScrollView)?.frame.height ?? 0
            let content = window.contentView
            let inside = alert.buttons.allSatisfy { b in
                guard let content, let parent = b.superview else { return false }
                return content.bounds.insetBy(dx: -0.5, dy: -0.5).contains(parent.convert(b.frame, to: content))
            }
            var problems: [String] = []
            if height > c.screenHeight - 40 { problems.append("창 높이 \(Int(height))pt가 화면 \(Int(c.screenHeight))pt에서 메뉴 막대 여유 40pt를 뺀 값을 넘음") }
            if scrollHeight > limit + 0.5 { problems.append("본문 영역 \(Int(scrollHeight))pt가 상한 \(Int(limit))pt를 넘음") }
            if !inside { problems.append("버튼이 창 밖에 있음") }
            if alert.buttons.count != 2 { problems.append("버튼 수 \(alert.buttons.count)") }
            if c.notes.isEmpty, alert.accessoryView != nil { problems.append("본문이 없는데 스크롤 영역이 붙음") }
            if !c.notes.isEmpty, alert.accessoryView == nil { problems.append("본문이 있는데 스크롤 영역이 없음") }
            if c.name.hasPrefix("long") || c.name.hasPrefix("changelog"), abs(scrollHeight - limit) > 0.5 { problems.append("긴 본문인데 본문 영역 \(Int(scrollHeight))pt가 상한 \(Int(limit))pt와 다름") }
            if c.name.hasPrefix("short"), scrollHeight >= limit { problems.append("짧은 본문이 상한까지 늘어남") }
            if let scroll = alert.accessoryView as? NSScrollView, let doc = scroll.documentView, c.name.hasPrefix("long"), doc.frame.height <= scrollHeight { problems.append("긴 본문이 스크롤되지 않음") }
            if problems.isEmpty {
                print("통과 \(c.name) 창 높이 \(Int(height))pt 본문 영역 \(Int(scrollHeight))pt 상한 \(Int(limit))pt 글자 \(c.notes.count)")
            } else {
                failures += 1
                print("실패 \(c.name): \(problems.joined(separator: ", "))")
            }
        }
        print(failures == 0 ? "업데이트 확인 창 점검 통과 (\(cases.count)건)" : "업데이트 확인 창 점검 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
