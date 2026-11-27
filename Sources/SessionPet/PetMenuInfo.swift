import AppKit

/// 펫 우클릭 메뉴 최상위 줄의 종류. 정보 줄과 권한 안내 줄은 `PetMenuInfo.items`와 `addAttentionItems`가 따로 만든다.
enum PetMenuLine: Equatable {
    case separator
    case skin
    case size
    case notify
    case dock
    case settings
    case shop
    case refresh
    case callPet
    case hub
    case reportProblem
    case quit
}

/// 펫 우클릭 메뉴의 줄 구성과 맨 위 비활성 정보 줄. 개수 줄이 항상 있고, 사용량 줄은 사용량 표시를 켰을 때만, 버전 줄은 Option을 누른 채 열 때만 붙는다.
@MainActor
enum PetMenuInfo {
    static let usagePrefix = "사용량 "
    static let versionPrefix = "SessionPet "
    static let skinTitle = "스킨"
    static let manageTitle = "스킨 관리…"
    static let callPetTitle = "펫 불러오기"
    static let refreshTitle = "새로고침"
    static let hubTitle = "Orchestration Hub 열기"
    static let quitTitle = "종료"

    /// 우클릭 메뉴 "스킨 상점"을 눌렀을 때 열 화면. 메뉴에 새 글 수가 보이면 이야기, 없으면 nil(마지막 화면).
    static func shopPage(unseen: Int) -> ShopPage? {
        unseen > 0 ? .feed : nil
    }

    /// 정보 줄 아래에 놓는 줄 순서. Option을 누른 채 열면 종료 앞에 Option 줄이 붙는다. 허브 줄은 주소를 지정했을 때만 있다.
    static func layout(optionHeld: Bool, hub: Bool) -> [PetMenuLine] {
        var lines: [PetMenuLine] = [.separator, .skin, .size, .notify, .dock, .separator, .settings, .shop]
        if optionHeld {
            lines += [.separator, .refresh, .callPet]
            if hub { lines.append(.hub) }
            lines.append(.reportProblem)
        }
        lines += [.separator, .quit]
        return lines
    }

    /// 버전 줄 문구. 예: "SessionPet 2.4.0". Option을 누른 채 메뉴를 열면 맨 위에 보인다.
    static func versionTitle(_ version: String) -> String { versionPrefix + version }

    /// 사용량 줄 문구. 예: "사용량 5시간 42% · 주간 18%". 저장값이면 "(12분 전 기준)"이 붙고, 값이 하나도 없이 조회가 막혔으면 안내 문구만 나온다.
    /// 표시 설정이 꺼져 있거나 값이 준비되지 않았으면 nil이다. 계정 이메일은 넣지 않는다.
    static func usageTitle(_ state: UsageState, enabled: Bool) -> String? {
        guard enabled else { return nil }
        switch state {
        case .ready: return state.line.map { usagePrefix + $0 }
        case .limited: return UsageState.limitedMessage
        case .hidden, .needsRelogin, .needsPermission: return nil
        }
    }

    /// 맨 위 줄 문구 목록. 버전 줄(Option을 누른 채 열 때만), 개수 줄, 사용량 줄(있을 때만) 순서다.
    static func titles(counts: String, usage: UsageState, usageEnabled: Bool, showVersion: Bool = false, version: String = UpdateKit.runningVersion) -> [String] {
        var list = showVersion ? [versionTitle(version)] : []
        list.append(counts)
        if let line = usageTitle(usage, enabled: usageEnabled) { list.append(line) }
        return list
    }

    /// 같은 모양의 비활성 메뉴 항목들.
    static func items(counts: String, usage: UsageState, usageEnabled: Bool, showVersion: Bool = false, version: String = UpdateKit.runningVersion) -> [NSMenuItem] {
        titles(counts: counts, usage: usage, usageEnabled: usageEnabled, showVersion: showVersion, version: version).map { title in
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item
        }
    }

    /// 우클릭 메뉴 최상위의 "스킨" 하위 메뉴 항목. 하위에는 스킨 줄, 구분선, "스킨 관리…"가 차례로 온다. 스킨 상점은 최상위 줄 하나로 연다.
    /// 즐겨찾기가 있으면 적용 중인 스킨과 즐겨찾기만, 없으면 설치된 스킨을 `SkinFavorites.menuLimit`개까지 보인다.
    static func skinItem(
        skins: [(id: String, name: String)],
        applied: String?,
        favorites: [String],
        target: AnyObject,
        select: Selector,
        manage: Selector
    ) -> NSMenuItem {
        let sub = NSMenu()
        for entry in SkinFavorites.menuEntries(skins: skins, applied: applied, favorites: favorites) {
            let item = NSMenuItem(title: entry.name, action: select, keyEquivalent: "")
            item.target = target
            item.representedObject = entry.id
            item.state = entry.checked ? .on : .off
            sub.addItem(item)
        }
        sub.addItem(.separator())
        let manager = NSMenuItem(title: manageTitle, action: manage, keyEquivalent: "")
        manager.target = target
        manager.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil)
        sub.addItem(manager)
        let top = NSMenuItem(title: skinTitle, action: nil, keyEquivalent: "")
        top.image = NSImage(systemSymbolName: "theatermasks", accessibilityDescription: nil)
        top.submenu = sub
        return top
    }
}

/// 우클릭 메뉴 점검(`--check-menu`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 가짜 사용량 값만 쓰고 앱 창이나 설정은 건드리지 않는다.
@MainActor
enum PetMenuCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        _ = NSApplication.shared
        let counts = "확인 필요 1 · 작업 중 2 · 완료 3"
        let window = UsageWindow(percent: 42, resetsAt: nil)
        let weekly = UsageWindow(percent: 18, resetsAt: nil)
        let snapshot = UsageSnapshot(fiveHour: window, sevenDay: weekly, models: [])
        let ready = UsageState.ready(snapshot)

        let plain = PetMenuInfo.layout(optionHeld: false, hub: false)
        let always = PetMenuInfo.items(counts: counts, usage: .hidden, usageEnabled: false).count + plain.filter { $0 != .separator }.count
        expect("항상 보이는 줄은 8줄(\(always)줄)", always == 8)
        expect("항상 줄 순서는 스킨, 펫 크기, 알림 받기, 화면 아래에 붙기, 설정, 스킨 상점, 종료", plain.filter { $0 != .separator } == [.skin, .size, .notify, .dock, .settings, .shop, .quit])
        expect("스킨 상점 줄 문구에 새 글 수", BoardMenu.title(unseen: 0) == "스킨 상점" && BoardMenu.title(unseen: 4) == "스킨 상점 (4)")
        expect("구분선이 겹치거나 맨 끝에 있지 않음", zip(plain, plain.dropFirst()).allSatisfy { !($0 == .separator && $1 == .separator) } && plain.last != .separator)
        expect("문제 신고는 항상 줄에 없음", !plain.contains(.reportProblem))
        let option = PetMenuInfo.layout(optionHeld: true, hub: false)
        expect("Option 줄은 새로고침, 펫 불러오기, 문제 신고", option.filter { !plain.contains($0) } == [.refresh, .callPet, .reportProblem])
        expect("Option 줄은 종료 바로 앞 묶음", Array(option.suffix(2)) == [.separator, .quit] && option.firstIndex(of: .refresh).map { option[$0 - 1] == .separator } == true)
        expect("허브 주소가 있으면 허브 줄이 문제 신고 앞", PetMenuInfo.layout(optionHeld: true, hub: true).filter { !plain.contains($0) } == [.refresh, .callPet, .hub, .reportProblem])
        expect("허브 줄은 Option 없이는 없음", !PetMenuInfo.layout(optionHeld: false, hub: true).contains(.hub))
        expect("펫 불러오기 이름은 메뉴 막대 아이콘과 같음", PetMenuInfo.callPetTitle == PetStatusItem.revealTitle)

        let on = PetMenuInfo.items(counts: counts, usage: ready, usageEnabled: true)
        expect("사용량 켬이면 개수, 사용량 두 줄", on.map(\.title) == [counts, "사용량 5시간 42% · 주간 18%"])
        expect("사용량 문구는 목록 줄과 같은 값", on.count == 2 && on[1].title == PetMenuInfo.usagePrefix + snapshot.line)
        expect("모든 줄이 비활성 정보 줄", on.allSatisfy { !$0.isEnabled && $0.action == nil && $0.target == nil && $0.submenu == nil && $0.image == nil })
        expect("사용량 줄에 이메일이 없음", on.allSatisfy { !$0.title.contains("@") && !$0.title.contains("계정") })
        let versioned = PetMenuInfo.items(counts: counts, usage: ready, usageEnabled: true, showVersion: true, version: "2.4.0")
        expect("Option이면 맨 위에 버전 줄", versioned.map(\.title) == ["SessionPet 2.4.0", counts, "사용량 5시간 42% · 주간 18%"])
        expect("기본 버전은 실행 중인 앱 버전", PetMenuInfo.items(counts: counts, usage: .hidden, usageEnabled: false, showVersion: true)[0].title == "SessionPet " + UpdateKit.runningVersion)

        expect("사용량 끔이면 개수 한 줄", PetMenuInfo.items(counts: counts, usage: ready, usageEnabled: false).map(\.title) == [counts])
        expect("값이 없으면 개수 한 줄", PetMenuInfo.items(counts: counts, usage: .hidden, usageEnabled: true).count == 1)
        expect("다시 로그인 필요 안내는 정보 줄에 넣지 않음", PetMenuInfo.items(counts: counts, usage: .needsRelogin, usageEnabled: true).count == 1)
        expect("허용 대기 안내는 정보 줄에 넣지 않음", PetMenuInfo.items(counts: counts, usage: .needsPermission, usageEnabled: true).count == 1)

        let withModel = UsageSnapshot(fiveHour: window, sevenDay: weekly, models: [ModelUsage(label: "Opus", window: UsageWindow(percent: 12, resetsAt: nil))])
        expect("모델별 값도 같은 한 줄", PetMenuInfo.usageTitle(.ready(withModel), enabled: true) == "사용량 5시간 42% · 주간 18% · Opus 12%")

        let skinList = [(id: "fox", name: "여우"), (id: "dog", name: "강아지")]
        let owner = NSObject()
        defer { withExtendedLifetime(owner) {} }
        let sel = #selector(NSObject.description)
        for favorites in [[String](), ["dog"]] {
            let top = PetMenuInfo.skinItem(skins: skinList, applied: "fox", favorites: favorites, target: owner, select: sel, manage: sel)
            let label = favorites.isEmpty ? "즐겨찾기 없음" : "즐겨찾기 있음"
            expect("\(label): 최상위 항목은 스킨 하위 메뉴 하나", top.title == "스킨" && top.submenu != nil)
            let sub = top.submenu?.items ?? []
            let skinRows = sub.prefix { !$0.isSeparatorItem }
            let tail = sub.suffix(2)
            expect("\(label): 스킨 줄 뒤에 구분선, 스킨 관리(스킨 상점은 최상위 줄에만)", tail.count == 2 && tail.first?.isSeparatorItem == true && tail.dropFirst().map(\.title) == ["스킨 관리…"] && !sub.contains { $0.title.hasPrefix("스킨 상점") })
            expect("\(label): 스킨 관리는 바로 실행", tail.dropFirst().allSatisfy { $0.submenu == nil && $0.action != nil && $0.isEnabled })
            expect("\(label): 구분선은 하나", sub.filter(\.isSeparatorItem).count == 1)
            expect("\(label): 적용 중인 스킨이 맨 위에서 체크", skinRows.first?.title == "여우" && skinRows.first?.state == .on && skinRows.dropFirst().allSatisfy { $0.state == .off })
            expect("\(label): 안내 줄 없음", !sub.contains { !$0.isSeparatorItem && !$0.isEnabled })
            let names = skinRows.map(\.title)
            expect("\(label): 스킨 줄 \(names)", names == (favorites.isEmpty ? ["여우", "기본 스킨", "강아지"] : ["여우", "강아지"]))
        }

        print(failures == 0 ? "통과: 우클릭 메뉴" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
