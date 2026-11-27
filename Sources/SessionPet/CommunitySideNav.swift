import SwiftUI

/// 사이드 내비 항목 하나. `id`는 고른 항목을 알리는 값이다.
struct SideNavItem: Identifiable, Equatable {
    enum Icon: Equatable {
        case symbol(String)
        case emoji(String)
    }

    /// `alert`는 빨간 숫자(활동처럼 바로 볼 것), `muted`는 흐린 숫자(커뮤니티 새 글)다.
    enum BadgeStyle: Equatable {
        case alert
        case muted
    }

    var id: String
    var title: String
    var icon: Icon
    var badge = 0
    var badgeStyle: BadgeStyle = .alert
    var shortcut: Character?
}

/// 사이드 내비의 묶음. `title`이 없으면 제목 없이 항목만 그린다. `footer`가 있으면 묶음 끝에 그 문구의 버튼을 둔다.
struct SideNavSection: Identifiable, Equatable {
    var id: String
    var title: String?
    var items: [SideNavItem]
    var footer: String?
}

/// 사이드 내비 폭 규칙. 창이 760pt보다 좁거나 사용자가 접으면 64pt 아이콘 열로 바뀐다.
enum SideNavLayout {
    static let wideWidth: CGFloat = 200
    static let compactWidth: CGFloat = 64
    static let autoCompactBelow: CGFloat = 760

    static func compact(windowWidth: CGFloat, userCollapsed: Bool) -> Bool {
        userCollapsed || windowWidth < autoCompactBelow
    }

    static func width(compact: Bool) -> CGFloat { compact ? compactWidth : wideWidth }

    /// 접힘 상태를 저장하는 UserDefaults 키. 창마다 따로 둔다(`board`, `store`).
    static func collapsedKey(_ scope: String) -> String { "sideNavCollapsed.\(scope)" }

    /// 접근성 문구. 숫자가 있으면 "새 소식 n개"를 붙인다.
    static func accessibilityLabel(_ item: SideNavItem) -> String {
        guard let text = BoardBadge.text(item.badge) else { return item.title }
        return "\(item.title), 새 소식 \(text)개"
    }
}

/// 커뮤니티와 상점 창이 함께 쓰는 왼쪽 내비. 넓을 때는 아이콘과 이름, 좁을 때는 아이콘만 보인다.
struct CommunitySideNav: View {
    let sections: [SideNavSection]
    let selection: String?
    let compact: Bool
    var canCollapse = true
    var onSelect: (String) -> Void
    var onFooter: (String) -> Void = { _ in }
    var onToggleCollapse: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: compact ? .center : .leading, spacing: 2) {
                    ForEach(sections) { section in
                        sectionView(section)
                    }
                }
                .padding(.horizontal, compact ? 8 : 10)
                .padding(.top, 12)
            }
            Spacer(minLength: 0)
            if canCollapse {
                Button(action: onToggleCollapse) {
                    Image(systemName: compact ? "sidebar.right" : "sidebar.left")
                        .font(.system(size: 14))
                        .frame(width: 32, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(compact ? "내비 펼치기" : "내비 접기")
                .accessibilityLabel(compact ? "내비 펼치기" : "내비 접기")
                .padding(compact ? 16 : 12)
            }
        }
        .frame(width: SideNavLayout.width(compact: compact))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.35))
    }

    @ViewBuilder
    private func sectionView(_ section: SideNavSection) -> some View {
        if let title = section.title {
            if compact {
                Divider().frame(width: 32).padding(.vertical, 8)
            } else {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.top, 14)
                    .padding(.bottom, 4)
            }
        }
        ForEach(section.items) { item in
            row(item)
        }
        if let footer = section.footer {
            Button {
                onFooter(section.id)
            } label: {
                if compact {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 13)).frame(width: 44, height: 30)
                } else {
                    Text(footer).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 6)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(footer)
        }
    }

    private func row(_ item: SideNavItem) -> some View {
        let selected = item.id == selection
        return Button {
            onSelect(item.id)
        } label: {
            Group {
                if compact {
                    icon(item.icon, selected: selected)
                        .frame(width: 44, height: 36)
                        .overlay(alignment: .topTrailing) { badge(item, compact: true) }
                } else {
                    HStack(spacing: 10) {
                        icon(item.icon, selected: selected).frame(width: 22)
                        Text(item.title)
                            .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        badge(item, compact: false)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 34)
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.primary.opacity(0.08) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Color.primary : Color.secondary)
        .help(compact ? item.title : "")
        .accessibilityLabel(SideNavLayout.accessibilityLabel(item))
        .modifier(SideNavShortcut(key: item.shortcut))
    }

    @ViewBuilder
    private func icon(_ icon: SideNavItem.Icon, selected: Bool) -> some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: selected ? name + ".fill" : name)
                .font(.system(size: 16, weight: selected ? .semibold : .regular))
        case .emoji(let text):
            Text(verbatim: text).font(.system(size: 16))
        }
    }

    @ViewBuilder
    private func badge(_ item: SideNavItem, compact: Bool) -> some View {
        if let text = BoardBadge.text(item.badge) {
            switch item.badgeStyle {
            case .alert:
                Text(text)
                    .font(.system(size: compact ? 9.5 : 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, compact ? 4 : 6)
                    .frame(minWidth: compact ? 15 : 18, minHeight: compact ? 15 : 18)
                    .background(Capsule().fill(Color.red))
            case .muted:
                if compact {
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7).padding(4)
                } else {
                    Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct SideNavShortcut: ViewModifier {
    let key: Character?

    func body(content: Content) -> some View {
        if let key {
            content.keyboardShortcut(KeyEquivalent(key), modifiers: .command)
        } else {
            content
        }
    }
}
