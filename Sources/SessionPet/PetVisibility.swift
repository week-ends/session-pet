import AppKit
import CoreGraphics

/// 펫이 화면 밖으로 사라지지 않게 보정하고, 불러올 위치를 계산한다.
/// 계산은 화면 배열을 인자로 받는 순수 함수라 가짜 화면으로 시험할 수 있다. 메뉴 막대와 Dock은 `visibleFrame`이 이미 뺀 영역이다.
enum PetVisibility {
    /// 펫이 화면 보이는 영역 안에 있어야 하는 최소 비율.
    static let minimumVisible: Double = 0.8
    static let revealInset: CGFloat = 24

    /// 펫 면적 중 어느 화면의 보이는 영역 안에 있는 비율. 0...1이다.
    static func visibleFraction(pet: NSRect, screens: [PlacementScreen]) -> Double {
        let area = pet.width * pet.height
        guard area > 0 else { return 1 }
        var inside: CGFloat = 0
        for screen in screens {
            let overlap = screen.visibleFrame.intersection(pet)
            if !overlap.isNull { inside += overlap.width * overlap.height }
        }
        return Double(min(inside / area, 1))
    }

    /// 펫과 가장 넓게 겹치는 보이는 영역의 화면. 겹치는 화면이 없으면 펫 중심에서 가장 가까운 화면이다.
    static func nearestScreen(to pet: NSRect, in screens: [PlacementScreen]) -> PlacementScreen? {
        var best: (screen: PlacementScreen, area: CGFloat)?
        for screen in screens {
            let overlap = screen.visibleFrame.intersection(pet)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > (best?.area ?? 0) { best = (screen, area) }
        }
        if let best { return best.screen }
        let center = NSPoint(x: pet.midX, y: pet.midY)
        return screens.min { distance(from: center, to: $0.visibleFrame) < distance(from: center, to: $1.visibleFrame) }
    }

    private static func distance(from point: NSPoint, to rect: NSRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
    }

    /// 드래그를 끝내거나 화면 구성이 바뀐 뒤 펫을 둘 원점.
    /// 펫의 80% 이상이 보이면 그대로 두고, 아니면 가장 가까운 화면의 보이는 영역 안으로 통째로 들인다.
    static func corrected(pet: NSRect, screens: [PlacementScreen]) -> NSPoint {
        guard visibleFraction(pet: pet, screens: screens) < minimumVisible,
              let target = nearestScreen(to: pet, in: screens) else { return pet.origin }
        return PetLayout.clampedOrigin(pet.origin, side: pet.width, in: target.visibleFrame)
    }

    /// 마우스가 있는 화면. 어느 화면에도 없으면 주 화면이다.
    static func screen(containing mouse: NSPoint, in screens: [PlacementScreen]) -> PlacementScreen? {
        screens.first { $0.frame.contains(mouse) } ?? screens.first
    }

    /// 펫을 불러올 원점. `force`가 참이면 항상 마우스가 있는 화면의 가운데 아래로 옮긴다.
    /// 거짓이면 펫이 그 화면의 보이는 영역 안에 통째로 있을 때만 제자리에 두고, 아니면 같은 자리로 옮긴다.
    static func revealOrigin(pet: NSRect, screens: [PlacementScreen], mouse: NSPoint, force: Bool) -> NSPoint {
        guard let screen = screen(containing: mouse, in: screens) else { return pet.origin }
        let vf = screen.visibleFrame
        if !force, vf.insetBy(dx: -0.01, dy: -0.01).contains(pet) { return pet.origin }
        let raw = NSPoint(x: vf.midX - pet.width / 2, y: vf.minY + revealInset)
        return PetLayout.clampedOrigin(raw, side: pet.width, in: vf)
    }
}

/// 펫 보이기 점검(`--check-pet-visibility`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 가짜 화면 배열로 계산만 확인하고 창, 설정, 마우스는 건드리지 않는다.
@MainActor
enum PetVisibilityCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }
        func near(_ a: NSPoint, _ b: NSPoint) -> Bool { abs(a.x - b.x) < 0.5 && abs(a.y - b.y) < 0.5 }
        func pet(_ x: CGFloat, _ y: CGFloat, _ side: CGFloat = 80) -> NSRect { NSRect(x: x, y: y, width: side, height: side) }

        let left = PlacementScreen(id: "LEFT", frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
                                   visibleFrame: NSRect(x: 0, y: 70, width: 1440, height: 805))
        let right = PlacementScreen(id: "RIGHT", frame: NSRect(x: 1440, y: 0, width: 1440, height: 900),
                                    visibleFrame: NSRect(x: 1440, y: 0, width: 1440, height: 875))
        let both = [left, right]

        expect("화면 안이면 비율 1", PetVisibility.visibleFraction(pet: pet(100, 200), screens: both) == 1)
        expect("화면 밖이면 비율 0", PetVisibility.visibleFraction(pet: pet(-500, 200), screens: both) == 0)
        expect("절반만 걸치면 비율 0.5", abs(PetVisibility.visibleFraction(pet: pet(-40, 200), screens: both) - 0.5) < 0.001)
        expect("두 화면 경계에 걸쳐도 합쳐서 1", PetVisibility.visibleFraction(pet: pet(1400, 200), screens: both) == 1)

        expect("화면 안은 그대로", near(PetVisibility.corrected(pet: pet(100, 200), screens: both), NSPoint(x: 100, y: 200)))

        let offscreen = PetVisibility.corrected(pet: pet(-900, 300), screens: both)
        expect("왼쪽 화면 밖은 왼쪽 화면 안으로", near(offscreen, NSPoint(x: 0, y: 300)))
        let farBelow = PetVisibility.corrected(pet: pet(300, -900), screens: both)
        expect("아래쪽 화면 밖은 Dock 위로", near(farBelow, NSPoint(x: 300, y: 70)))
        let farAbove = PetVisibility.corrected(pet: pet(300, 5000), screens: both)
        expect("위쪽 화면 밖은 메뉴 막대 아래로", near(farAbove, NSPoint(x: 300, y: 875 - 80)))
        let farRight = PetVisibility.corrected(pet: pet(9000, 300), screens: both)
        expect("오른쪽 화면 밖은 오른쪽 화면 안으로", near(farRight, NSPoint(x: 2880 - 80, y: 300)))

        let halfOut = PetVisibility.corrected(pet: pet(-40, 300), screens: both)
        expect("절반만 보이면 통째로 안으로", near(halfOut, NSPoint(x: 0, y: 300)))
        let under = pet(300, 875 - 40)
        expect("메뉴 막대와 겹치면 비율 0.5", abs(PetVisibility.visibleFraction(pet: under, screens: both) - 0.5) < 0.001)
        expect("메뉴 막대와 절반 겹치면 아래로 들임", near(PetVisibility.corrected(pet: under, screens: both), NSPoint(x: 300, y: 875 - 80)))
        let dock = pet(300, 70 - 50)
        expect("Dock과 겹치면 위로 들임", near(PetVisibility.corrected(pet: dock, screens: both), NSPoint(x: 300, y: 70)))

        let edge = pet(-8, 300)
        expect("90% 보이면 그대로 둠", near(PetVisibility.corrected(pet: edge, screens: both), edge.origin))
        let limit = pet(-16, 300)
        expect("80%이면 그대로 둠", near(PetVisibility.corrected(pet: limit, screens: both), limit.origin))
        let below = pet(-17, 300)
        expect("80% 미만이면 안으로 들임", near(PetVisibility.corrected(pet: below, screens: both), NSPoint(x: 0, y: 300)))

        let between = pet(1400, 300)
        expect("두 화면 경계에 걸친 펫은 그대로 둠", near(PetVisibility.corrected(pet: between, screens: both), between.origin))

        let gap = PlacementScreen(id: "GAP", frame: NSRect(x: 3000, y: 0, width: 800, height: 600),
                                  visibleFrame: NSRect(x: 3000, y: 0, width: 800, height: 575))
        let nearGap = PetVisibility.corrected(pet: pet(2950, 100), screens: [left, right, gap])
        expect("화면 사이 빈 곳은 가까운 화면으로", near(nearGap, NSPoint(x: 2880 - 80, y: 100)) || near(nearGap, NSPoint(x: 3000, y: 100)))

        expect("화면이 없으면 그대로", near(PetVisibility.corrected(pet: pet(5, 5), screens: []), NSPoint(x: 5, y: 5)))

        let tiny = PlacementScreen(id: "TINY", frame: NSRect(x: 0, y: 0, width: 300, height: 300),
                                   visibleFrame: NSRect(x: 0, y: 0, width: 300, height: 275))
        let big = PetVisibility.corrected(pet: pet(500, 500, 640), screens: [tiny])
        expect("화면보다 큰 펫도 화면 왼쪽 아래에 맞춤", near(big, NSPoint(x: 0, y: 0)))

        let sides: [CGFloat] = [48, 80, 200, 320]
        let points: [NSPoint] = [NSPoint(x: -9000, y: -9000), NSPoint(x: 9000, y: 9000), NSPoint(x: 1400, y: 860),
                                 NSPoint(x: -40, y: 70), NSPoint(x: 1439, y: 874), NSPoint(x: 100, y: 100)]
        var broken = 0
        for side in sides {
            for point in points {
                let moved = PetVisibility.corrected(pet: pet(point.x, point.y, side), screens: both)
                let next = pet(moved.x, moved.y, side)
                if PetVisibility.visibleFraction(pet: next, screens: both) < PetVisibility.minimumVisible { broken += 1 }
                let again = PetVisibility.corrected(pet: next, screens: both)
                if !near(again, moved) { broken += 1 }
            }
        }
        expect("보정 뒤 80% 이상 보이고 다시 보정해도 같음(\(broken)건 어긋남)", broken == 0)

        let mouseLeft = NSPoint(x: 700, y: 500)
        let mouseRight = NSPoint(x: 2000, y: 500)
        let leftCenter = NSPoint(x: 720 - 40, y: 70 + PetVisibility.revealInset)
        let rightCenter = NSPoint(x: 2160 - 40, y: 0 + PetVisibility.revealInset)
        expect("불러오기는 마우스 화면 가운데 아래(왼쪽)",
               near(PetVisibility.revealOrigin(pet: pet(2000, 300), screens: both, mouse: mouseLeft, force: true), leftCenter))
        expect("불러오기는 마우스 화면 가운데 아래(오른쪽)",
               near(PetVisibility.revealOrigin(pet: pet(100, 300), screens: both, mouse: mouseRight, force: true), rightCenter))
        expect("force면 이미 그 화면 안이어도 옮김",
               near(PetVisibility.revealOrigin(pet: pet(100, 300), screens: both, mouse: mouseLeft, force: true), leftCenter))
        expect("force가 아니면 마우스 화면 안에 통째로 있을 때 제자리",
               near(PetVisibility.revealOrigin(pet: pet(100, 300), screens: both, mouse: mouseLeft, force: false), NSPoint(x: 100, y: 300)))
        expect("force가 아니어도 다른 화면에 있으면 마우스 화면으로",
               near(PetVisibility.revealOrigin(pet: pet(100, 300), screens: both, mouse: mouseRight, force: false), rightCenter))
        expect("force가 아니어도 절반 걸치면 옮김",
               near(PetVisibility.revealOrigin(pet: pet(-40, 300), screens: both, mouse: mouseLeft, force: false), leftCenter))
        expect("force가 아니어도 화면 밖이면 옮김",
               near(PetVisibility.revealOrigin(pet: pet(-5000, -5000), screens: both, mouse: mouseLeft, force: false), leftCenter))
        expect("마우스가 어느 화면에도 없으면 주 화면",
               near(PetVisibility.revealOrigin(pet: pet(2000, 300), screens: both, mouse: NSPoint(x: -9000, y: -9000), force: true), leftCenter))
        expect("화면이 없으면 불러오기도 제자리",
               near(PetVisibility.revealOrigin(pet: pet(5, 5), screens: [], mouse: mouseLeft, force: true), NSPoint(x: 5, y: 5)))

        var revealBroken = 0
        for side in sides {
            for mouse in [mouseLeft, mouseRight, NSPoint(x: -9000, y: 9000)] {
                for force in [true, false] {
                    for point in points {
                        let o = PetVisibility.revealOrigin(pet: pet(point.x, point.y, side), screens: both, mouse: mouse, force: force)
                        if PetVisibility.visibleFraction(pet: pet(o.x, o.y, side), screens: both) < 1 { revealBroken += 1 }
                    }
                }
            }
        }
        expect("불러온 펫은 항상 통째로 보임(\(revealBroken)건 어긋남)", revealBroken == 0)

        let titles = PetStatusItem.menuTitles
        expect("메뉴 막대 아이콘 메뉴 항목", titles == ["펫 불러오기", "스킨 관리…", "설정…", "종료"])
        expect("메뉴 막대 아이콘은 저장값이 없으면 끔", !PetStatusItem.isEnabled(raw: nil))
        expect("메뉴 막대 아이콘 끔 저장값", !PetStatusItem.isEnabled(raw: false))
        expect("메뉴 막대 아이콘 켬 저장값", PetStatusItem.isEnabled(raw: true))
        expect("메뉴 막대 아이콘 형식이 틀린 저장값은 끔", !PetStatusItem.isEnabled(raw: "no"))

        print(failures == 0 ? "통과: 펫 보이기" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
