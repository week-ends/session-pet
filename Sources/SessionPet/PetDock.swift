import AppKit
import CoreGraphics

/// "화면 아래에 붙기". 켜면 펫 그림의 맨 아래가 화면 맨 아래 픽셀에 닿도록 펫이 붙어 앉고 좌우로만 움직인다.
/// 기준은 Dock을 뺀 보이는 영역이 아니라 화면 전체 영역의 맨 아래이고, 펫 창은 Dock보다 위 레벨에 둬서 Dock에 가려지지 않는다.
/// 창 안 투명 여백은 스킨 설정에서 계산하고, 계산하지 못하면 첫 프레임의 알파 경계 상자로 재서 그만큼 창을 화면 아래로 내린다.
/// 계산은 화면 배열을 인자로 받는 순수 함수라 가짜 화면으로 시험할 수 있다.
enum PetDock {
    static let defaultsKey = "petDockBottom"
    static let title = "화면 아래에 붙기"
    static let detail = "펫 그림이 화면 맨 아래에 닿게 붙고, 끌면 좌우로만 움직여요. 다른 화면으로 끌면 그 화면 아래로 붙어요. 끄면 마지막 자유 위치로 돌아가요."

    /// 펫 창 레벨. Dock 창 바로 위라 Dock이 보여도 펫이 가려지지 않는다.
    static var windowLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
    }

    /// 저장값이 없거나 형식이 틀리면 끔이다.
    static func isEnabled(raw: Any?) -> Bool { (raw as? Bool) ?? false }

    static var currentlyEnabled: Bool { isEnabled(raw: UserDefaults.standard.object(forKey: defaultsKey)) }

    static func toggle() {
        UserDefaults.standard.set(!currentlyEnabled, forKey: defaultsKey)
    }

    /// 창 맨 아래에서 그림의 불투명 픽셀 맨 아래까지의 거리(pt). 경계 상자가 없으면 0이고 창 높이를 넘지 않는다.
    static func bottomGap(bounds: AlphaBounds?, side: CGFloat) -> CGFloat {
        guard let bounds, side > 0 else { return 0 }
        return min(max(0, CGFloat(1 - bounds.maxY) * side), side * 0.95)
    }

    /// 스킨 설정으로 계산한 그 칸의 바닥 여백(pt). 칸 그림이 인물 높이 기준으로 다시 배치돼도 렌더링 결과와 맞는다.
    /// 스킨이 없거나 계산하지 못하면 `fallback`의 값(그려진 프레임에서 잰 여백)을 쓴다. 창 높이를 넘지 않는다.
    static func bottomGap(info: SkinInfo?, slot: SkinSlot, side: CGFloat, fallback: () -> CGFloat) -> CGFloat {
        guard side > 0 else { return 0 }
        guard let info, let inset = CellScale.restingBottomInset(info: info, slot: slot, side: side) else { return fallback() }
        return min(max(0, inset), side * 0.95)
    }

    /// 움직이는 칸도 첫 프레임 하나로만 잰다. 프레임마다 바닥 여백이 달라도 붙는 자리는 흔들리지 않는다.
    static func bottomGap(frames: [CGImage], side: CGFloat) -> CGFloat {
        guard let first = frames.first else { return 0 }
        return bottomGap(bounds: AccessoryBounds.compute(first), side: side)
    }

    /// 가로 위치 `x`를 화면의 보이는 영역 안으로 맞추고, 그림 바닥이 화면 전체 영역의 맨 아래에 닿게 한 원점.
    static func dockedOrigin(x: CGFloat, side: CGFloat, gap: CGFloat, on screen: PlacementScreen) -> NSPoint {
        let vf = screen.visibleFrame
        return NSPoint(x: min(max(x, vf.minX), max(vf.minX, vf.maxX - side)), y: screen.frame.minY - gap)
    }

    /// 펫과 전체 영역이 가장 넓게 겹치는 화면. 겹치는 화면이 없으면 가장 가까운 화면이다.
    static func screen(for pet: NSRect, in screens: [PlacementScreen]) -> PlacementScreen? {
        var best: (screen: PlacementScreen, area: CGFloat)?
        for screen in screens {
            let overlap = screen.frame.intersection(pet)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > (best?.area ?? 0) { best = (screen, area) }
        }
        if let best { return best.screen }
        let center = NSPoint(x: pet.midX, y: pet.midY)
        return screens.min { distance(from: center, to: $0.frame) < distance(from: center, to: $1.frame) }
    }

    private static func distance(from point: NSPoint, to rect: NSRect) -> CGFloat {
        hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
    }

    /// 놓았을 때나 화면이 바뀐 뒤 펫을 둘 원점.
    static func snapped(pet: NSRect, screens: [PlacementScreen], gap: CGFloat) -> NSPoint {
        guard let screen = screen(for: pet, in: screens) else { return pet.origin }
        return dockedOrigin(x: pet.minX, side: pet.width, gap: gap, on: screen)
    }

    /// 드래그 중 펫을 둘 원점. 마우스가 있는 화면의 바닥에 붙고 가로만 따라간다.
    static func dragOrigin(proposed: NSPoint, side: CGFloat, gap: CGFloat, mouse: NSPoint, screens: [PlacementScreen]) -> NSPoint {
        guard let screen = PetVisibility.screen(containing: mouse, in: screens) else { return proposed }
        return dockedOrigin(x: proposed.x, side: side, gap: gap, on: screen)
    }
}

/// 화면 아래에 붙기가 켜 있을 때 펫 창 아래의 투명 여백(pt). 화면 맨 아래에 걸쳐 잘리지 않도록 작업 수 배지를 이만큼 올린다.
@MainActor
final class DockMetrics: ObservableObject {
    static let shared = DockMetrics()
    @Published var badgeLift: CGFloat = 0
}

/// 화면 아래에 붙기 점검(`--check-pet-dock`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 가짜 화면 배열과 직접 그린 이미지로 계산만 확인하고 창, 설정, 마우스는 건드리지 않는다.
enum PetDockCheck {
    /// `size` 정사각형 이미지에서 맨 아래 `bottomPad` 픽셀 위로 불투명 사각형을 둔 이미지.
    static func image(size: Int, bottomPad: Int, topPad: Int = 10) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.setFillColor(CGColor(red: 1, green: 0.5, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: size / 4, y: bottomPad, width: size / 2, height: size - bottomPad - topPad))
        return ctx.makeImage()
    }

    /// 인물 높이 기준으로 배치되는 칸의 바닥 여백이 그린 결과와 맞는지 본다. 임시 폴더에 시험 스킨을 만들고 끝나면 지운다.
    private static func heightCells(expect: (String, Bool) -> Void) -> Int {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("sessionpet-dock-check-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            print("실패: 임시 폴더를 만들지 못함")
            return 1
        }
        let files: [(String, Int, Int, AlphaBounds)] = [
            ("idle.png", 450, 600, AlphaBounds(minX: 0.1, maxX: 0.9, minY: 0.05, maxY: 0.9)),
            ("team.png", 1000, 600, AlphaBounds(minX: 0.15, maxX: 0.85, minY: 0.05, maxY: 1.0)),
            ("wide.png", 2400, 578, AlphaBounds(minX: 0.01, maxX: 0.99, minY: 0.05, maxY: 1.0)),
            ("near.png", 500, 600, AlphaBounds(minX: 0.1, maxX: 0.9, minY: 0.12, maxY: 0.8)),
        ]
        for (name, w, h, b) in files {
            guard let data = CellScaleCheck.person(width: w, height: h, b), (try? data.write(to: folder.appendingPathComponent(name))) != nil else {
                print("실패: 시험 이미지 \(name)을 만들지 못함")
                return 1
            }
        }
        let json = """
        {"name":"dock-check","scaleMode":"height","states":{"idle":["idle.png"],"subagent":["team.png"],"working":["wide.png"],"waiting":["near.png"]},
         "style":{"motion":"none","halo":false,"shadow":false,"smoothEdges":false}}
        """
        guard let manifest = try? JSONDecoder().decode(SkinManifest.self, from: Data(json.utf8)) else {
            print("실패: 시험 스킨 skin.json을 읽지 못함")
            return 1
        }
        let info = SkinInfo(id: "dock-check", name: "dock-check", manifest: manifest, folder: folder)
        let side: CGFloat = 80
        var failures = 0
        for slot in [SkinSlot.idle, .subagent, .working, .waiting] {
            guard let frames = SkinAnimator.animation(info: info, slot: slot, side: side, scale: 2, reduced: true)?.frames else {
                failures += 1
                print("실패: 시험 스킨 \(slot.key) 칸을 그리지 못함")
                continue
            }
            let measured = PetDock.bottomGap(frames: frames, side: side)
            let gap = PetDock.bottomGap(info: info, slot: slot, side: side, fallback: { -100 })
            expect("height 배치 \(slot.key) 칸 바닥 여백이 그린 결과와 1.5px(80pt 기준 0.75pt) 이내(\(gap) / \(measured))", abs(gap - measured) <= 0.75)
        }
        let idle = PetDock.bottomGap(info: info, slot: .idle, side: side, fallback: { -100 })
        let team = PetDock.bottomGap(info: info, slot: .subagent, side: side, fallback: { -100 })
        expect("유휴 칸은 종전 방식의 바닥선 9단위보다 아래 여백이 큼", idle >= 9 - 0.75)
        expect("height 배치에서 인물 바닥이 유휴와 같은 칸은 여백도 같음", abs(team - idle) <= 0.75)
        let missing = SkinInfo(id: "dock-check-empty", name: "dock-check-empty", manifest: SkinManifest(), folder: folder.appendingPathComponent("none", isDirectory: true))
        expect("그릴 이미지가 없는 스킨은 프레임에서 잰 값", PetDock.bottomGap(info: missing, slot: .idle, side: side, fallback: { 11 }) == 11)
        return failures
    }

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

        let dockBottom = PlacementScreen(id: "A", frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
                                         visibleFrame: NSRect(x: 0, y: 70, width: 1440, height: 805))
        let hidden = PlacementScreen(id: "A", frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
                                     visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875))
        let dockLeft = PlacementScreen(id: "A", frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
                                       visibleFrame: NSRect(x: 80, y: 0, width: 1360, height: 875))
        let dockRight = PlacementScreen(id: "A", frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
                                        visibleFrame: NSRect(x: 0, y: 0, width: 1360, height: 875))
        let second = PlacementScreen(id: "B", frame: NSRect(x: 1440, y: -200, width: 2560, height: 1440),
                                     visibleFrame: NSRect(x: 1440, y: -200, width: 2560, height: 1415))

        expect("Dock이 아래여도 화면 전체 맨 아래에 붙음", near(PetDock.snapped(pet: pet(300, 500), screens: [dockBottom], gap: 0), NSPoint(x: 300, y: 0)))
        expect("Dock 자동 숨김도 같은 맨 아래", near(PetDock.snapped(pet: pet(300, 500), screens: [hidden], gap: 0), NSPoint(x: 300, y: 0)))
        expect("Dock이 왼쪽이면 가로만 Dock 오른쪽 끝으로 들임", near(PetDock.snapped(pet: pet(10, 500), screens: [dockLeft], gap: 0), NSPoint(x: 80, y: 0)))
        expect("Dock이 오른쪽이면 가로만 Dock 왼쪽 끝으로 들임", near(PetDock.snapped(pet: pet(1350, 500), screens: [dockRight], gap: 0), NSPoint(x: 1280, y: 0)))
        expect("가로 위치는 그대로 둠", near(PetDock.snapped(pet: pet(777, 0), screens: [dockBottom], gap: 0), NSPoint(x: 777, y: 0)))
        expect("바닥 여백만큼 창을 화면 아래로 내림", near(PetDock.snapped(pet: pet(300, 500), screens: [dockBottom], gap: 12), NSPoint(x: 300, y: -12)))
        expect("화면 밖 펫도 가까운 화면 바닥으로", near(PetDock.snapped(pet: pet(-900, 5000), screens: [dockBottom, second], gap: 0), NSPoint(x: 0, y: 0)))
        expect("오른쪽 화면에 걸친 펫은 그 화면 바닥으로", near(PetDock.snapped(pet: pet(2000, 900), screens: [dockBottom, second], gap: 0), NSPoint(x: 2000, y: -200)))
        expect("오른쪽 화면 바닥에서 여백도 그 화면 기준", near(PetDock.snapped(pet: pet(2000, -200), screens: [dockBottom, second], gap: 8), NSPoint(x: 2000, y: -208)))
        expect("화면이 없으면 그대로", near(PetDock.snapped(pet: pet(5, 5), screens: [], gap: 3), NSPoint(x: 5, y: 5)))

        let both = [dockBottom, second]
        let leftMouse = NSPoint(x: 700, y: 400)
        let rightMouse = NSPoint(x: 2500, y: 400)
        expect("드래그 중 세로는 바닥에 고정", near(PetDock.dragOrigin(proposed: NSPoint(x: 400, y: 600), side: 80, gap: 0, mouse: leftMouse, screens: both), NSPoint(x: 400, y: 0)))
        expect("드래그 중에도 바닥 여백 반영", near(PetDock.dragOrigin(proposed: NSPoint(x: 400, y: 600), side: 80, gap: 15, mouse: leftMouse, screens: both), NSPoint(x: 400, y: -15)))
        expect("다른 화면으로 끌면 그 화면 바닥으로", near(PetDock.dragOrigin(proposed: NSPoint(x: 2400, y: 600), side: 80, gap: 0, mouse: rightMouse, screens: both), NSPoint(x: 2400, y: -200)))
        expect("마우스는 오른쪽 화면인데 펫 가로가 왼쪽에 남아도 오른쪽 화면 안으로", near(PetDock.dragOrigin(proposed: NSPoint(x: 1400, y: 600), side: 80, gap: 0, mouse: rightMouse, screens: both), NSPoint(x: 1440, y: -200)))
        expect("드래그 중 왼쪽 가장자리에서 가로 보정", near(PetDock.dragOrigin(proposed: NSPoint(x: -300, y: 100), side: 80, gap: 0, mouse: leftMouse, screens: both), NSPoint(x: 0, y: 0)))
        expect("드래그 중 오른쪽 가장자리에서 가로 보정", near(PetDock.dragOrigin(proposed: NSPoint(x: 5000, y: 100), side: 80, gap: 0, mouse: rightMouse, screens: both), NSPoint(x: 4000 - 80, y: -200)))
        expect("화면이 없으면 드래그 위치 그대로", near(PetDock.dragOrigin(proposed: NSPoint(x: 5, y: 6), side: 80, gap: 4, mouse: leftMouse, screens: []), NSPoint(x: 5, y: 6)))
        expect("펫이 화면보다 넓어도 왼쪽 끝에 맞춤", near(PetDock.dockedOrigin(x: 500, side: 640, gap: 0, on: PlacementScreen(id: "T", frame: NSRect(x: 0, y: 0, width: 300, height: 300), visibleFrame: NSRect(x: 0, y: 0, width: 300, height: 275))), NSPoint(x: 0, y: 0)))

        expect("경계 상자가 없으면 여백 0", PetDock.bottomGap(bounds: nil, side: 80) == 0)
        expect("바닥에 닿는 그림은 여백 0", PetDock.bottomGap(bounds: AlphaBounds(minX: 0.2, maxX: 0.8, minY: 0.1, maxY: 1), side: 80) == 0)
        expect("바닥에서 25% 뜬 그림은 80pt에서 20pt", abs(PetDock.bottomGap(bounds: AlphaBounds(minX: 0, maxX: 1, minY: 0, maxY: 0.75), side: 80) - 20) < 0.001)
        expect("여백은 크기에 비례", abs(PetDock.bottomGap(bounds: AlphaBounds(minX: 0, maxX: 1, minY: 0, maxY: 0.75), side: 320) - 80) < 0.001)
        expect("창 높이를 넘는 여백은 줄임", PetDock.bottomGap(bounds: AlphaBounds(minX: 0, maxX: 1, minY: 0, maxY: 0.0001), side: 80) <= 76.001)

        let flush = image(size: 100, bottomPad: 0)
        let padded = image(size: 100, bottomPad: 20)
        let paddedMore = image(size: 100, bottomPad: 35)
        let empty = image(size: 100, bottomPad: 50, topPad: 50)
        if let flush, let padded, let paddedMore {
            expect("바닥에 닿는 이미지는 여백 0", abs(PetDock.bottomGap(frames: [flush], side: 80)) < 0.001)
            expect("바닥 20% 여백 이미지는 80pt에서 16pt", abs(PetDock.bottomGap(frames: [padded], side: 80) - 16) < 0.001)
            expect("바닥 35% 여백 이미지는 80pt에서 28pt", abs(PetDock.bottomGap(frames: [paddedMore], side: 80) - 28) < 0.001)
            expect("움직이는 칸은 첫 프레임만 잼", abs(PetDock.bottomGap(frames: [padded, flush, paddedMore], side: 80) - 16) < 0.001)
            let onA = PetDock.snapped(pet: pet(300, 500), screens: [dockBottom], gap: PetDock.bottomGap(frames: [padded], side: 80))
            let onB = PetDock.snapped(pet: pet(300, 500), screens: [dockBottom], gap: PetDock.bottomGap(frames: [paddedMore], side: 80))
            expect("칸이 바뀌어 바닥 여백이 달라지면 창 위치가 달라져 그림 바닥은 같은 자리", near(onA, NSPoint(x: 300, y: -16)) && near(onB, NSPoint(x: 300, y: -28)))
            let imageBottomA = onA.y + PetDock.bottomGap(frames: [padded], side: 80)
            let imageBottomB = onB.y + PetDock.bottomGap(frames: [paddedMore], side: 80)
            expect("두 칸 모두 그림 바닥이 화면 맨 아래 픽셀", abs(imageBottomA) < 0.001 && abs(imageBottomB) < 0.001)
            let onSecond = PetDock.snapped(pet: pet(2000, 900), screens: both, gap: PetDock.bottomGap(frames: [padded], side: 80))
            expect("여러 화면에서도 그림 바닥이 그 화면 맨 아래", abs(onSecond.y + 16 - second.frame.minY) < 0.001)
        } else {
            expect("시험 이미지 생성", false)
        }
        expect("스킨이 없으면 프레임에서 잰 값", PetDock.bottomGap(info: nil, slot: .idle, side: 80, fallback: { 11 }) == 11)
        failures += heightCells(expect: expect)
        expect("불투명 픽셀이 없는 이미지는 여백 0", empty.map { PetDock.bottomGap(frames: [$0], side: 80) == 0 } ?? false)
        expect("프레임이 없으면 여백 0", PetDock.bottomGap(frames: [], side: 80) == 0)

        var broken = 0
        for config in [[dockBottom], [hidden], [dockLeft], [dockRight], both, [second, dockLeft]] {
            for side in [48, 80, 200, 640] as [CGFloat] {
                for gap in [0, 7, side * 0.5] as [CGFloat] {
                    for x in [-9000, -5, 0, 700, 1400, 1439, 2500, 9000] as [CGFloat] {
                        for y in [-9000, -200, 0, 70, 500, 9000] as [CGFloat] {
                            let o = PetDock.snapped(pet: pet(x, y, side), screens: config, gap: gap)
                            let target = PetDock.screen(for: pet(x, y, side), in: config)
                            if target.map({ abs(o.y + gap - $0.frame.minY) > 0.01 }) ?? true { broken += 1 }
                            if !near(PetDock.snapped(pet: pet(o.x, o.y, side), screens: config, gap: gap), o) { broken += 1 }
                        }
                    }
                }
            }
        }
        expect("어느 구성에서도 그림 바닥이 화면 맨 아래에 닿고 다시 맞춰도 같음(\(broken)건 어긋남)", broken == 0)

        expect("저장값이 없으면 끔", !PetDock.isEnabled(raw: nil))
        expect("켬 저장값", PetDock.isEnabled(raw: true))
        expect("끔 저장값", !PetDock.isEnabled(raw: false))
        expect("형식이 틀린 저장값은 끔", !PetDock.isEnabled(raw: "yes"))
        expect("메뉴 이름", PetDock.title == "화면 아래에 붙기")
        expect("펫 창 레벨이 Dock보다 위", PetDock.windowLevel.rawValue > Int(CGWindowLevelForKey(.dockWindow)))
        expect("펫 창 레벨이 일반 떠 있는 창보다 위", PetDock.windowLevel.rawValue > NSWindow.Level.floating.rawValue)

        print(failures == 0 ? "통과: 화면 아래에 붙기" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
