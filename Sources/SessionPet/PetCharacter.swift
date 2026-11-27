import AppKit
import QuartzCore
import SwiftUI

private struct RGB {
    var r: Double
    var g: Double
    var b: Double

    static let white = RGB(r: 1, g: 1, b: 1)

    init(_ hex: UInt32) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    static func mix(_ a: RGB, _ b: RGB, _ k: Double) -> RGB {
        RGB(r: a.r + (b.r - a.r) * k, g: a.g + (b.g - a.g) * k, b: a.b + (b.b - a.b) * k)
    }

    func color(_ opacity: Double = 1) -> Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

private struct Palette {
    var top: RGB
    var bottom: RGB
    var edge: RGB
    var ear: RGB

    static func of(_ s: SessionState) -> Palette {
        switch s {
        case .idle:
            return Palette(top: RGB(0xB7BFFF), bottom: RGB(0x8590F0), edge: RGB(0x4B54B8), ear: RGB(0x7782E6))
        case .working:
            return Palette(top: RGB(0x8FE6CB), bottom: RGB(0x3CC6A0), edge: RGB(0x1B7F66), ear: RGB(0x32B592))
        case .waiting:
            return Palette(top: RGB(0xFFC06B), bottom: RGB(0xFF7A3D), edge: RGB(0xB8431A), ear: RGB(0xF2682C))
        }
    }

    /// 광원 쪽 가장 밝은 몸색.
    var light: RGB { .mix(top, .white, 0.42) }
    /// 광원 반대쪽 가장 어두운 몸색.
    var deep: RGB { .mix(bottom, edge, 0.38) }
    /// 바닥에서 올라오는 반사광 색.
    var rim: RGB { .mix(top, .white, 0.55) }
    var earLight: RGB { .mix(ear, top, 0.6) }
    var earDeep: RGB { .mix(ear, edge, 0.35) }
}

/// 상태별 반복 애니메이션의 주기와 프레임 수.
enum PetLoop {
    static func period(_ s: SessionState) -> Double {
        switch s {
        case .idle: return 4.0
        case .working: return 2.7
        case .waiting: return 2.0
        }
    }

    static func fps(_ s: SessionState) -> Double {
        s == .idle ? 15 : 30
    }

    static func frameCount(_ s: SessionState) -> Int {
        Int((period(s) * fps(s)).rounded())
    }
}

/// 한 시점의 펫 모습. Canvas 한 장에 직접 그리며 시간 입력은 호출자가 준다.
/// 그림 좌표계는 80pt 기준이고 `side`에 맞춰 벡터로 확대·축소한다.
struct PetFrameView: View {
    let state: SessionState
    let t: Double
    var side: CGFloat = 80
    /// true면 바닥 그림자와 대기 후광을 그리지 않는다. GIF로 내보낼 때 쓴다.
    var plain = false

    private static let ink = RGB(r: 0.13, g: 0.14, b: 0.24)
    private static let pink = RGB(r: 1, g: 0.45, b: 0.55)

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, _ in
            ctx.scaleBy(x: side / 80, y: side / 80)
            draw(&ctx, t: t)
        }
        .frame(width: side, height: side)
    }

    /// 가장자리로 갈수록 투명해지는 타원. 볼터치, 하이라이트, 바닥 그림자에 쓴다.
    private static func softEllipse(
        _ ctx: inout GraphicsContext, center: CGPoint, rx: CGFloat, ry: CGFloat,
        color: Color, core: Double = 0, angle: Double = 0
    ) {
        guard rx > 0, ry > 0 else { return }
        ctx.drawLayer { g in
            g.translateBy(x: center.x, y: center.y)
            if angle != 0 { g.rotate(by: .radians(angle)) }
            g.scaleBy(x: 1, y: ry / rx)
            g.fill(
                Path(ellipseIn: CGRect(x: -rx, y: -rx, width: rx * 2, height: rx * 2)),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: color, location: 0),
                        .init(color: color, location: core),
                        .init(color: color.opacity(0), location: 1)
                    ]),
                    center: .zero, startRadius: 0, endRadius: rx))
        }
    }

    private func draw(_ ctx: inout GraphicsContext, t: Double) {
        let period = PetLoop.period(state)
        let w = 2 * Double.pi / period
        let pal = Palette.of(state)
        var yOff: CGFloat = 0
        var sx: CGFloat = 1
        var sy: CGFloat = 1
        var rot: Double = 0
        var lift: CGFloat = 0
        switch state {
        case .idle:
            let b = sin(w * t)
            sy = 1 + 0.035 * b
            sx = 1 - 0.022 * b
        case .working:
            let p = abs(sin(2 * w * t))
            yOff = -CGFloat(p) * 5
            lift = CGFloat(p)
            if p < 0.14 {
                let s = 1 - p / 0.14
                sy = 1 - 0.07 * s
                sx = 1 + 0.05 * s
            }
        case .waiting:
            let cycle = t.truncatingRemainder(dividingBy: period)
            if cycle < 0.75 {
                rot = sin(cycle * 36) * 5.5 * (1 - cycle / 0.75)
            }
            let p = abs(sin(w * t))
            yOff = -CGFloat(p) * 2
            lift = CGFloat(p) * 0.4
        }

        let groundW = 40 - 6 * lift
        if !plain {
            Self.softEllipse(
            &ctx, center: CGPoint(x: 40, y: 73), rx: groundW / 2 + 3, ry: 4.2 - 0.8 * lift,
            color: .black.opacity(0.3 - 0.1 * Double(lift)), core: 0.2)
        }

        if state == .waiting && !plain {
            let pulse = 0.5 + 0.5 * sin(w * t)
            let r = 34 + 3 * pulse
            ctx.fill(
                Path(ellipseIn: CGRect(x: 40 - r, y: 44 - r, width: r * 2, height: r * 2)),
                with: .radialGradient(
                    Gradient(colors: [Color(.sRGB, red: 1, green: 0.55, blue: 0.2, opacity: 0.34 + 0.12 * pulse), .clear]),
                    center: CGPoint(x: 40, y: 44), startRadius: 8, endRadius: r)
            )
        }

        ctx.drawLayer { l in
            l.translateBy(x: 40, y: 67 + yOff)
            l.rotate(by: .degrees(rot))
            l.scaleBy(x: sx, y: sy)

            drawFeet(&l, pal: pal)
            drawEars(&l, pal: pal, t: t, w: w)
            drawArms(&l, pal: pal, t: t, w: w)
            drawBody(&l, pal: pal)

            for s in [-1.0, 1.0] {
                Self.softEllipse(
                    &l, center: CGPoint(x: CGFloat(s) * 16.5, y: -18.6), rx: 6, ry: 3.6,
                    color: Self.pink.color(state == .idle ? 0.4 : 0.55), core: 0.25)
            }

            drawFace(&l, pal: pal, t: t, w: w, period: period)
        }

        if state == .idle {
            for (i, phase) in [0.0, 0.5].enumerated() {
                let p = (t / period + phase).truncatingRemainder(dividingBy: 1)
                let alpha = sin(p * .pi)
                let x = 62 + p * 8 + Double(i) * 3
                let y = 20 - p * 14
                ctx.draw(
                    Text("z").font(.system(size: 9 + CGFloat(i) * 3 + CGFloat(p) * 3, weight: .heavy, design: .rounded))
                        .foregroundColor(pal.edge.color(0.75 * alpha)),
                    at: CGPoint(x: x, y: y))
            }
        }

        if state == .working {
            let pulse = 0.5 + 0.5 * sin(w * t)
            ctx.drawLayer { s in
                s.translateBy(x: 11, y: 20)
                s.rotate(by: .radians(t / period * .pi / 2))
                let r = 3.5 + 2.2 * pulse
                var star = Path()
                star.move(to: CGPoint(x: 0, y: -r * 1.5))
                star.addQuadCurve(to: CGPoint(x: r * 1.5, y: 0), control: CGPoint(x: 0.5, y: -0.5))
                star.addQuadCurve(to: CGPoint(x: 0, y: r * 1.5), control: CGPoint(x: 0.5, y: 0.5))
                star.addQuadCurve(to: CGPoint(x: -r * 1.5, y: 0), control: CGPoint(x: -0.5, y: 0.5))
                star.addQuadCurve(to: CGPoint(x: 0, y: -r * 1.5), control: CGPoint(x: -0.5, y: -0.5))
                Self.softEllipse(&s, center: .zero, rx: r * 1.6, ry: r * 1.6,
                                 color: Color(.sRGB, red: 1, green: 0.92, blue: 0.5, opacity: 0.35 * pulse))
                s.fill(star, with: .linearGradient(
                    Gradient(colors: [Color(.sRGB, red: 1, green: 0.97, blue: 0.75, opacity: 0.7 + 0.3 * pulse),
                                      Color(.sRGB, red: 1, green: 0.82, blue: 0.3, opacity: 0.6 + 0.35 * pulse)]),
                    startPoint: CGPoint(x: 0, y: -r * 1.5), endPoint: CGPoint(x: 0, y: r * 1.5)))
            }
        }
    }

    private func drawFeet(_ l: inout GraphicsContext, pal: Palette) {
        for s in [-1.0, 1.0] {
            l.drawLayer { f in
                f.translateBy(x: CGFloat(s) * 13, y: -3)
                let foot = Path(ellipseIn: CGRect(x: -6.5, y: -3, width: 13, height: 7))
                f.fill(foot, with: .linearGradient(
                    Gradient(colors: [pal.deep.color(), pal.edge.color()]),
                    startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: 4)))
                f.stroke(foot, with: .color(pal.edge.color(0.55)), lineWidth: 0.7)
                Self.softEllipse(&f, center: CGPoint(x: -1.5, y: 2), rx: 3.2, ry: 1.1, color: .white.opacity(0.22))
            }
        }
    }

    private func drawEars(_ l: inout GraphicsContext, pal: Palette, t: Double, w: Double) {
        for s in [-1.0, 1.0] {
            l.drawLayer { e in
                e.translateBy(x: CGFloat(s) * 17, y: -44)
                var tilt: Double
                switch state {
                case .idle: tilt = s * (30 + 3 * sin(w * t))
                case .working: tilt = s * (18 + 4 * sin(2 * w * t + 1))
                case .waiting: tilt = s * (10 + 5 * sin(4 * w * t + s))
                }
                e.rotate(by: .degrees(tilt))
                let outer = Path(roundedRect: CGRect(x: -7, y: -15, width: 14, height: 19), cornerRadius: 6.5, style: .continuous)
                e.fill(outer, with: .radialGradient(
                    Gradient(stops: [
                        .init(color: pal.earLight.color(), location: 0),
                        .init(color: pal.ear.color(), location: 0.55),
                        .init(color: pal.earDeep.color(), location: 1)
                    ]),
                    center: CGPoint(x: -3, y: -12), startRadius: 0, endRadius: 19))
                e.stroke(outer, with: .color(pal.edge.color(0.45)), lineWidth: 0.75)
                let inner = Path(roundedRect: CGRect(x: -3.6, y: -11.5, width: 7.2, height: 12), cornerRadius: 3.4, style: .continuous)
                e.fill(inner, with: .linearGradient(
                    Gradient(colors: [Color(.sRGB, red: 1, green: 0.88, blue: 0.9, opacity: 0.92),
                                      Color(.sRGB, red: 1, green: 0.66, blue: 0.74, opacity: 0.92)]),
                    startPoint: CGPoint(x: 0, y: -11.5), endPoint: CGPoint(x: 0, y: 0.5)))
                Self.softEllipse(&e, center: CGPoint(x: -1, y: -8), rx: 1.6, ry: 3, color: .white.opacity(0.35))
            }
        }
    }

    private func drawArms(_ l: inout GraphicsContext, pal: Palette, t: Double, w: Double) {
        for s in [-1.0, 1.0] {
            l.drawLayer { a in
                a.translateBy(x: CGFloat(s) * 25, y: -23)
                var angle: Double
                switch state {
                case .idle: angle = s * -(8 + 2 * sin(w * t))
                case .working: angle = s == 1 ? -(10 + 26 * abs(sin(4 * w * t))) : 10 + 26 * abs(sin(4 * w * t + 1.7))
                case .waiting: angle = s * -(150 + 14 * sin(4 * w * t + (s > 0 ? 0 : 1.4)))
                }
                a.rotate(by: .degrees(angle))
                let arm = Path(roundedRect: CGRect(x: -4.2, y: -2, width: 8.4, height: 17), cornerRadius: 4.2, style: .continuous)
                a.fill(arm, with: .linearGradient(
                    Gradient(colors: [pal.earLight.color(), pal.ear.color(), pal.earDeep.color()]),
                    startPoint: CGPoint(x: -4.2, y: 0), endPoint: CGPoint(x: 4.2, y: 15)))
                a.stroke(arm, with: .color(pal.edge.color(0.45)), lineWidth: 0.75)
            }
        }
    }

    private func drawBody(_ l: inout GraphicsContext, pal: Palette) {
        let body = Path(roundedRect: CGRect(x: -26, y: -49, width: 52, height: 47), cornerRadius: 23, style: .continuous)
        l.fill(body, with: .radialGradient(
            Gradient(stops: [
                .init(color: pal.light.color(), location: 0),
                .init(color: pal.top.color(), location: 0.3),
                .init(color: pal.bottom.color(), location: 0.74),
                .init(color: pal.deep.color(), location: 1)
            ]),
            center: CGPoint(x: -10, y: -38), startRadius: 0, endRadius: 54))
        l.drawLayer { c in
            c.clip(to: body)
            c.drawLayer { o in
                o.addFilter(.blur(radius: 3))
                o.stroke(body, with: .color(pal.edge.color(0.26)), lineWidth: 6)
            }
            c.drawLayer { r in
                r.addFilter(.blur(radius: 1.4))
                r.stroke(body, with: .linearGradient(
                    Gradient(colors: [pal.rim.color(0), pal.rim.color(0.8)]),
                    startPoint: CGPoint(x: 0, y: -20), endPoint: CGPoint(x: 0, y: -2)), lineWidth: 3.2)
            }
            Self.softEllipse(&c, center: CGPoint(x: 0, y: -13.5), rx: 15, ry: 9.5, color: .white.opacity(0.2), core: 0.35)
            Self.softEllipse(&c, center: CGPoint(x: -10, y: -40.5), rx: 10.5, ry: 4.8, color: .white.opacity(0.55), core: 0.2, angle: -0.38)
            Self.softEllipse(&c, center: CGPoint(x: -19.2, y: -32), rx: 1.9, ry: 1.4, color: .white.opacity(0.75), core: 0.4, angle: -0.9)
        }
        l.stroke(body, with: .color(pal.edge.color(0.5)), lineWidth: 0.8)
    }

    private func eyeFill(_ pal: Palette, top: CGFloat, bottom: CGFloat) -> GraphicsContext.Shading {
        .linearGradient(
            Gradient(colors: [Self.ink.color(), RGB.mix(Self.ink, pal.edge, 0.55).color()]),
            startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: bottom))
    }

    private func drawFace(_ l: inout GraphicsContext, pal: Palette, t: Double, w: Double, period: Double) {
        let ink = Self.ink.color()
        switch state {
        case .idle:
            for s in [-1.0, 1.0] {
                var lid = Path()
                let x = CGFloat(s) * 10
                lid.move(to: CGPoint(x: x - 5, y: -28))
                lid.addQuadCurve(to: CGPoint(x: x + 5, y: -28), control: CGPoint(x: x, y: -22.5))
                l.stroke(lid, with: .color(ink), style: StrokeStyle(lineWidth: 2.1, lineCap: .round))
                var lash = Path()
                lash.move(to: CGPoint(x: x + CGFloat(s) * 4.6, y: -27.6))
                lash.addLine(to: CGPoint(x: x + CGFloat(s) * 6.4, y: -29.2))
                l.stroke(lash, with: .color(ink.opacity(0.7)), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
            }
            let open = 3.2 + 1.2 * (0.5 + 0.5 * sin(w * t))
            l.fill(Path(ellipseIn: CGRect(x: -2.6, y: -19, width: 5.2, height: open)), with: .color(ink.opacity(0.78)))

        case .working:
            let phase = t.truncatingRemainder(dividingBy: period)
            var open = 1.0
            if phase < 0.16 { open = max(0.1, abs(phase - 0.08) / 0.08) }
            let gaze = CGFloat(sin(w * t)) * 1.3
            for s in [-1.0, 1.0] {
                let x = CGFloat(s) * 10 + gaze
                let h = 10 * open
                l.fill(Path(ellipseIn: CGRect(x: x - 3.6, y: -28 - h / 2, width: 7.2, height: h)),
                       with: eyeFill(pal, top: -28 - h / 2, bottom: -28 + h / 2))
                if open > 0.5 {
                    l.fill(Path(ellipseIn: CGRect(x: x - 1.9, y: -31.6, width: 3.2, height: 3.2)), with: .color(.white.opacity(0.97)))
                    l.fill(Path(ellipseIn: CGRect(x: x + 0.7, y: -26.4, width: 1.5, height: 1.5)), with: .color(.white.opacity(0.75)))
                }
            }
            var smile = Path()
            smile.move(to: CGPoint(x: -5, y: -18.5))
            smile.addQuadCurve(to: CGPoint(x: 5, y: -18.5), control: CGPoint(x: 0, y: -13))
            l.stroke(smile, with: .color(ink), style: StrokeStyle(lineWidth: 1.9, lineCap: .round))

        case .waiting:
            for s in [-1.0, 1.0] {
                let x = CGFloat(s) * 10
                l.fill(Path(ellipseIn: CGRect(x: x - 4.6, y: -34, width: 9.2, height: 12)), with: eyeFill(pal, top: -34, bottom: -22))
                l.fill(Path(ellipseIn: CGRect(x: x - 2.8, y: -32.6, width: 4.4, height: 4.4)), with: .color(.white))
                l.fill(Path(ellipseIn: CGRect(x: x + 0.9, y: -26.6, width: 2, height: 2)), with: .color(.white.opacity(0.8)))
                var brow = Path()
                let inner = CGPoint(x: x - CGFloat(s) * 5, y: -39.5)
                let outer = CGPoint(x: x + CGFloat(s) * 5, y: -37)
                brow.move(to: inner)
                brow.addLine(to: outer)
                l.stroke(brow, with: .color(ink.opacity(0.8)), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
            }
            l.fill(Path(ellipseIn: CGRect(x: -3.4, y: -20, width: 6.8, height: 8.4)), with: .color(ink))
            l.fill(Path(ellipseIn: CGRect(x: -2.2, y: -15.2, width: 4.4, height: 3.2)), with: .color(Color(.sRGB, red: 1, green: 0.5, blue: 0.55, opacity: 0.9)))
            var drop = Path()
            drop.move(to: CGPoint(x: 21, y: -45))
            drop.addQuadCurve(to: CGPoint(x: 24.5, y: -39), control: CGPoint(x: 24.5, y: -42.5))
            drop.addQuadCurve(to: CGPoint(x: 17.5, y: -39), control: CGPoint(x: 21, y: -34.5))
            drop.addQuadCurve(to: CGPoint(x: 21, y: -45), control: CGPoint(x: 17.5, y: -42.5))
            l.fill(drop, with: .linearGradient(
                Gradient(colors: [Color(.sRGB, red: 0.9, green: 0.97, blue: 1, opacity: 0.97),
                                  Color(.sRGB, red: 0.55, green: 0.8, blue: 1, opacity: 0.97)]),
                startPoint: CGPoint(x: 21, y: -45), endPoint: CGPoint(x: 21, y: -36)))
            l.stroke(drop, with: .color(Color(.sRGB, red: 0.3, green: 0.55, blue: 0.85, opacity: 0.45)), lineWidth: 0.6)
            Self.softEllipse(&l, center: CGPoint(x: 19.6, y: -39.4), rx: 0.9, ry: 1.4, color: .white.opacity(0.9), core: 0.4)
        }
    }
}

/// 캐시에 넣는 프레임 한 장. 바탕화면과 분리되도록 실루엣 그림자를 얇게 붙인다.
struct PetFrameImage: View {
    let state: SessionState
    let t: Double
    var side: CGFloat = 80

    var body: some View {
        PetFrameView(state: state, t: t, side: side)
            .shadow(color: .black.opacity(0.16), radius: 2.5 * side / 80, y: 1.2 * side / 80)
    }
}

/// 상태별 프레임을 한 번만 그려 CGImage로 캐시한다. 재생은 Core Animation이 맡는다.
/// 한 변이 768px을 넘는 크기는 768px로 그려 레이어가 늘이고, 프레임 수도 메모리 상한 안으로 줄인다.
/// 캐시 키는 상태, 펫 크기, 화면 배율, 스킨이다. 크기·배율·스킨이 바뀌면 이전 프레임은 버린다.
/// 프레임은 화면에 보일 상태가 정해질 때 그 상태 하나만 그린다.
@MainActor
enum PetFrames {
    private struct Key: Hashable {
        var state: SessionState
        var side: CGFloat
        var scale: CGFloat
        var reduced: Bool
    }

    private struct SkinKey: Hashable {
        var skin: String
        var slot: SkinSlot
        var side: CGFloat
        var scale: CGFloat
        var look: Int
        var reduced: Bool
    }

    private static var cache: [Key: [CGImage]] = [:]
    private static var skinCache: [SkinKey: PetAnimation] = [:]
    private static var skinMisses = Set<SkinKey>()
    private static var infoCache: [String: SkinInfo?] = [:]

    /// 기본 캐릭터 프레임. `reduced`가 true면 움직임 없는 한 장만 그린다.
    static func frames(for state: SessionState, side: CGFloat = 80, scale: CGFloat, reduced: Bool = false) -> [CGImage] {
        let key = Key(state: state, side: side, scale: scale, reduced: reduced)
        if let c = cache[key] { return c }
        let keepAllStates = Int((side * scale).rounded()) <= FrameBudget.keepAllStatesPixel
        cache = cache.filter { $0.key.side == side && $0.key.scale == scale && $0.key.reduced == reduced && (keepAllStates || $0.key.state == state) }
        let renderScale = FrameBudget.renderScale(side: side, scale: scale)
        let n = reduced ? 1 : min(PetLoop.frameCount(state), FrameBudget.limit(px: Int((side * renderScale).rounded())))
        let period = PetLoop.period(state)
        var out: [CGImage] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let r = ImageRenderer(content: PetFrameImage(state: state, t: period * Double(i) / Double(n), side: side))
            r.scale = renderScale
            if let img = r.cgImage { out.append(img) }
        }
        cache[key] = out
        return out
    }

    /// 캐시 키용 값. skin.json 값과 설정 창의 가장자리 전체 강도가 바뀌면 달라진다.
    private static func lookHash(_ manifest: SkinManifest) -> Int {
        var hasher = Hasher()
        hasher.combine(manifest)
        hasher.combine(EdgeSmoothing.radius)
        return hasher.finalize()
    }

    /// 스킨 정보. 파일을 매번 읽지 않도록 `resetSkins`까지 보관한다.
    static func info(_ skin: String?) -> SkinInfo? {
        guard let skin, !skin.isEmpty else { return nil }
        if let c = infoCache[skin] { return c }
        let i = SkinStore.skin(id: skin)
        infoCache[skin] = i
        return i
    }

    /// 우선순위 순서의 칸 목록에서 실제로 보여 줄 칸을 고른다. 비어 있는 반응 칸(완료 직후, 사용량 경고)은 건너뛴다.
    static func resolve(_ slots: [SkinSlot], skin: String?) -> SkinSlot {
        let i = info(skin)
        for s in slots {
            if !s.isReaction { return s }
            if let i, !i.files(for: s).isEmpty { return s }
        }
        return .idle
    }

    /// 재생할 애니메이션. 스킨에 읽을 수 있는 이미지가 있으면 스킨을, 아니면 기본 캐릭터를 쓴다.
    /// `reduced`가 true면 모든 경우에 움직임 없는 한 장만 돌려준다.
    static func animation(for slot: SkinSlot, side: CGFloat = 80, scale: CGFloat, skin: String?, reduced: Bool = false) -> PetAnimation {
        if let skin, !skin.isEmpty, let a = skinAnimation(skin: skin, slot: slot, side: side, scale: scale, reduced: reduced) {
            return a
        }
        let state = slot.baseState
        return PetAnimation(frames: frames(for: state, side: side, scale: scale, reduced: reduced), keyTimes: nil, duration: reduced ? 1 : PetLoop.period(state))
    }

    /// 스킨 애니메이션. 비어 있는 칸은 대체 규칙을 따른다. 쓸 이미지가 없거나 읽지 못하면 nil.
    /// 캐시 키에 skin.json의 움직임·조정 값을 넣어, 값이 바뀌면 새로 그린다.
    static func skinAnimation(skin: String, slot: SkinSlot, side: CGFloat, scale: CGFloat, reduced: Bool = false) -> PetAnimation? {
        guard let info = info(skin) else { return nil }
        let key = SkinKey(skin: skin, slot: slot, side: side, scale: scale, look: lookHash(info.manifest), reduced: reduced)
        if let a = skinCache[key] { return a }
        if skinMisses.contains(key) { return nil }
        let keepAllStates = Int((side * scale).rounded()) <= FrameBudget.keepAllStatesPixel
        skinCache = skinCache.filter {
            $0.key.skin == skin && $0.key.side == side && $0.key.scale == scale && $0.key.look == key.look && $0.key.reduced == reduced && (keepAllStates || $0.key.slot == slot)
        }
        guard let a = SkinAnimator.animation(info: info, slot: slot, side: side, scale: FrameBudget.renderScale(side: side, scale: scale), reduced: reduced) else {
            petLog("스킨 \(skin)의 \(slot.key) 이미지가 없거나 읽지 못해 기본 캐릭터 사용")
            skinMisses.insert(key)
            return nil
        }
        skinCache[key] = a
        return a
    }

    /// 스킨 파일이 바뀌었을 수 있을 때 스킨 캐시를 비운다.
    static func resetSkins() {
        skinCache.removeAll()
        skinMisses.removeAll()
        infoCache.removeAll()
    }
}

private final class PetLayerView: NSView {
    private struct Shown: Equatable {
        var state: SkinSlot
        var side: CGFloat
        var scale: CGFloat
        var skin: String?
        var revision: Int
        var reduced: Bool
    }

    private struct Wanted {
        var state: SkinSlot
        var side: CGFloat
        var skin: String?
        var revision: Int
        var reduced: Bool
    }

    /// 크기만 바뀐 요청을 모아 프레임을 다시 그리기까지 기다리는 시간.
    static let rerenderDelay: TimeInterval = 0.25

    private var shown: Shown?
    private var pending: DispatchWorkItem?
    private var wanted: Wanted?
    private var loopAnimation: CAKeyframeAnimation?
    private var restFrame: CGImage?
    private var restBounds: AlphaBounds?
    private var outgoing: CALayer?
    private var cellToken = 0
    private var cellEndsAt: CFTimeInterval = 0
    private var reacting = false
    private var reactionToken = 0
    private var lastReactionID: Int?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let w = wanted else { return }
        pending?.cancel()
        pending = nil
        render(w)
    }

    /// 상태, 스킨, 배율이 바뀌면 바로 그린다. 크기만 바뀌면 기존 프레임을 늘이거나 줄여 보여 주고, 멈춘 뒤 한 번 다시 그린다.
    func show(_ state: SkinSlot, side: CGFloat, skin: String?, revision: Int, reduced: Bool) {
        let w = Wanted(state: state, side: side, skin: skin, revision: revision, reduced: reduced)
        wanted = w
        guard let current = shown else {
            render(w)
            return
        }
        let scale = currentScale
        let same = current.state == state && current.skin == skin && current.revision == revision && current.scale == scale && current.reduced == reduced
        if same && current.side == side {
            pending?.cancel()
            pending = nil
            return
        }
        guard same else {
            pending?.cancel()
            pending = nil
            render(w)
            return
        }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let latest = self.wanted else { return }
            self.pending = nil
            self.render(latest)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.rerenderDelay, execute: work)
    }

    private var currentScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    private func render(_ w: Wanted) {
        let scale = currentScale
        let next = Shown(state: w.state, side: w.side, scale: scale, skin: w.skin, revision: w.revision, reduced: w.reduced)
        guard let layer, shown != next else { return }
        let anim = PetFrames.animation(for: w.state, side: w.side, scale: scale, skin: w.skin, reduced: w.reduced)
        guard let first = anim.frames.first else { return }
        endReaction(resume: false)
        endCellTransition()
        let changed = !w.reduced && !MotionSettings.shared.reduced && shown != nil && shown?.state != w.state
        var blend: (start: CGFloat, bounds: AlphaBounds, old: CGImage)?
        var newBounds: AlphaBounds?
        if changed, let old = shownContents(layer) {
            newBounds = AccessoryBounds.compute(first)
            let oldBounds = restBounds ?? restFrame.flatMap { AccessoryBounds.compute($0) }
            if let newBounds, let start = CellTransition.startScale(from: oldBounds, to: newBounds, reduced: false) {
                blend = (start, newBounds, old)
            }
        }
        shown = next
        layer.contentsScale = scale
        if changed && blend == nil {
            let t = CATransition()
            t.type = .fade
            t.duration = 0.3
            layer.add(t, forKey: "fade")
        }
        layer.removeAnimation(forKey: "loop")
        layer.contents = first
        restFrame = first
        restBounds = newBounds
        loopAnimation = nil
        if let blend { beginCellTransition(start: blend.start, bounds: blend.bounds, old: blend.old, scale: scale) }
        guard !w.reduced, anim.frames.count > 1 else { return }
        let ca = CAKeyframeAnimation(keyPath: "contents")
        ca.values = anim.frames
        ca.keyTimes = anim.keyTimes
        ca.calculationMode = .discrete
        ca.duration = anim.duration
        ca.repeatCount = .infinity
        ca.isRemovedOnCompletion = false
        loopAnimation = ca
        layer.add(ca, forKey: "loop")
    }

    /// 반응을 한 번 재생한다. 재생하는 동안 반복 움직임은 멈추고 첫 프레임을 보이며, 끝나면 반복 움직임이 처음부터 이어진다.
    /// 앞선 반응이 남아 있으면 대체한다. 같은 요청은 다시 재생하지 않는다.
    func play(_ request: PetReactionPlay) {
        guard lastReactionID != request.id else { return }
        lastReactionID = request.id
        guard let layer, let shown, !shown.reduced else { return }
        endReaction(resume: false)
        layer.removeAnimation(forKey: "loop")
        if let restFrame { layer.contents = restFrame }
        reacting = true
        let token = reactionToken
        let ca = PetReaction.animation(request.kind, size: bounds.size, anchor: layer.anchorPoint, flipped: layer.isGeometryFlipped)
        let remaining = cellEndsAt - CACurrentMediaTime()
        if remaining > 0 { ca.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + remaining }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.finishReaction(token) }
        }
        layer.add(ca, forKey: "react")
        CATransaction.commit()
    }

    /// 지금 화면에 보이는 그림. 반복 재생 중이면 그 순간의 프레임이고, 읽지 못하면 마지막 첫 프레임이다.
    private func shownContents(_ layer: CALayer) -> CGImage? {
        if let c = layer.presentation()?.contents, CFGetTypeID(c as CFTypeRef) == CGImage.typeID {
            return (c as! CGImage)
        }
        return restFrame
    }

    /// 칸이 바뀔 때 새 그림을 앞 그림의 크기에서 원래 크기로 키우거나 줄이고, 앞 그림은 제 크기로 두고 흐려지게 한다.
    /// 기준점은 새 그림 인물의 바닥 가운데다. 앞 그림 레이어는 부모의 배율을 거꾸로 받아 크기가 변하지 않는다.
    /// 반응 동작은 같은 `transform`을 쓰므로 전환이 끝난 뒤에 시작한다.
    private func beginCellTransition(start: CGFloat, bounds figure: AlphaBounds, old: CGImage, scale: CGFloat) {
        guard let layer else { return }
        let size = layer.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let pivot = CellTransition.pivot(figure, size: size, flipped: layer.isGeometryFlipped)
        let samples = CellTransition.samples(from: start)
        let over = CALayer()
        over.frame = layer.bounds
        over.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        over.contents = old
        over.contentsGravity = .resize
        over.contentsScale = scale
        over.opacity = 0

        let grow = CAKeyframeAnimation(keyPath: "transform")
        grow.values = samples.map { NSValue(caTransform3D: CellTransition.scaling($0.scale, pivot: pivot, size: size, anchor: layer.anchorPoint)) }
        grow.keyTimes = samples.map { NSNumber(value: $0.time) }
        grow.calculationMode = .linear
        grow.duration = CellTransition.duration

        let hold = CAKeyframeAnimation(keyPath: "transform")
        hold.values = samples.map { NSValue(caTransform3D: CellTransition.scaling(1 / $0.scale, pivot: pivot, size: size, anchor: over.anchorPoint)) }
        hold.keyTimes = grow.keyTimes
        hold.calculationMode = .linear
        hold.duration = CellTransition.duration

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fade.duration = CellTransition.duration

        outgoing = over
        cellEndsAt = CACurrentMediaTime() + CellTransition.duration
        let token = cellToken
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.finishCellTransition(token) }
        }
        layer.addSublayer(over)
        layer.add(grow, forKey: "cellScale")
        over.add(hold, forKey: "cellHold")
        over.add(fade, forKey: "cellFade")
        CATransaction.commit()
    }

    private func finishCellTransition(_ token: Int) {
        guard token == cellToken else { return }
        endCellTransition()
    }

    private func endCellTransition() {
        cellToken += 1
        cellEndsAt = 0
        layer?.removeAnimation(forKey: "cellScale")
        outgoing?.removeAllAnimations()
        outgoing?.removeFromSuperlayer()
        outgoing = nil
    }

    /// 이미 지난 요청이라 새로 만든 뷰에서는 재생하지 않도록 표시한다.
    func markReactionSeen(_ request: PetReactionPlay?) {
        lastReactionID = request?.id
    }

    /// 진행 중인 반응을 멈추고 반복 움직임을 이어 간다.
    func cancelReaction() {
        lastReactionID = nil
        endReaction(resume: true)
    }

    private func finishReaction(_ token: Int) {
        guard token == reactionToken else { return }
        endReaction(resume: true)
    }

    private func endReaction(resume: Bool) {
        reactionToken += 1
        layer?.removeAnimation(forKey: "react")
        guard reacting else { return }
        reacting = false
        if resume, let loopAnimation { layer?.add(loopAnimation, forKey: "loop") }
    }
}

/// 상태에 따라 표정과 움직임이 바뀌는 펫. 미리 그린 프레임을 레이어 애니메이션으로 재생한다.
/// `ready`가 false인 동안은 프레임을 그리지 않는다. 첫 스캔 전에 쓰이지 않을 상태를 그리는 비용을 막는다.
struct PetCharacter: NSViewRepresentable {
    let state: SkinSlot
    var side: CGFloat = 80
    var skin: String?
    var skinRevision = 0
    var ready = true
    var reduced = false
    var reaction: PetReactionPlay?

    func makeNSView(context: Context) -> NSView {
        let v = PetLayerView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        if ready { v.show(state, side: side, skin: skin, revision: skinRevision, reduced: reduced) }
        v.markReactionSeen(reaction)
        return v
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard ready, let v = view as? PetLayerView else { return }
        v.show(state, side: side, skin: skin, revision: skinRevision, reduced: reduced)
        if let reaction { v.play(reaction) } else { v.cancelReaction() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: side, height: side)
    }
}

/// 쓰다듬기 판정 기준과 반응 길이.
enum PatTiming {
    /// 누르고 있어야 쓰다듬기로 보는 시간(초).
    static let holdSeconds: Double = 0.6
    /// 이 거리(pt) 이상 움직이면 쓰다듬기가 아니라 드래그다.
    static let moveLimit: CGFloat = 4
    /// 반응 동작을 줄였을 때 하트가 정지 이미지로 보이는 시간(초).
    static let stillHeartSeconds: Double = 0.8
    /// 하트가 떠올랐다 사라지는 시간(초).
    static let risingHeartSeconds: Double = 0.9
    /// 눌렸을 때 높이가 줄고 너비가 늘어나는 양(pt).
    static let squashPoints: CGFloat = 3
    /// 눌리는 데 걸리는 시간(초).
    static let pressSeconds: Double = 0.12

    /// 누른 채 움직인 거리가 쓰다듬기로 볼 수 있는 범위인지.
    static func isHold(movedBy distance: CGFloat) -> Bool { distance < moveLimit }

    /// 하트가 화면에 남는 시간(초). 동작을 줄였으면 정지 이미지 시간이다.
    static func heartSeconds(reduced: Bool) -> Double { reduced ? stillHeartSeconds : risingHeartSeconds }

    /// 눌렸다 펴지는 반응 동작을 할지. 동작을 줄였으면 하지 않는다.
    static func reacts(reduced: Bool) -> Bool { !reduced }
}

/// 쓰다듬기 판정 기준 점검(`--check-pat`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
enum PatCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ actual: Bool) {
            if !actual {
                failures += 1
                print("실패: \(name)")
            }
        }
        expect("누르는 시간 0.6초", PatTiming.holdSeconds == 0.6)
        expect("3.9pt 움직임은 쓰다듬기", PatTiming.isHold(movedBy: 3.9))
        expect("4pt 움직임은 드래그", !PatTiming.isHold(movedBy: 4))
        expect("동작 줄임이면 하트 0.8초", PatTiming.heartSeconds(reduced: true) == 0.8)
        expect("동작 줄임이면 반응 동작 생략", !PatTiming.reacts(reduced: true))
        expect("애니메이션 켬이면 반응 동작", PatTiming.reacts(reduced: false))
        expect("눌림 진폭 4pt 이하", PatTiming.squashPoints <= 4)
        print(failures == 0 ? "통과: 쓰다듬기 기준" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}

/// 쓰다듬기 반응 상태. 하트 표시와 눌림을 한 번씩 켜고 일회성 지연으로 끈다.
@MainActor
final class PatEffect: ObservableObject {
    @Published private(set) var heartID = 0
    @Published private(set) var heartVisible = false
    @Published private(set) var pressed = false
    private var hideWork: DispatchWorkItem?
    private var releaseWork: DispatchWorkItem?

    /// 눌림을 바로 푼다. 상태 반응이 시작될 때 앞선 쓰다듬기 눌림을 대체한다.
    func cancelPress() {
        releaseWork?.cancel()
        guard pressed else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { pressed = false }
    }

    /// 쓰다듬기 한 번을 보인다. 앞선 반응이 남아 있으면 새로 시작한다.
    func trigger(reduced: Bool) {
        hideWork?.cancel()
        releaseWork?.cancel()
        heartID += 1
        heartVisible = true
        let hide = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.heartVisible = false }
        }
        hideWork = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + PatTiming.heartSeconds(reduced: reduced), execute: hide)
        guard PatTiming.reacts(reduced: reduced) else {
            pressed = false
            return
        }
        withAnimation(.easeOut(duration: PatTiming.pressSeconds)) { pressed = true }
        let release = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { self?.pressed = false }
            }
        }
        releaseWork = release
        DispatchQueue.main.asyncAfter(deadline: .now() + PatTiming.pressSeconds, execute: release)
    }
}

/// 펫 위로 떠오르며 사라지는 하트. 동작을 줄였으면 떠오르지 않고 제자리에 보인다.
private struct PatHeart: View {
    let side: CGFloat
    let reduced: Bool
    @State private var risen = false

    var body: some View {
        let size = min(40, max(14, side * 0.22))
        let start = -side * 0.22
        let end = -side * 0.36
        Image(systemName: "heart.fill")
            .font(.system(size: size))
            .foregroundStyle(Color(.sRGB, red: 1, green: 0.38, blue: 0.5))
            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
            .offset(y: reduced ? end : (risen ? end : start))
            .opacity(reduced ? 1 : (risen ? 0 : 1))
            .onAppear {
                guard !reduced else { return }
                withAnimation(.easeOut(duration: PatTiming.risingHeartSeconds)) { risen = true }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// 펫 패널의 루트 뷰.
struct PetRootView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var pat: PatEffect
    @ObservedObject var reaction: PetReactionEffect
    @ObservedObject private var motion = MotionSettings.shared
    @ObservedObject private var badgeStyle = BadgeStyleSettings.shared
    @ObservedObject private var dock = DockMetrics.shared

    var body: some View {
        let reduced = motion.reduced
        let side = CGFloat(store.petSide)
        let skin = store.shownSkin
        let slot = PetFrames.resolve(store.petSlots, skin: skin)
        let badge = PetFrames.info(skin)?.manifest.badgePosition ?? .topRight
        let squash = min(PatTiming.squashPoints, side * 0.1)
        ZStack {
            PetCharacter(state: slot, side: side, skin: skin, skinRevision: store.skinRevision, ready: store.loaded, reduced: reduced, reaction: reaction.play)
                .scaleEffect(x: pat.pressed ? 1 + squash / side : 1, y: pat.pressed ? 1 - squash / side : 1, anchor: .bottom)
            PetBadges(waiting: store.waitingCount, working: store.workingCount, side: side, position: badge, style: badgeStyle.style, lift: dock.badgeLift)
            if pat.heartVisible {
                PatHeart(side: side, reduced: reduced)
                    .id(pat.heartID)
            }
        }
        .frame(width: side, height: side)
        .onChange(of: store.reactionSlot) { _, slot in
            if reaction.observe(slot, reduced: reduced) { pat.cancelPress() }
        }
        .animation(reduced ? nil : .spring(response: 0.35, dampingFraction: 0.6), value: store.waitingCount)
        .animation(reduced ? nil : .easeOut(duration: 0.2), value: store.workingCount)
    }
}
