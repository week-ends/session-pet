import AppKit
import ImageIO
import UniformTypeIdentifiers

enum Slot: String, CaseIterable {
    case idle, working, waiting, permission, answer, subagent, done, usage
}

typealias Pt = (CGFloat, CGFloat)

func rgbOf(_ h: String) -> (CGFloat, CGFloat, CGFloat) {
    var s = h
    if s.hasPrefix("#") { s.removeFirst() }
    let v = UInt32(s, radix: 16)!
    return (CGFloat((v >> 16) & 255) / 255, CGFloat((v >> 8) & 255) / 255, CGFloat(v & 255) / 255)
}

func C(_ h: String, _ a: CGFloat = 1) -> CGColor {
    let (r, g, b) = rgbOf(h)
    return CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func mixC(_ a: String, _ b: String, _ t: CGFloat) -> CGColor {
    let x = rgbOf(a), y = rgbOf(b)
    return CGColor(srgbRed: x.0 + (y.0 - x.0) * t, green: x.1 + (y.1 - x.1) * t, blue: x.2 + (y.2 - x.2) * t, alpha: 1)
}

func rr(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    let rad = min(r, min(w, h) / 2)
    return CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: rad, cornerHeight: rad, transform: nil)
}

func ov(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2), transform: nil)
}

func ci(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> CGPath { ov(cx, cy, r, r) }

func poly(_ pts: [Pt], close: Bool = true) -> CGPath {
    let p = CGMutablePath()
    guard let f = pts.first else { return p }
    p.move(to: CGPoint(x: f.0, y: f.1))
    for q in pts.dropFirst() { p.addLine(to: CGPoint(x: q.0, y: q.1)) }
    if close { p.closeSubpath() }
    return p
}

func arcPts(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ a0: CGFloat, _ a1: CGFloat, _ n: Int = 28) -> [Pt] {
    (0...n).map { i in
        let a = (a0 + (a1 - a0) * CGFloat(i) / CGFloat(n)) * .pi / 180
        return (cx + rx * cos(a), cy + ry * sin(a))
    }
}

func spiky(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ n: Int, _ amp: CGFloat, from: CGFloat = 0, to: CGFloat = 360) -> CGPath {
    var pts: [Pt] = []
    for i in 0..<(n * 2) {
        let a = (from + (to - from) * CGFloat(i) / CGFloat(n * 2 - 1)) * .pi / 180
        let k: CGFloat = i % 2 == 0 ? 1 : amp
        pts.append((cx + rx * k * cos(a), cy + ry * k * sin(a)))
    }
    return poly(pts)
}

final class Canvas {
    let ctx: CGContext
    let ink: CGColor
    let white = C("#FFFFFF", 0.97)

    init(ink: String) {
        self.ink = C(ink)
        ctx = CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: 512)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
    }

    var image: CGImage { ctx.makeImage()! }

    func sh(_ p: CGPath, _ fill: CGColor?, _ stroke: CGColor? = nil, _ lw: CGFloat = 10) {
        if let f = fill { ctx.addPath(p); ctx.setFillColor(f); ctx.fillPath() }
        if let s = stroke { ctx.addPath(p); ctx.setStrokeColor(s); ctx.setLineWidth(lw); ctx.strokePath() }
    }

    func shi(_ p: CGPath, _ fill: CGColor?, _ lw: CGFloat = 10) { sh(p, fill, ink, lw) }

    func line(_ pts: [Pt], _ color: CGColor? = nil, _ lw: CGFloat = 8) {
        guard let f = pts.first else { return }
        ctx.beginPath()
        ctx.move(to: CGPoint(x: f.0, y: f.1))
        for q in pts.dropFirst() { ctx.addLine(to: CGPoint(x: q.0, y: q.1)) }
        ctx.setStrokeColor(color ?? ink)
        ctx.setLineWidth(lw)
        ctx.strokePath()
    }

    func bez(_ a: Pt, _ c1: Pt, _ c2: Pt, _ b: Pt, _ color: CGColor? = nil, _ lw: CGFloat = 8) {
        ctx.beginPath()
        ctx.move(to: CGPoint(x: a.0, y: a.1))
        ctx.addCurve(to: CGPoint(x: b.0, y: b.1), control1: CGPoint(x: c1.0, y: c1.1), control2: CGPoint(x: c2.0, y: c2.1))
        ctx.setStrokeColor(color ?? ink)
        ctx.setLineWidth(lw)
        ctx.strokePath()
    }

    func thick(_ pts: [Pt], fill: CGColor, _ lw: CGFloat) {
        line(pts, ink, lw + 12)
        line(pts, fill, lw)
    }

    func tf(_ cx: CGFloat, _ cy: CGFloat, rot: CGFloat = 0, sx: CGFloat = 1, sy: CGFloat = 1, dx: CGFloat = 0, dy: CGFloat = 0, _ body: () -> Void) {
        ctx.saveGState()
        ctx.translateBy(x: cx + dx, y: cy + dy)
        ctx.rotate(by: rot * .pi / 180)
        ctx.scaleBy(x: sx, y: sy)
        ctx.translateBy(x: -cx, y: -cy)
        body()
        ctx.restoreGState()
    }

    func clip(_ p: CGPath, _ body: () -> Void) {
        ctx.saveGState()
        ctx.addPath(p)
        ctx.clip()
        body()
        ctx.restoreGState()
    }

    func ground(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) {
        for i in 0..<7 {
            let k = 1.3 - 0.09 * CGFloat(i)
            sh(ov(cx, cy, rx * k, ry * k), C("#000000", 0.05))
        }
    }

    func text(_ s: String, _ cx: CGFloat, _ cy: CGFloat, _ size: CGFloat, _ color: CGColor? = nil) {
        let font = NSFont(name: "AppleSDGothicNeo-Bold", size: size) ?? NSFont.boldSystemFont(ofSize: size)
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor(cgColor: color ?? ink)!])
        let sz = a.size()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        a.draw(at: NSPoint(x: cx - sz.width / 2, y: cy - sz.height / 2))
        NSGraphicsContext.restoreGraphicsState()
    }

    func textWidth(_ s: String, _ size: CGFloat) -> CGFloat {
        let font = NSFont(name: "AppleSDGothicNeo-Bold", size: size) ?? NSFont.boldSystemFont(ofSize: size)
        return NSAttributedString(string: s, attributes: [.font: font]).size().width
    }

    func bubble(_ s: String) {
        var size: CGFloat = 40
        while textWidth(s, size) > 400 && size > 20 { size -= 2 }
        let w = textWidth(s, size) + 56
        let x = 256 - w / 2
        let body = rr(x, 14, w, 64, 32)
        let tail = poly([(238, 70), (256, 98), (276, 70)])
        sh(body, nil, ink, 12)
        sh(tail, nil, ink, 12)
        sh(body, white)
        sh(tail, white)
        text(s, 256, 47, size)
    }

    func chip(_ s: String, _ cx: CGFloat, _ cy: CGFloat, _ size: CGFloat, tail: Pt? = nil) {
        let w = textWidth(s, size) + 30
        let h = size + 24
        let body = rr(cx - w / 2, cy - h / 2, w, h, h / 2)
        sh(body, nil, ink, 10)
        var tp: CGPath? = nil
        if let t = tail {
            tp = poly([(cx - 10, cy + h / 2 - 4), t, (cx + 12, cy + h / 2 - 4)])
            sh(tp!, nil, ink, 10)
        }
        sh(body, white)
        if let tp = tp { sh(tp, white) }
        text(s, cx, cy, size)
    }

    func check(_ cx: CGFloat, _ cy: CGFloat, _ s: CGFloat, _ color: CGColor, _ lw: CGFloat = 14) {
        line([(cx - 0.5 * s, cy + 0.02 * s), (cx - 0.12 * s, cy + 0.4 * s), (cx + 0.55 * s, cy - 0.4 * s)], color, lw)
    }

    func cross(_ cx: CGFloat, _ cy: CGFloat, _ s: CGFloat, _ color: CGColor, _ lw: CGFloat = 10) {
        line([(cx - s / 2, cy - s / 2), (cx + s / 2, cy + s / 2)], color, lw)
        line([(cx + s / 2, cy - s / 2), (cx - s / 2, cy + s / 2)], color, lw)
    }

    func sparkle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ fill: CGColor, _ lw: CGFloat = 4) {
        let k = r * 0.28
        let p = poly([(cx, cy - r), (cx + k, cy - k), (cx + r, cy), (cx + k, cy + k), (cx, cy + r), (cx - k, cy + k), (cx - r, cy), (cx - k, cy - k)])
        sh(p, fill, ink, lw)
    }

    func drop(_ cx: CGFloat, _ cy: CGFloat, _ s: CGFloat, _ fill: CGColor) {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: cx, y: cy - s * 1.4))
        p.addCurve(to: CGPoint(x: cx, y: cy + s), control1: CGPoint(x: cx + s * 1.1, y: cy - s * 0.2), control2: CGPoint(x: cx + s * 1.1, y: cy + s))
        p.addCurve(to: CGPoint(x: cx, y: cy - s * 1.4), control1: CGPoint(x: cx - s * 1.1, y: cy + s), control2: CGPoint(x: cx - s * 1.1, y: cy - s * 0.2))
        sh(p, fill, ink, 4)
    }

    func hourglass(_ cx: CGFloat, _ cy: CGFloat, _ s: CGFloat, _ sand: CGColor, _ glass: CGColor) {
        let top = poly([(cx - 22 * s, cy - 34 * s), (cx + 22 * s, cy - 34 * s), (cx + 3 * s, cy), (cx - 3 * s, cy)])
        let bot = poly([(cx - 3 * s, cy), (cx + 3 * s, cy), (cx + 22 * s, cy + 34 * s), (cx - 22 * s, cy + 34 * s)])
        sh(top, glass, ink, 6)
        sh(bot, glass, ink, 6)
        sh(poly([(cx - 12 * s, cy - 26 * s), (cx + 12 * s, cy - 26 * s), (cx, cy - 6 * s)]), sand)
        sh(poly([(cx - 17 * s, cy + 30 * s), (cx + 17 * s, cy + 30 * s), (cx, cy + 12 * s)]), sand)
        line([(cx - 28 * s, cy - 36 * s), (cx + 28 * s, cy - 36 * s)], ink, 8)
        line([(cx - 28 * s, cy + 36 * s), (cx + 28 * s, cy + 36 * s)], ink, 8)
    }

    enum Eye { case open, big, closed, happy, half, x }

    func eye(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ mode: Eye, _ color: CGColor? = nil, look: Pt = (0, 0)) {
        let col = color ?? ink
        switch mode {
        case .open:
            sh(ci(x + look.0, y + look.1, r), col)
            sh(ci(x + look.0 + r * 0.3, y + look.1 - r * 0.32, r * 0.32), C("#FFFFFF"))
        case .big:
            sh(ci(x, y, r * 1.35), C("#FFFFFF"), col, 5)
            sh(ci(x + look.0, y + look.1, r * 0.75), col)
            sh(ci(x + look.0 + r * 0.25, y + look.1 - r * 0.25, r * 0.25), C("#FFFFFF"))
        case .closed:
            line(arcPts(x, y - r * 0.5, r * 1.1, r * 0.9, 20, 160, 12), col, r * 0.5)
        case .happy:
            line(arcPts(x, y + r * 0.6, r * 1.1, r * 1.0, 205, 335, 12), col, r * 0.5)
        case .half:
            sh(ov(x, y + r * 0.2, r, r * 0.6), col)
            line([(x - r * 1.2, y - r * 0.4), (x + r * 1.2, y - r * 0.4)], col, r * 0.4)
        case .x:
            cross(x, y, r * 1.6, col, r * 0.5)
        }
    }

    enum Mouth { case smile, flat, o, big, wavy, none }

    func mouth(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ kind: Mouth, _ color: CGColor? = nil, fill: CGColor? = nil) {
        let col = color ?? ink
        switch kind {
        case .smile: line(arcPts(x, y - w * 0.25, w / 2, w * 0.4, 30, 150, 12), col, 7)
        case .flat: line([(x - w / 2, y), (x + w / 2, y)], col, 7)
        case .o: sh(ov(x, y, w * 0.22, w * 0.28), fill ?? col, col, 5)
        case .big:
            let p = CGMutablePath()
            for (i, q) in arcPts(x, y - w * 0.15, w / 2, w * 0.6, 0, 180, 16).enumerated() {
                if i == 0 { p.move(to: CGPoint(x: q.0, y: q.1)) } else { p.addLine(to: CGPoint(x: q.0, y: q.1)) }
            }
            p.closeSubpath()
            sh(p, fill ?? col, col, 6)
        case .wavy:
            var pts: [Pt] = []
            for i in 0...12 { pts.append((x - w / 2 + w * CGFloat(i) / 12, y + sin(CGFloat(i) * .pi / 1.5) * 5)) }
            line(pts, col, 6)
        case .none: break
        }
    }

    func cheek(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: CGColor) {
        sh(ov(x, y, r, r * 0.62), color)
    }
}

func downscale(_ img: CGImage, _ side: Int) -> CGImage {
    let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    c.draw(img, in: CGRect(x: 0, y: 0, width: side, height: side))
    return c.makeImage()!
}

func writePNG(_ img: CGImage, _ url: URL) {
    let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil)
    CGImageDestinationFinalize(d)
}

func writeAPNG(_ imgs: [CGImage], delay: Double, _ url: URL) {
    let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, imgs.count, nil)!
    CGImageDestinationSetProperties(d, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]] as CFDictionary)
    for i in imgs {
        CGImageDestinationAddImage(d, i, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: delay]] as CFDictionary)
    }
    CGImageDestinationFinalize(d)
}

struct SkinDef {
    let id: String
    let name: String
    let desc: String
    let tags: [String]
    let ink: String
    let accent: String
    let texts: [Slot: String]
    let frames: [Slot: Int]
    let delay: [Slot: Double]
    let motion: [Slot: (String, Double, Double)]
    let palette: [String]
    let draw: (Canvas, Slot, Int) -> Void
}
