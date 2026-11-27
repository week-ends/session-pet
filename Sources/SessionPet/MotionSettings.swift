import AppKit
import Combine

/// 애니메이션 설정값. 시스템 설정을 따르거나 사용자가 켬·끔을 직접 고른다.
/// 저장 문자열은 이전 버전과 같은 값을 쓴다. `on`은 움직임을 줄임(애니메이션 끔), `off`는 줄이지 않음(애니메이션 켬)이다.
enum MotionPreference: String, CaseIterable, Sendable {
    case system
    case on
    case off

    static let defaultsKey = "reduceMotion"

    /// 화면에 보이는 이름. 애니메이션 기준이라 저장 값 `on`이 "끔", `off`가 "켬"이다.
    var label: String {
        switch self {
        case .system: return "시스템 설정 따르기"
        case .on: return "끔"
        case .off: return "켬"
        }
    }

    /// 선택 창에 늘어놓는 순서. 켬, 끔, 시스템 설정 따르기.
    static let pickerOrder: [MotionPreference] = [.off, .on, .system]

    /// 애니메이션이 켜져 있을 때 누르면 끔, 꺼져 있을 때 누르면 켬을 명시값으로 돌려준다.
    static func toggled(animationEnabled: Bool) -> MotionPreference {
        animationEnabled ? .on : .off
    }

    /// 저장된 문자열을 읽는다. 없거나 모르는 값이면 시스템 설정 따르기다.
    init(stored: String?) {
        self = stored.flatMap(MotionPreference.init(rawValue:)) ?? .system
    }

    /// 진단 정보에 적는 한 줄. 예: `애니메이션 끔(시스템 따름)`.
    static func diagnosticsLine(stored: String?, system: Bool) -> String {
        let preference = MotionPreference(stored: stored)
        let state = resolve(preference, system: system) ? "끔" : "켬"
        return "애니메이션 \(state)(\(preference == .system ? "시스템 따름" : "직접 지정"))"
    }

    /// 사용자 선택과 시스템의 "동작 줄이기" 값으로 움직임을 줄일지 정한다.
    static func resolve(_ preference: MotionPreference, system: Bool) -> Bool {
        switch preference {
        case .system: return system
        case .on: return true
        case .off: return false
        }
    }
}

/// 애니메이션 설정의 현재 값. 끄면 코드로 만든 움직임, 애니메이션 스킨, 상태 전환 효과가 멈춘다.
/// 기본값은 macOS 손쉬운 사용의 "동작 줄이기"를 따르고, 시스템 설정이 바뀌면 바로 반영한다.
@MainActor
final class MotionSettings: ObservableObject {
    static let shared = MotionSettings()

    @Published private(set) var preference: MotionPreference
    /// 움직임을 멈춰야 하는지(애니메이션 끔). 사용자 선택과 시스템 설정을 합친 값이다.
    @Published private(set) var reduced: Bool
    private var systemReduced: Bool
    private var observer: NSObjectProtocol?

    private init() {
        let pref = MotionPreference(stored: UserDefaults.standard.string(forKey: MotionPreference.defaultsKey))
        let system = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        preference = pref
        systemReduced = system
        reduced = MotionPreference.resolve(pref, system: system)
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemChanged() }
        }
    }

    /// 사용자가 고른 값을 저장하고 바로 반영한다.
    func set(_ value: MotionPreference) {
        guard value != preference else { return }
        preference = value
        if value == .system {
            UserDefaults.standard.removeObject(forKey: MotionPreference.defaultsKey)
        } else {
            UserDefaults.standard.set(value.rawValue, forKey: MotionPreference.defaultsKey)
        }
        recompute()
        petLog("애니메이션 설정 \(value.rawValue), 적용 \(reduced ? "끔" : "켬")")
    }

    /// 지금 애니메이션이 켜져 있는지.
    var animationEnabled: Bool { !reduced }

    /// 현재 상태를 뒤집어 명시값으로 저장한다. 시스템 설정을 따르던 사용자도 이때부터 직접 지정이 된다.
    func toggleAnimation() {
        set(MotionPreference.toggled(animationEnabled: animationEnabled))
    }

    var systemValue: Bool { systemReduced }

    private func systemChanged() {
        systemReduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        recompute()
        petLog("시스템 동작 줄이기 변경 \(systemReduced ? "켬" : "끔"), 애니메이션 적용 \(reduced ? "끔" : "켬")")
    }

    private func recompute() {
        let next = MotionPreference.resolve(preference, system: systemReduced)
        if next != reduced { reduced = next }
    }
}

/// 애니메이션 설정값 해석 점검(`--check-motion`).
enum MotionCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ actual: Bool) {
            if !actual {
                failures += 1
                print("실패: \(name)")
            }
        }
        func enabled(_ stored: String?, system: Bool) -> Bool {
            !MotionPreference.resolve(MotionPreference(stored: stored), system: system)
        }
        expect("미설정, 시스템 동작 줄이기 꺼짐이면 애니메이션 켬", enabled(nil, system: false))
        expect("미설정, 시스템 동작 줄이기 켜짐이면 애니메이션 끔", !enabled(nil, system: true))
        expect("저장값 system은 시스템을 따름(꺼짐)", enabled("system", system: false))
        expect("저장값 system은 시스템을 따름(켜짐)", !enabled("system", system: true))
        expect("저장값 off는 시스템과 무관하게 애니메이션 켬(시스템 켜짐)", enabled("off", system: true))
        expect("저장값 off는 시스템과 무관하게 애니메이션 켬(시스템 꺼짐)", enabled("off", system: false))
        expect("저장값 on은 시스템과 무관하게 애니메이션 끔(시스템 켜짐)", !enabled("on", system: true))
        expect("저장값 on은 시스템과 무관하게 애니메이션 끔(시스템 꺼짐)", !enabled("on", system: false))
        expect("모르는 저장값은 시스템을 따름", enabled("garbage", system: false) && !enabled("garbage", system: true))
        expect("켜진 상태에서 누르면 저장값 on", MotionPreference.toggled(animationEnabled: true).rawValue == "on")
        expect("꺼진 상태에서 누르면 저장값 off", MotionPreference.toggled(animationEnabled: false).rawValue == "off")
        expect("키 이름 유지", MotionPreference.defaultsKey == "reduceMotion")
        expect("화면 이름", MotionPreference.off.label == "켬" && MotionPreference.on.label == "끔")
        expect("진단 줄 미설정", MotionPreference.diagnosticsLine(stored: nil, system: true) == "애니메이션 끔(시스템 따름)")
        expect("진단 줄 명시 켬", MotionPreference.diagnosticsLine(stored: "off", system: true) == "애니메이션 켬(직접 지정)")
        expect("선택 순서", MotionPreference.pickerOrder == [.off, .on, .system])
        print(failures == 0 ? "통과: 애니메이션 설정 해석" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
