import AppKit
import SwiftUI

/// 말풍선 스타일 점검(`--check-bubble [결과 폴더]`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 저장소를 읽거나 쓰지 않고 메모리 안에서만 확인한다. 결과 폴더를 주면 네 모양과 대표 색 둘의 미리보기를 오프스크린으로 합성한 `bubbles.png`를 남긴다.
@MainActor
enum BubbleCheck {
    static func run(_ args: [String]) -> Int32 {
        var failures = 0
        func expect(_ name: String, _ actual: Bool) {
            if !actual {
                failures += 1
                print("실패: \(name)")
            }
        }
        _ = NSApplication.shared

        expect("기본 스타일은 둥근 상자, 기본 흰색, 테두리 켬", BubbleStyle.standard == BubbleStyle(shape: .roundedBox, color: .standard, bordered: true))
        expect("기본 직렬화", BubbleStyle.standard.serialized == #"{"bordered":true,"color":"standard","shape":"roundedBox"}"#)
        expect("기본값 복원", BubbleStyle(stored: BubbleStyle.standard.serialized) == .standard)
        var roundTrips = true
        for shape in BubbleShapeKind.allCases {
            for color in BubbleColorPreset.allCases {
                for bordered in [true, false] {
                    let style = BubbleStyle(shape: shape, color: color, bordered: bordered)
                    if BubbleStyle(stored: style.serialized) != style { roundTrips = false }
                }
            }
        }
        expect("모든 조합 직렬화 후 복원", roundTrips)
        expect("저장값이 없으면 기본값", BubbleStyle(stored: nil) == .standard)
        expect("빈 문자열이면 기본값", BubbleStyle(stored: "") == .standard)
        expect("깨진 JSON이면 기본값", BubbleStyle(stored: #"{"shape":"cloud","color":"#) == .standard)
        expect("객체가 아닌 JSON이면 기본값", BubbleStyle(stored: "[1, 2]") == .standard && BubbleStyle(stored: #""cloud""#) == .standard)
        expect("모르는 모양은 그 항목만 기본값", BubbleStyle(stored: #"{"shape":"hexagon","color":"pink","bordered":false}"#) == BubbleStyle(shape: .roundedBox, color: .pink, bordered: false))
        expect("없는 항목은 기본값", BubbleStyle(stored: #"{"shape":"cloud"}"#) == BubbleStyle(shape: .cloud, color: .standard, bordered: true))
        expect("모르는 항목이 있어도 읽음", BubbleStyle(stored: #"{"shape":"memo","color":"dark","bordered":true,"font":"hand"}"#) == BubbleStyle(shape: .memo, color: .dark, bordered: true))
        expect("항목이 네 가지가 아니어도 직렬화는 항상 같은 글자열", BubbleStyle(shape: .cloud, color: .mint, bordered: false).serialized == #"{"bordered":false,"color":"mint","shape":"cloud"}"#)
        expect("모양 4종", BubbleShapeKind.allCases.count == 4)
        expect("색 프리셋 6종", BubbleColorPreset.allCases.count == 6)
        expect("모양 이름", BubbleShapeKind.allCases.map(\.label) == ["둥근 상자", "구름", "꼬리 달린 말풍선", "손글씨 메모"])
        expect("색 이름", BubbleColorPreset.allCases.map(\.label) == ["기본 흰색", "크림", "분홍", "하늘", "민트", "다크"])

        let palette = BubbleColorPreset.standard.palette
        expect("기본 흰색은 시스템 색을 따름", palette.background == nil && palette.text == nil && palette.border == nil)
        var presetsComplete = true
        for preset in BubbleColorPreset.allCases where preset != .standard {
            let p = preset.palette
            if p.background == nil || p.text == nil || p.border == nil { presetsComplete = false }
        }
        expect("나머지 프리셋은 배경, 글자, 테두리가 모두 있음", presetsComplete)
        expect("프리셋 배경이 서로 다름", Set(BubbleColorPreset.allCases.compactMap { $0.palette.background }).count == 5)
        func luminance(_ c: RGBColor) -> Double { 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b }
        var contrast = true
        for preset in BubbleColorPreset.allCases {
            guard let bg = preset.palette.background, let text = preset.palette.text else { continue }
            if abs(luminance(bg) - luminance(text)) < 0.5 { contrast = false }
        }
        expect("배경과 글자 밝기 차이가 0.5 이상", contrast)

        expect("둥근 상자 꼬리는 종전 8pt", BubbleShapeKind.roundedBox.tail == 8 && PetLayout.bubbleTail == 8)
        let frame = CGRect(x: 0, y: 0, width: BubbleView.width, height: 72)
        var paths: [BubbleShapeKind: Path] = [:]
        for kind in BubbleShapeKind.allCases {
            for onBottom in [true, false] {
                let path = kind.outline(tailX: 150, tailOnBottom: onBottom).path(in: frame)
                let box = path.boundingRect
                expect("\(kind.rawValue) 경로가 비어 있지 않음(꼬리 \(onBottom ? "아래" : "위"))", !path.isEmpty && box.width > frame.width * 0.9 && box.height > frame.height * 0.6)
                expect("\(kind.rawValue) 경로가 말풍선 사각형 근처 안(꼬리 \(onBottom ? "아래" : "위"))", box.insetBy(dx: 6, dy: 6).minX >= frame.minX - 1 && box.maxX <= frame.maxX + 6 && box.minY >= frame.minY - 6 && box.maxY <= frame.maxY + 6)
                if onBottom { paths[kind] = path }
            }
            let bottom = kind.outline(tailX: 150, tailOnBottom: true).path(in: frame).boundingRect
            let top = kind.outline(tailX: 150, tailOnBottom: false).path(in: frame).boundingRect
            expect("\(kind.rawValue) 꼬리가 펫 쪽으로 뻗음", bottom.maxY >= frame.maxY - 2 && top.minY <= frame.minY + 2)
        }
        expect("네 모양의 경로가 서로 다름", Set(paths.values.map { $0.description }).count == 4)
        expect("꼬리 길이가 모양마다 있음", BubbleShapeKind.allCases.allSatisfy { $0.tail >= 8 })

        expect("진단 줄 기본", BubbleStyle.diagnosticsLine(stored: nil) == "말풍선: 둥근 상자/기본 흰색/글꼴 시스템")
        expect("진단 줄 지정", BubbleStyle.diagnosticsLine(stored: BubbleStyle(shape: .cloud, color: .pink, bordered: false).serialized) == "말풍선: 구름/분홍/글꼴 시스템")
        expect("진단 줄 깨진 값", BubbleStyle.diagnosticsLine(stored: "{깨짐") == "말풍선: 둥근 상자/기본 흰색/글꼴 시스템")

        expect("설정 키 목록에 bubbleStyle", Telemetry.settingKeys.contains(BubbleStyle.defaultsKey))
        expect("기능 이름은 bubble-style", Telemetry.featureName(forSetting: BubbleStyle.defaultsKey) == "bubble-style")
        let off = [BubbleStyle.defaultsKey: ""]
        let on = [BubbleStyle.defaultsKey: BubbleStyle(shape: .cloud, color: .pink, bordered: false).serialized]
        let events = Telemetry.settingChangeEvents(old: off, new: on, ts: 1)
        expect("스타일을 바꾸면 setting_changed bubble-style 한 건", events.count == 1 && events[0].name == "setting_changed" && events[0].feature == "bubble-style")
        expect("모양만 바뀌어도 한 건", Telemetry.settingChangeEvents(old: on, new: [BubbleStyle.defaultsKey: BubbleStyle(shape: .memo, color: .pink, bordered: false).serialized], ts: 1).count == 1)
        expect("값이 같으면 이벤트 없음", Telemetry.settingChangeEvents(old: on, new: on, ts: 1).isEmpty)
        if let body = Telemetry.settingChangeBody(old: off, new: on, ts: 1), let text = String(data: body, encoding: .utf8) {
            expect("페이로드에 값이 없음", !text.contains("cloud") && !text.contains("pink") && !text.contains("shape"))
            expect("페이로드에 bubble-style이 있음", text.contains("\"bubble-style\""))
            expect("페이로드에 설정 키 원문 bubbleStyle이 없음", !text.contains(BubbleStyle.defaultsKey))
        } else {
            expect("페이로드 생성", false)
        }

        let item = BubbleItem(sessionId: "demo", title: "결제 취소 API 리뷰 반영", phrase: "답 기다려요", since: Date().addingTimeInterval(-150), notice: false, next: "방식 A·B 중 선택해 답하기")
        let noticeItem = BubbleItem(sessionId: nil, title: "이미 최신이에요", phrase: "", since: nil, notice: true, action: .none)
        for (appearance, scheme) in [(NSAppearance.Name.aqua, ColorScheme.light), (.darkAqua, .dark)] {
            NSApp.appearance = NSAppearance(named: appearance)
            for (label, shown) in [("세션", item), ("안내", noticeItem), ("이름 있는 세션", item.spoken(as: "노노카"))] {
                for onBottom in [true, false] {
                    let currentView = BubbleView(model: BubbleModel(style: .standard, item: shown), tailX: 160, tailOnBottom: onBottom, onTap: {})
                    let legacyView = LegacyBubbleView(item: shown, tailX: 160, tailOnBottom: onBottom)
                    for _ in 0..<3 {
                        _ = render(currentView, scheme: scheme)
                        _ = render(legacyView, scheme: scheme)
                    }
                    let current = render(currentView, scheme: scheme)
                    let legacy = render(legacyView, scheme: scheme)
                    guard let current, let legacy else {
                        expect("기본 스타일 렌더 생성(\(label))", false)
                        continue
                    }
                    expect("기본 스타일 렌더가 종전과 픽셀 단위로 같음(\(label), \(scheme == .dark ? "어두운 모드" : "밝은 모드"), 꼬리 \(onBottom ? "아래" : "위"))",
                           current.width == legacy.width && current.height == legacy.height && current.pixels == legacy.pixels && current.pixels.contains { $0 != 0 })
                }
            }
        }
        NSApp.appearance = nil

        if let folder = outputFolder(args) {
            expect("미리보기 PNG 저장", writePreview(to: folder))
        }

        print(failures == 0 ? "통과: 말풍선 스타일" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }

    private static func outputFolder(_ args: [String]) -> String? {
        guard let i = args.firstIndex(of: "--check-bubble"), args.count > i + 1, !args[i + 1].hasPrefix("--") else { return nil }
        return args[i + 1]
    }

    private static func render<V: View>(_ view: V, scheme: ColorScheme) -> RGBABuffer? {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
        renderer.scale = 2
        return renderer.cgImage.flatMap { RGBABuffer($0) }
    }

    private static func writePreview(to folder: String) -> Bool {
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        } catch {
            return false
        }
        let item = BubbleItem(sessionId: "demo", title: "결제 취소 API 리뷰 반영", phrase: "답 기다려요", since: Date().addingTimeInterval(-180), notice: false, next: "방식 A·B 중 선택해 답하기")
            .spoken(as: "노노카")
        let colors: [BubbleColorPreset] = [.standard, .dark]
        let scene = VStack(spacing: 4) {
            ForEach(BubbleShapeKind.allCases, id: \.self) { shape in
                HStack(spacing: 20) {
                    Text(shape.label)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.black.opacity(0.7))
                        .frame(width: 110, alignment: .trailing)
                    ForEach(colors, id: \.self) { color in
                        BubbleView(model: BubbleModel(style: BubbleStyle(shape: shape, color: color, bordered: true), item: item), tailX: 160, tailOnBottom: true, onTap: {})
                    }
                }
            }
        }
        .padding(24)
        .background(Color(red: 0.86, green: 0.88, blue: 0.92))
        .environment(\.colorScheme, .light)
        NSApp.appearance = NSAppearance(named: .aqua)
        defer { NSApp.appearance = nil }
        let renderer = ImageRenderer(content: scene)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
        let path = folder + "/bubbles.png"
        do {
            try png.write(to: URL(fileURLWithPath: path))
        } catch {
            return false
        }
        print(path)
        return true
    }
}

/// 둥근 상자 도형이 스타일 구조로 나뉘기 전의 말풍선 그림. 기본 스타일 렌더를 비교하는 기준이다.
private struct LegacyBubbleShape: Shape {
    var tailX: CGFloat
    var tailOnBottom: Bool
    static let tail: CGFloat = 8

    func path(in rect: CGRect) -> Path {
        let body = tailOnBottom
            ? CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - Self.tail)
            : CGRect(x: rect.minX, y: rect.minY + Self.tail, width: rect.width, height: rect.height - Self.tail)
        var p = Path(roundedRect: body, cornerRadius: 16, style: .continuous)
        let x = min(max(tailX, rect.minX + 26), rect.maxX - 26)
        var tail = Path()
        if tailOnBottom {
            tail.move(to: CGPoint(x: x - 8, y: body.maxY - 0.5))
            tail.addQuadCurve(to: CGPoint(x: x, y: rect.maxY), control: CGPoint(x: x - 2, y: body.maxY + 1))
            tail.addQuadCurve(to: CGPoint(x: x + 8, y: body.maxY - 0.5), control: CGPoint(x: x + 2, y: body.maxY + 1))
        } else {
            tail.move(to: CGPoint(x: x - 8, y: body.minY + 0.5))
            tail.addQuadCurve(to: CGPoint(x: x, y: rect.minY), control: CGPoint(x: x - 2, y: body.minY - 1))
            tail.addQuadCurve(to: CGPoint(x: x + 8, y: body.minY + 0.5), control: CGPoint(x: x + 2, y: body.minY - 1))
        }
        tail.closeSubpath()
        p.addPath(tail)
        return p
    }
}

/// 스타일 기능을 넣기 전의 말풍선 뷰를 그대로 옮긴 기준 뷰.
private struct LegacyBubbleView: View {
    var item: BubbleItem
    var tailX: CGFloat
    var tailOnBottom: Bool

    var body: some View {
        content
            .frame(width: BubbleView.width + BubbleView.margin * 2, alignment: .top)
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(accent)
                Image(systemName: item.notice ? "info" : "exclamationmark")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(.white)
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 3) {
                label
                    .font(.system(size: 13))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let n = item.next, !item.notice {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("다음")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.tertiary)
                        Text(n)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10 + (tailOnBottom ? 0 : LegacyBubbleShape.tail))
        .padding(.bottom, 10 + (tailOnBottom ? LegacyBubbleShape.tail : 0))
        .frame(width: BubbleView.width, alignment: .leading)
        .background(
            LegacyBubbleShape(tailX: tailX - BubbleView.margin, tailOnBottom: tailOnBottom)
                .fill(Color(nsColor: .windowBackgroundColor))
                .overlay(
                    LegacyBubbleShape(tailX: tailX - BubbleView.margin, tailOnBottom: tailOnBottom)
                        .stroke(accent.opacity(0.55), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
        .padding(BubbleView.margin)
        .contentShape(Rectangle())
    }

    private var label: Text {
        let body = item.notice
            ? Text(item.title).foregroundStyle(.primary)
            : Text(item.title).fontWeight(.semibold) + Text(item.detail).foregroundStyle(phraseColor)
        guard let speaker = item.speaker else { return body }
        return Text("\(speaker): ").fontWeight(.semibold).foregroundStyle(phraseColor) + body
    }

    private var accent: Color { Color(red: 1, green: 0.52, blue: 0.2) }
    private var phraseColor: Color { Color(red: 0.95, green: 0.45, blue: 0.12) }
}
