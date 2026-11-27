import AppKit
import SwiftUI

/// 우클릭 메뉴, 설정 창, 처음 설정 창이 같은 설정을 같은 이름으로 부르게 하는 화면 이름.
enum SettingLabel {
    static let petSize = "펫 크기"
    static let petName = "펫 이름"
    static let animation = "애니메이션"
    static let hideDone = "완료된 세션 숨기기"
    static let notify = "알림 받기"
    static let notifyThumbnail = "알림에 스킨 썸네일 붙이기"
    static let usage = "사용량 표시"
    static let usageDetail = "켜면 macOS가 허락을 물을 수 있어요. 끄면 묻지 않아요."
    static let usageAlert = "사용량 알림 기준"
    static let claudeAppList = "Claude 앱 대화 보기"
    static let claudeAppState = "Claude 앱 대화 상태 읽기"
    static let terminalLink = "터미널 대화 더 정확하게 알리기"
    static let autoUpdate = "업데이트 자동 확인"
    static let updateBubble = "새 버전 말풍선"
    static let telemetry = "사용 통계 보내기"
    static let boardCheck = "스킨 상점 새 글 수 확인"
    static let installFile = "업데이트 파일로 설치…"
    static let onboarding = "처음 설정 다시 보기…"
    static let reportProblem = "문제 신고…"
    static let copyDiagnostics = "진단 정보 복사"
    static let settings = "설정…"
    static let bubbleShape = "말풍선 모양"
    static let bubbleColor = "말풍선 색(모든 스킨)"
    static let bubbleBorder = "말풍선 테두리"
    static let bubbleFont = "글꼴"
    static let bubbleFontSize = "글자 크기"
    static let fontLicense = "글꼴 사용 조건 보기"
    static let badgePlacement = "배지 위치(모든 스킨)"
    static let smoothEdges = "가장자리 부드럽게"
    static let statusItem = "메뉴 막대 아이콘 보이기"
    static let dockBottom = PetDock.title
}

/// 설정 창이 펫 쪽 동작을 부르는 길. 업데이트 감시 켜고 끄기, 업데이트 확인, 다른 창 열기가 여기에 속한다.
struct SettingsActions {
    var setAutoUpdate: @MainActor (Bool) -> Void
    var downloadsDenied: @MainActor () -> Bool
    var checkUpdate: @MainActor (@escaping @MainActor (String) -> Void) -> Void
    var installFile: @MainActor () -> Void
    var showOnboarding: @MainActor () -> Void
    var reportProblem: @MainActor () -> Void
    var openFilesSettings: @MainActor () -> Void
}

/// 설정 창의 상태와 동작. 바꾼 값은 처음 설정 창과 우클릭 메뉴가 읽는 저장소와 모니터의 설정을 그대로 바꾸고 바로 반영한다.
@MainActor
final class SettingsModel: ObservableObject {
    @Published private(set) var notifyOn: Bool
    @Published private(set) var notifyNote: String?
    @Published private(set) var notifyThumbnailOn: Bool
    @Published private(set) var linkOn: Bool
    @Published private(set) var linkNote: String?
    @Published private(set) var claudeAppOn: Bool
    @Published private(set) var claudeAppNote: String?
    @Published private(set) var alertThreshold: Int
    @Published private(set) var autoUpdateOn: Bool
    @Published private(set) var downloadsDenied: Bool
    @Published private(set) var updateStatus: String?
    @Published private(set) var checking = false
    @Published private(set) var diagnosticsStatus: String?
    @Published private(set) var copying = false
    @Published private(set) var petNameDraft: String
    @Published private(set) var agentOn: [AgentKind: Bool] = [:]
    @Published private(set) var agentNote: [AgentKind: String] = [:]
    /// 도구가 이 Mac에 있는지. 실행하지 않고 파일 위치만 본다.
    let agentPresent: [AgentKind: Bool]

    private let notifier: SessionNotifier
    private let actions: SettingsActions

    init(notifier: SessionNotifier, actions: SettingsActions) {
        self.notifier = notifier
        self.actions = actions
        notifyOn = SessionNotifier.enabled
        notifyThumbnailOn = SessionNotifier.thumbnailEnabled
        linkOn = HookInstaller.isInstalled()
        claudeAppOn = ClaudeAppAccess.enabledSetting()
        alertThreshold = UsageMonitor.alertThreshold
        autoUpdateOn = DownloadsWatcher.enabled
        downloadsDenied = actions.downloadsDenied()
        petNameDraft = PetName.current ?? ""
        agentPresent = Dictionary(uniqueKeysWithValues: AgentKind.others.map { ($0, AgentHookTargets.isPresent($0)) })
        agentOn = Self.agentInstalled()
    }

    private static func agentInstalled() -> [AgentKind: Bool] {
        Dictionary(uniqueKeysWithValues: AgentKind.others.map { ($0, HookInstaller.isInstalled(target: AgentHookTargets.target($0))) })
    }

    /// 도구 훅을 넣거나 빼고, 실제로 연결된 상태를 목록 표시 설정으로 저장한다. 끌 때는 SessionPet 항목만 지운다.
    func setAgent(_ agent: AgentKind, _ on: Bool) {
        agentNote[agent] = nil
        let target = AgentHookTargets.target(agent)
        let code = on ? HookInstaller.install(target: target) : HookInstaller.uninstall(target: target)
        let installed = HookInstaller.isInstalled(target: target)
        UserDefaults.standard.set(installed, forKey: agent.enabledKey)
        agentOn[agent] = installed
        if code != 0 { agentNote[agent] = "설정 파일을 바꾸지 못했어요. 원래 설정은 그대로예요." }
    }

    /// 창이 다시 앞으로 올 때 다른 곳(우클릭 메뉴, 시스템 설정)에서 바뀐 값을 다시 읽는다.
    func refresh() {
        notifyOn = SessionNotifier.enabled
        notifyThumbnailOn = SessionNotifier.thumbnailEnabled
        linkOn = HookInstaller.isInstalled()
        agentOn = Self.agentInstalled()
        claudeAppOn = ClaudeAppAccess.enabledSetting()
        alertThreshold = UsageMonitor.alertThreshold
        autoUpdateOn = DownloadsWatcher.enabled
        downloadsDenied = actions.downloadsDenied()
        if claudeAppOn && AXIsProcessTrusted() { claudeAppNote = nil }
        if notifyOn {
            notifier.systemDenied { [weak self] denied in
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
            notifier.setEnabled(false) { _ in }
            notifyOn = false
            return
        }
        notifier.setEnabled(true) { [weak self] granted in
            self?.notifyOn = granted
            if !granted { self?.notifyNote = "알림이 허용되지 않았어요. 시스템 설정의 알림에서 이 앱을 허용해 주세요." }
        }
    }

    /// 입력란 글자를 12자로 맞춰 보여 주고, 정규화한 이름을 바로 저장한다. 비면 저장값을 지운다.
    func setPetName(_ raw: String) {
        petNameDraft = PetName.draft(raw)
        PetName.save(petNameDraft)
    }

    func setNotifyThumbnail(_ on: Bool) {
        SessionNotifier.thumbnailEnabled = on
        notifyThumbnailOn = on
    }

    func setAlertThreshold(_ value: Int) {
        UsageMonitor.alertThreshold = value
        alertThreshold = value
    }

    func setLink(_ on: Bool) {
        linkNote = nil
        let code = on ? HookInstaller.install(path: nil) : HookInstaller.uninstall(path: nil)
        linkOn = HookInstaller.isInstalled()
        if code != 0 { linkNote = "설정을 바꾸지 못했어요. 원래 설정은 그대로예요." }
    }

    /// 켤 때만 macOS 손쉬운 사용 허락을 묻는다. 허용 전이면 설정을 열 수 있게 안내를 남긴다.
    func setClaudeApp(_ on: Bool, refreshSessions: @escaping @MainActor () -> Void) {
        claudeAppNote = nil
        claudeAppOn = on
        ClaudeAppAccess.shared.setEnabled(on, prompt: on) { [weak self] trusted in
            guard let self else { return }
            if on && !trusted {
                self.claudeAppNote = "시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용에서 SessionPet을 켜 주세요."
            }
            refreshSessions()
        }
    }

    func openAccessibilitySettings() {
        if let url = ClaudeAppAccess.settingsURL { NSWorkspace.shared.open(url) }
    }

    func setAutoUpdate(_ on: Bool) {
        actions.setAutoUpdate(on)
        autoUpdateOn = DownloadsWatcher.enabled
        downloadsDenied = actions.downloadsDenied()
    }

    func openFilesSettings() { actions.openFilesSettings() }

    func checkUpdate() {
        guard !checking else { return }
        checking = true
        updateStatus = nil
        actions.checkUpdate { [weak self] text in
            self?.checking = false
            self?.updateStatus = text
        }
    }

    func installFile() { actions.installFile() }
    func showOnboarding() { actions.showOnboarding() }
    func reportProblem() { actions.reportProblem() }

    /// 문제 신고 창이 보여 주는 것과 같은 진단 정보를 모아 클립보드에 복사한다.
    func copyDiagnostics() {
        guard !copying else { return }
        copying = true
        diagnosticsStatus = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let text = ProblemReport.prepareDiagnostics()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                    self?.copying = false
                    self?.diagnosticsStatus = "진단 정보를 복사했어요. 경로의 사용자 이름, 이메일, 토큰 형태 문자열은 가렸어요."
                }
            }
        }
    }
}

/// 설정 창 내용. 탭은 일반, 꾸미기, 알림·세션, 고급 네 개다. 꾸미기 탭에서 드물게 바꾸는 값은 "자세히" 아래에 접어 둔다.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var store: SessionStore
    @ObservedObject var usage: UsageMonitor
    @ObservedObject var motion: MotionSettings
    @ObservedObject var bubble: BubbleStyleSettings
    @AppStorage("telemetryEnabled") private var telemetryEnabled = false
    @AppStorage(BoardSettings.checkKey) private var boardCheckEnabled = true
    @State private var smoothEdgesAll = EdgeSmoothing.radius
    @AppStorage(PetStatusItem.defaultsKey) private var statusItemVisible = false
    @AppStorage(OnlineUpdate.bubbleKey) private var updateBubble = false
    @AppStorage(PetDock.defaultsKey) private var dockBottom = false
    @State private var showDetails = false

    static let width: CGFloat = 520
    static let height: CGFloat = 560

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("일반", systemImage: "gearshape") }
            customizeTab
                .tabItem { Label("꾸미기", systemImage: "paintbrush") }
            sessionTab
                .tabItem { Label("알림·세션", systemImage: "bell") }
            advancedTab
                .tabItem { Label("고급", systemImage: "wrench.and.screwdriver") }
        }
        .frame(width: Self.width, height: Self.height)
    }

    private var generalTab: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(SettingLabel.petSize)
                        Spacer()
                        Text("\(store.petSide)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(get: { Double(store.petSide) }, set: { store.setPetSide(Int($0.rounded())) }),
                        in: Double(PetSize.minimum)...Double(PetSize.maximum),
                        step: Double(PetSize.step),
                        onEditingChanged: { editing in if !editing { store.setPetSide(store.petSide, settle: true) } }
                    )
                    .labelsHidden()
                    .accessibilityLabel(SettingLabel.petSize)
                    .accessibilityValue("\(store.petSide)")
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(SettingLabel.petName)
                        Spacer()
                        TextField(SettingLabel.petName, text: Binding(get: { model.petNameDraft }, set: { model.setPetName($0) }))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 160)
                    }
                    Text("말풍선, 알림 제목, 펫 툴팁에 써요. 최대 \(PetName.maxLength)자이고 비워 두면 종전 그대로예요.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Picker(SettingLabel.animation, selection: Binding(get: { motion.preference }, set: { motion.set($0) })) {
                    ForEach(MotionPreference.pickerOrder, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                toggleRow(SettingLabel.hideDone, detail: "작업이 끝나 기다리는 세션을 목록에서 감춰요.",
                          isOn: Binding(get: { store.hideIdle }, set: { store.hideIdle = $0 }))
                toggleRow(SettingLabel.dockBottom, detail: PetDock.detail, isOn: $dockBottom)
                toggleRow(SettingLabel.statusItem, detail: "펫이 안 보이면 메뉴 막대 아이콘에서 '펫 불러오기'를 누르세요. SessionPet을 다시 실행해도 펫이 돌아와요.",
                          isOn: $statusItemVisible)
            } header: {
                Text("펫과 목록")
            }
        }
        .formStyle(.grouped)
    }

    private var customizeTab: some View {
        Form {
            Section {
                Picker(SettingLabel.bubbleShape, selection: Binding(get: { bubble.style.shape }, set: { var next = bubble.style; next.shape = $0; bubble.set(next) })) {
                    ForEach(BubbleShapeKind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                HStack {
                    Text(SettingLabel.bubbleColor)
                    Spacer()
                    ForEach(BubbleColorPreset.allCases, id: \.self) { preset in
                        BubbleColorSwatch(preset: preset, selected: bubble.style.color == preset) {
                            var next = bubble.style
                            next.color = preset
                            bubble.set(next)
                        }
                    }
                }
                toggleRow(SettingLabel.bubbleBorder, isOn: Binding(get: { bubble.style.bordered }, set: { var next = bubble.style; next.bordered = $0; bubble.set(next) }))
                BubbleFontControls(bubble: bubble, fonts: BubbleFonts.shared)
                BubblePreview(style: bubble.style)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
            } header: {
                Text("말풍선")
            }
            Section {
                BadgeControls(badge: BadgeStyleSettings.shared)
            } header: {
                Text("배지")
            }
            Section {
                Text("소품(리본, 왕관 등)은 스킨 관리 창에서 스킨마다 골라요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("소품")
            }
            Section {
                DisclosureGroup(isExpanded: $showDetails) {
                    VStack(alignment: .leading, spacing: 14) {
                        BadgeControls(badge: BadgeStyleSettings.shared, part: .details)
                        Divider()
                        BubbleFontControls(bubble: bubble, fonts: BubbleFonts.shared, part: .details)
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(SettingLabel.smoothEdges)
                                Spacer()
                                Text(EdgeSmoothing.label(smoothEdgesAll))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Slider(
                                value: Binding(get: { smoothEdgesAll }, set: { v in
                                    let next = EdgeSmoothing.clamp((v / EdgeSmoothing.step).rounded() * EdgeSmoothing.step)
                                    guard next != smoothEdgesAll else { return }
                                    smoothEdgesAll = next
                                    EdgeSmoothing.radius = next
                                    store.reloadSkin()
                                }),
                                in: 0...EdgeSmoother.maxRadius
                            )
                            .labelsHidden()
                            .accessibilityLabel(SettingLabel.smoothEdges)
                            .accessibilityValue(EdgeSmoothing.label(smoothEdgesAll))
                            Text("스킨 이미지의 계단 같은 가장자리를 부드럽게 다듬어요. 0이면 끄고 모든 스킨을 원본 그대로 보여 줘요. 스킨 관리 창에서 값을 정한 스킨은 그 값을 따라요.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text("자세히")
                }
            }
        }
        .formStyle(.grouped)
    }

    private var usageNote: String? {
        guard usage.enabled else { return nil }
        if usage.guiding || !usage.guided { return UsageState.guideMessage }
        return usage.loginMissing ? "Claude Code에 로그인하면 사용량이 보여요" : nil
    }

    private var sessionTab: some View {
        Form {
            Section {
                toggleRow(SettingLabel.notify,
                          detail: "확인이 필요하거나 작업이 끝나면 macOS 알림으로 알려 줘요. 켜면 macOS가 허락을 물어봐요.",
                          note: model.notifyNote,
                          isOn: Binding(get: { model.notifyOn }, set: { model.setNotify($0) }))
                toggleRow(SettingLabel.notifyThumbnail, detail: SessionNotifier.thumbnailHelp,
                          isOn: Binding(get: { model.notifyThumbnailOn }, set: { model.setNotifyThumbnail($0) }),
                          disabled: !model.notifyOn)
            } header: {
                Text("알림")
            }
            Section {
                toggleRow(SettingLabel.usage, detail: SettingLabel.usageDetail,
                          note: usageNote,
                          isOn: Binding(get: { usage.enabled }, set: { usage.enabled = $0 }))
                Picker(SettingLabel.usageAlert, selection: Binding(get: { model.alertThreshold }, set: { model.setAlertThreshold($0) })) {
                    ForEach(UsageMonitor.alertThresholds, id: \.self) { Text(Self.thresholdTitle($0)).tag($0) }
                }
                .disabled(!usage.enabled)
            } header: {
                Text("사용량")
            }
            Section {
                toggleRow(SettingLabel.claudeAppList, detail: "Claude 앱에서 하는 대화(Code 탭, Cowork)의 상태를 목록에 보여 줘요.",
                          isOn: Binding(get: { store.showDesktop }, set: { store.showDesktop = $0 }))
                toggleRow(SettingLabel.claudeAppState,
                          detail: "Claude 앱 화면에서 Chat과 Cowork 대화가 작업 중인지 읽어 와요. 켜면 macOS가 손쉬운 사용 허락을 물어봐요.",
                          note: model.claudeAppNote,
                          isOn: Binding(get: { model.claudeAppOn }, set: { on in model.setClaudeApp(on) { store.refresh() } }))
                if model.claudeAppNote != nil {
                    Button("손쉬운 사용 설정 열기") { model.openAccessibilitySettings() }
                        .buttonStyle(.link)
                }
            } header: {
                Text("Claude 앱")
            }
            Section {
                toggleRow(SettingLabel.terminalLink,
                          detail: "Claude Code 설정 파일에 연결 항목 4개를 추가해요. 바꾸기 전에 백업을 만들어 두고, 끄면 다시 지워요.",
                          note: model.linkNote,
                          isOn: Binding(get: { model.linkOn }, set: { model.setLink($0) }))
            } header: {
                Text("터미널")
            }
            Section {
                ForEach(AgentKind.others, id: \.self) { a in
                    toggleRow(a.displayName, detail: Self.agentDetail(a),
                              note: model.agentNote[a] ?? (model.agentPresent[a] == true ? nil : "이 Mac에서 찾지 못했어요."),
                              isOn: Binding(get: { model.agentOn[a] ?? false }, set: { on in model.setAgent(a, on); store.refresh() }),
                              disabled: model.agentPresent[a] != true && model.agentOn[a] != true)
                }
                Text("Codex는 새 훅을 처음 실행하기 전에 Codex의 /hooks에서 신뢰해 달라고 물어요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("다른 에이전트")
            }
            Section {
                toggleRow(SettingLabel.boardCheck,
                          detail: "구독한 분야의 새 글 수와 내 글·스킨 활동 수를 5분마다 확인해 우클릭 메뉴의 스킨 상점 옆에 숫자로 보여요. 시스템 알림은 보내지 않아요.",
                          isOn: $boardCheckEnabled)
            } header: {
                Text("스킨 상점")
            }
        }
        .formStyle(.grouped)
    }

    private var advancedTab: some View {
        Form {
            Section {
                toggleRow(SettingLabel.telemetry,
                          detail: "어떤 기능을 많이 쓰는지 익명으로 보내요. 세션 제목·파일 경로는 보내지 않아요.",
                          isOn: $telemetryEnabled)
            } header: {
                Text("데이터")
            }
            Section {
                toggleRow(SettingLabel.autoUpdate,
                          detail: "다운로드 폴더와 온라인에서 새 버전을 찾아요. 찾으면 우클릭 메뉴에 새 버전 설치 줄이 생겨요.",
                          note: model.autoUpdateOn && model.downloadsDenied ? "다운로드 폴더 자동 확인이 꺼져 있어요. 시스템 설정에서 허용해 주세요." : nil,
                          isOn: Binding(get: { model.autoUpdateOn }, set: { model.setAutoUpdate($0) }))
                if model.autoUpdateOn && model.downloadsDenied {
                    Button("파일 및 폴더 설정 열기") { model.openFilesSettings() }
                        .buttonStyle(.link)
                }
                toggleRow(SettingLabel.updateBubble,
                          detail: "온라인에서 새 버전을 찾으면 펫 말풍선으로도 알려 줘요. 다운로드 폴더에서 찾은 새 버전은 늘 말풍선으로 알려요.",
                          isOn: $updateBubble,
                          disabled: !model.autoUpdateOn)
                HStack {
                    Button(model.checking ? "확인하는 중…" : "지금 확인") { model.checkUpdate() }
                        .disabled(model.checking)
                    if let status = model.updateStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Text("버전 \(UpdateKit.runningVersion)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("업데이트")
            }
            Section {
                InstallKeyControls()
            } header: {
                Text("다른 Mac으로 옮기기")
            }
            Section {
                Button(SettingLabel.installFile) { model.installFile() }
                Button(SettingLabel.onboarding) { model.showOnboarding() }
                Button(SettingLabel.reportProblem) { model.reportProblem() }
                HStack {
                    Button(SettingLabel.copyDiagnostics) { model.copyDiagnostics() }
                        .disabled(model.copying)
                    if let status = model.diagnosticsStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } header: {
                Text("도구")
            }
        }
        .formStyle(.grouped)
    }

    private static func agentDetail(_ a: AgentKind) -> String {
        let file = AgentHookTargets.defaultPath(a, home: "~")
        let n = AgentHookTargets.events(a).count
        let usage = a == .codex ? " 켜면 Codex 기록 파일의 사용량도 보여 줘요." : ""
        return "\(file)에 연결 항목 \(n)개를 추가해 세션 상태를 목록에 보여 줘요. 바꾸기 전에 백업을 만들고, 끄면 SessionPet 항목만 지워요.\(usage)"
    }

    private func toggleRow(_ title: String, detail: String? = nil, note: String? = nil, isOn: Binding<Bool>, disabled: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(title, isOn: isOn)
                .disabled(disabled)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(Color(red: 1.0, green: 0.52, blue: 0.2))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 사용량 알림 기준 선택지 이름. 0은 끔이고 기본값에는 표시를 붙인다.
    static func thresholdTitle(_ value: Int) -> String {
        if value == 0 { return "끔" }
        if value == UsageMonitor.defaultAlertThreshold { return "\(value)% 넘으면 (기본)" }
        return "\(value)% 넘으면"
    }
}

/// 말풍선 색 프리셋 한 칸. 배경색 동그라미에 테두리색 선을 두르고, 고른 칸은 바깥에 고리를 더한다.
struct BubbleColorSwatch: View {
    let preset: BubbleColorPreset
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let palette = preset.palette
        Button(action: action) {
            Circle()
                .fill(palette.background?.color ?? Color(nsColor: .windowBackgroundColor))
                .overlay(Circle().stroke(palette.border?.color ?? Color(red: 1, green: 0.52, blue: 0.2).opacity(0.55), lineWidth: 1))
                .frame(width: 20, height: 20)
                .padding(3)
                .overlay(Circle().stroke(Color.accentColor, lineWidth: selected ? 2 : 0))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 설정 창의 말풍선 미리보기. 실제 말풍선과 같은 뷰를 정적으로 그리고 펫 이름이 있으면 화자로 붙인다.
struct BubblePreview: View {
    let style: BubbleStyle
    private let since = Date().addingTimeInterval(-180)

    var body: some View {
        let item = BubbleItem(sessionId: nil, title: "결제 취소 API 리뷰 반영", phrase: "답 기다려요", since: since, notice: false, action: .none, next: "방식 A·B 중 선택해 답하기")
            .spoken(as: PetName.current)
        BubbleView(model: BubbleModel(style: style, item: item), tailX: BubbleView.width / 2 + BubbleView.margin, tailOnBottom: true, onTap: {})
    }
}

/// 설정 창을 띄우고 닫는다. 한 번에 하나만 둔다.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private let store: SessionStore
    private let usage: UsageMonitor
    private let notifier: SessionNotifier
    private let actions: SettingsActions
    private var window: NSWindow?
    private var model: SettingsModel?
    private var activeObserver: NSObjectProtocol?

    init(store: SessionStore, usage: UsageMonitor, notifier: SessionNotifier, actions: SettingsActions) {
        self.store = store
        self.usage = usage
        self.notifier = notifier
        self.actions = actions
        super.init()
    }

    func show() {
        if let window, window.isVisible {
            model?.refresh()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = SettingsModel(notifier: notifier, actions: actions)
        let host = NSHostingView(rootView: SettingsView(model: model, store: store, usage: usage, motion: MotionSettings.shared, bubble: BubbleStyleSettings.shared))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "설정"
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
        window = nil
        model = nil
    }
}
