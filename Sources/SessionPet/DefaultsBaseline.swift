import Foundation

/// 기본값을 끔으로 바꾼 설정을 앱 시작 때 한 번 정리한다.
/// 기존 사용자는 값이 없는 키에만 종전 기본(켬)을 저장해 업데이트 뒤에도 동작이 그대로이고, 새로 설치한 Mac은 끔으로 시작한다.
/// 새로 설치한 Mac에는 `usageEnabled`를 저장하지 않는다. 저장하면 처음 설정 창 판정(`OnboardingModel.isFreshInstall`)이 기존 사용자로 바뀐다.
@MainActor
enum DefaultsBaseline {
    static let doneKey = "defaultsBaseline"
    static let version = "2.4.2"

    /// 종전 기본이 켬이고 코드 기본값을 끔으로 바꾼 키. 사용량 표시, 메뉴 막대 아이콘, 새 버전 말풍선이다.
    static let keptOnKeys = [UsageMonitor.enabledKey, PetStatusItem.defaultsKey, OnlineUpdate.bubbleKey]

    enum Outcome: Equatable { case skipped, existing, fresh }

    /// 기존 사용자인지. 처음 설정을 마쳤거나 예전 설정이 하나라도 있으면 기존 사용자다.
    static func isExisting(domain: String = Diagnostics.domain) -> Bool {
        OnboardingModel.isDone(domain: domain) || !OnboardingModel.isFreshInstall(domain: domain)
    }

    /// 한 번만 정리한다. 이미 정리한 도메인이면 아무것도 쓰지 않는다.
    /// 기존 사용자는 `keptOnKeys` 중 값이 없는 키에 켬을 저장하고, 새로 설치한 Mac은 커뮤니티 새 글 확인만 끔으로 저장한다.
    @discardableResult
    static func apply(_ defaults: UserDefaults, existing: Bool) -> Outcome {
        guard defaults.object(forKey: doneKey) == nil else { return .skipped }
        if existing {
            for key in keptOnKeys where defaults.object(forKey: key) == nil {
                defaults.set(true, forKey: key)
            }
        } else if defaults.object(forKey: BoardSettings.checkKey) == nil {
            defaults.set(false, forKey: BoardSettings.checkKey)
        }
        defaults.set(version, forKey: doneKey)
        return existing ? .existing : .fresh
    }

    /// 앱 시작 때 AppDelegate를 만들기 전에 한 번 부른다.
    static func runAtLaunch() {
        apply(.standard, existing: isExisting())
    }
}

/// 기본값 이전 점검(`--check-defaults-baseline`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 신규 설치와 기존 사용자 두 경우를 임시 UserDefaults 도메인에서만 확인하고 실제 설정은 건드리지 않는다.
@MainActor
enum DefaultsBaselineCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        func domain(_ tag: String) -> (String, UserDefaults)? {
            let name = "io.github.week-ends.sessionpet.check-defaults-\(tag).\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: name) else { return nil }
            return (name, defaults)
        }
        guard let (freshName, fresh) = domain("fresh"), let (oldName, old) = domain("existing"), let (doneName, done) = domain("done") else {
            print("실패: 임시 설정 도메인을 만들 수 없음")
            return 1
        }
        defer {
            fresh.removePersistentDomain(forName: freshName)
            old.removePersistentDomain(forName: oldName)
            done.removePersistentDomain(forName: doneName)
        }

        expect("코드 기본값: 메뉴 막대 아이콘 끔", !PetStatusItem.isEnabled(raw: nil))
        expect("코드 기본값: 새 버전 말풍선 끔", !OnlineUpdate.bubbleEnabled(fresh))
        expect("코드 기본값: 사용량 표시 끔", !UsageMonitor(defaults: fresh).enabled)
        expect("코드 기본값: 커뮤니티 새 글 확인 켬", BoardSettings(defaults: fresh).checkEnabled)

        expect("신규: 빈 도메인은 신규 설치", !DefaultsBaseline.isExisting(domain: freshName))
        expect("신규: 결과", DefaultsBaseline.apply(fresh, existing: DefaultsBaseline.isExisting(domain: freshName)) == .fresh)
        expect("신규: 커뮤니티 새 글 확인 끔 저장", fresh.object(forKey: BoardSettings.checkKey) as? Bool == false)
        expect("신규: 커뮤니티 새 글 확인 읽기값 끔", !BoardSettings(defaults: fresh).checkEnabled)
        for key in DefaultsBaseline.keptOnKeys {
            expect("신규: \(key) 저장하지 않음", fresh.object(forKey: key) == nil)
        }
        expect("신규: 정리 뒤에도 처음 설정 창 판정은 신규", OnboardingModel.isFreshInstall(domain: freshName))
        expect("신규: 사용량 표시 끔", !UsageMonitor(defaults: fresh).enabled)
        expect("신규: 메뉴 막대 아이콘 끔", !PetStatusItem.isEnabled(raw: fresh.object(forKey: PetStatusItem.defaultsKey)))
        expect("신규: 새 버전 말풍선 끔", !OnlineUpdate.bubbleEnabled(fresh))
        fresh.set(OnboardingModel.currentVersion, forKey: OnboardingModel.doneKey)
        expect("신규: 처음 설정을 마친 뒤 다음 실행은 다시 정리하지 않음",
               DefaultsBaseline.apply(fresh, existing: DefaultsBaseline.isExisting(domain: freshName)) == .skipped)
        expect("신규: 다음 실행 뒤에도 켬을 저장하지 않음", DefaultsBaseline.keptOnKeys.allSatisfy { fresh.object(forKey: $0) == nil })

        old.set(120.0, forKey: "petX")
        old.set(false, forKey: PetStatusItem.defaultsKey)
        expect("기존: 예전 설정이 있으면 기존 사용자", DefaultsBaseline.isExisting(domain: oldName))
        expect("기존: 결과", DefaultsBaseline.apply(old, existing: DefaultsBaseline.isExisting(domain: oldName)) == .existing)
        expect("기존: 사용량 표시 켬 저장", old.object(forKey: UsageMonitor.enabledKey) as? Bool == true)
        expect("기존: 사용량 표시 읽기값 켬", UsageMonitor(defaults: old).enabled)
        expect("기존: 새 버전 말풍선 켬", OnlineUpdate.bubbleEnabled(old))
        expect("기존: 직접 끈 메뉴 막대 아이콘은 끔 그대로", old.object(forKey: PetStatusItem.defaultsKey) as? Bool == false)
        expect("기존: 커뮤니티 새 글 확인은 저장하지 않고 켬", old.object(forKey: BoardSettings.checkKey) == nil && BoardSettings(defaults: old).checkEnabled)
        old.set(false, forKey: UsageMonitor.enabledKey)
        expect("기존: 두 번째 실행은 건너뜀", DefaultsBaseline.apply(old, existing: true) == .skipped)
        expect("기존: 두 번째 실행 뒤 사용자가 끈 값 유지", old.object(forKey: UsageMonitor.enabledKey) as? Bool == false)

        done.set(OnboardingModel.currentVersion, forKey: OnboardingModel.doneKey)
        expect("기존: 처음 설정만 마친 Mac도 기존 사용자", DefaultsBaseline.isExisting(domain: doneName))
        expect("기존: 처음 설정만 마친 Mac 결과", DefaultsBaseline.apply(done, existing: DefaultsBaseline.isExisting(domain: doneName)) == .existing)
        expect("기존: 처음 설정만 마친 Mac은 메뉴 막대 아이콘 켬",
               PetStatusItem.isEnabled(raw: done.object(forKey: PetStatusItem.defaultsKey)))

        print(failures == 0 ? "통과: 기본값 이전(신규 끔, 기존 종전 기본 유지, 한 번만)" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
