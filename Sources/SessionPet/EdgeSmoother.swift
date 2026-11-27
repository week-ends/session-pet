import CoreGraphics
import Foundation

/// 표시용 이미지의 알파 가장자리를 부드럽게 한다. 알파 채널만 가로·세로 필터로 흐리게 하고 원래 불투명했던 픽셀의 색은 그대로 둔다.
/// 새로 반투명이 되는 바깥 픽셀의 색은 이웃 색의 가중 평균이다. 원본 파일은 건드리지 않고 표시용 복사본만 만든다.
/// 강도(`radius`)는 0~3픽셀이다. 0이면 원본 그대로이고, 1이면 [1 4 6 4 1] 필터이며, 그 밖의 값은 표준편차가 `radius`인 가우시안 필터다.
enum EdgeSmoother {
    static let maxRadius = 3.0
    static let defaultRadius = 1.0

    /// 한 방향 필터 가중치. 가운데가 `radius`에 따라 넓어지며, 합이 0보다 크다.
    static func kernel(radius: Double) -> [Int] {
        let r = min(maxRadius, max(0, radius))
        if r <= 0 { return [1] }
        if abs(r - defaultRadius) < 1e-9 { return [1, 4, 6, 4, 1] }
        let half = Int((2 * r).rounded(.up))
        let raw = (-half...half).map { exp(-Double($0 * $0) / (2 * r * r)) }
        let total = raw.reduce(0, +)
        return raw.map { max(1, Int((($0 / total) * 1024).rounded())) }
    }

    /// 가장자리를 부드럽게 한 새 이미지. `radius`가 0이면 원본을 그대로 돌려준다. 픽셀을 읽지 못하면 nil.
    static func smooth(_ image: CGImage, radius: Double = defaultRadius) -> CGImage? {
        guard radius > 0 else { return image }
        guard var buffer = RGBABuffer(image) else { return nil }
        smooth(&buffer, radius: radius)
        return buffer.cgImage()
    }

    static func smooth(_ b: inout RGBABuffer, radius: Double = defaultRadius) {
        let w = b.width
        let h = b.height
        guard w > 0, h > 0, radius > 0 else { return }
        let weights = kernel(radius: radius)
        let reach = weights.count / 2
        let weightSum = weights.reduce(0, +)
        let count = w * h
        let src = b.pixels
        var horizontal = [Int](repeating: 0, count: count * 4)
        var blurred = [Int](repeating: 0, count: count * 4)
        src.withUnsafeBufferPointer { s in
            for y in 0..<h {
                for x in 0..<w {
                    var acc0 = 0, acc1 = 0, acc2 = 0, acc3 = 0
                    for k in 0..<weights.count {
                        let xx = x + k - reach
                        guard xx >= 0, xx < w else { continue }
                        let i = (y * w + xx) * 4
                        let wt = weights[k]
                        acc0 += Int(s[i]) * wt
                        acc1 += Int(s[i + 1]) * wt
                        acc2 += Int(s[i + 2]) * wt
                        acc3 += Int(s[i + 3]) * wt
                    }
                    let o = (y * w + x) * 4
                    horizontal[o] = acc0
                    horizontal[o + 1] = acc1
                    horizontal[o + 2] = acc2
                    horizontal[o + 3] = acc3
                }
            }
        }
        for y in 0..<h {
            for x in 0..<w {
                var acc0 = 0, acc1 = 0, acc2 = 0, acc3 = 0
                for k in 0..<weights.count {
                    let yy = y + k - reach
                    guard yy >= 0, yy < h else { continue }
                    let i = (yy * w + x) * 4
                    let wt = weights[k]
                    acc0 += horizontal[i] * wt
                    acc1 += horizontal[i + 1] * wt
                    acc2 += horizontal[i + 2] * wt
                    acc3 += horizontal[i + 3] * wt
                }
                let o = (y * w + x) * 4
                blurred[o] = acc0
                blurred[o + 1] = acc1
                blurred[o + 2] = acc2
                blurred[o + 3] = acc3
            }
        }
        let scale = weightSum * weightSum
        for i in 0..<count {
            let o = i * 4
            let newAlpha = min(255, (blurred[o + 3] + scale / 2) / scale)
            let oldAlpha = Int(src[o + 3])
            if oldAlpha == newAlpha && oldAlpha == 255 { continue }
            if oldAlpha > 0 {
                let a = min(newAlpha, 255)
                for c in 0..<3 {
                    let straight = min(255, Int(src[o + c]) * 255 / oldAlpha)
                    b.pixels[o + c] = UInt8(min(a, (straight * a + 127) / 255))
                }
                b.pixels[o + 3] = UInt8(a)
            } else if newAlpha > 0 {
                for c in 0..<3 {
                    b.pixels[o + c] = UInt8(min(newAlpha, (blurred[o + c] + scale / 2) / scale))
                }
                b.pixels[o + 3] = UInt8(newAlpha)
            }
        }
    }
}
