import Foundation

/// 구독 커뮤니티의 새 글 수와 내 글·스킨의 활동 수를 앱이 켜져 있는 동안 5분 간격으로 확인한다(`/me/pulse` 한 번).
/// 시스템 알림은 보내지 않고 우클릭 메뉴 스킨 상점 줄 옆 숫자와 스킨 상점 창 내비 배지로만 보인다. 설정에서 끄면 확인하지 않고 숫자도 숨긴다.
@MainActor
final class BoardWatcher: ObservableObject {
    static let shared = BoardWatcher()
    static let firstDelay: TimeInterval = 60

    /// 메뉴 숫자. 새 글 수와 활동 수의 합이고 99에서 멈춘다.
    @Published private(set) var unseen = 0

    private var newPosts = 0
    private var activity = 0
    private var timer: Timer?
    private var inFlight = false
    private let settings = BoardSettings()

    /// 메뉴에 보이는 숫자. 설정이 꺼져 있으면 0이다.
    var shownUnseen: Int { settings.checkEnabled ? unseen : 0 }

    /// 우클릭 메뉴 항목 문구. 설정이 꺼져 있으면 숫자를 붙이지 않는다.
    var menuTitle: String {
        BoardMenu.title(unseen: shownUnseen)
    }

    /// 앱 시작 때 한 번 부른다. 첫 확인은 1분 뒤이고 이후 5분마다 한다.
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: BoardLimits.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.firstDelay) { [weak self] in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    /// 사용자가 구독 목록을 본 뒤 새 글 수를 지운다. 활동 수는 남긴다.
    func clear() {
        newPosts = 0
        unseen = BoardNewPosts.capped(activity)
    }

    /// 활동 화면을 연 뒤 활동 수를 지운다.
    func clearActivity() {
        activity = 0
        unseen = BoardNewPosts.capped(newPosts)
    }

    func apply(_ pulse: BoardPulse) {
        newPosts = pulse.newPosts.count
        activity = pulse.activity
        unseen = pulse.total
    }

    private func check() {
        guard settings.checkEnabled, !inFlight, BoardClient.unavailableProblem == nil else { return }
        let tags = Array(settings.subscribedTags.prefix(BoardLimits.filterTags))
        let afters = tags.map { settings.seenId(tag: $0) }
        let since = settings.activityBaseline()
        let key = settings.installKey()
        inFlight = true
        Task { [weak self] in
            let result = try? await BoardClient.pulse(tags: tags, afters: afters, activitySince: since, key: key)
            guard let self else { return }
            self.inFlight = false
            if let result { self.apply(result) }
        }
    }
}
