import AppKit

/// 메뉴 막대의 발자국 아이콘. 펫이 화면 밖으로 사라져도 여기서 펫을 불러올 수 있다.
/// 설정의 "메뉴 막대 아이콘 보이기"가 켜 있을 때만 보인다.
@MainActor
final class PetStatusItem: NSObject {
    static let defaultsKey = "statusItemVisible"
    static let revealTitle = "펫 불러오기"
    static let menuTitles = [revealTitle, PetMenuInfo.manageTitle, SettingLabel.settings, PetMenuInfo.quitTitle]

    /// 저장값이 없거나 형식이 틀리면 끔이다. 기존 사용자는 `DefaultsBaseline`이 켬을 저장해 둔다.
    static func isEnabled(raw: Any?) -> Bool { (raw as? Bool) ?? false }

    static var currentlyEnabled: Bool { isEnabled(raw: UserDefaults.standard.object(forKey: defaultsKey)) }

    private let reveal: () -> Void
    private let manageSkins: () -> Void
    private let showSettings: () -> Void
    private let quit: () -> Void
    private var item: NSStatusItem?
    private var observer: NSObjectProtocol?

    init(reveal: @escaping () -> Void, manageSkins: @escaping () -> Void, showSettings: @escaping () -> Void, quit: @escaping () -> Void) {
        self.reveal = reveal
        self.manageSkins = manageSkins
        self.showSettings = showSettings
        self.quit = quit
        super.init()
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        sync()
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// 설정값에 맞춰 아이콘을 만들거나 없앤다. 값이 그대로면 아무것도 하지 않는다.
    func sync() {
        if Self.currentlyEnabled {
            guard item == nil else { return }
            let created = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            if let button = created.button {
                let image = NSImage(systemSymbolName: "pawprint", accessibilityDescription: "SessionPet")
                image?.isTemplate = true
                button.image = image
                button.toolTip = "SessionPet"
            }
            created.menu = makeMenu()
            item = created
        } else if let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let titles = Self.menuTitles
        func add(_ title: String, _ symbol: String, _ action: Selector) -> NSMenuItem {
            let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
            menuItem.target = self
            menuItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(menuItem)
            return menuItem
        }
        _ = add(titles[0], "scope", #selector(revealPet))
        menu.addItem(.separator())
        _ = add(titles[1], "paintpalette", #selector(openSkins))
        _ = add(titles[2], "gearshape", #selector(openSettings))
        menu.addItem(.separator())
        _ = add(titles[3], "power", #selector(quitApp))
        return menu
    }

    @objc private func revealPet() { reveal() }
    @objc private func openSkins() { manageSkins() }
    @objc private func openSettings() { showSettings() }
    @objc private func quitApp() { quit() }
}
