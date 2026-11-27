import AppKit
import CoreGraphics
import ImageIO

/// 소품 점검(`--check-accessory [결과 폴더]`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 소품 그림, 알파 경계 상자, 위치와 크기 프리셋, 소품이 없을 때 합성 결과를 메모리 안의 가짜 이미지로 확인한다.
/// 사용자 스킨 폴더와 설정은 읽거나 쓰지 않고, 저장소 `bundled-skins/`도 열지 않는다. 결과 폴더를 주면 앱 번들의 기본 스킨 nonoka(없으면 임시 폴더의 시험용 스킨)에 소품을 메모리로 얹어 그린 PNG를 남긴다.
@MainActor
enum AccessoryCheck {
    /// `소품,위치,크기` 형식(예: `crown,headTop,normal`)을 읽는다. 위치와 크기를 생략하면 머리 위, 보통이다.
    nonisolated static func parse(_ text: String) -> AccessorySetting? {
        let parts = text.split(separator: ",").map(String.init)
        guard let first = parts.first, let prop = SkinProp(rawValue: first) else { return nil }
        let placement = parts.count > 1 ? PropPlacement(rawValue: parts[1]) : .headTop
        let size = parts.count > 2 ? PropSize(rawValue: parts[2]) : .normal
        guard let placement, let size else { return nil }
        return AccessorySetting(prop: prop, placement: placement, size: size)
    }

    /// 앱 번들 안 기본 스킨 폴더(`roots` 기본값)에서 읽은 스킨. 사용자 스킨 폴더와 저장소 `bundled-skins/`는 열지 않는다.
    nonisolated static func bundledSkin(_ id: String, roots: [URL]? = nil) -> SkinInfo? {
        let candidates = roots ?? BundledSkins.sourceRoot.map { [$0] } ?? []
        for root in candidates {
            let folder = root.appendingPathComponent(id, isDirectory: true)
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("skin.json")),
                  let manifest = try? JSONDecoder().decode(SkinManifest.self, from: data) else { continue }
            return SkinInfo(id: id, name: manifest.name ?? id, manifest: manifest, folder: folder)
        }
        return nil
    }

    /// 앱 번들에 기본 스킨이 없을 때 쓰는 시험용 스킨. 유휴 2장, 작업 1장, 대기 1장을 메모리에서 그려 `folder`에 확장자 `tmp` 파일로 둔다.
    static func sampleSkin(in folder: URL) -> SkinInfo? {
        let fm = FileManager.default
        guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        let shades: [(String, UInt8)] = [("idle-1.tmp", 200), ("idle-2.tmp", 150), ("working-1.tmp", 120), ("waiting-1.tmp", 90)]
        for (name, shade) in shades {
            guard let image = fakeImage(width: 100, height: 100, opaque: CGRect(x: 20, y: 10, width: 60, height: 50), shade: shade),
                  let data = SkinImageKit.pngData(image),
                  (try? data.write(to: folder.appendingPathComponent(name))) != nil else { return nil }
        }
        let manifest = SkinManifest(name: "sample", states: ["idle": ["idle-1.tmp", "idle-2.tmp"], "working": ["working-1.tmp"], "waiting": ["waiting-1.tmp"]])
        return SkinInfo(id: "sample", name: "sample", manifest: manifest, folder: folder)
    }

    static func run(_ args: [String]) -> Int32 {
        var failures = 0
        func expect(_ name: String, _ actual: Bool) {
            if !actual {
                failures += 1
                print("실패: \(name)")
            }
        }
        func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 1e-6) -> Bool { abs(a - b) <= tolerance }

        var pngs: [Data] = []
        for prop in SkinProp.allCases {
            let data = AccessoryArt.pngData(prop)
            expect("\(prop.rawValue) PNG 생성", data != nil && !(data?.isEmpty ?? true))
            guard let data else { continue }
            pngs.append(data)
            expect("\(prop.rawValue) PNG 서명", Array(data.prefix(4)) == [0x89, 0x50, 0x4E, 0x47])
            guard let src = CGImageSourceCreateWithData(data as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
                  let buffer = RGBABuffer(img) else {
                expect("\(prop.rawValue) PNG 해독", false)
                continue
            }
            expect("\(prop.rawValue) 크기 256x256", img.width == AccessoryArt.pixel && img.height == AccessoryArt.pixel)
            let corners = [(0, 0), (buffer.width - 1, 0), (0, buffer.height - 1), (buffer.width - 1, buffer.height - 1)]
            expect("\(prop.rawValue) 네 모서리 투명", corners.allSatisfy { buffer.alpha($0.0, $0.1) == 0 })
            var solid = 0
            for y in 0..<buffer.height {
                for x in 0..<buffer.width where buffer.alpha(x, y) > SkinImageKit.solidAlpha { solid += 1 }
            }
            let ratio = Double(solid) / Double(buffer.width * buffer.height)
            expect("\(prop.rawValue) 불투명 비율 8~90%(\(Int(ratio * 100))%)", ratio > 0.08 && ratio < 0.9)
            expect("\(prop.rawValue) 이름 있음", !prop.label.isEmpty)
        }
        expect("소품 PNG 6개", pngs.count == 6 && SkinProp.allCases.count == 6)
        expect("소품 PNG가 서로 다름", Set(pngs).count == pngs.count)
        expect("소품 이름이 서로 다름", Set(SkinProp.allCases.map(\.label)).count == 6)

        let fake = fakeImage(width: 100, height: 100, opaque: CGRect(x: 20, y: 10, width: 60, height: 50))
        let faint = fakeImage(width: 100, height: 100, opaque: CGRect(x: 20, y: 10, width: 60, height: 50), extra: (0, 99, 10))
        guard let fake, let faint, let bounds = AccessoryBounds.compute(fake) else {
            print("실패: 가짜 이미지 준비")
            return 1
        }
        expect("경계 상자 minX 0.2", near(CGFloat(bounds.minX), 0.2))
        expect("경계 상자 maxX 0.8", near(CGFloat(bounds.maxX), 0.8))
        expect("경계 상자 minY 0.1(위쪽 기준)", near(CGFloat(bounds.minY), 0.1))
        expect("경계 상자 maxY 0.6", near(CGFloat(bounds.maxY), 0.6))
        expect("알파 32 이하 픽셀은 경계 상자에 넣지 않음", AccessoryBounds.compute(faint) == bounds)
        let empty = fakeImage(width: 50, height: 50, opaque: .zero)
        expect("투명한 이미지는 경계 상자 없음", empty.flatMap { AccessoryBounds.compute($0) } == nil)

        let before = AccessoryBounds.cachedCount
        let first = AccessoryBounds.bounds(key: "check-cache", image: fake)
        let second = AccessoryBounds.bounds(key: "check-cache", image: empty ?? fake)
        expect("같은 키는 한 번만 계산해 캐시", first == bounds && second == first && AccessoryBounds.cachedCount == before + 1)

        let rect = CGRect(x: 0, y: 0, width: 100, height: 100)
        let head = AccessoryLayout.plan(placement: .headTop, size: .normal, bounds: bounds, imageRect: rect, maxTop: nil)
        let forehead = AccessoryLayout.plan(placement: .forehead, size: .normal, bounds: bounds, imageRect: rect, maxTop: nil)
        let face = AccessoryLayout.plan(placement: .faceCenter, size: .normal, bounds: bounds, imageRect: rect, maxTop: nil)
        expect("머리 위 좌표(50, 96)", near(head.center.x, 50) && near(head.center.y, 96))
        expect("이마 좌표(50, 80)", near(forehead.center.x, 50) && near(forehead.center.y, 80))
        expect("얼굴 가운데 좌표(50, 70)", near(face.center.x, 50) && near(face.center.y, 70))
        expect("머리 위 소품이 경계 상자 위 가장자리(y 90)에 걸침", head.rect.minY < 90 && head.rect.maxY > 90)
        expect("보통 크기는 경계 상자 폭 60의 40%", near(head.size.width, 24) && near(head.size.height, 24))
        let small = AccessoryLayout.plan(placement: .headTop, size: .small, bounds: bounds, imageRect: rect, maxTop: nil)
        let large = AccessoryLayout.plan(placement: .headTop, size: .large, bounds: bounds, imageRect: rect, maxTop: nil)
        expect("작게 30%, 크게 52%", near(small.size.width, 18) && near(large.size.width, 31.2))
        let clamped = AccessoryLayout.plan(placement: .headTop, size: .normal, bounds: bounds, imageRect: rect, maxTop: 100)
        expect("윗변이 상한을 넘으면 아래로 내림", near(clamped.rect.maxY, 100))
        let shifted = AccessoryLayout.plan(placement: .forehead, size: .normal, bounds: bounds, imageRect: CGRect(x: -50, y: 30, width: 100, height: 100), maxTop: nil)
        expect("이미지 사각형이 옮겨지면 좌표도 따라감", near(shifted.center.x, 0) && near(shifted.center.y, 110))

        expect("소품 없는 설정은 요청이 없음", AccessoryRequest(AccessorySetting(prop: nil, placement: .faceCenter, size: .large), boundsKey: "none") == nil
            && AccessoryRequest(nil, boundsKey: "none") == nil)
        expect("빈 설정은 비어 있음", AccessorySetting().isEmpty && !AccessorySetting(prop: .crown).isEmpty)

        let (manifest, style) = plainStyle()
        let original = StillSkinRenderer.animation(source: .alternate([fake], interval: 1), style: style, side: 80, scale: 2, manifest: manifest, reduced: true)?.frames.first
        let none = renderStill(fake, AccessorySetting(prop: nil, placement: .faceCenter, size: .large), manifest, style)
        expect("소품 없음이면 합성 결과가 원본과 같음", original != nil && none != nil && same(original!, none!))
        expect("설정 자체가 없어도 원본과 같음", renderStill(fake, nil, manifest, style).map { same(original!, $0) } == true)
        var diffs: [PropPlacement: CGRect] = [:]
        var widths: [PropSize: CGFloat] = [:]
        if let original {
            let px = original.width
            let k = CGFloat(px) / 80
            for placement in PropPlacement.allCases {
                let setting = AccessorySetting(prop: .crown, placement: placement, size: .normal)
                guard let out = renderStill(fake, setting, manifest, style), let box = diffBox(original, out) else {
                    expect("정지 이미지 \(placement.label) 합성", false)
                    continue
                }
                diffs[placement] = box
                let plan = AccessoryLayout.plan(placement: placement, size: .normal, bounds: bounds,
                                                imageRect: CGRect(x: -62, y: 0, width: 124, height: 124), maxTop: 69.5 * k)
                let target = canvasRect(plan, originX: 40 * k, originY: CGFloat(px) - 71 * k, px: px).insetBy(dx: -2, dy: -2)
                expect("정지 이미지 \(placement.label) 합성 위치가 계산한 자리 안", target.contains(box))
            }
            for size in PropSize.allCases {
                let setting = AccessorySetting(prop: .ribbon, placement: .forehead, size: size)
                if let out = renderStill(fake, setting, manifest, style), let box = diffBox(original, out) { widths[size] = box.width }
            }
        }
        if let h = diffs[.headTop], let f = diffs[.forehead], let c = diffs[.faceCenter] {
            expect("합성 위치가 머리 위, 이마, 얼굴 가운데 순으로 아래로 내려감", h.midY < f.midY && f.midY < c.midY)
        }
        if let s = widths[.small], let n = widths[.normal], let l = widths[.large] {
            expect("합성 크기가 작게, 보통, 크게 순으로 커짐", s < n && n < l)
        } else {
            expect("크기별 합성", false)
        }

        checkMovingSkin(expect)
        checkManifestStorage(expect)

        let sampleFolder = FileManager.default.temporaryDirectory.appendingPathComponent("sessionpet-accessory-skin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sampleFolder) }
        if let info = bundledSkin("nonoka") ?? sampleSkin(in: sampleFolder) {
            let base = SkinSlot.allCases.map { SkinAnimator.animation(info: info, slot: $0, side: 80, scale: 2, reduced: true)?.frames.first }
            let blank = SkinInfo(id: info.id, name: info.name, manifest: withAccessory(info.manifest, AccessorySetting(prop: nil, placement: .headTop, size: .large)), folder: info.folder)
            let blankOut = SkinSlot.allCases.map { SkinAnimator.animation(info: blank, slot: $0, side: 80, scale: 2, reduced: true)?.frames.first }
            expect("기본 스킨 형태 소품 없음이면 8칸 모두 원본과 같음", zip(base, blankOut).allSatisfy { a, b in
                guard let a, let b else { return a == nil && b == nil }
                return same(a, b)
            })
            let crowned = SkinInfo(id: info.id, name: info.name, manifest: withAccessory(info.manifest, AccessorySetting(prop: .crown, placement: .headTop, size: .normal)), folder: info.folder)
            let idleCrown = SkinAnimator.animation(info: crowned, slot: .idle, side: 80, scale: 2, reduced: true)?.frames.first
            expect("기본 스킨 형태에 왕관을 얹으면 유휴 칸이 달라짐", idleCrown != nil && base[0] != nil && !same(idleCrown!, base[0]!))
        } else {
            expect("기본 스킨 형태 시험 스킨 준비", false)
        }

        if let i = args.firstIndex(of: "--check-accessory"), args.count > i + 1, !args[i + 1].hasPrefix("--") {
            writeSamples(into: args[i + 1])
        }

        print(failures == 0 ? "통과: 소품" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }

    /// 움직이는 GIF 스킨에서 소품이 모든 프레임의 같은 자리에 겹치는지 임시 폴더에서 확인한다.
    private static func checkMovingSkin(_ expect: (String, Bool) -> Void) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("sessionpet-accessory-check-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        guard let a = fakeImage(width: 100, height: 100, opaque: CGRect(x: 20, y: 10, width: 60, height: 50)),
              let b = fakeImage(width: 100, height: 100, opaque: CGRect(x: 20, y: 10, width: 60, height: 50), shade: 90),
              (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil,
              GifDecoder.write(frames: [a, b], delay: 0.2, to: dir.appendingPathComponent("idle.tmp")) else {
            expect("움직이는 스킨 시험 준비", false)
            return
        }
        var manifest = SkinManifest(states: ["idle": ["idle.tmp"]])
        let plain = SkinInfo(id: "moving-check", name: "moving-check", manifest: manifest, folder: dir)
        manifest.accessory = AccessorySetting(prop: .crown, placement: .forehead, size: .normal)
        let crowned = SkinInfo(id: "moving-check", name: "moving-check", manifest: manifest, folder: dir)
        manifest.accessory = AccessorySetting(prop: nil, placement: .forehead, size: .normal)
        let blank = SkinInfo(id: "moving-check", name: "moving-check", manifest: manifest, folder: dir)
        guard let base = SkinAnimator.animation(info: plain, slot: .idle, side: 80, scale: 2),
              let withProp = SkinAnimator.animation(info: crowned, slot: .idle, side: 80, scale: 2),
              let withBlank = SkinAnimator.animation(info: blank, slot: .idle, side: 80, scale: 2) else {
            expect("움직이는 스킨 그리기", false)
            return
        }
        expect("움직이는 스킨은 프레임이 2장", base.frames.count == 2 && withProp.frames.count == 2)
        expect("움직이는 스킨 소품 없음이면 모든 프레임이 원본과 같음", zip(base.frames, withBlank.frames).allSatisfy { same($0, $1) })
        guard let bounds = AccessoryBounds.compute(a) else { return }
        let px = base.frames[0].width
        let plan = AccessoryLayout.plan(placement: .forehead, size: .normal, bounds: bounds,
                                        imageRect: CGRect(x: -CGFloat(px) / 2, y: -CGFloat(px) / 2, width: CGFloat(px), height: CGFloat(px)), maxTop: nil)
        let target = canvasRect(plan, originX: CGFloat(px) / 2, originY: CGFloat(px) / 2, px: px).insetBy(dx: -2, dy: -2)
        let boxes = zip(base.frames, withProp.frames).map { diffBox($0, $1) }
        expect("움직이는 스킨 모든 프레임에 소품이 계산한 자리로 겹침", boxes.allSatisfy { $0 != nil && target.contains($0!) })
        expect("움직이는 스킨 소품 자리가 프레임마다 같음", boxes.count == 2 && boxes[0] == boxes[1])
    }

    /// skin.json 저장, 읽기, 내용 해시, 내보내기용 항목 제거를 임시 폴더에서 확인한다.
    private static func checkManifestStorage(_ expect: (String, Bool) -> Void) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sessionpet-accessory-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let withProp = root.appendingPathComponent("with", isDirectory: true)
        let without = root.appendingPathComponent("without", isDirectory: true)
        guard (try? fm.createDirectory(at: withProp, withIntermediateDirectories: true)) != nil,
              (try? fm.createDirectory(at: without, withIntermediateDirectories: true)) != nil else {
            expect("저장 시험 준비", false)
            return
        }
        let setting = AccessorySetting(prop: .santaHat, placement: .forehead, size: .large)
        var manifest = SkinManifest(name: "check", states: [:])
        try? SkinStore.writeManifest(manifest, folder: without)
        manifest.accessory = setting
        try? SkinStore.writeManifest(manifest, folder: withProp)
        let file = withProp.appendingPathComponent("skin.json")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let decoded = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(SkinManifest.self, from: $0) }
        expect("skin.json에 소품 설정이 저장되고 다시 읽힘", text.contains("\"accessory\"") && decoded?.accessory == setting)
        expect("소품은 skin.json 안의 스킨별 설정이고 별도 파일을 만들지 않음", ((try? fm.contentsOfDirectory(atPath: withProp.path)) ?? []) == ["skin.json"])
        let hashWith = SkinStore.contentHash(folder: withProp)
        expect("소품 설정은 상점 스킨 수정 판정 해시에 들어가지 않음", hashWith != nil && hashWith == SkinStore.contentHash(folder: without))
        try? SkinStore.stripManifestKeys(file, keys: ["accessory"])
        let stripped = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        expect("내보내기용 제거 뒤 skin.json에 소품이 없음", !stripped.contains("accessory") && stripped.contains("\"name\""))
        let odd = Data(#"{"name":"odd","accessory":{"prop":"unicorn","placement":"forehead","size":"huge"}}"#.utf8)
        let lenient = try? JSONDecoder().decode(SkinManifest.self, from: odd)
        expect("모르는 소품 값은 그 항목만 비움", lenient?.accessory?.prop == nil && lenient?.accessory?.placement == .forehead && lenient?.accessory?.size == nil)
        if let lenient {
            try? SkinStore.writeManifest(lenient, folder: without)
            let rewritten = (try? String(contentsOf: without.appendingPathComponent("skin.json"), encoding: .utf8)) ?? ""
            expect("소품이 없는 설정은 저장할 때 skin.json에서 사라짐", !rewritten.contains("accessory"))
        }
    }

    private static func plainStyle() -> (SkinManifest, ResolvedStyle) {
        var manifest = SkinManifest()
        manifest.slots = ["idle": SlotStyle(motion: SkinMotion.none, shadow: false)]
        return (manifest, ResolvedStyle(slot: .idle, manifest: manifest, animated: false))
    }

    private static func withAccessory(_ manifest: SkinManifest, _ setting: AccessorySetting?) -> SkinManifest {
        var m = manifest
        m.accessory = setting
        return m
    }

    private static func renderStill(_ image: CGImage, _ setting: AccessorySetting?, _ manifest: SkinManifest, _ style: ResolvedStyle) -> CGImage? {
        let key = "check-still-\(setting?.prop?.rawValue ?? "none")"
        let request = AccessoryRequest(setting, boundsKey: key)
        return StillSkinRenderer.animation(source: .alternate([image], interval: 1), style: style, side: 80, scale: 2, manifest: manifest,
                                           reduced: true, accessory: request)?.frames.first
    }

    /// 투명한 `width`x`height` 이미지에 `opaque`(위쪽 기준 픽셀 좌표) 사각형만 채운다. `extra`는 (x, y, 알파)로 점 하나를 더 찍는다.
    private static func fakeImage(width: Int, height: Int, opaque: CGRect, extra: (Int, Int, UInt8)? = nil, shade: UInt8 = 200) -> CGImage? {
        var buffer = RGBABuffer(width: width, height: height)
        func put(_ x: Int, _ y: Int, _ alpha: UInt8) {
            let i = (y * width + x) * 4
            let a = Int(alpha)
            buffer.pixels[i] = UInt8(Int(shade) * a / 255)
            buffer.pixels[i + 1] = UInt8(120 * a / 255)
            buffer.pixels[i + 2] = UInt8(120 * a / 255)
            buffer.pixels[i + 3] = alpha
        }
        for y in Int(opaque.minY)..<Int(opaque.maxY) {
            for x in Int(opaque.minX)..<Int(opaque.maxX) { put(x, y, 255) }
        }
        if let extra { put(extra.0, extra.1, extra.2) }
        return buffer.cgImage()
    }

    private static func same(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height, let x = RGBABuffer(a), let y = RGBABuffer(b) else { return false }
        return x.pixels == y.pixels
    }

    /// 두 이미지에서 달라진 픽셀의 경계 사각형(위쪽 기준 픽셀 좌표). 달라진 곳이 없으면 nil.
    private static func diffBox(_ a: CGImage, _ b: CGImage) -> CGRect? {
        guard a.width == b.width, a.height == b.height, let x = RGBABuffer(a), let y = RGBABuffer(b) else { return nil }
        var minX = x.width
        var maxX = -1
        var minY = x.height
        var maxY = -1
        for row in 0..<x.height {
            for col in 0..<x.width {
                let i = (row * x.width + col) * 4
                if x.pixels[i..<(i + 4)] != y.pixels[i..<(i + 4)] {
                    minX = min(minX, col)
                    maxX = max(maxX, col)
                    minY = min(minY, row)
                    maxY = max(maxY, row)
                }
            }
        }
        guard maxX >= minX else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// 원점이 캔버스 아래에서 (`originX`, `originY`)만큼 올라간 지점인 좌표계의 소품 자리를 위쪽 기준 픽셀 사각형으로 바꾼다.
    private static func canvasRect(_ plan: AccessoryPlan, originX: CGFloat, originY: CGFloat, px: Int) -> CGRect {
        let r = plan.rect
        return CGRect(x: originX + r.minX, y: CGFloat(px) - (originY + r.maxY), width: r.width, height: r.height)
    }

    /// 기본 스킨(앱 번들에 없으면 시험용 스킨)에 소품을 얹은 결과를 `folder`에 PNG로 남긴다. 상태 8칸에 왕관(머리 위, 보통), 소품 6개와 위치 3단계 모음 두 장이다.
    /// `roots`는 기본 스킨 폴더를 찾을 곳이고 시험에서만 바꾼다. `folder`가 기본 스킨 원본 폴더 안이면 쓰지 않는다.
    @discardableResult
    static func writeSamples(into folder: String, roots: [URL]? = nil) -> Bool {
        guard !BundledSkins.isSourcePath(URL(fileURLWithPath: folder, isDirectory: true)) else {
            print("번들 스킨 폴더에는 합성 PNG를 쓰지 않음: \(folder)")
            return false
        }
        let sampleFolder = FileManager.default.temporaryDirectory.appendingPathComponent("sessionpet-accessory-skin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sampleFolder) }
        guard let info = bundledSkin("nonoka", roots: roots) ?? sampleSkin(in: sampleFolder) else {
            print("건너뜀: 시험용 스킨을 만들지 못해 합성 PNG를 남기지 않음")
            return false
        }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        Snapshot.states(id: info.id, path: folder + "/states-nonoka-crown.png", accessory: AccessorySetting(prop: .crown, placement: .headTop, size: .normal), skin: info)
        Snapshot.accessoryGallery(info: info, path: folder + "/props-nonoka.png")
        return true
    }
}
