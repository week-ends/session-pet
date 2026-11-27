import AppKit
import Combine
import SwiftUI

/// 말풍선 모양 종류. 저장 문자열이 곧 `rawValue`다.
enum BubbleShapeKind: String, Codable, CaseIterable, Sendable {
    case roundedBox
    case cloud
    case speech
    case memo

    /// 설정 창에 보이는 이름.
    var label: String {
        switch self {
        case .roundedBox: return "둥근 상자"
        case .cloud: return "구름"
        case .speech: return "꼬리 달린 말풍선"
        case .memo: return "손글씨 메모"
        }
    }

    /// 펫 쪽으로 튀어나오는 꼬리 길이. 말풍선 위·아래 안쪽 여백에 더해진다.
    var tail: CGFloat {
        switch self {
        case .roundedBox: return RoundedBoxBubble.tail
        case .cloud: return CloudBubble.tail
        case .speech: return SpeechBubble.tail
        case .memo: return MemoBubble.tail
        }
    }

    /// 이 모양의 도형. 꼬리는 `tailX` 위치에서 위 또는 아래로 붙는다.
    func outline(tailX: CGFloat, tailOnBottom: Bool) -> AnyShape {
        switch self {
        case .roundedBox: return AnyShape(RoundedBoxBubble(tailX: tailX, tailOnBottom: tailOnBottom))
        case .cloud: return AnyShape(CloudBubble(tailX: tailX, tailOnBottom: tailOnBottom))
        case .speech: return AnyShape(SpeechBubble(tailX: tailX, tailOnBottom: tailOnBottom))
        case .memo: return AnyShape(MemoBubble(tailX: tailX, tailOnBottom: tailOnBottom))
        }
    }
}

/// 말풍선 색 프리셋. 배경, 글자, 테두리 색이 한 세트다. 기본 흰색은 시스템 색을 따라 밝은 모드와 어두운 모드에서 달라지고, 나머지는 고정색이다.
enum BubbleColorPreset: String, Codable, CaseIterable, Sendable {
    case standard
    case cream
    case pink
    case sky
    case mint
    case dark

    /// 설정 창에 보이는 이름.
    var label: String {
        switch self {
        case .standard: return "기본 흰색"
        case .cream: return "크림"
        case .pink: return "분홍"
        case .sky: return "하늘"
        case .mint: return "민트"
        case .dark: return "다크"
        }
    }

    /// 프리셋의 색 세트. 기본 흰색은 값이 없고 종전 시스템 색과 스킨 강조색을 그대로 쓴다.
    var palette: BubblePalette {
        switch self {
        case .standard: return BubblePalette(background: nil, text: nil, border: nil)
        case .cream:
            return BubblePalette(background: RGBColor(r: 1.00, g: 0.97, b: 0.88), text: RGBColor(r: 0.24, g: 0.19, b: 0.10), border: RGBColor(r: 0.85, g: 0.72, b: 0.45))
        case .pink:
            return BubblePalette(background: RGBColor(r: 1.00, g: 0.90, b: 0.93), text: RGBColor(r: 0.35, g: 0.12, b: 0.22), border: RGBColor(r: 0.93, g: 0.55, b: 0.70))
        case .sky:
            return BubblePalette(background: RGBColor(r: 0.88, g: 0.95, b: 1.00), text: RGBColor(r: 0.10, g: 0.22, b: 0.38), border: RGBColor(r: 0.50, g: 0.72, b: 0.93))
        case .mint:
            return BubblePalette(background: RGBColor(r: 0.87, g: 0.98, b: 0.93), text: RGBColor(r: 0.08, g: 0.28, b: 0.20), border: RGBColor(r: 0.45, g: 0.80, b: 0.65))
        case .dark:
            return BubblePalette(background: RGBColor(r: 0.16, g: 0.17, b: 0.20), text: RGBColor(r: 0.94, g: 0.94, b: 0.96), border: RGBColor(r: 0.45, g: 0.47, b: 0.55))
        }
    }
}

/// 색 프리셋 하나의 배경, 글자, 테두리 색. nil이면 종전 기본 표현을 쓴다.
struct BubblePalette: Equatable, Sendable {
    var background: RGBColor?
    var text: RGBColor?
    var border: RGBColor?
}

/// 말풍선 스타일. 모양, 색 프리셋, 테두리 켬·끔, 글꼴, 글자 크기를 담고 UserDefaults 키 `bubbleStyle`에 JSON 문자열로 저장한다.
/// 읽을 때는 항목마다 따로 해석하므로 새 항목을 더해도 이전에 저장한 값이 기본값으로 채워져 읽힌다.
/// 글꼴과 글자 크기는 기본값이 아닐 때만 저장 문자열에 들어가므로 글꼴을 쓰지 않은 저장값은 글자 하나 달라지지 않는다.
struct BubbleStyle: Codable, Equatable, Sendable {
    var shape: BubbleShapeKind
    var color: BubbleColorPreset
    var bordered: Bool
    var font: BubbleFontChoice
    var fontSize: BubbleFontSize

    static let defaultsKey = "bubbleStyle"

    /// 종전 말풍선과 같은 스타일. 둥근 상자, 기본 흰색, 테두리 켬, 시스템 글꼴, 보통 크기.
    static let standard = BubbleStyle(shape: .roundedBox, color: .standard, bordered: true)

    init(shape: BubbleShapeKind = .roundedBox, color: BubbleColorPreset = .standard, bordered: Bool = true,
         font: BubbleFontChoice = .system, fontSize: BubbleFontSize = .normal) {
        self.shape = shape
        self.color = color
        self.bordered = bordered
        self.font = font
        self.fontSize = fontSize
    }

    private enum CodingKeys: String, CodingKey {
        case shape, color, bordered, font, fontSize
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            shape: c.lenient(BubbleShapeKind.self, forKey: .shape) ?? Self.standard.shape,
            color: c.lenient(BubbleColorPreset.self, forKey: .color) ?? Self.standard.color,
            bordered: c.lenient(Bool.self, forKey: .bordered) ?? Self.standard.bordered,
            font: c.lenient(BubbleFontChoice.self, forKey: .font) ?? Self.standard.font,
            fontSize: c.lenient(BubbleFontSize.self, forKey: .fontSize) ?? Self.standard.fontSize)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(shape, forKey: .shape)
        try c.encode(color, forKey: .color)
        try c.encode(bordered, forKey: .bordered)
        if font != Self.standard.font { try c.encode(font, forKey: .font) }
        if fontSize != Self.standard.fontSize { try c.encode(fontSize, forKey: .fontSize) }
    }

    var palette: BubblePalette { color.palette }

    /// 키 순서를 고정한 JSON 문자열. 저장값 비교와 사용 통계의 변경 감지가 같은 글자열을 보게 한다.
    var serialized: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    /// 저장된 문자열을 읽는다. 없거나 깨진 JSON이면 종전 스타일이다.
    init(stored: String?) {
        guard let data = stored?.data(using: .utf8), let decoded = try? JSONDecoder().decode(BubbleStyle.self, from: data) else {
            self = .standard
            return
        }
        self = decoded
    }

    /// 진단 정보의 설정 줄에 넣는 문구. 모양, 색 이름과 글꼴 종류(시스템, 기본 글꼴 이름, 내 글꼴)만 적는다.
    static func diagnosticsLine(stored: String?) -> String {
        let style = BubbleStyle(stored: stored)
        return "말풍선: \(style.shape.label)/\(style.color.label)/글꼴 \(style.font.diagnosticsName)"
    }
}

/// 말풍선 스타일의 현재 값. 바꾸면 저장하고 떠 있는 말풍선과 설정 창 미리보기가 바로 반영한다.
@MainActor
final class BubbleStyleSettings: ObservableObject {
    static let shared = BubbleStyleSettings()

    @Published private(set) var style: BubbleStyle

    private init() {
        style = BubbleStyle(stored: UserDefaults.standard.string(forKey: BubbleStyle.defaultsKey))
    }

    /// 사용자가 고른 스타일을 저장한다. 종전 스타일로 돌아오면 저장값을 지운다.
    func set(_ value: BubbleStyle) {
        guard value != style else { return }
        style = value
        if value == .standard {
            UserDefaults.standard.removeObject(forKey: BubbleStyle.defaultsKey)
        } else {
            UserDefaults.standard.set(value.serialized, forKey: BubbleStyle.defaultsKey)
        }
    }
}

/// 둥근 상자. 본문 둥근 사각형과 꼬리를 한 도형으로 그린다. 꼬리는 위 또는 아래에 붙는다.
struct RoundedBoxBubble: Shape {
    var tailX: CGFloat
    var tailOnBottom: Bool
    static let tail: CGFloat = 8

    func path(in rect: CGRect) -> Path {
        let body = BubbleGeometry.body(rect, tail: Self.tail, tailOnBottom: tailOnBottom)
        var p = Path(roundedRect: body, cornerRadius: 16, style: .continuous)
        let x = BubbleGeometry.clampedTailX(tailX, in: rect)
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

/// 구름. 본문 가장자리를 둥근 물결로 두르고, 꼬리 자리에는 펫 쪽으로 작아지는 동그라미 두 개를 둔다.
struct CloudBubble: Shape {
    var tailX: CGFloat
    var tailOnBottom: Bool
    static let tail: CGFloat = 12
    static let bump: CGFloat = 5

    func path(in rect: CGRect) -> Path {
        let body = BubbleGeometry.body(rect, tail: Self.tail, tailOnBottom: tailOnBottom)
        let core = body.insetBy(dx: Self.bump, dy: Self.bump)
        let radius = min(18, core.height / 2, core.width / 2)
        let loop = ScallopLoop(rect: core, cornerRadius: radius)
        let count = max(8, Int((loop.length / 22).rounded()))
        let step = loop.length / CGFloat(count)
        var p = Path()
        p.move(to: loop.sample(0).point)
        for i in 0..<count {
            let a = loop.sample(CGFloat(i) * step)
            let b = loop.sample(CGFloat(i + 1) * step)
            let reach = Self.bump * 4 / 3
            p.addCurve(
                to: b.point,
                control1: CGPoint(x: a.point.x + a.normal.dx * reach, y: a.point.y + a.normal.dy * reach),
                control2: CGPoint(x: b.point.x + b.normal.dx * reach, y: b.point.y + b.normal.dy * reach))
        }
        p.closeSubpath()
        let x = BubbleGeometry.clampedTailX(tailX, in: rect)
        let direction: CGFloat = tailOnBottom ? 1 : -1
        let edge = tailOnBottom ? body.maxY : body.minY
        p.addEllipse(in: CGRect(x: x - 3.4, y: edge + direction * 4.2 - 3.4, width: 6.8, height: 6.8))
        p.addEllipse(in: CGRect(x: x - 2, y: edge + direction * 10 - 2, width: 4, height: 4))
        return p
    }
}

/// 꼬리 달린 말풍선. 모서리를 덜 둥글게 하고 펫을 향해 뾰족하게 뻗는 큰 꼬리를 붙인다.
struct SpeechBubble: Shape {
    var tailX: CGFloat
    var tailOnBottom: Bool
    static let tail: CGFloat = 14

    func path(in rect: CGRect) -> Path {
        let body = BubbleGeometry.body(rect, tail: Self.tail, tailOnBottom: tailOnBottom)
        var p = Path(roundedRect: body, cornerRadius: 10, style: .continuous)
        let x = BubbleGeometry.clampedTailX(tailX, in: rect)
        var tail = Path()
        if tailOnBottom {
            tail.move(to: CGPoint(x: x - 10, y: body.maxY - 0.5))
            tail.addQuadCurve(to: CGPoint(x: x, y: rect.maxY), control: CGPoint(x: x - 6, y: body.maxY + 5))
            tail.addQuadCurve(to: CGPoint(x: x + 8, y: body.maxY - 0.5), control: CGPoint(x: x + 1, y: body.maxY + 6))
        } else {
            tail.move(to: CGPoint(x: x - 10, y: body.minY + 0.5))
            tail.addQuadCurve(to: CGPoint(x: x, y: rect.minY), control: CGPoint(x: x - 6, y: body.minY - 5))
            tail.addQuadCurve(to: CGPoint(x: x + 8, y: body.minY + 0.5), control: CGPoint(x: x + 1, y: body.minY - 6))
        }
        tail.closeSubpath()
        p.addPath(tail)
        return p
    }
}

/// 손글씨 메모. 거의 각진 종이에 오른쪽 위 접힌 모서리를 두고 전체를 1.2도 기울인다.
struct MemoBubble: Shape {
    var tailX: CGFloat
    var tailOnBottom: Bool
    static let tail: CGFloat = 8
    static let fold: CGFloat = 14
    static let tilt: CGFloat = -1.2 * .pi / 180

    func path(in rect: CGRect) -> Path {
        let body = BubbleGeometry.body(rect, tail: Self.tail, tailOnBottom: tailOnBottom)
        let r: CGFloat = 3
        let f = Self.fold
        var p = Path()
        p.move(to: CGPoint(x: body.minX + r, y: body.minY))
        p.addLine(to: CGPoint(x: body.maxX - f, y: body.minY))
        p.addLine(to: CGPoint(x: body.maxX, y: body.minY + f))
        p.addLine(to: CGPoint(x: body.maxX, y: body.maxY - r))
        p.addQuadCurve(to: CGPoint(x: body.maxX - r, y: body.maxY), control: CGPoint(x: body.maxX, y: body.maxY))
        p.addLine(to: CGPoint(x: body.minX + r, y: body.maxY))
        p.addQuadCurve(to: CGPoint(x: body.minX, y: body.maxY - r), control: CGPoint(x: body.minX, y: body.maxY))
        p.addLine(to: CGPoint(x: body.minX, y: body.minY + r))
        p.addQuadCurve(to: CGPoint(x: body.minX + r, y: body.minY), control: CGPoint(x: body.minX, y: body.minY))
        p.closeSubpath()
        var flap = Path()
        flap.move(to: CGPoint(x: body.maxX - f, y: body.minY))
        flap.addLine(to: CGPoint(x: body.maxX, y: body.minY + f))
        flap.addLine(to: CGPoint(x: body.maxX - f, y: body.minY + f))
        flap.closeSubpath()
        p.addPath(flap)
        let x = BubbleGeometry.clampedTailX(tailX, in: rect)
        var tail = Path()
        if tailOnBottom {
            tail.move(to: CGPoint(x: x - 7, y: body.maxY - 0.5))
            tail.addLine(to: CGPoint(x: x, y: rect.maxY))
            tail.addLine(to: CGPoint(x: x + 5, y: body.maxY - 0.5))
        } else {
            tail.move(to: CGPoint(x: x - 7, y: body.minY + 0.5))
            tail.addLine(to: CGPoint(x: x, y: rect.minY))
            tail.addLine(to: CGPoint(x: x + 5, y: body.minY + 0.5))
        }
        tail.closeSubpath()
        p.addPath(tail)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let turn = CGAffineTransform(translationX: -center.x, y: -center.y)
            .concatenating(CGAffineTransform(rotationAngle: Self.tilt))
            .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
        return p.applying(turn)
    }
}

/// 네 모양이 함께 쓰는 치수 계산.
enum BubbleGeometry {
    /// 꼬리 자리를 뺀 본문 사각형.
    static func body(_ rect: CGRect, tail: CGFloat, tailOnBottom: Bool) -> CGRect {
        CGRect(x: rect.minX, y: tailOnBottom ? rect.minY : rect.minY + tail, width: rect.width, height: rect.height - tail)
    }

    /// 꼬리가 모서리에 붙지 않게 양끝에서 26pt 안쪽으로 맞춘 꼬리 위치.
    static func clampedTailX(_ x: CGFloat, in rect: CGRect) -> CGFloat {
        min(max(x, rect.minX + 26), rect.maxX - 26)
    }
}

/// 둥근 사각형 둘레 위의 점과 바깥쪽 방향. 구름 물결을 둘레에 같은 간격으로 놓는 데 쓴다.
struct ScallopLoop {
    let rect: CGRect
    let cornerRadius: CGFloat

    private var horizontal: CGFloat { rect.width - 2 * cornerRadius }
    private var vertical: CGFloat { rect.height - 2 * cornerRadius }
    private var quarter: CGFloat { .pi * cornerRadius / 2 }

    var length: CGFloat { 2 * horizontal + 2 * vertical + 4 * quarter }

    /// 윗변 왼쪽 끝에서 시계 방향으로 `distance`만큼 간 지점.
    func sample(_ distance: CGFloat) -> (point: CGPoint, normal: CGVector) {
        var s = distance.truncatingRemainder(dividingBy: length)
        if s < 0 { s += length }
        let r = cornerRadius
        if s < horizontal {
            return (CGPoint(x: rect.minX + r + s, y: rect.minY), CGVector(dx: 0, dy: -1))
        }
        s -= horizontal
        if s < quarter { return arc(center: CGPoint(x: rect.maxX - r, y: rect.minY + r), start: -.pi / 2, along: s) }
        s -= quarter
        if s < vertical {
            return (CGPoint(x: rect.maxX, y: rect.minY + r + s), CGVector(dx: 1, dy: 0))
        }
        s -= vertical
        if s < quarter { return arc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r), start: 0, along: s) }
        s -= quarter
        if s < horizontal {
            return (CGPoint(x: rect.maxX - r - s, y: rect.maxY), CGVector(dx: 0, dy: 1))
        }
        s -= horizontal
        if s < quarter { return arc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r), start: .pi / 2, along: s) }
        s -= quarter
        if s < vertical {
            return (CGPoint(x: rect.minX, y: rect.maxY - r - s), CGVector(dx: -1, dy: 0))
        }
        s -= vertical
        return arc(center: CGPoint(x: rect.minX + r, y: rect.minY + r), start: .pi, along: s)
    }

    private func arc(center: CGPoint, start: CGFloat, along: CGFloat) -> (point: CGPoint, normal: CGVector) {
        let angle = start + along / cornerRadius
        let normal = CGVector(dx: cos(angle), dy: sin(angle))
        return (CGPoint(x: center.x + normal.dx * cornerRadius, y: center.y + normal.dy * cornerRadius), normal)
    }
}
