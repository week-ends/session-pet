import SwiftUI

/// 설정 창 꾸미기 탭의 배지 고르기. 기본 부분은 모양, 위치, 숨기기와 미리보기이고, 자세히 부분은 크기, 배경색, 글자색이다.
struct BadgeControls: View {
    enum Part { case basic, details }

    @ObservedObject var badge: BadgeStyleSettings
    var part: Part = .basic

    var body: some View {
        switch part {
        case .basic: basic
        case .details: details
        }
    }

    private var basic: some View {
        let style = badge.style
        return VStack(alignment: .leading, spacing: 10) {
            Picker("배지 모양", selection: binding(\.shape)) {
                ForEach(BadgeShapeKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker(SettingLabel.badgePlacement, selection: binding(\.placement)) {
                ForEach(BadgePlacement.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("배지 숨기기", isOn: binding(\.hidden))
            HStack(spacing: 14) {
                Spacer()
                CountBadge(count: 3, style: style)
                CountBadge(count: 12, style: style)
                WorkingBadge(count: 2)
                Spacer()
            }
            .padding(.vertical, 6)
            .opacity(style.hidden ? 0.35 : 1)
            .accessibilityHidden(true)
        }
    }

    private var details: some View {
        let style = badge.style
        return VStack(alignment: .leading, spacing: 10) {
            Picker("배지 크기", selection: binding(\.size)) {
                ForEach(BadgeSize.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack {
                Text("배지 배경색")
                Spacer()
                BadgeColorSwatch(label: "기본 주황", color: BadgePalette.defaultBottom, selected: style.background == nil) { set(\.background, nil) }
                ForEach(BadgePalette.backgrounds, id: \.label) { item in
                    BadgeColorSwatch(label: item.label, color: item.color, selected: style.background == item.color) { set(\.background, item.color) }
                }
                ColorPicker("배지 배경색 직접 고르기", selection: Binding(get: { (style.background ?? BadgePalette.defaultBottom).color }, set: { set(\.background, RGBColor($0)) }), supportsOpacity: false)
                    .labelsHidden()
            }
            HStack {
                Text("배지 글자색")
                Spacer()
                BadgeColorSwatch(label: "흰색", color: BadgePalette.defaultText, selected: style.text == nil) { set(\.text, nil) }
                ForEach(BadgePalette.texts, id: \.label) { item in
                    BadgeColorSwatch(label: item.label, color: item.color, selected: style.text == item.color) { set(\.text, item.color) }
                }
                ColorPicker("배지 글자색 직접 고르기", selection: Binding(get: { style.textColor.color }, set: { set(\.text, RGBColor($0)) }), supportsOpacity: false)
                    .labelsHidden()
            }
        }
    }

    private func set<T>(_ keyPath: WritableKeyPath<BadgeStyle, T>, _ value: T) {
        var next = badge.style
        next[keyPath: keyPath] = value
        badge.set(next)
    }

    private func binding<T>(_ keyPath: WritableKeyPath<BadgeStyle, T>) -> Binding<T> {
        Binding(get: { badge.style[keyPath: keyPath] }, set: { set(keyPath, $0) })
    }
}

/// 배지 색 후보 한 칸. 고른 칸은 바깥에 고리를 더한다.
struct BadgeColorSwatch: View {
    let label: String
    let color: RGBColor
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color.color)
                .overlay(Circle().stroke(Color.primary.opacity(0.25), lineWidth: 1))
                .frame(width: 20, height: 20)
                .padding(3)
                .overlay(Circle().stroke(Color.accentColor, lineWidth: selected ? 2 : 0))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
