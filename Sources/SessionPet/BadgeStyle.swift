import AppKit
import Combine
import CoreText
import SwiftUI

/// 배지 모양. 저장 문자열이 곧 `rawValue`다.
enum BadgeShapeKind: String, Codable, CaseIterable, Sendable {
    case circle
    case roundedRect
    case pill

    /// 설정 창에 보이는 이름.
    var label: String {
        switch self {
        case .circle: return "원"
        case .roundedRect: return "둥근 사각형"
        case .pill: return "알약"
        }
    }
}

/// 배지 크기. 펫 크기에 맞춘 기본 배율에 곱한다.
enum BadgeSize: String, Codable, CaseIterable, Sendable {
    case small
    case normal
    case large

    var label: String {
        switch self {
        case .small: return "작게"
        case .normal: return "보통"
        case .large: return "크게"
        }
    }

    var multiplier: CGFloat {
        switch self {
        case .small: return 0.8
        case .normal: return 1
        case .large: return 1.25
        }
    }
}

/// 대기 수 배지 위치. `skin`은 스킨 설정(기본 오른쪽 위)을 따른다.
enum BadgePlacement: String, Codable, CaseIterable, Sendable {
    case skin
    case topRight
    case topLeft

    var label: String {
        switch self {
        case .skin: return "스킨 설정 따름"
        case .topRight: return "오른쪽 위"
        case .topLeft: return "왼쪽 위"
        }
    }
}

/// 배지 색 후보. 배경과 글자 모두 `nil`이면 종전 색이다.
enum BadgePalette {
    /// 종전 배경 그라데이션의 위쪽과 아래쪽 색.
    static let defaultTop = RGBColor(r: 1, g: 0.56, b: 0.24)
    static let defaultBottom = RGBColor(r: 0.93, g: 0.27, b: 0.12)
    static let defaultText = RGBColor(r: 1, g: 1, b: 1)

    /// 설정 창에 늘어놓는 배경색 프리셋. 맨 앞 기본색은 `nil`로 저장한다.
    static let backgrounds: [(label: String, color: RGBColor)] = [
        ("빨강", RGBColor(hex: "#E03342")!),
        ("파랑", RGBColor(hex: "#3373F2")!),
        ("초록", RGBColor(hex: "#29A366")!),
        ("보라", RGBColor(hex: "#8C59D9")!),
        ("회색", RGBColor(hex: "#666B78")!),
    ]

    /// 설정 창에 늘어놓는 글자색 프리셋. 맨 앞 흰색은 `nil`로 저장한다.
    static let texts: [(label: String, color: RGBColor)] = [
        ("검정", RGBColor(hex: "#1A1A1F")!),
        ("노랑", RGBColor(hex: "#FFEB66")!),
    ]

    /// 배경색 하나로 만든 위·아래 그라데이션 색. 위쪽은 25% 밝게 섞는다.
    static func gradient(for color: RGBColor) -> (top: RGBColor, bottom: RGBColor) {
        (RGBColor(r: color.r + (1 - color.r) * 0.25, g: color.g + (1 - color.g) * 0.25, b: color.b + (1 - color.b) * 0.25), color)
    }
}

/// 배지 스타일. 배경색, 글자색, 모양, 크기, 위치, 숨김을 담고 UserDefaults 키 `badgeStyle`에 JSON 문자열로 저장한다.
/// 읽을 때는 항목마다 따로 해석하므로 새 항목을 더해도 이전에 저장한 값이 기본값으로 채워져 읽히고, 기본값인 항목은 저장 문자열에 넣지 않는다.
struct BadgeStyle: Codable, Equatable, Sendable {
    var background: RGBColor?
    var text: RGBColor?
    var shape: BadgeShapeKind
    var size: BadgeSize
    var placement: BadgePlacement
    var hidden: Bool

    static let defaultsKey = "badgeStyle"

    /// 종전 배지와 같은 스타일. 주황 배경, 흰 글자, 알약(한 자리는 원), 보통 크기, 스킨 설정 위치, 보임.
    static let standard = BadgeStyle()

    init(background: RGBColor? = nil, text: RGBColor? = nil, shape: BadgeShapeKind = .pill, size: BadgeSize = .normal,
         placement: BadgePlacement = .skin, hidden: Bool = false) {
        self.background = background
        self.text = text
        self.shape = shape
        self.size = size
        self.placement = placement
        self.hidden = hidden
    }

    private enum CodingKeys: String, CodingKey {
        case background, text, shape, size, placement, hidden
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            background: c.lenient(String.self, forKey: .background).flatMap { RGBColor(hex: $0) },
            text: c.lenient(String.self, forKey: .text).flatMap { RGBColor(hex: $0) },
            shape: c.lenient(BadgeShapeKind.self, forKey: .shape) ?? Self.standard.shape,
            size: c.lenient(BadgeSize.self, forKey: .size) ?? Self.standard.size,
            placement: c.lenient(BadgePlacement.self, forKey: .placement) ?? Self.standard.placement,
            hidden: c.lenient(Bool.self, forKey: .hidden) ?? Self.standard.hidden)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let background { try c.encode(background.hex, forKey: .background) }
        if let text { try c.encode(text.hex, forKey: .text) }
        if shape != Self.standard.shape { try c.encode(shape, forKey: .shape) }
        if size != Self.standard.size { try c.encode(size, forKey: .size) }
        if placement != Self.standard.placement { try c.encode(placement, forKey: .placement) }
        if hidden { try c.encode(hidden, forKey: .hidden) }
    }

    /// 키 순서를 고정한 JSON 문자열. 저장값 비교가 같은 글자열을 보게 한다.
    var serialized: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    /// 저장된 문자열을 읽는다. 없거나 깨진 JSON이면 종전 스타일이다.
    init(stored: String?) {
        guard let data = stored?.data(using: .utf8), let decoded = try? JSONDecoder().decode(BadgeStyle.self, from: data) else {
            self = .standard
            return
        }
        self = decoded
    }

    /// 대기 수 배지가 놓일 위치. 숨김이면 `.hidden`, 위치가 스킨 따름이면 스킨 설정을 쓴다.
    func position(skin: BadgePosition) -> BadgePosition {
        if hidden { return .hidden }
        switch placement {
        case .skin: return skin
        case .topRight: return .topRight
        case .topLeft: return .topLeft
        }
    }

    var textColor: RGBColor { text ?? BadgePalette.defaultText }

    /// 배경 그라데이션의 위쪽·아래쪽 색.
    var gradientColors: (top: RGBColor, bottom: RGBColor) {
        guard let background else { return (BadgePalette.defaultTop, BadgePalette.defaultBottom) }
        return BadgePalette.gradient(for: background)
    }
}

/// 배지 스타일의 현재 값. 바꾸면 저장하고 떠 있는 배지와 설정 창 미리보기가 바로 반영한다.
@MainActor
final class BadgeStyleSettings: ObservableObject {
    static let shared = BadgeStyleSettings()

    @Published private(set) var style: BadgeStyle

    private init() {
        style = BadgeStyle(stored: UserDefaults.standard.string(forKey: BadgeStyle.defaultsKey))
    }

    /// 사용자가 고른 스타일을 저장한다. 종전 스타일로 돌아오면 저장값을 지운다.
    func set(_ value: BadgeStyle) {
        guard value != style else { return }
        style = value
        if value == .standard {
            UserDefaults.standard.removeObject(forKey: BadgeStyle.defaultsKey)
        } else {
            UserDefaults.standard.set(value.serialized, forKey: BadgeStyle.defaultsKey)
        }
    }
}

/// 배지 숫자를 글꼴 기준선이 아니라 글자 잉크의 가운데에 맞춰 그리는 계산과 그리기.
enum BadgeGlyphs {
    /// 같은 숫자 폭으로 그리는 둥근 굵은 시스템 글꼴.
    static func font(size: CGFloat, weight: NSFont.Weight) -> CTFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let rounded = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        let tabular = rounded.addingAttributes([
            .featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: 6,
                NSFontDescriptor.FeatureKey.selectorIdentifier: 0,
            ]],
        ])
        return NSFont(descriptor: tabular, size: size) ?? base
    }

    private static func line(_ text: String, size: CGFloat, weight: NSFont.Weight, color: CGColor) -> CTLine {
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font(size: size, weight: weight),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
        return CTLineCreateWithAttributedString(attributed)
    }

    /// 글자 잉크가 차지하는 사각형. 원점은 첫 글자의 기준선 왼쪽 끝이고 y는 위로 늘어난다.
    static func inkBounds(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGRect {
        CTLineGetBoundsWithOptions(line(text, size: size, weight: weight, color: CGColor(gray: 0, alpha: 1)), .useGlyphPathBounds)
    }

    /// 글자가 차지하는 폭. 배지 폭 계산에 쓴다.
    static func advance(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line(text, size: size, weight: weight, color: CGColor(gray: 0, alpha: 1)), nil, nil, nil))
    }

    /// 글자 잉크의 가운데가 `center`에 오도록 `context`에 그린다. `context`는 위가 y=0인 좌표계다.
    static func draw(_ text: String, size: CGFloat, weight: NSFont.Weight, color: CGColor, center: CGPoint, in context: CGContext) {
        let ink = inkBounds(text, size: size, weight: weight)
        let line = line(text, size: size, weight: weight, color: color)
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: center.x - ink.midX, y: center.y + ink.midY)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

/// 가로·세로 가운데에 숫자를 그리는 라벨. 크기는 받은 값 그대로이고 글자 잉크가 그 한가운데에 온다.
struct BadgeGlyphLabel: View {
    let text: String
    let size: CGFloat
    let weight: NSFont.Weight
    let color: RGBColor
    let frameSize: CGSize

    var body: some View {
        Canvas { context, canvas in
            context.withCGContext { cg in
                BadgeGlyphs.draw(text, size: size, weight: weight, color: color.cgColor(1), center: CGPoint(x: canvas.width / 2, y: canvas.height / 2), in: cg)
            }
        }
        .frame(width: frameSize.width, height: frameSize.height)
        .accessibilityLabel(text)
    }
}

/// 입력 대기 세션 수 배지.
struct CountBadge: View {
    let text: String
    var style: BadgeStyle = .standard

    init(count: Int, style: BadgeStyle = .standard) {
        self.init(text: "\(count)", style: style)
    }

    init(text: String, style: BadgeStyle = .standard) {
        self.text = text
        self.style = style
    }

    static let fontSize: CGFloat = 12
    static let height: CGFloat = 20

    /// 모양과 글자 수에 따른 배지 폭. 한 자리는 20pt, 두 자리는 26pt가 종전 값이다.
    static func width(for text: String, shape: BadgeShapeKind) -> CGFloat {
        let ink = BadgeGlyphs.inkBounds(text, size: fontSize, weight: .heavy).width
        switch shape {
        case .circle:
            return max(height, ink + 4)
        case .roundedRect, .pill:
            if text.count <= 1 { return height }
            return max(26 + CGFloat(text.count - 2) * 8, ink + 8)
        }
    }

    var body: some View {
        let width = Self.width(for: text, shape: style.shape)
        let outline = Self.outline(style.shape)
        BadgeGlyphLabel(text: text, size: Self.fontSize, weight: .heavy, color: style.textColor, frameSize: CGSize(width: width, height: Self.height))
            .shadow(color: Color(red: 0.55, green: 0.15, blue: 0.02).opacity(0.45), radius: 0.5, y: 0.5)
            .background(fill(outline))
            .overlay(outline.stroke(Color.white, lineWidth: 3.5).clipShape(outline))
            .compositingGroup()
            .shadow(color: .black.opacity(0.3), radius: 2.5, y: 1.2)
    }

    private func fill(_ outline: AnyShape) -> some View {
        let colors = style.gradientColors
        let base = LinearGradient(colors: [colors.top.color, colors.bottom.color], startPoint: .top, endPoint: .bottom)
        let gloss = LinearGradient(colors: [Color.white.opacity(0.35), Color.white.opacity(0)], startPoint: .top, endPoint: .center)
        return ZStack {
            outline.fill(base)
            outline.fill(gloss).padding(1.5)
        }
    }

    private static func outline(_ shape: BadgeShapeKind) -> AnyShape {
        switch shape {
        case .circle: return AnyShape(Circle())
        case .roundedRect: return AnyShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .pill: return AnyShape(Capsule())
        }
    }
}

/// 작업 중 세션 수 보조 표시. 초록 점과 숫자를 작은 캡슐에 담는다.
struct WorkingBadge: View {
    let count: Int

    static let fontSize: CGFloat = 9.5
    static let height: CGFloat = 14

    var body: some View {
        let text = "\(count)"
        let width = BadgeGlyphs.advance(text, size: Self.fontSize, weight: .bold)
        HStack(spacing: 3) {
            Circle()
                .fill(Color(red: 0.2, green: 0.78, blue: 0.58))
                .frame(width: 5, height: 5)
            BadgeGlyphLabel(text: text, size: Self.fontSize, weight: .bold, color: RGBColor(r: 0.08, g: 0.38, b: 0.29), frameSize: CGSize(width: ceil(width), height: Self.height))
        }
        .padding(.horizontal, 4.5)
        .frame(height: Self.height)
        .background(Capsule().fill(Color.white.opacity(0.94)))
        .overlay(Capsule().strokeBorder(Color(red: 0.2, green: 0.74, blue: 0.58).opacity(0.55), lineWidth: 0.75))
        .compositingGroup()
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }
}

/// 펫 위에 겹치는 배지 묶음. 대기 수는 배지 스타일과 스킨 설정에 따라 오른쪽 위(기본), 왼쪽 위에 두거나 숨기고, 작업 수는 왼쪽 아래에 둔다.
/// 배지 숨김을 고르면 둘 다 숨긴다.
struct PetBadges: View {
    let waiting: Int
    let working: Int
    let side: CGFloat
    var position: BadgePosition = .topRight
    var style: BadgeStyle = .standard
    /// 펫 창 바닥이 화면 아래로 걸칠 때 작업 수 배지를 위로 올리는 거리.
    var lift: CGFloat = 0

    var body: some View {
        let badgeScale = PetLayout.badgeScale(side) * style.size.multiplier
        let waitingInset = PetLayout.waitingBadgeInset(side: side)
        let workingInset = PetLayout.workingBadgeInset(side: side)
        let placed = style.position(skin: position)
        ZStack {
            if waiting > 0 && placed != .hidden {
                let left = placed == .topLeft
                CountBadge(count: waiting, style: style)
                    .scaleEffect(badgeScale, anchor: left ? .topLeading : .topTrailing)
                    .offset(x: left ? waitingInset.right : -waitingInset.right, y: waitingInset.top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: left ? .topLeading : .topTrailing)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
            if working > 0 && !style.hidden {
                WorkingBadge(count: working)
                    .scaleEffect(badgeScale, anchor: .bottomLeading)
                    .offset(x: workingInset.left, y: -workingInset.bottom - lift)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .transition(.opacity)
            }
        }
        .frame(width: side, height: side)
        .allowsHitTesting(false)
    }
}
