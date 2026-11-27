import AppKit
import CoreGraphics

/// 스킨 파일로 칸별 애니메이션을 만든다. GIF·APNG는 원본 프레임을, 정지 이미지는 코드로 움직임을 준다.
enum SkinAnimator {
    /// `slot`을 그린 애니메이션. 비어 있는 반응 칸이거나 읽을 파일이 없으면 nil.
    /// `reduced`가 true면 첫 프레임 한 장만 움직임 없이 그린다. `maxFrames`가 있으면 프레임 수를 그 값(기본 상한과 중 작은 쪽) 이하로 만든다.
    static func animation(info: SkinInfo, slot: SkinSlot, side: CGFloat, scale: CGFloat, reduced: Bool = false, maxFrames: Int? = nil) -> PetAnimation? {
        guard let styleSlot = info.styleSlot(for: slot) else { return nil }
        let files = info.resolvedFiles(for: slot)
        guard !files.isEmpty else { return nil }
        let px = max(8, Int((side * scale).rounded()))
        let frameLimit = min(maxFrames ?? Int.max, FrameBudget.limit(px: px))
        let m = Double(info.manifest.clampedScale)
        if let moving = files.first(where: { GifDecoder.frameCount($0) > 1 }) {
            let style = ResolvedStyle(slot: styleSlot, manifest: info.manifest, animated: true)
            let accessory = AccessoryRequest(info.manifest.accessory, file: moving)
            if style.motion == .none && !style.halo && !style.shadow {
                let cell = CellScale.placement(info: info, lead: moving, image: nil, frame: .full(scale: m), flip: style.flip)
                return GifDecoder.animation(url: moving, side: side, scale: scale, manifest: info.manifest, style: style, firstFrameOnly: reduced, maxFrames: maxFrames, accessory: accessory, cell: cell)
            }
            guard let raw = GifDecoder.rawFrames(url: moving, keep: reduced ? 1 : frameLimit) else { return nil }
            let kt = GifDecoder.keyTimes(raw.delays)
            let source = PetAnimation(frames: raw.frames, keyTimes: kt.keys, duration: kt.total)
            let cell = CellScale.placement(info: info, lead: moving, image: raw.frames.first, frame: .still(scale: m), flip: style.flip)
            return StillSkinRenderer.animation(source: .timed(source), style: style, side: side, scale: scale, manifest: info.manifest, reduced: reduced, maxFrames: maxFrames, accessory: accessory, cell: cell)
        }
        let loaded = files.compactMap { url in SkinImageKit.loadStill(url).map { (url: url, image: $0) } }
        let images = loaded.map(\.image)
        guard !images.isEmpty else {
            petLog("스킨 \(info.id)의 \(slot.key) 이미지를 읽지 못함")
            return nil
        }
        let own = info.manifest.slots?[styleSlot.key]?.playback ?? info.manifest.style?.playback
        let frameMode = images.count > 1 && own == .frames
        let style = ResolvedStyle(slot: styleSlot, manifest: info.manifest, animated: frameMode)
        let source: StillSkinRenderer.Source = frameMode
            ? .frames(images, fps: style.fps)
            : .alternate(images, interval: info.manifest.clampedInterval)
        let accessory = AccessoryRequest(info.manifest.accessory, file: loaded.first?.url)
        let cell = CellScale.placement(info: info, lead: loaded[0].url, image: loaded[0].image, frame: .still(scale: m), flip: style.flip)
        return StillSkinRenderer.animation(source: source, style: style, side: side, scale: scale, manifest: info.manifest, reduced: reduced, maxFrames: maxFrames, accessory: accessory, cell: cell)
    }
}

/// 이미지에 움직임(숨쉬기, 통통, 흔들기, 둥둥, 회전 흔들기, 깜빡임, 팝), 후광, 바닥 그림자를 입혀 프레임을 미리 그린다.
/// 좌표는 기본 캐릭터와 같은 80pt 기준이다.
enum StillSkinRenderer {
    /// 프레임마다 쓸 그림의 출처.
    enum Source {
        /// 정지 이미지를 `interval`초마다 바꿔 보여 준다.
        case alternate([CGImage], interval: Double)
        /// 정지 이미지를 프레임 애니메이션으로 `fps` 속도로 재생한다.
        case frames([CGImage], fps: Double)
        /// GIF·APNG 원본 프레임과 지연시간.
        case timed(PetAnimation)

        var images: [CGImage] {
            switch self {
            case .alternate(let i, _), .frames(let i, _): return i
            case .timed(let a): return a.frames
            }
        }

        /// 원본이 한 바퀴 도는 시간. 그림이 한 장이면 0.
        var natural: Double {
            switch self {
            case .alternate(let i, let interval): return i.count > 1 ? interval * Double(i.count) : 0
            case .frames(let i, let fps): return i.count > 1 ? Double(i.count) / fps : 0
            case .timed(let a): return a.frames.count > 1 ? a.duration : 0
            }
        }

        /// 원본 그림이 바뀌는 시각. 한 바퀴 안의 값이다.
        var changeTimes: [Double] {
            switch self {
            case .alternate(let i, let interval): return (0..<i.count).map { Double($0) * interval }
            case .frames(let i, let fps): return (0..<i.count).map { Double($0) / fps }
            case .timed(let a):
                guard let keys = a.keyTimes, keys.count >= a.frames.count else {
                    return (0..<a.frames.count).map { a.duration * Double($0) / Double(a.frames.count) }
                }
                return (0..<a.frames.count).map { keys[$0].doubleValue * a.duration }
            }
        }

        /// 첫 그림 한 장만 남긴 출처. 움직이지 않고 한 장으로 보여 줄 때 쓴다.
        var firstFrame: Source {
            switch self {
            case .alternate(let i, _), .frames(let i, _): return .alternate(Array(i.prefix(1)), interval: 1)
            case .timed(let a): return .timed(PetAnimation(frames: Array(a.frames.prefix(1)), keyTimes: nil, duration: 1))
            }
        }

        func index(at t: Double) -> Int {
            let n = images.count
            guard n > 1 else { return 0 }
            switch self {
            case .alternate(_, let interval): return Int(t / interval) % n
            case .frames(_, let fps): return Int((t * fps + 1e-6).rounded(.down)) % n
            case .timed(let a): return a.frameIndex(at: t)
            }
        }

        /// 원본을 여러 번 돌려 움직임 주기에 맞출지. 번갈아 보기는 예전 동작대로 한 바퀴만 쓴다.
        var repeatsToMotion: Bool {
            if case .alternate = self { return false }
            return true
        }
    }

    /// `reduced`가 true면 움직임을 빼고 첫 그림 한 장을 시점 0의 정적 모습으로 그린다. 후광은 움직이지 않는 테두리로 남는다.
    /// `accessory`가 있으면 첫 그림의 알파 경계 상자로 정한 한 자리에 소품을 그림과 같은 움직임으로 겹친다.
    /// `cell`은 상자 맞춤 크기에 곱할 배율과 크기 100 기준 이동량이다. 기본값이면 2.4.1과 같은 그림이 나온다.
    static func animation(source fullSource: Source, style fullStyle: ResolvedStyle, side: CGFloat, scale: CGFloat, manifest: SkinManifest, reduced: Bool = false, maxFrames: Int? = nil,
                          accessory: AccessoryRequest? = nil, cell: CellPlacement = .identity) -> PetAnimation? {
        var style = fullStyle
        if reduced { style.motion = .none }
        let source = reduced ? fullSource.firstFrame : fullSource
        let px = max(8, Int((side * scale).rounded()))
        let k = CGFloat(px) / 80
        let still = reduced || (style.motion == .none && !style.halo)
        let period = style.motion.period / style.speed
        let natural = source.natural
        let total: Double
        if natural > 0 {
            let reps = still || !source.repeatsToMotion ? 1 : max(1, (period / natural).rounded())
            total = natural * reps
        } else {
            total = still ? 1 : period
        }
        let cycles = max(1, (total / period).rounded())
        let motionPeriod = total / cycles
        let budget = min(maxFrames ?? Int.max, FrameBudget.limit(px: px))
        var times: [Double]
        var keyTimes: [NSNumber]?
        if still {
            times = natural > 0 ? source.changeTimes : [0]
            if times.count > budget {
                times = (0..<budget).map { times[$0 * times.count / budget] }
            }
            keyTimes = times.map { NSNumber(value: $0 / total) } + [1]
        } else {
            let fps = style.motion == .none ? 24 : style.motion.fps
            let n = min(max(1, Int((total * fps).rounded())), budget)
            times = (0..<n).map { total * Double($0) / Double(n) }
        }
        let box = manifest.clampedScale * CGFloat(style.size / 100) * CGFloat(cell.scale)
        let fitted = source.images.map { image -> CGImage? in
            guard let img = fit(image, w: 66 * k * box, h: 62 * k * box) else { return nil }
            return style.smoothRadius > 0 ? (EdgeSmoother.smooth(img, radius: style.smoothRadius) ?? img) : img
        }
        let unit = k * CGFloat(style.size / 100)
        let shift = CGPoint(x: CGFloat(cell.dx) * unit, y: CGFloat(cell.dy) * unit)
        let prop = accessory.flatMap { request in
            accessoryDraw(request, first: source.images.first, fittedFirst: fitted.first ?? nil, k: k, style: style, lift: shift.y)
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var frames: [CGImage] = []
        frames.reserveCapacity(times.count)
        for t in times {
            guard let img = fitted[min(fitted.count - 1, source.index(at: t))] else { continue }
            guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.interpolationQuality = .high
            draw(ctx, image: img, style: style, t: t, period: motionPeriod, k: k, px: CGFloat(px), shift: shift, accessory: prop)
            if let out = ctx.makeImage() { frames.append(out) }
        }
        guard !frames.isEmpty else { return nil }
        if keyTimes != nil && frames.count != times.count { keyTimes = nil }
        return PetAnimation(frames: frames, keyTimes: keyTimes, duration: total)
    }

    /// 첫 그림의 소품 자리. 그림 아래 가운데를 원점으로 하는 좌표이고, 윗변이 캔버스 위쪽 여백 1.5단위 안에 들어오게 한다.
    /// `lift`는 칸 배치로 그림을 위로 옮긴 픽셀 수다.
    static func accessoryDraw(_ request: AccessoryRequest, first: CGImage?, fittedFirst: CGImage?, k: CGFloat, style: ResolvedStyle, lift: CGFloat = 0) -> AccessoryDraw? {
        guard let first, let fittedFirst else { return nil }
        let w = CGFloat(fittedFirst.width)
        let h = CGFloat(fittedFirst.height)
        return request.draw(first: first, imageRect: CGRect(x: -w / 2, y: 0, width: w, height: h), maxTop: 69.5 * k - CGFloat(style.offsetY) * k - lift)
    }

    /// 상자 크기에 맞춰 비율을 지킨 이미지를 한 번만 만들어 둔다. 프레임마다 큰 원본을 줄이지 않게 한다.
    private static func fit(_ img: CGImage, w: CGFloat, h: CGFloat) -> CGImage? {
        let s = min(w / CGFloat(img.width), h / CGFloat(img.height))
        let dw = max(1, Int((CGFloat(img.width) * s).rounded()))
        let dh = max(1, Int((CGFloat(img.height) * s).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: dw, height: dh, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: dw, height: dh))
        return ctx.makeImage()
    }

    /// 한 시점의 움직임 값.
    struct Pose {
        var yOff: CGFloat = 0
        var sx: CGFloat = 1
        var sy: CGFloat = 1
        var rot: Double = 0
        var lift: CGFloat = 0
        var alpha: CGFloat = 1
    }

    /// 움직임 종류와 세기로 `t`초의 자세를 계산한다. 세기 1은 1.7까지의 기본 움직임과 같다.
    static func pose(_ motion: SkinMotion, t: Double, period: Double, strength s: Double) -> Pose {
        let w = 2 * Double.pi / period
        let cs = CGFloat(s)
        var p = Pose()
        switch motion {
        case .none:
            break
        case .breathe:
            let b = sin(w * t)
            p.sy = 1 + 0.035 * CGFloat(b) * cs
            p.sx = 1 - 0.022 * CGFloat(b) * cs
        case .bounce:
            let q = abs(sin(2 * w * t))
            p.yOff = CGFloat(q) * 5 * cs
            p.lift = CGFloat(q) * min(1, cs)
            if q < 0.14 {
                let sq = CGFloat(1 - q / 0.14)
                p.sy = 1 - 0.07 * sq * cs
                p.sx = 1 + 0.05 * sq * cs
            }
        case .sway:
            let cycle = t.truncatingRemainder(dividingBy: period)
            if cycle < 0.75 {
                p.rot = sin(cycle * 36) * 5.5 * (1 - cycle / 0.75) * s
            }
            let q = abs(sin(w * t))
            p.yOff = CGFloat(q) * 2 * cs
            p.lift = CGFloat(q) * 0.4 * min(1, cs)
        case .float:
            let q = 0.5 + 0.5 * sin(w * t)
            p.yOff = CGFloat(q) * 4 * cs
            p.lift = CGFloat(q) * 0.6 * min(1, cs)
        case .rock:
            p.rot = sin(w * t) * 8 * s
        case .blink:
            let q = 0.5 - 0.5 * cos(w * t)
            p.alpha = 1 - CGFloat(min(0.9, 0.55 * s) * q)
        case .pop:
            let ph = t.truncatingRemainder(dividingBy: period) / period
            if ph < 0.3 {
                let e = CGFloat(sin(Double.pi * ph / 0.3))
                p.sx = 1 + 0.14 * e * cs
                p.sy = p.sx
                p.yOff = 1.5 * e * cs
            }
        }
        return p
    }

    private static func draw(_ ctx: CGContext, image: CGImage, style: ResolvedStyle, t: Double, period: Double, k: CGFloat, px: CGFloat, shift: CGPoint = .zero, accessory: AccessoryDraw? = nil) {
        let p = pose(style.motion, t: t, period: period, strength: style.strength)
        let w = 2 * Double.pi / period
        let ox = CGFloat(style.offsetX) * k
        let oy = CGFloat(style.offsetY) * k

        if style.shadow {
            let groundW = 40 - 6 * p.lift
            softEllipse(ctx, center: CGPoint(x: 40 * k + ox, y: px - 73 * k), rx: (groundW / 2 + 3) * k, ry: (4.2 - 0.8 * p.lift) * k,
                        alpha: 0.3 - 0.1 * Double(p.lift), core: 0.2)
        }

        if style.halo {
            let pulse = 0.5 + 0.5 * sin(w * t)
            let r = (34 + 3 * pulse) * k
            let colors = [style.haloColor.cgColor(0.34 + 0.12 * pulse), style.haloColor.cgColor(0)] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) {
                let c = CGPoint(x: 40 * k + ox, y: px - 44 * k + oy)
                ctx.drawRadialGradient(g, startCenter: c, startRadius: 8 * k, endCenter: c, endRadius: r, options: [.drawsBeforeStartLocation])
            }
        }

        let dw = CGFloat(image.width)
        let dh = CGFloat(image.height)
        ctx.saveGState()
        ctx.setAlpha(p.alpha)
        ctx.translateBy(x: 40 * k + ox + shift.x, y: px - 71 * k + p.yOff * k + oy + shift.y)
        ctx.rotate(by: -CGFloat(p.rot) * .pi / 180)
        ctx.scaleBy(x: p.sx, y: p.sy)
        if style.rotation != 0 {
            ctx.translateBy(x: 0, y: dh / 2)
            ctx.rotate(by: -CGFloat(style.rotation) * .pi / 180)
            ctx.translateBy(x: 0, y: -dh / 2)
        }
        if style.flip { ctx.scaleBy(x: -1, y: 1) }
        if style.shadow {
            ctx.setShadow(offset: CGSize(width: 0, height: -1.2 * k), blur: 2.5 * k, color: CGColor(gray: 0, alpha: 0.18))
        }
        ctx.draw(image, in: CGRect(x: -dw / 2, y: 0, width: dw, height: dh))
        if let accessory { AccessoryPainter.draw(ctx, accessory, flip: style.flip) }
        ctx.restoreGState()
    }

    private static func softEllipse(_ ctx: CGContext, center: CGPoint, rx: CGFloat, ry: CGFloat, alpha: Double, core: CGFloat) {
        guard rx > 0, ry > 0 else { return }
        let colors = [CGColor(gray: 0, alpha: alpha), CGColor(gray: 0, alpha: alpha), CGColor(gray: 0, alpha: 0)] as CFArray
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, core, 1]) else { return }
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: 1, y: ry / rx)
        ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: rx, options: [])
        ctx.restoreGState()
    }
}
