import Combine
import SwiftUI

/// 말풍선을 클릭했을 때의 동작.
enum BubbleAction: Equatable {
    case none
    case openSession
    case openAutomationSettings
    case openAccessibilitySettings
    case openUpdate
    case openOnlineUpdate
}

/// 말풍선 한 건.
struct BubbleItem: Equatable {
    var sessionId: String?
    var title: String
    var phrase: String
    var since: Date?
    var notice: Bool
    var action: BubbleAction = .openSession
    var next: String?
    var speaker: String?

    /// 제목 뒤에 이어 붙는 사유와 경과 시간. 안내 말풍선은 없다.
    var detail: String {
        guard !notice else { return "" }
        return " · \(phrase) (\(since.map { Elapsed.short(from: $0) } ?? ""))"
    }

    /// 말풍선에 보이는 한 줄 문구. 화자가 있으면 `이름: `이 앞에 붙는다.
    var plainText: String {
        let base = title + detail
        guard let speaker else { return base }
        return "\(speaker): \(base)"
    }

    /// 펫 이름을 화자로 붙인 사본. 이름이 비어 있으면 화자 없이 그대로 돌려준다.
    func spoken(as name: String?) -> BubbleItem {
        var copy = self
        copy.speaker = PetName.nonEmpty(name)
        return copy
    }
}

/// 말풍선 내용을 바꿔 끼우는 모델.
@MainActor
final class BubbleModel: ObservableObject {
    @Published var item: BubbleItem?
    /// 스킨이 정한 강조색. nil이면 기본 주황.
    @Published var accent: RGBColor?
    /// 모양과 색 스타일. 스타일을 주지 않으면 설정에 저장된 값을 따라 바뀐다.
    @Published var style: BubbleStyle
    private var cancellable: AnyCancellable?

    init(style fixed: BubbleStyle? = nil, item: BubbleItem? = nil) {
        self.item = item
        if let fixed {
            style = fixed
        } else {
            style = BubbleStyleSettings.shared.style
            cancellable = BubbleStyleSettings.shared.$style.dropFirst().sink { [weak self] value in
                MainActor.assumeIsolated { self?.style = value }
            }
        }
    }
}

/// 펫 위에 뜨는 말풍선.
struct BubbleView: View {
    @ObservedObject var model: BubbleModel
    var tailX: CGFloat
    var tailOnBottom: Bool
    var onTap: () -> Void

    static let width: CGFloat = 300
    static let margin: CGFloat = 12

    var body: some View {
        Group {
            if let item = model.item {
                content(item)
            }
        }
        .frame(width: Self.width + Self.margin * 2, alignment: .top)
    }

    private func content(_ item: BubbleItem) -> some View {
        let style = model.style
        let fonts = BubbleFonts.shared
        let tail = style.shape.tail
        let outline = style.shape.outline(tailX: tailX - Self.margin, tailOnBottom: tailOnBottom)
        return HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(accent)
                Image(systemName: item.notice ? "info" : "exclamationmark")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(.white)
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 3) {
                label(item, palette: style.palette)
                    .font(fonts.font(style.font, size: 13, step: style.fontSize))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let n = item.next, !item.notice {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("다음")
                            .font(fonts.font(style.font, size: 10, step: style.fontSize, weight: .medium))
                            .foregroundStyle(tertiaryStyle(style.palette))
                        Text(n)
                            .font(fonts.font(style.font, size: 12, step: style.fontSize))
                            .foregroundStyle(secondaryStyle(style.palette))
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10 + (tailOnBottom ? 0 : tail))
        .padding(.bottom, 10 + (tailOnBottom ? tail : 0))
        .frame(width: Self.width, alignment: .leading)
        .background(
            outline
                .fill(style.palette.background?.color ?? Color(nsColor: .windowBackgroundColor))
                .overlay {
                    if style.bordered {
                        outline.stroke(style.palette.border?.color ?? accent.opacity(0.55), lineWidth: 1)
                    }
                }
        )
        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
        .padding(Self.margin)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }

    private func label(_ item: BubbleItem, palette: BubblePalette) -> Text {
        let title = palette.text.map { Text(item.title).foregroundStyle($0.color) } ?? Text(item.title)
        let body = item.notice
            ? (palette.text == nil ? title.foregroundStyle(.primary) : title)
            : title.fontWeight(.semibold) + Text(item.detail).foregroundStyle(phraseColor)
        guard let speaker = item.speaker else { return body }
        return Text("\(speaker): ").fontWeight(.semibold).foregroundStyle(phraseColor) + body
    }

    private func secondaryStyle(_ palette: BubblePalette) -> AnyShapeStyle {
        palette.text.map { AnyShapeStyle($0.color.opacity(0.7)) } ?? AnyShapeStyle(.secondary)
    }

    private func tertiaryStyle(_ palette: BubblePalette) -> AnyShapeStyle {
        palette.text.map { AnyShapeStyle($0.color.opacity(0.45)) } ?? AnyShapeStyle(.tertiary)
    }

    private var accent: Color { model.accent?.color ?? Color(red: 1, green: 0.52, blue: 0.2) }

    private var phraseColor: Color {
        guard let a = model.accent else { return Color(red: 0.95, green: 0.45, blue: 0.12) }
        return Color(.sRGB, red: a.r * 0.92, green: a.g * 0.92, blue: a.b * 0.92)
    }
}
