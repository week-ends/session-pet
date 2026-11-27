import Foundation
import Combine

/// 세션 목록의 단일 출처. 파싱은 백그라운드에서만 하고 결과만 메인에서 받는다.
@MainActor
final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [SessionInfo] = []
    @Published var hideIdle: Bool {
        didSet { UserDefaults.standard.set(hideIdle, forKey: "hideIdle") }
    }
    /// 펫 한 변(pt). 바꾼 값은 `setPetSide`가 멈춘 뒤 한 번만 저장한다.
    @Published private(set) var petSide: Int
    /// 선택한 스킨 폴더 이름. nil이면 기본 캐릭터.
    @Published var skin: String? {
        didSet {
            UserDefaults.standard.set(skin, forKey: "skin")
            if skin != oldValue { Telemetry.track("feature_used", feature: "skin.apply") }
        }
    }
    /// 같은 스킨의 파일을 다시 읽게 할 때 올린다.
    @Published private(set) var skinRevision = 0
    /// Claude Desktop의 Code 탭과 Cowork 세션을 목록에 넣을지. 기본값은 켬이다.
    @Published var showDesktop: Bool {
        didSet {
            guard showDesktop != oldValue else { return }
            UserDefaults.standard.set(showDesktop, forKey: DesktopSessionScanner.defaultsKey)
            scanner.includeDesktop = showDesktop
            scanner.noteDesktopChange()
            refresh()
        }
    }
    /// 첫 스캔이 끝났는지.
    @Published private(set) var loaded = false
    /// 5시간 사용량이 90% 이상인지. 사용량 모니터가 넣는다.
    @Published var usageHigh = false
    /// 목록 머리에 보여 줄 다른 도구 사용량. 사용량 모니터가 넣는다.
    @Published var agentUsage: [AgentUsage] = []
    /// 완료 반응을 보일 시각 상한. 지나면 반응을 끝낸다.
    @Published private(set) var doneUntil: Date?
    /// 미리 보기로 잠깐 보여 줄 칸. 실제 세션 상태는 바꾸지 않는다.
    @Published private(set) var preview: SkinSlot?
    /// 미리 보기 동안 대신 보여 줄 스킨. nil이면 적용한 스킨.
    @Published private(set) var previewSkin: String?

    /// 완료 반응을 같은 세션에서 다시 보이지 않는 간격(초).
    static let doneCooldown: TimeInterval = 10
    /// 완료 반응을 보이는 시간(초).
    static let doneDuration: TimeInterval = 3
    private var lastDone: [String: Date] = [:]
    private var doneWork: DispatchWorkItem?
    private var previewWork: DispatchWorkItem?

    private let scanner = SessionScanner()
    private let demo = ProcessInfo.processInfo.environment["SESSIONPET_DEMO"] == "1"
    private var scanning = false
    private var rescanRequested = false
    private var debounce: DispatchWorkItem?
    private var timer: Timer?
    private var lastFinished = Date.distantPast
    private var watchers: [PathWatcher] = []
    private var desktopWatchers: [PathWatcher] = []
    private var desktopWatchRefreshed = Date.distantPast
    private var petSideSaveWork: DispatchWorkItem?

    init() {
        hideIdle = UserDefaults.standard.bool(forKey: "hideIdle")
        petSide = PetSize.load()
        let savedSkin = UserDefaults.standard.string(forKey: "skin")
        skin = savedSkin?.isEmpty == false ? savedSkin : nil
        showDesktop = DesktopSessionScanner.enabledSetting()
        scanner.includeDesktop = showDesktop
    }

    var waitingCount: Int { sessions.filter { $0.state == .waiting }.count }
    var workingCount: Int { sessions.filter { $0.state == .working }.count }
    var idleCount: Int { sessions.filter { $0.state == .idle }.count }

    /// 상태별 세션 수 한 줄. 예: "확인 필요 1 · 작업 중 2 · 완료 7".
    var countsLine: String {
        "확인 필요 \(waitingCount) · 작업 중 \(workingCount) · 완료 \(idleCount)"
    }

    /// 가장 오래 기다린 대기 세션.
    var longestWaiting: SessionInfo? {
        sessions.filter { $0.state == .waiting }.min { $0.since < $1.since }
    }

    var petState: SessionState {
        if waitingCount > 0 { return .waiting }
        if workingCount > 0 { return .working }
        return .idle
    }

    /// 상태 반응을 판단하는 대표 칸. 사용량 경고는 건너뛰고, 첫 스캔 전과 미리 보기 중에는 nil이다.
    var reactionSlot: SkinSlot? {
        guard loaded, preview == nil else { return nil }
        return petSlots.first { $0 != .usage }
    }

    /// 지금 펫에 그릴 스킨. 미리 보기 중이면 미리 보는 스킨이다. 빈 문자열은 기본 캐릭터.
    var shownSkin: String? { previewSkin.map { $0.isEmpty ? nil : $0 } ?? skin }

    /// 펫에 보여 줄 칸을 우선순위 순서로 나열한다. 사용량 경고 > 대기(권한 요청, 답 기다림) > 완료 직후 > 작업(서브에이전트) > 유휴.
    /// 비어 있는 반응 칸은 그리는 쪽이 건너뛰므로 마지막 칸은 항상 그릴 수 있는 기본 칸이다. 미리 보기가 있으면 그 칸만 쓴다.
    var petSlots: [SkinSlot] {
        if let preview { return preview.isReaction ? [preview, preview.baseState == .idle ? .idle : .working] : [preview] }
        var out: [SkinSlot] = []
        if usageHigh { out.append(.usage) }
        let waiting = sessions.filter { $0.state == .waiting }
        if !waiting.isEmpty {
            if waiting.contains(where: { $0.waitingKind == .permission }) {
                out.append(.permission)
            } else if waiting.contains(where: { $0.waitingKind == .answer || $0.waitingKind == .input }) {
                out.append(.answer)
            } else {
                out.append(.waiting)
            }
            return out
        }
        if let until = doneUntil, until > Date() { out.append(.done) }
        let working = sessions.filter { $0.state == .working }
        if !working.isEmpty {
            out.append(working.contains { $0.subagents > 0 } ? .subagent : .working)
            return out
        }
        out.append(.idle)
        return out
    }

    /// 펫이 `slot` 모습으로 `seconds`초 보였다가 돌아온다. 세션 상태는 바꾸지 않는다.
    func showPreview(_ slot: SkinSlot, seconds: Double, skin: String? = nil) {
        previewWork?.cancel()
        preview = slot
        previewSkin = skin
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.preview = nil
                self?.previewSkin = nil
                petLog("미리 보기 끝 slot=\(slot.key)")
            }
        }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1, min(30, seconds)), execute: work)
        petLog("미리 보기 시작 slot=\(slot.key) 초=\(max(1, min(30, seconds)))")
    }

    /// 작업 중이던 세션이 유휴가 되면 완료 반응을 3초 보인다. 같은 세션은 10초 안에 다시 반응하지 않는다.
    private func noteTransitions(from old: [SessionInfo], to new: [SessionInfo]) {
        let before = Dictionary(old.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        let now = Date()
        var fired = false
        for s in new where s.state == .idle && before[s.id] == .working {
            if let last = lastDone[s.id], now.timeIntervalSince(last) < Self.doneCooldown { continue }
            lastDone[s.id] = now
            fired = true
        }
        lastDone = lastDone.filter { now.timeIntervalSince($0.value) < 60 }
        guard fired else { return }
        doneUntil = now.addingTimeInterval(Self.doneDuration)
        doneWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.doneUntil = nil }
        }
        doneWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.doneDuration, execute: work)
    }

    func start() {
        let home = NSHomeDirectory()
        scanner.onSummaryUpdate = { [weak self] in
            DispatchQueue.main.async { self?.refresh() }
        }
        let trigger: () -> Void = { [weak self] in
            DispatchQueue.main.async { self?.noteChange() }
        }
        watchers = [
            PathWatcher(path: SessionScanner.sessionsDirectory(home: home), handler: trigger),
            PathWatcher(path: ProcessInfo.processInfo.environment["SESSIONPET_EVENTS_PATH"] ?? "\(home)/.claude/dashboard/events.ndjson", handler: trigger),
            PathWatcher(path: HookPaths.appEvents(home: home), handler: trigger)
        ]
        watchers.forEach { $0.start() }
        refreshDesktopWatchers()

        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = 0.5
        scanNow()
    }

    func inject(_ list: [SessionInfo]) {
        sessions = list
        loaded = true
    }

    /// 펫 크기를 바로 바꾼다. 저장은 `settle`이면 즉시, 아니면 마지막 변경 0.5초 뒤 한 번만 한다.
    func setPetSide(_ value: Int, settle: Bool = false) {
        let next = PetSize.clamped(value)
        if next != petSide { petSide = next }
        petSideSaveWork?.cancel()
        petSideSaveWork = nil
        if settle {
            PetSize.save(next)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                PetSize.save(self.petSide)
                self.petSideSaveWork = nil
            }
        }
        petSideSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// 명령줄이 저장한 크기를 다시 읽어 적용한다. 다시 저장하지 않는다.
    func reloadPetSideFromDefaults() {
        petSideSaveWork?.cancel()
        petSideSaveWork = nil
        let saved = PetSize.load()
        if saved != petSide { petSide = saved }
    }

    /// 스킨 파일을 다시 읽게 한다.
    func reloadSkin() {
        PetFrames.resetSkins()
        skinRevision += 1
    }

    func refresh() {
        scanNow()
    }

    private func tick() {
        watchers.forEach { $0.rearmIfNeeded() }
        if Date().timeIntervalSince(desktopWatchRefreshed) >= DesktopSessionScanner.fullScanInterval {
            refreshDesktopWatchers()
        }
        if Date().timeIntervalSince(lastFinished) >= 1.9 {
            scanNow()
        }
    }

    /// Desktop 메타데이터 폴더 감시를 다시 건다. 폴더가 새로 생기거나 사라진 경우를 30초마다 반영한다.
    private func refreshDesktopWatchers() {
        desktopWatchRefreshed = Date()
        let paths = scanner.desktopWatchPaths()
        let current = desktopWatchers.map(\.path)
        if paths == current {
            desktopWatchers.forEach { $0.rearmIfNeeded() }
            return
        }
        desktopWatchers.forEach { $0.stop() }
        let scanner = self.scanner
        desktopWatchers = paths.map { path in
            PathWatcher(path: path) { [weak self] in
                scanner.noteDesktopChange()
                DispatchQueue.main.async { self?.noteChange() }
            }
        }
        desktopWatchers.forEach { $0.start() }
    }

    private func noteChange() {
        guard debounce == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.debounce = nil
                self?.scanNow()
            }
        }
        debounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: item)
    }

    private func scanNow() {
        if scanning {
            rescanRequested = true
            return
        }
        scanning = true
        let scanner = self.scanner
        Task.detached(priority: .utility) { [weak self] in
            let result = scanner.scan()
            await self?.finish(result)
        }
    }

    private func finish(_ result: [SessionInfo]) {
        scanning = false
        lastFinished = Date()
        var list = result
        if demo {
            list.append(SessionInfo(
                id: "demo", pid: 0, relatedPids: [], isBackground: false, cwd: "/tmp", title: "결제 취소 API 리뷰 반영",
                titleCandidates: [], activity: "AskUserQuestion · 반영 방식 선택", state: .waiting, waitingKind: .answer,
                since: Date().addingTimeInterval(-180), warning: nil))
            list.sort { $0.state != $1.state ? $0.state < $1.state : $0.since > $1.since }
        }
        if list != sessions {
            if loaded { noteTransitions(from: sessions, to: list) }
            sessions = list
        }
        if !loaded { loaded = true }
        if rescanRequested {
            rescanRequested = false
            scanNow()
        }
    }
}
