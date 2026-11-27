import AppKit
import SwiftUI

private enum Tone {
    static let waiting = Color(red: 1.0, green: 0.52, blue: 0.2)
    static let working = Color(red: 0.2, green: 0.74, blue: 0.58)
    static let idle = Color.secondary.opacity(0.55)

    static func color(_ s: SessionState) -> Color {
        switch s {
        case .waiting: return waiting
        case .working: return working
        case .idle: return idle
        }
    }

    static func symbol(_ s: SessionState) -> String {
        switch s {
        case .waiting: return "bell.badge.fill"
        case .working: return "bolt.fill"
        case .idle: return "moon.zzz.fill"
        }
    }
}

private struct SnapshotModeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 오프스크린 렌더링 시 NSViewRepresentable 배경 대신 단색을 쓰게 한다.
    var snapshotMode: Bool {
        get { self[SnapshotModeKey.self] }
        set { self[SnapshotModeKey.self] = newValue }
    }
}

private struct ForcedExpandKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// 오프스크린 렌더링에서 특정 행을 펼친 상태로 그리게 한다.
    var forcedExpandId: String? {
        get { self[ForcedExpandKey.self] }
        set { self[ForcedExpandKey.self] = newValue }
    }
}

enum ListMetrics {
    static let width: CGFloat = 360
    static let margin: CGFloat = 14
    static let header: CGFloat = 54
    static let usage: CGFloat = 28
    static let account: CGFloat = 22
    static let sectionHeader: CGFloat = 30
    static let row: CGFloat = 56
    static let footer: CGFloat = 8
    static let maxContent: CGFloat = 500

    static func contentHeight(groups: [(SessionState, Int)], cap: CGFloat = maxContent, usageLine: Bool = false, accountLine: Bool = false, agentLines: Int = 0) -> CGFloat {
        let top = header + (usageLine ? usage + (accountLine ? account : 0) : 0) + CGFloat(agentLines) * usage
        if groups.isEmpty { return top + 96 }
        let body = groups.reduce(CGFloat(0)) { $0 + sectionHeader + CGFloat($1.1) * row }
        return min(cap, top + body + footer)
    }
}

/// 세션 목록 패널의 루트 뷰.
struct SessionListView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var usage: UsageMonitor
    let onSelect: (SessionInfo) -> Void
    @Environment(\.snapshotMode) private var snapshot

    private var visible: [SessionInfo] {
        store.hideIdle ? store.sessions.filter { $0.state != .idle } : store.sessions
    }

    var groups: [(SessionState, [SessionInfo])] {
        [SessionState.waiting, .working, .idle].compactMap { s in
            let rows = visible.filter { $0.state == s }
            return rows.isEmpty ? nil : (s, rows)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if groups.isEmpty {
                if usageVisible { usageBlock }
                empty
            } else {
                if snapshot {
                    rowsView
                    Spacer(minLength: 0)
                } else {
                    ScrollView {
                        rowsView
                    }
                    .scrollIndicators(.never)
                }
            }
        }
        .frame(width: ListMetrics.width)
        .background {
            if snapshot {
                Color(nsColor: .windowBackgroundColor).opacity(0.94)
            } else {
                VisualEffectBlur(material: .popover, blendingMode: .behindWindow)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
        )
        .padding(ListMetrics.margin)
        .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
        .onAppear { if !snapshot { Telemetry.track("feature_used", feature: "session.list") } }
    }

    private var usageVisible: Bool { usage.state.line != nil || !agentLines.isEmpty }

    private var agentLines: [String] { store.agentUsage.compactMap { $0.line() } }

    private var usageBlock: some View {
        VStack(spacing: 0) {
            if usage.state.line != nil {
                if let account = usage.account {
                    AccountLineView(account: account)
                }
                UsageLineView(state: usage.state, onRetry: { usage.retryPermission() })
            }
            ForEach(agentLines, id: \.self) { line in
                HStack(spacing: 0) {
                    Image(systemName: "gauge.with.dots.needle.33percent")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                        .padding(.trailing, 8)
                        .accessibilityHidden(true)
                    Text(line)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(height: ListMetrics.usage)
            }
        }
    }

    private var rowsView: some View {
        let order = groups.flatMap { $0.1.map(\.id) }
        let upward = Set(order.suffix(2))
        let slots = ListOrder.slots(states: groups.map(\.0), usageVisible: usageVisible)
        return VStack(spacing: 0) {
            ForEach(slots, id: \.self) { slot in
                switch slot {
                case .usage:
                    usageBlock
                        .padding(.horizontal, -6)
                case .section(let state):
                    let rows = groups.first { $0.0 == state }?.1 ?? []
                    sectionHeader(state, count: rows.count)
                    ForEach(rows) { row in
                        SessionRow(session: row, expandUp: upward.contains(row.id) && order.count > 2,
                                   onTap: { Telemetry.track("feature_used", feature: "session.jump"); onSelect(row) },
                                   onOpenDesktop: { Telemetry.track("feature_used", feature: "session.jump"); onSelect(row.openingInDesktop) })
                    }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, ListMetrics.footer)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "pawprint.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Tone.waiting)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Claude 세션")
                    .font(.system(size: 13, weight: .semibold))
                Text(summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            IconButton(symbol: "arrow.clockwise", help: "새로고침") { store.refresh() }
            IconButton(symbol: store.hideIdle ? "eye.slash.fill" : "eye.slash", help: "완료된 세션 숨기기", active: store.hideIdle) {
                store.hideIdle.toggle()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: ListMetrics.header)
        .overlay(alignment: .bottom) { Divider().opacity(0.6) }
    }

    private var summary: String {
        var parts: [String] = []
        if store.waitingCount > 0 { parts.append("확인 필요 \(store.waitingCount)") }
        if store.workingCount > 0 { parts.append("작업 중 \(store.workingCount)") }
        parts.append("완료 \(store.idleCount)")
        return parts.joined(separator: " · ")
    }

    private func sectionHeader(_ state: SessionState, count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: Tone.symbol(state))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Tone.color(state))
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(state.groupTitle)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: ListMetrics.sectionHeader, alignment: .bottom)
        .padding(.bottom, 4)
        .frame(height: ListMetrics.sectionHeader, alignment: .bottom)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "moon.stars")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(store.hideIdle ? "확인이 필요하거나 작업 중인 세션이 없어요" : "실행 중인 세션이 없어요")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 96)
    }
}

/// 사용량 줄 위의 로그인 계정 한 줄. 이메일이 길면 가운데를 줄인다.
private struct AccountLineView: View {
    let account: ClaudeAccount

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .padding(.trailing, 8)
                .accessibilityHidden(true)
            Text(account.line)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: ListMetrics.account, alignment: .bottom)
        .help(account.line)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccessibilityText.accountLabel(account))
    }
}

/// 사용량 한 줄. 항목에 마우스를 올리면 초기화까지 남은 시간을 보여 준다.
private struct UsageLineView: View {
    let state: UsageState
    var onRetry: () -> Void = {}

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .padding(.trailing, 8)
                .accessibilityHidden(true)
            switch state {
            case .ready(let snapshot):
                ForEach(Array(snapshot.headerItems().enumerated()), id: \.offset) { index, item in
                    if index > 0 {
                        Text(" · ")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    HStack(spacing: 3) {
                        Text(item.label)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        if let value = item.value {
                            Text(UsageFormat.percent(value))
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Self.color(value))
                        } else if let suffix = item.suffix {
                            Text(suffix)
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                    .help(item.help)
                }
                if let notice = snapshot.listNotice() {
                    Text(notice)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .padding(.leading, 8)
                        .help(snapshot.notice() ?? notice)
                }
            case .limited:
                Text(UsageState.limitedMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            case .needsRelogin:
                Text(UsageState.reloginMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            case .needsPermission:
                Button(action: onRetry) {
                    Text(UsageState.permissionMessage)
                        .font(.system(size: 11))
                        .underline()
                        .foregroundStyle(Color(red: 0.96, green: 0.55, blue: 0.1))
                }
                .buttonStyle(.plain)
                .help("누르면 macOS가 'Claude Code-credentials' 사용 허용을 다시 물어요")
            case .hidden:
                EmptyView()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: ListMetrics.usage)
        .overlay(alignment: .bottom) { Divider().opacity(0.6) }
        .modifier(UsageLabel(state: state))
    }

    static func color(_ value: Double) -> Color {
        switch UsageFormat.level(value) {
        case .critical: return Color(red: 0.92, green: 0.23, blue: 0.2)
        case .warning: return Color(red: 0.96, green: 0.55, blue: 0.1)
        case .normal: return .primary
        }
    }
}

/// 사용량이 준비된 줄은 항목 전체를 한 문장으로 읽게 하고, 다시 시도 버튼이 있는 줄은 그대로 둔다.
private struct UsageLabel: ViewModifier {
    let state: UsageState

    func body(content: Content) -> some View {
        if case .ready(let snapshot) = state {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(AccessibilityText.usageLineLabel(
                    items: snapshot.entries().map { $0.pending ? "\($0.label) \(UsageSnapshot.pendingText)" : "\($0.label) \(UsageFormat.percent($0.window.percent))" }
                        + (snapshot.notice().map { [$0] } ?? [])))
        } else {
            content
        }
    }
}

private struct IconButton: View {
    let symbol: String
    let help: String
    var active = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? Tone.waiting : Color.secondary)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(hover ? 0.09 : 0))
                )
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hover = $0 }
    }
}

private struct SessionRow: View {
    let session: SessionInfo
    let expandUp: Bool
    let onTap: () -> Void
    let onOpenDesktop: () -> Void
    @State private var hover = false
    @State private var cardHover = false
    @Environment(\.snapshotMode) private var snapshot
    @Environment(\.forcedExpandId) private var forcedId
    @ObservedObject private var motion = MotionSettings.shared

    private var expanded: Bool {
        session.summaryStatus == .ready && session.summary != nil && (hover || cardHover || forcedId == session.id)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            StatusDot(state: session.state)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(session.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if let badge = session.badge {
                        OriginBadge(text: badge)
                    }
                    if session.isBackground {
                        Image(systemName: "gearshape.2.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                            .help("백그라운드 작업")
                    }
                    if let w = session.warning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Tone.waiting)
                            .help(w)
                    }
                    Spacer(minLength: 6)
                    if hover {
                        HStack(spacing: 4) {
                            Image(systemName: jumpSymbol)
                                .font(.system(size: 10, weight: .medium))
                            Text(jumpLabel)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.secondary)
                    } else {
                        TimelineView(.periodic(from: .now, by: 15)) { tl in
                            timeLabel(now: tl.date)
                        }
                    }
                }
                secondLine
            }
        }
        .padding(.horizontal, 10)
        .frame(height: ListMetrics.row)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(hover ? 0.08 : 0))
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hover = $0 }
        .onTapGesture(perform: onTap)
        .contextMenu { rowMenu }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccessibilityText.sessionRowLabel(title: session.title, state: session.state, elapsed: Elapsed.long(from: session.since)))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onTap)
        .overlay(alignment: expandUp ? .bottom : .top) {
            if expanded, let s = session.summary {
                expandedCard(s)
                    .onHover { cardHover = $0 }
                    .onTapGesture(perform: onTap)
                    .transition(.opacity)
            }
        }
        .zIndex(expanded ? 10 : 0)
        .animation(motion.reduced ? nil : .easeOut(duration: 0.12), value: expanded)
    }

    private var jumpSymbol: String {
        if session.opensInDesktop { return "macwindow" }
        return session.terminal == .detached ? "doc.on.clipboard" : "arrow.up.forward.app"
    }

    private var jumpLabel: String {
        if session.opensInDesktop { return "Claude 앱으로 이동" }
        return session.terminal == .detached ? "이어서 열기" : "터미널로 이동"
    }

    @ViewBuilder
    private var rowMenu: some View {
        if session.opensInDesktop {
            desktopMenu
        } else {
            terminalMenu
        }
    }

    @ViewBuilder
    private var desktopMenu: some View {
        Button(action: onTap) {
            Label("Claude 앱에서 열기", systemImage: "macwindow")
        }
        Button {
            Self.copy(session.id)
        } label: {
            Label("세션 ID 복사", systemImage: "number")
        }
        Button {
            NSWorkspace.shared.open(URL(fileURLWithPath: session.cwd, isDirectory: true))
        } label: {
            Label("작업 폴더 Finder에서 열기", systemImage: "folder")
        }
        .disabled(!Self.isDirectory(session.cwd))
    }

    @ViewBuilder
    private var terminalMenu: some View {
        Button(action: onTap) {
            Label("터미널로 이동", systemImage: "arrow.up.forward.app")
        }
        if session.alsoOpensInDesktop {
            Button(action: onOpenDesktop) {
                Label("Claude 앱에서 열기", systemImage: "macwindow")
            }
        }
        Button {
            Self.copy(session.resumeCommand)
        } label: {
            Label("재개 명령 복사", systemImage: "doc.on.clipboard")
        }
        Button {
            NSWorkspace.shared.open(URL(fileURLWithPath: session.cwd, isDirectory: true))
        } label: {
            Label("작업 폴더 Finder에서 열기", systemImage: "folder")
        }
        .disabled(!Self.isDirectory(session.cwd))
        Divider()
        Button {
            Self.copy(session.id)
        } label: {
            Label("세션 ID 복사", systemImage: "number")
        }
    }

    private static func copy(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    private static func isDirectory(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return !path.isEmpty && FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    @ViewBuilder
    private var secondLine: some View {
        if session.summaryStatus == .ready, let s = session.summary {
            HStack(spacing: 5) {
                Text("상황")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .frame(width: 24, alignment: .leading)
                Text(s.situation)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if s.hasBlocker {
                    Text("걸림")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Tone.waiting)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Tone.waiting.opacity(0.16)))
                }
            }
        } else {
            HStack(spacing: 5) {
                Image(systemName: session.warning != nil ? "exclamationmark.circle" : (session.opensInDesktop ? "macwindow" : "terminal"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .frame(width: 12)
                Text(session.activity)
                    .font(.system(size: 11))
                    .foregroundStyle(session.warning == nil ? Color.secondary : Tone.waiting)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if session.summaryStatus == .pending {
                    Text("요약 중…")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                } else if session.summaryStatus == .failed {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Tone.waiting)
                        .help("요약을 만들지 못했어요")
                }
            }
        }
    }

    private func summaryLine(_ label: String, _ text: String, emphasize: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
                .frame(width: 24, alignment: .leading)
            Text(text)
                .font(.system(size: 11, weight: emphasize ? .semibold : .regular))
                .foregroundStyle(emphasize ? Tone.waiting : Color.primary.opacity(0.78))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func expandedCard(_ s: SessionSummary) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                StatusDot(state: session.state)
                    .frame(width: 14)
                Text(session.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    Image(systemName: jumpSymbol)
                        .font(.system(size: 10, weight: .medium))
                    Text(jumpLabel)
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.secondary)
            }
            .padding(.bottom, 2)
            summaryLine("상황", s.situation)
            summaryLine("걸림", s.blocker, emphasize: s.hasBlocker)
            summaryLine("다음", s.next)
                .padding(.leading, 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private func timeLabel(now: Date) -> some View {
        if session.state == .waiting, let kind = session.waitingKind {
            HStack(spacing: 4) {
                Text(kind.chip)
                    .fontWeight(.semibold)
                Text(Elapsed.long(from: session.since, now: now))
            }
            .font(.system(size: 11))
            .foregroundStyle(Tone.waiting)
        } else if session.state == .working && session.subagents > 0 {
            Text("서브에이전트 \(session.subagents)개")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Tone.color(.working))
        } else {
            Text(Elapsed.long(from: session.since, now: now))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }
}

/// Desktop, Cowork 출처를 알리는 작은 배지.
private struct OriginBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
            .fixedSize()
    }
}

private struct StatusDot: View {
    let state: SessionState
    @State private var expanded = false
    @ObservedObject private var motion = MotionSettings.shared

    private var duration: Double { state == .waiting ? 1.4 : 2.2 }

    var body: some View {
        ZStack {
            if state != .idle && motion.reduced {
                Circle()
                    .strokeBorder(Tone.color(state).opacity(0.4), lineWidth: 1)
                    .frame(width: 13, height: 13)
            } else if state != .idle {
                Circle()
                    .fill(Tone.color(state))
                    .frame(width: 8, height: 8)
                    .scaleEffect(expanded ? 2 : 1)
                    .opacity(expanded ? 0 : 0.35)
                    .animation(.easeOut(duration: duration).repeatForever(autoreverses: false), value: expanded)
                    .onAppear { expanded = true }
            }
            Circle()
                .fill(Tone.color(state))
                .frame(width: 8, height: 8)
        }
        .frame(width: 14, height: 14)
    }
}
