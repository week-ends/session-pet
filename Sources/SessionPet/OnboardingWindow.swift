import AppKit
import SwiftUI

/// 처음 설정 창의 상태와 동작. 켜고 끄는 값은 저장소와 사용량 모니터가 가진 설정을 그대로 바꾼다.
@MainActor
final class OnboardingModel: ObservableObject {
    static let doneKey = "onboardingVersion"
    static let currentVersion = "2.1"
    static let downloadPage = URL(string: "https://claude.ai/download")!

    @Published private(set) var env: EnvironmentReport
    @Published private(set) var notifyOn: Bool
    @Published private(set) var notifyNote: String?
    @Published private(set) var linkOn: Bool
    @Published private(set) var linkNote: String?

    private let notifier: SessionNotifier?
    var onFinish: (() -> Void)?

    init(env: EnvironmentReport, notifier: SessionNotifier?) {
        self.env = env
        self.notifier = notifier
        notifyOn = SessionNotifier.enabled
        linkOn = HookInstaller.isInstalled()
    }

    /// 새로 설치한 Mac인지. 예전 설정이 하나라도 있으면 업데이트로 보고 창을 자동으로 열지 않는다.
    static func isFreshInstall(domain: String = Diagnostics.domain) -> Bool {
        let keys = [PetSize.defaultsKey, "petX", "skin", DesktopSessionScanner.defaultsKey, UsageMonitor.enabledKey, "hideIdle"]
        return !keys.contains { CFPreferencesCopyAppValue($0 as CFString, domain as CFString) != nil }
    }

    static func isDone(domain: String = Diagnostics.domain) -> Bool {
        CFPreferencesCopyAppValue(doneKey as CFString, domain as CFString) != nil
    }

    static func markDone() {
        UserDefaults.standard.set(currentVersion, forKey: doneKey)
    }

    func refresh() {
        env = EnvironmentProbe.scan()
        linkOn = HookInstaller.isInstalled()
        if notifyOn {
            notifier?.systemDenied { [weak self] denied in
                guard let self, denied else { return }
                self.notifyOn = false
                SessionNotifier.enabled = false
                self.notifyNote = "알림이 막혀 있어요. 시스템 설정의 알림에서 이 앱을 허용해 주세요."
            }
        }
    }

    func setNotify(_ on: Bool) {
        notifyNote = nil
        guard on else {
            notifier?.setEnabled(false) { _ in }
            notifyOn = false
            return
        }
        guard let notifier else {
            notifyOn = false
            return
        }
        notifier.setEnabled(true) { [weak self] granted in
            self?.notifyOn = granted
            if !granted { self?.notifyNote = "알림이 허용되지 않았어요. 시스템 설정의 알림에서 이 앱을 허용해 주세요." }
        }
    }

    func setLink(_ on: Bool) {
        linkNote = nil
        let code = on ? HookInstaller.install(path: nil) : HookInstaller.uninstall(path: nil)
        linkOn = HookInstaller.isInstalled()
        if code != 0 { linkNote = "설정을 바꾸지 못했어요. 원래 설정은 그대로예요." }
    }

    func finish() {
        Self.markDone()
        onFinish?()
    }

    func openDownloadPage() {
        NSWorkspace.shared.open(Self.downloadPage)
    }
}

/// 처음 설정 창 내용. 전문 용어 없이 감지 결과와 켤 수 있는 기능을 보여 준다.
struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject var store: SessionStore
    @ObservedObject var usage: UsageMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            VStack(alignment: .leading, spacing: 18) {
                detectedSection
                togglesSection
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            Divider()
            footer
        }
        .frame(width: 480)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "pawprint.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Color(red: 1.0, green: 0.52, blue: 0.2))
            VStack(alignment: .leading, spacing: 4) {
                Text("Claude 세션 펫을 시작해요")
                    .font(.system(size: 17, weight: .semibold))
                Text("Claude가 일하는 모습을 바탕화면 펫이 알려 줘요. 펫을 누르면 세션 목록이 열려요. 쓸 기능을 골라 주세요. 나중에 펫을 우클릭하고 '설정…'에서 바꿀 수 있어요. 펫이 안 보일 때 SessionPet을 다시 실행하면 펫이 돌아와요.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }

    private var detectedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("이 Mac에서 찾은 것")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            detectedRow(
                ok: model.env.desktopInstalled,
                title: "Claude 앱",
                detail: model.env.desktopInstalled ? "설치되어 있어요" : "설치되어 있지 않아요")
            if !model.env.desktopInstalled {
                Button("Claude 앱 내려받기 페이지 열기") { model.openDownloadPage() }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                    .padding(.leading, 26)
            }
            detectedRow(
                ok: model.env.claudeCodeInstalled,
                title: "터미널에서 쓰는 Claude Code",
                detail: model.env.claudeCodeInstalled ? "설치되어 있어요" : "설치되어 있지 않아요(없어도 괜찮아요)")
        }
    }

    private func detectedRow(ok: Bool, title: String, detail: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(ok ? Color.green : Color.secondary)
                .frame(width: 18)
            Text(title)
                .font(.system(size: 13, weight: .medium))
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    private var usageNote: String? {
        guard usage.enabled else { return nil }
        if usage.guiding || !usage.guided { return UsageState.guideMessage }
        return usage.loginMissing ? "Claude Code에 로그인하면 사용량이 보여요" : nil
    }

    private var togglesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("켤 수 있는 기능")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            FeatureRow(
                title: SettingLabel.claudeAppList,
                detail: model.env.desktopInstalled
                    ? "Claude 앱에서 하는 대화(Code 탭, Cowork)의 상태를 목록에 보여 줘요."
                    : "Claude 앱을 설치하면 쓸 수 있어요.",
                isOn: Binding(get: { store.showDesktop }, set: { store.showDesktop = $0 }),
                enabled: model.env.desktopInstalled)
            FeatureRow(
                title: SettingLabel.usage,
                detail: SettingLabel.usageDetail,
                note: usageNote,
                isOn: Binding(get: { usage.enabled }, set: { usage.enabled = $0 }),
                enabled: true)
            FeatureRow(
                title: SettingLabel.notify,
                detail: "확인이 필요하거나 작업이 끝나면 macOS 알림으로 알려 줘요. 켜면 macOS가 허락을 물어봐요.",
                note: model.notifyNote,
                isOn: Binding(get: { model.notifyOn }, set: { model.setNotify($0) }),
                enabled: true)
            if model.env.claudeCodeInstalled {
                FeatureRow(
                    title: SettingLabel.terminalLink,
                    detail: "Claude Code 설정 파일에 연결 항목 4개를 추가해요. 바꾸기 전에 백업을 만들어 두고, 끄면 다시 지워요.",
                    note: model.linkNote,
                    isOn: Binding(get: { model.linkOn }, set: { model.setLink($0) }),
                    enabled: true)
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("이 창은 설정 창 고급 탭의 '처음 설정 다시 보기'에서 다시 열 수 있어요.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            Spacer()
            Button("시작하기") { model.finish() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }
}

private struct FeatureRow: View {
    let title: String
    let detail: String
    var note: String?
    let isOn: Binding<Bool>
    let enabled: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(note)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(red: 1.0, green: 0.52, blue: 0.2))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!enabled)
        }
        .opacity(enabled ? 1 : 0.55)
    }
}

/// 처음 설정 창을 띄우고 닫는다.
@MainActor
final class OnboardingWindow: NSObject, NSWindowDelegate {
    private let store: SessionStore
    private let usage: UsageMonitor
    private let notifier: SessionNotifier
    private var window: NSWindow?
    private var model: OnboardingModel?
    private var activeObserver: NSObjectProtocol?

    init(store: SessionStore, usage: UsageMonitor, notifier: SessionNotifier) {
        self.store = store
        self.usage = usage
        self.notifier = notifier
        super.init()
    }

    func show() {
        if let window, window.isVisible {
            model?.refresh()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = OnboardingModel(env: EnvironmentProbe.scan(), notifier: notifier)
        model.onFinish = { [weak self] in self?.window?.close() }
        let host = NSHostingView(rootView: OnboardingView(model: model, store: store, usage: usage))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "처음 설정"
        w.contentView = host
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        self.model = model
        window = w
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak model] _ in
            MainActor.assumeIsolated { model?.refresh() }
        }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
        OnboardingModel.markDone()
        window = nil
        model = nil
        usage.startIfNeeded()
    }
}
