import AppKit
import CoreGraphics
import ImageIO

/// 이미지에서 불투명한 부분을 감싸는 상자. 값은 이미지 크기에 대한 비율이고 y는 위에서 아래로 잰다.
struct AlphaBounds: Equatable, Sendable {
    var minX: Double
    var maxX: Double
    var minY: Double
    var maxY: Double

    var width: Double { maxX - minX }
    var height: Double { maxY - minY }
}

/// 알파 경계 상자 계산과 캐시.
enum AccessoryBounds {
    private struct Entry {
        let bounds: AlphaBounds?
    }

    private static let lock = NSLock()
    private static var cache: [String: Entry] = [:]
    private static let cacheLimit = 256

    /// 알파가 `SkinImageKit.solidAlpha`보다 큰 픽셀의 경계 상자. 불투명한 픽셀이 없으면 nil.
    static func compute(_ image: CGImage) -> AlphaBounds? {
        guard let buffer = RGBABuffer(image) else { return nil }
        let w = buffer.width
        let h = buffer.height
        var minX = w
        var maxX = -1
        var minY = h
        var maxY = -1
        buffer.pixels.withUnsafeBufferPointer { p in
            for y in 0..<h {
                let row = y * w * 4
                for x in 0..<w where p[row + x * 4 + 3] > SkinImageKit.solidAlpha {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return AlphaBounds(minX: Double(minX) / Double(w), maxX: Double(maxX + 1) / Double(w),
                           minY: Double(minY) / Double(h), maxY: Double(maxY + 1) / Double(h))
    }

    /// 파일 경로, 수정 시각, 크기로 만든 캐시 키. 파일이 바뀌면 키도 바뀐다.
    static func key(for url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let stamp = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(stamp)|\(values?.fileSize ?? 0)"
    }

    /// 키로 캐시한 경계 상자. 처음 한 번만 `image`를 읽어 계산한다.
    static func bounds(key: String, image: CGImage) -> AlphaBounds? {
        lock.lock()
        let hit = cache[key]
        lock.unlock()
        if let hit { return hit.bounds }
        let computed = compute(image)
        lock.lock()
        if cache.count >= cacheLimit { cache.removeAll() }
        cache[key] = Entry(bounds: computed)
        lock.unlock()
        return computed
    }

    /// 캐시에 들어 있는 항목 수. 시험에서 한 번만 계산했는지 확인할 때 쓴다.
    static var cachedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cache.count
    }
}

/// 소품을 놓을 자리. 좌표는 스킨 이미지와 같은 변환을 받는 좌표계의 값이고 y는 위쪽이 +다.
struct AccessoryPlan: Equatable {
    var center: CGPoint
    var size: CGSize

    var rect: CGRect { CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height) }
}

/// 소품을 그릴 자리와 그림.
struct AccessoryDraw {
    let plan: AccessoryPlan
    let art: CGImage
}

/// 스킨 한 칸에 소품을 얹어 달라는 요청. 설정에 소품이 없으면 만들어지지 않는다.
struct AccessoryRequest {
    let setting: AccessorySetting
    let boundsKey: String

    init?(_ setting: AccessorySetting?, file: URL?) {
        guard let setting, setting.prop != nil, let file else { return nil }
        self.setting = setting
        boundsKey = AccessoryBounds.key(for: file)
    }

    init?(_ setting: AccessorySetting?, boundsKey: String) {
        guard let setting, setting.prop != nil else { return nil }
        self.setting = setting
        self.boundsKey = boundsKey
    }

    /// 첫 프레임 `first`의 알파 경계 상자와 그 프레임이 놓인 사각형 `imageRect`로 소품 자리를 정한다.
    /// `maxTop`이 있으면 소품 윗변이 그 값을 넘지 않게 아래로 내린다.
    func draw(first: CGImage, imageRect: CGRect, maxTop: CGFloat?) -> AccessoryDraw? {
        guard let prop = setting.prop, let art = AccessoryArt.image(prop),
              let bounds = AccessoryBounds.bounds(key: boundsKey, image: first) else { return nil }
        let plan = AccessoryLayout.plan(placement: setting.placement ?? .headTop, size: setting.size ?? .normal,
                                        bounds: bounds, imageRect: imageRect, maxTop: maxTop)
        return AccessoryDraw(plan: plan, art: art)
    }
}

/// 위치와 크기 프리셋으로 소품 자리를 계산한다.
enum AccessoryLayout {
    /// 머리 위에서 소품 아랫부분이 경계 상자 위 가장자리 아래로 내려가는 정도(소품 높이 비율).
    static let headTopOverlap: CGFloat = 0.25

    /// 소품 가운데 x는 경계 상자 가운데, 소품 폭은 경계 상자 폭의 `size.widthFraction`이다.
    /// 높이 방향은 `placement.depth`가 0이면 소품 아랫부분이 위 가장자리에 `headTopOverlap`만큼 걸치고, 그 밖에는 위 가장자리에서 경계 상자 높이의 `depth`만큼 내려온 곳이 소품 가운데다.
    static func plan(placement: PropPlacement, size: PropSize, bounds: AlphaBounds, imageRect: CGRect, maxTop: CGFloat?) -> AccessoryPlan {
        let boxW = CGFloat(bounds.width) * imageRect.width
        let boxH = CGFloat(bounds.height) * imageRect.height
        let side = max(1, boxW * CGFloat(size.widthFraction))
        let cx = imageRect.minX + CGFloat(bounds.minX + bounds.maxX) / 2 * imageRect.width
        let top = imageRect.maxY - CGFloat(bounds.minY) * imageRect.height
        var cy: CGFloat
        if placement == .headTop {
            cy = top + side * (0.5 - headTopOverlap)
        } else {
            cy = top - CGFloat(placement.depth) * boxH
        }
        if let maxTop, cy + side / 2 > maxTop { cy = maxTop - side / 2 }
        return AccessoryPlan(center: CGPoint(x: cx, y: cy), size: CGSize(width: side, height: side))
    }
}

/// 소품 그림을 스킨 이미지와 같은 변환을 받는 컨텍스트에 그린다.
enum AccessoryPainter {
    /// `flip`이 true면 컨텍스트가 좌우로 뒤집혀 있으므로 소품 그림만 다시 뒤집어 똑바로 보이게 한다.
    static func draw(_ ctx: CGContext, _ item: AccessoryDraw, flip: Bool) {
        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.translateBy(x: item.plan.center.x, y: item.plan.center.y)
        if flip { ctx.scaleBy(x: -1, y: 1) }
        let s = item.plan.size
        ctx.draw(item.art, in: CGRect(x: -s.width / 2, y: -s.height / 2, width: s.width, height: s.height))
        ctx.restoreGState()
    }
}

/// 소품 여섯 가지를 코드로 그린다. 투명 배경의 256px 정사각 이미지이고, 그림은 가로세로 100 단위 격자에 놓는다.
enum AccessoryArt {
    static let pixel = 256

    private static let lock = NSLock()
    private static var cache: [SkinProp: CGImage] = [:]

    static func image(_ prop: SkinProp) -> CGImage? {
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[prop] { return hit }
        guard let img = render(prop) else { return nil }
        cache[prop] = img
        return img
    }

    static func pngData(_ prop: SkinProp) -> Data? {
        image(prop).flatMap { SkinImageKit.pngData($0) }
    }

    private static func render(_ prop: SkinProp) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pixel, height: pixel, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(pixel) / 100, y: CGFloat(pixel) / 100)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        switch prop {
        case .ribbon: drawRibbon(ctx)
        case .crown: drawCrown(ctx)
        case .sunglasses: drawSunglasses(ctx)
        case .heartPin: drawHeartPin(ctx)
        case .santaHat: drawSantaHat(ctx)
        case .flower: drawFlower(ctx)
        }
        return ctx.makeImage()
    }

    private static func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    private static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    private static func paint(_ ctx: CGContext, _ path: CGPath, fill: CGColor, stroke: CGColor, width: CGFloat = 3) {
        ctx.addPath(path)
        ctx.setFillColor(fill)
        ctx.setStrokeColor(stroke)
        ctx.setLineWidth(width)
        ctx.drawPath(using: .fillStroke)
    }

    private static func gloss(_ ctx: CGContext, _ rect: CGRect, alpha: CGFloat = 0.7) {
        ctx.setFillColor(CGColor(gray: 1, alpha: alpha))
        ctx.fillEllipse(in: rect)
    }

    private static func mirrored(_ path: CGPath) -> CGPath {
        var flip = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 100, ty: 0)
        return path.copy(using: &flip) ?? path
    }

    private static func heartPath() -> CGPath {
        let p = CGMutablePath()
        p.move(to: pt(50, 10))
        p.addCurve(to: pt(8, 60), control1: pt(32, 26), control2: pt(8, 42))
        p.addCurve(to: pt(50, 72), control1: pt(8, 86), control2: pt(40, 90))
        p.addCurve(to: pt(92, 60), control1: pt(60, 90), control2: pt(92, 86))
        p.addCurve(to: pt(50, 10), control1: pt(92, 42), control2: pt(68, 26))
        p.closeSubpath()
        return p
    }

    private static func drawRibbon(_ ctx: CGContext) {
        let pink = color(0xFF7FB0)
        let dark = color(0xD93F7E)
        let tail = CGMutablePath()
        tail.move(to: pt(46, 46))
        tail.addLine(to: pt(24, 10))
        tail.addLine(to: pt(40, 14))
        tail.addLine(to: pt(52, 40))
        tail.closeSubpath()
        paint(ctx, tail, fill: color(0xFF5C98), stroke: dark)
        paint(ctx, mirrored(tail), fill: color(0xFF5C98), stroke: dark)
        let loop = CGMutablePath()
        loop.move(to: pt(50, 50))
        loop.addCurve(to: pt(9, 80), control1: pt(36, 84), control2: pt(14, 92))
        loop.addCurve(to: pt(9, 20), control1: pt(0, 64), control2: pt(0, 36))
        loop.addCurve(to: pt(50, 50), control1: pt(14, 8), control2: pt(36, 16))
        loop.closeSubpath()
        paint(ctx, loop, fill: pink, stroke: dark)
        paint(ctx, mirrored(loop), fill: pink, stroke: dark)
        gloss(ctx, CGRect(x: 17, y: 56, width: 14, height: 8))
        gloss(ctx, CGRect(x: 69, y: 56, width: 14, height: 8))
        paint(ctx, CGPath(roundedRect: CGRect(x: 41, y: 38, width: 18, height: 24), cornerWidth: 7, cornerHeight: 7, transform: nil),
              fill: color(0xFF4F8F), stroke: dark)
    }

    private static func drawCrown(_ ctx: CGContext) {
        let gold = color(0xFFCE3A)
        let edge = color(0xC98A00)
        let body = CGMutablePath()
        body.move(to: pt(12, 24))
        body.addLine(to: pt(8, 68))
        body.addLine(to: pt(30, 48))
        body.addLine(to: pt(50, 76))
        body.addLine(to: pt(70, 48))
        body.addLine(to: pt(92, 68))
        body.addLine(to: pt(88, 24))
        body.closeSubpath()
        paint(ctx, body, fill: gold, stroke: edge)
        gloss(ctx, CGRect(x: 18, y: 44, width: 8, height: 14), alpha: 0.55)
        paint(ctx, CGPath(roundedRect: CGRect(x: 11, y: 17, width: 78, height: 17), cornerWidth: 6, cornerHeight: 6, transform: nil),
              fill: color(0xFFB300), stroke: edge)
        for tip in [pt(8, 70), pt(50, 79), pt(92, 70)] {
            paint(ctx, CGPath(ellipseIn: CGRect(x: tip.x - 5, y: tip.y - 5, width: 10, height: 10), transform: nil), fill: color(0xFFE27A), stroke: edge, width: 2.5)
        }
        let gems: [(CGFloat, UInt32)] = [(28, 0xE8335A), (50, 0x3DA5F5), (72, 0xE8335A)]
        for (x, hex) in gems {
            paint(ctx, CGPath(ellipseIn: CGRect(x: x - 4.5, y: 21, width: 9, height: 9), transform: nil), fill: color(hex), stroke: edge, width: 2)
        }
    }

    private static func drawSunglasses(_ ctx: CGContext) {
        let lens = color(0x2D2A3E)
        let edge = color(0x15131F)
        let left = CGPath(roundedRect: CGRect(x: 5, y: 26, width: 39, height: 32), cornerWidth: 13, cornerHeight: 13, transform: nil)
        let right = CGPath(roundedRect: CGRect(x: 56, y: 26, width: 39, height: 32), cornerWidth: 13, cornerHeight: 13, transform: nil)
        let bridge = CGMutablePath()
        bridge.move(to: pt(43, 49))
        bridge.addCurve(to: pt(57, 49), control1: pt(47, 58), control2: pt(53, 58))
        ctx.addPath(bridge)
        ctx.setStrokeColor(edge)
        ctx.setLineWidth(4)
        ctx.strokePath()
        paint(ctx, left, fill: lens, stroke: edge)
        paint(ctx, right, fill: lens, stroke: edge)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.6))
        ctx.setLineWidth(3.5)
        ctx.move(to: pt(13, 45))
        ctx.addLine(to: pt(22, 52))
        ctx.move(to: pt(64, 45))
        ctx.addLine(to: pt(73, 52))
        ctx.strokePath()
    }

    private static func drawHeartPin(_ ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 50, y: 46)
        ctx.rotate(by: -0.45)
        paint(ctx, CGPath(roundedRect: CGRect(x: -46, y: -5, width: 92, height: 10), cornerWidth: 5, cornerHeight: 5, transform: nil),
              fill: color(0xE8EAF2), stroke: color(0x8F94AA))
        ctx.restoreGState()
        ctx.saveGState()
        ctx.translateBy(x: 11, y: 14)
        ctx.scaleBy(x: 0.78, y: 0.78)
        paint(ctx, heartPath(), fill: color(0xFF4D7D), stroke: color(0xC62A58), width: 3.5)
        gloss(ctx, CGRect(x: 20, y: 56, width: 16, height: 10))
        ctx.restoreGState()
    }

    private static func drawSantaHat(_ ctx: CGContext) {
        let red = color(0xE63946)
        let edge = color(0xA81D2A)
        let fur = color(0xFFFFFF)
        let furEdge = color(0xB9C2D3)
        let cone = CGMutablePath()
        cone.move(to: pt(10, 28))
        cone.addCurve(to: pt(70, 68), control1: pt(16, 60), control2: pt(46, 84))
        cone.addCurve(to: pt(92, 28), control1: pt(84, 58), control2: pt(92, 44))
        cone.closeSubpath()
        paint(ctx, cone, fill: red, stroke: edge)
        ctx.setStrokeColor(color(0xF47A82))
        ctx.setLineWidth(3.5)
        ctx.move(to: pt(26, 44))
        ctx.addQuadCurve(to: pt(44, 68), control: pt(32, 62))
        ctx.strokePath()
        paint(ctx, CGPath(roundedRect: CGRect(x: 4, y: 13, width: 92, height: 24), cornerWidth: 12, cornerHeight: 12, transform: nil), fill: fur, stroke: furEdge)
        paint(ctx, CGPath(ellipseIn: CGRect(x: 60, y: 58, width: 21, height: 21), transform: nil), fill: fur, stroke: furEdge)
    }

    private static func drawFlower(_ ctx: CGContext) {
        let petal = CGPath(ellipseIn: CGRect(x: -13, y: 10, width: 26, height: 33), transform: nil)
        for i in 0..<5 {
            ctx.saveGState()
            ctx.translateBy(x: 50, y: 50)
            ctx.rotate(by: CGFloat(i) * 2 * .pi / 5)
            paint(ctx, petal, fill: color(0xFF8FB8), stroke: color(0xD9548A))
            ctx.restoreGState()
        }
        paint(ctx, CGPath(ellipseIn: CGRect(x: 38, y: 38, width: 24, height: 24), transform: nil), fill: color(0xFFD93D), stroke: color(0xD9A300))
        gloss(ctx, CGRect(x: 43, y: 52, width: 8, height: 5), alpha: 0.8)
    }
}
