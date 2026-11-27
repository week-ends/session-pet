import AppKit
import SwiftUI

/// 배지 점검(`--check-badge`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 저장은 시험용 임시 UserDefaults 영역에서만 하고 사용자 설정과 앱 창은 건드리지 않는다.
/// 글자 잉크의 가운데가 배지 한가운데에서 얼마나 벗어나는지는 오프스크린 렌더 픽셀로 잰다.
@MainActor
enum BadgeCheck {
    static let tolerance: Double = 0.5
    private static let scale: CGFloat = 4

    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ actual: Bool) {
            if !actual {
                failures += 1
                print("실패: \(name)")
            }
        }
        _ = NSApplication.shared

        expect("기본 스타일은 알약, 보통, 스킨 위치, 보임", BadgeStyle.standard == BadgeStyle(background: nil, text: nil, shape: .pill, size: .normal, placement: .skin, hidden: false))
        expect("기본 직렬화는 빈 객체", BadgeStyle.standard.serialized == "{}")
        expect("기본값 복원", BadgeStyle(stored: BadgeStyle.standard.serialized) == .standard)
        expect("기본 색은 종전 그라데이션과 흰 글자", BadgeStyle.standard.gradientColors.top == BadgePalette.defaultTop && BadgeStyle.standard.gradientColors.bottom == BadgePalette.defaultBottom && BadgeStyle.standard.textColor == BadgePalette.defaultText)
        expect("저장값이 없으면 기본값", BadgeStyle(stored: nil) == .standard)
        expect("빈 문자열이면 기본값", BadgeStyle(stored: "") == .standard)
        expect("깨진 JSON이면 기본값", BadgeStyle(stored: #"{"shape":"circle","size":"#) == .standard)
        expect("객체가 아닌 JSON이면 기본값", BadgeStyle(stored: "[1, 2]") == .standard)
        expect("모르는 모양은 그 항목만 기본값", BadgeStyle(stored: #"{"shape":"star","size":"large"}"#) == BadgeStyle(size: .large))
        expect("잘못된 색은 기본색", BadgeStyle(stored: ##"{"background":"파랑","text":"#12"}"##) == .standard)
        expect("모양 3종", BadgeShapeKind.allCases.map(\.label) == ["원", "둥근 사각형", "알약"])
        expect("크기 3단계", BadgeSize.allCases.map(\.label) == ["작게", "보통", "크게"] && BadgeSize.normal.multiplier == 1 && BadgeSize.small.multiplier < 1 && BadgeSize.large.multiplier > 1)
        expect("위치 선택지", BadgePlacement.allCases.map(\.label) == ["스킨 설정 따름", "오른쪽 위", "왼쪽 위"])

        let blue = RGBColor(hex: "#3373F2")!
        let custom = BadgeStyle(background: blue, text: RGBColor(hex: "#1A1A1F")!, shape: .roundedRect, size: .large, placement: .topLeft, hidden: true)
        expect("지정 스타일 직렬화 후 복원", BadgeStyle(stored: custom.serialized) == custom)
        var roundTrips = true
        for shape in BadgeShapeKind.allCases {
            for size in BadgeSize.allCases {
                for placement in BadgePlacement.allCases {
                    for hidden in [true, false] {
                        for background in [nil, blue] {
                            let style = BadgeStyle(background: background, text: background == nil ? nil : RGBColor(hex: "#FFEB66")!, shape: shape, size: size, placement: placement, hidden: hidden)
                            if BadgeStyle(stored: style.serialized) != style { roundTrips = false }
                        }
                    }
                }
            }
        }
        expect("모든 조합 직렬화 후 복원", roundTrips)

        let suiteName = "SessionPetBadgeCheck-\(UUID().uuidString)"
        if let suite = UserDefaults(suiteName: suiteName) {
            suite.set(custom.serialized, forKey: BadgeStyle.defaultsKey)
            expect("저장한 값을 다시 읽으면 같음", BadgeStyle(stored: suite.string(forKey: BadgeStyle.defaultsKey)) == custom)
            suite.removePersistentDomain(forName: suiteName)
            expect("저장값을 지우면 기본값", BadgeStyle(stored: suite.string(forKey: BadgeStyle.defaultsKey)) == .standard)
        } else {
            expect("시험용 저장 영역 열기", false)
        }
        expect("설정 키 이름", BadgeStyle.defaultsKey == "badgeStyle")

        expect("위치는 스킨 설정을 따름", BadgeStyle.standard.position(skin: .topRight) == .topRight && BadgeStyle.standard.position(skin: .topLeft) == .topLeft && BadgeStyle.standard.position(skin: .hidden) == .hidden)
        expect("위치를 고르면 스킨 설정보다 우선", BadgeStyle(placement: .topLeft).position(skin: .topRight) == .topLeft && BadgeStyle(placement: .topRight).position(skin: .topLeft) == .topRight)
        expect("숨기면 어떤 위치든 숨김", BadgeStyle(placement: .topLeft, hidden: true).position(skin: .topRight) == .hidden)

        expect("기본 폭은 한 자리 20pt, 두 자리 26pt", CountBadge.width(for: "1", shape: .pill) == 20 && CountBadge.width(for: "12", shape: .pill) == 26 && CountBadge.width(for: "9", shape: .roundedRect) == 20 && CountBadge.width(for: "12", shape: .roundedRect) == 26)
        expect("원은 한 자리와 두 자리 모두 정사각", CountBadge.width(for: "1", shape: .circle) == CountBadge.height && CountBadge.width(for: "12", shape: .circle) == CountBadge.height)

        for text in ["1", "7", "12", "9+", "99", "100"] {
            let width = CountBadge.width(for: text, shape: .pill)
            let label = BadgeGlyphLabel(text: text, size: CountBadge.fontSize, weight: .heavy, color: RGBColor(r: 1, g: 1, b: 1), frameSize: CGSize(width: width, height: CountBadge.height))
            guard let image = render(label), let box = inkBox(image, where: { $0.a >= 128 }) else {
                expect("글자 렌더 생성(\(text))", false)
                continue
            }
            let dx = abs((box.midX) / Double(scale) - Double(width) / 2)
            let dy = abs((box.midY) / Double(scale) - Double(CountBadge.height) / 2)
            expect("글자 가운데 오차 \(tolerance)pt 이하(\(text)) 가로 \(fmt(dx)) 세로 \(fmt(dy))", dx <= tolerance && dy <= tolerance)
        }

        for shape in BadgeShapeKind.allCases {
            for text in ["1", "12", "9+"] {
                let style = BadgeStyle(background: RGBColor(r: 0, g: 0, b: 1), text: RGBColor(r: 0, g: 0, b: 0), shape: shape)
                guard let image = render(CountBadge(text: text, style: style)), let box = inkBox(image, where: { $0.a >= 200 && $0.r < 80 && $0.g < 80 && $0.b < 80 }) else {
                    expect("배지 렌더 생성(\(shape.rawValue), \(text))", false)
                    continue
                }
                let dx = abs(box.midX - Double(image.width) / 2) / Double(scale)
                let dy = abs(box.midY - Double(image.height) / 2) / Double(scale)
                expect("배지 안 글자 가운데 오차 \(tolerance)pt 이하(\(shape.rawValue), \(text)) 가로 \(fmt(dx)) 세로 \(fmt(dy))", dx <= tolerance && dy <= tolerance)
            }
        }

        let working = render(WorkingBadge(count: 12))
        if let working, let box = inkBox(working, where: { $0.a >= 200 && $0.r < 60 && $0.g > 70 && $0.g < 110 && $0.b < 90 }) {
            let dy = abs(box.midY - Double(working.height) / 2) / Double(scale)
            expect("작업 중 배지 글자 세로 오차 \(tolerance)pt 이하 \(fmt(dy))", dy <= tolerance)
        } else {
            expect("작업 중 배지 렌더 생성", false)
        }

        let standard = render(CountBadge(count: 3))
        let recolored = render(CountBadge(count: 3, style: BadgeStyle(background: blue)))
        expect("색을 바꾸면 렌더가 달라짐", standard != nil && recolored != nil && standard?.pixels != recolored?.pixels)
        let circle = render(CountBadge(count: 3, style: BadgeStyle(shape: .circle)))
        let rounded = render(CountBadge(count: 3, style: BadgeStyle(shape: .roundedRect)))
        expect("모양을 바꾸면 렌더가 달라짐", circle != nil && rounded != nil && circle?.pixels != rounded?.pixels && standard?.pixels != rounded?.pixels)

        print(failures == 0 ? "통과: 배지" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }

    private struct Pixel {
        var r: Int
        var g: Int
        var b: Int
        var a: Int
    }

    private static func fmt(_ value: Double) -> String { String(format: "%.2f", value) }

    private static func render<V: View>(_ view: V) -> RGBABuffer? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        return renderer.cgImage.flatMap { RGBABuffer($0) }
    }

    /// 조건에 맞는 픽셀을 모두 감싸는 사각형의 가운데. 픽셀 좌표이고 가장자리 칸의 반 칸을 포함한다. 색은 곱해지지 않은 값으로 되돌려 비교한다.
    private static func inkBox(_ image: RGBABuffer, where match: (Pixel) -> Bool) -> (midX: Double, midY: Double)? {
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in 0..<image.height {
            for x in 0..<image.width {
                let i = (y * image.width + x) * 4
                let a = Int(image.pixels[i + 3])
                guard a > 0 else { continue }
                let r = Int(image.pixels[i]) * 255 / a
                let g = Int(image.pixels[i + 1]) * 255 / a
                let b = Int(image.pixels[i + 2]) * 255 / a
                if match(Pixel(r: r, g: g, b: b, a: a)) {
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= 0 else { return nil }
        return (Double(minX + maxX + 1) / 2, Double(minY + maxY + 1) / 2)
    }
}
