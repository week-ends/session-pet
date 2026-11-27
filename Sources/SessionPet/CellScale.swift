import AppKit
import CoreGraphics
import ImageIO

/// 칸 이미지를 펫 캔버스에 맞추는 방식. skin.json의 `scaleMode`이고 비어 있으면 `height`다.
enum SkinScaleMode: String, CaseIterable, Codable, Hashable, Sendable {
    /// 칸마다 이미지 전체를 상자에 꽉 맞춘다. 2.4.1까지의 방식이다.
    case fit
    /// 칸 이미지의 불투명 영역 높이를 유휴 칸에 맞춘다. 가로가 넓은 칸은 허용 폭을 넘을 때만 줄인다.
    case height
}

extension SkinManifest {
    var resolvedScaleMode: SkinScaleMode { scaleMode ?? .height }
}

/// 이미지 한 장의 가로세로비(가로 나누기 세로)와 불투명 영역.
struct CellSubject: Equatable, Sendable {
    var aspect: Double
    var bounds: AlphaBounds

    /// 불투명 영역의 가로세로비.
    var subjectAspect: Double { bounds.height > 0 ? aspect * bounds.width / bounds.height : 0 }
}

/// 칸 이미지가 놓이는 자리. 값은 펫 한 변을 80으로 본 단위이고 크기 100%일 때다.
struct CellFrame: Equatable, Sendable {
    /// 종전 방식에서 이미지 전체를 맞추는 상자의 가로.
    var boxWidth: Double
    /// 종전 방식에서 이미지 전체를 맞추는 상자의 세로.
    var boxHeight: Double
    /// 종전 방식에서 이미지 아래 변이 놓이는 높이. 캔버스 아래에서 잰다.
    var baseline: Double
    /// 불투명 영역 가로 폭의 상한. 펫 창 안에 들어오는 폭이다.
    var allowance: Double

    /// 정지 이미지와 움직임을 입히는 GIF·APNG. 상자 66×62, 바닥선 9다.
    /// 허용 폭 76은 통통 움직임으로 가로가 5% 늘어나도 펫 창(80) 안에 드는 폭이다.
    static func still(scale m: Double) -> CellFrame {
        CellFrame(boxWidth: 66 * m, boxHeight: 62 * m, baseline: 9, allowance: max(66 * m, 76))
    }

    /// 움직임 없이 원본 프레임을 그대로 쓰는 GIF·APNG. 캔버스 전체가 상자다.
    static func full(scale m: Double) -> CellFrame {
        let side = 80 * m
        return CellFrame(boxWidth: side, boxHeight: side, baseline: side <= 80 ? 0 : (80 - side) / 2, allowance: max(side, 80))
    }
}

/// 기준 칸(유휴) 불투명 영역이 종전 방식으로 보이는 크기와 자리. 80 단위다.
struct CellReference: Equatable, Sendable {
    var height: Double
    var width: Double
    /// 캔버스 아래에서 잰 불투명 영역 아래 변.
    var bottom: Double
}

/// 종전 방식 결과에 곱할 배율과 옮길 거리. 거리는 80 단위이고 크기 100%일 때 값이다.
struct CellPlacement: Equatable, Sendable {
    var scale: Double
    var dx: Double
    var dy: Double

    static let identity = CellPlacement(scale: 1, dx: 0, dy: 0)
}

/// 칸 사이 크기 차가 큰 칸 하나.
struct CellWarning: Equatable, Sendable {
    var slot: SkinSlot
    /// 종전 방식으로 보이는 불투명 영역 높이를 유휴 칸 값으로 나눈 비.
    var heightRatio: Double
    /// 불투명 영역의 가로세로비.
    var aspect: Double
}

/// 칸 이미지의 표시 크기를 인물(불투명 영역) 높이 기준으로 맞춘다.
enum CellScale {
    /// 유휴 칸과 높이 차가 이 비율 이내면 종전 방식 그대로 둔다. 자세 차이로 생기는 작은 차를 지키기 위해서다.
    static let tolerance = 0.15
    /// 가로가 넓은 칸의 불투명 영역 폭 상한. 유휴 칸 불투명 영역 폭의 배수다.
    static let widthFactor = 2.0
    /// 만드는 쪽 경고 기준. 유휴 칸과 높이 차 비율.
    static let warnHeight = 0.4
    /// 만드는 쪽 경고 기준. 불투명 영역 가로세로비.
    static let warnAspect = 2.5
    /// 여러 명을 합친 칸에 권하는 가로세로비 상한.
    static let composeAspect = 1.8

    /// 종전 방식으로 맞춘 이미지 전체 높이.
    static func fitHeight(aspect: Double, frame: CellFrame) -> Double {
        guard aspect > 0 else { return 0 }
        return min(frame.boxHeight, frame.boxWidth / aspect)
    }

    /// 종전 방식으로 보이는 불투명 영역 높이.
    static func fitSubjectHeight(_ s: CellSubject, frame: CellFrame) -> Double {
        s.bounds.height * fitHeight(aspect: s.aspect, frame: frame)
    }

    static func reference(_ s: CellSubject, frame: CellFrame) -> CellReference {
        let h = fitHeight(aspect: s.aspect, frame: frame)
        return CellReference(height: s.bounds.height * h, width: s.bounds.width * s.aspect * h, bottom: frame.baseline + (1 - s.bounds.maxY) * h)
    }

    /// 인물 높이 기준 배치. 불투명 영역 높이를 기준 칸과 같게 하고 아래 변을 기준 칸 아래 변에 맞춘다.
    /// 높이 차가 `tolerance` 이내면 종전 그대로다. 폭이 `widthFactor`배 기준 폭과 허용 폭 중 작은 값을 넘으면 그 폭까지만 키운다.
    /// 그래도 종전 방식보다 좁게 줄이지는 않는다. 불투명 영역이 허용 폭 밖으로 나가면 가로로 옮겨 들인다.
    static func placement(_ s: CellSubject, frame: CellFrame, reference ref: CellReference, flip: Bool) -> CellPlacement {
        let h0 = fitHeight(aspect: s.aspect, frame: frame)
        let subH0 = s.bounds.height * h0
        guard subH0 > 0, ref.height > 0, s.bounds.width > 0 else { return .identity }
        if abs(subH0 / ref.height - 1) <= tolerance { return .identity }
        let unitWidth = s.bounds.width * s.aspect
        let cap = min(frame.allowance, max(widthFactor * ref.width, unitWidth * h0))
        var h = ref.height / s.bounds.height
        if unitWidth * h > cap { h = cap / unitWidth }
        let w = s.aspect * h
        let dy = ref.bottom - (1 - s.bounds.maxY) * h - frame.baseline
        var lo = (s.bounds.minX - 0.5) * w
        var hi = (s.bounds.maxX - 0.5) * w
        if flip { (lo, hi) = (-hi, -lo) }
        let half = frame.allowance / 2
        var dx = 0.0
        if lo < -half { dx = -half - lo } else if hi > half { dx = half - hi }
        return CellPlacement(scale: h / h0, dx: dx, dy: dy)
    }

    /// 배치를 적용한 뒤 불투명 영역 높이.
    static func shownSubjectHeight(_ s: CellSubject, frame: CellFrame, placement p: CellPlacement) -> Double {
        fitSubjectHeight(s, frame: frame) * p.scale
    }

    /// 경고할 칸인지. 유휴 칸과 높이 차가 `warnHeight`를 넘거나 가로세로비가 `warnAspect`를 넘으면 true.
    static func warns(heightRatio: Double, aspect: Double) -> Bool {
        abs(heightRatio - 1) > warnHeight || aspect > warnAspect
    }

    private struct Entry {
        let value: CellSubject?
    }

    private static let lock = NSLock()
    private static var cache: [String: Entry] = [:]
    private static let cacheLimit = 256

    /// 파일 첫 프레임의 가로세로비와 불투명 영역. `image`가 있으면 그 그림으로 계산한다. 파일이 바뀌지 않으면 한 번만 계산한다.
    static func subject(of url: URL, image: CGImage? = nil) -> CellSubject? {
        let key = AccessoryBounds.key(for: url)
        lock.lock()
        let hit = cache[key]
        lock.unlock()
        if let hit { return hit.value }
        var value: CellSubject?
        if let img = image ?? firstImage(url), img.width > 0, img.height > 0, let b = AccessoryBounds.bounds(key: key, image: img) {
            value = CellSubject(aspect: Double(img.width) / Double(img.height), bounds: b)
        }
        lock.lock()
        if cache.count >= cacheLimit { cache.removeAll() }
        cache[key] = Entry(value: value)
        lock.unlock()
        return value
    }

    private static func firstImage(_ url: URL) -> CGImage? {
        if GifDecoder.frameCount(url) > 1 { return GifDecoder.rawFrames(url: url, keep: 1)?.frames.first }
        return SkinImageKit.loadStill(url)
    }

    /// 그 칸을 그릴 때 크기를 재는 파일과 놓이는 자리. `SkinAnimator`와 같은 규칙으로 고른다. 그릴 파일이 없으면 nil.
    static func lead(info: SkinInfo, slot: SkinSlot) -> (url: URL, frame: CellFrame, style: ResolvedStyle)? {
        guard let styleSlot = info.styleSlot(for: slot) else { return nil }
        let files = info.resolvedFiles(for: slot)
        guard let first = files.first else { return nil }
        let m = Double(info.manifest.clampedScale)
        if let moving = files.first(where: { GifDecoder.frameCount($0) > 1 }) {
            let style = ResolvedStyle(slot: styleSlot, manifest: info.manifest, animated: true)
            let full = style.motion == .none && !style.halo && !style.shadow
            return (moving, full ? .full(scale: m) : .still(scale: m), style)
        }
        let own = info.manifest.slots?[styleSlot.key]?.playback ?? info.manifest.style?.playback
        let style = ResolvedStyle(slot: styleSlot, manifest: info.manifest, animated: files.count > 1 && own == .frames)
        return (first, .still(scale: m), style)
    }

    /// 스킨 설정에 따라 그 칸에 쓸 배치. 종전 방식이거나 기준 칸을 읽지 못하면 그대로 둔다.
    static func placement(info: SkinInfo, lead url: URL, image: CGImage?, frame: CellFrame, flip: Bool) -> CellPlacement {
        guard info.manifest.resolvedScaleMode == .height, let ref = lead(info: info, slot: .idle) else { return .identity }
        if ref.url == url && ref.frame == frame { return .identity }
        guard let refSubject = subject(of: ref.url), let own = subject(of: url, image: image) else { return .identity }
        return placement(own, frame: frame, reference: reference(refSubject, frame: ref.frame), flip: flip)
    }

    /// 칸을 움직임 없이 그렸을 때 캔버스 아래 변에서 불투명 영역 아래 변까지의 거리. 펫 한 변을 80으로 본 단위다.
    /// 스킨 설정의 맞춤 방식, 크기, 세로 위치를 반영하고 회전과 움직임은 반영하지 않는다. 그릴 이미지가 없으면 nil.
    static func restingBottomInset(info: SkinInfo, slot: SkinSlot) -> Double? {
        guard let lead = lead(info: info, slot: slot), let s = subject(of: lead.url) else { return nil }
        let p = placement(info: info, lead: lead.url, image: nil, frame: lead.frame, flip: lead.style.flip)
        let size = lead.style.size / 100
        let h = fitHeight(aspect: s.aspect, frame: lead.frame) * p.scale * size
        return lead.frame.baseline + lead.style.offsetY + p.dy * size + (1 - s.bounds.maxY) * h
    }

    /// `restingBottomInset`을 펫 한 변 `side`(pt)에 맞춘 값.
    static func restingBottomInset(info: SkinInfo, slot: SkinSlot, side: CGFloat) -> CGFloat? {
        restingBottomInset(info: info, slot: slot).map { CGFloat($0) * side / 80 }
    }

    /// 칸 사이 크기 차가 큰 칸 목록. 유휴 칸 기준으로 종전 방식 표시 높이를 비교한다. 이미지를 직접 넣은 칸만 본다.
    static func warnings(info: SkinInfo) -> [CellWarning] {
        guard let ref = lead(info: info, slot: .idle), let refSubject = subject(of: ref.url) else { return [] }
        let refHeight = fitSubjectHeight(refSubject, frame: ref.frame)
        guard refHeight > 0 else { return [] }
        var out: [CellWarning] = []
        for slot in SkinSlot.allCases where !info.files(for: slot).isEmpty {
            guard let lead = lead(info: info, slot: slot), let s = subject(of: lead.url) else { continue }
            let ratio = fitSubjectHeight(s, frame: lead.frame) / refHeight
            if warns(heightRatio: ratio, aspect: s.subjectAspect) {
                out.append(CellWarning(slot: slot, heightRatio: ratio, aspect: s.subjectAspect))
            }
        }
        return out
    }

    /// 경고 목록을 한 문단으로 쓴다. 비어 있으면 nil.
    static func warningText(_ list: [CellWarning]) -> String? {
        guard !list.isEmpty else { return nil }
        let items = list.map { w in
            "\(w.slot.label)(인물 높이 \(Int((w.heightRatio * 100).rounded()))%, 가로세로비 \(String(format: "%.1f", w.aspect)))"
        }.joined(separator: ", ")
        return "칸 사이 크기 차가 커요: \(items). 유휴 칸과 인물 높이가 40% 넘게 다르거나 가로세로비가 2.5를 넘으면 칸이 바뀔 때 펫 크기가 달라 보여요. 조정 패널의 \"크기\"로 칸마다 맞추거나, 여러 명을 합친 그림은 인물을 겹쳐 가로세로비 \(String(format: "%.1f", composeAspect)) 이하로 만들어 주세요."
    }
}

/// 칸이 바뀔 때 크기 차이가 크면 크기와 투명도를 함께 보간한다.
enum CellTransition {
    /// 앞뒤 칸 불투명 영역 넓이 비가 이 값 이상이면 보간한다.
    static let areaRatio = 1.3
    /// 보간 길이(초).
    static let duration = 0.25

    /// 새 그림이 시작할 배율. 앞 그림 불투명 영역 넓이에 맞춘 값이다. 동작을 줄였거나 넓이 비가 `areaRatio`보다 작으면 nil.
    static func startScale(from old: AlphaBounds?, to new: AlphaBounds?, reduced: Bool) -> CGFloat? {
        guard !reduced, let old, let new else { return nil }
        let a = old.width * old.height
        let b = new.width * new.height
        guard a > 0, b > 0, max(a, b) / min(a, b) >= areaRatio else { return nil }
        return CGFloat((a / b).squareRoot())
    }

    /// 시작 배율에서 1까지 감속하는 배율 표본. 시간은 0에서 1 사이 비율이다.
    /// 새 그림 레이어는 이 값으로, 앞 그림 레이어는 역수로 움직여 앞 그림이 제 크기를 지키게 한다.
    static func samples(from start: CGFloat, count: Int = 48) -> [(time: Double, scale: CGFloat)] {
        (0...count).map { i in
            let t = Double(i) / Double(count)
            let eased = 1 - pow(1 - t, 3)
            return (t, start + (1 - start) * CGFloat(eased))
        }
    }

    /// 불투명 영역 아래 가운데. 레이어 좌표이고 `flipped`면 y가 아래로 커진다.
    static func pivot(_ b: AlphaBounds, size: CGSize, flipped: Bool) -> CGPoint {
        CGPoint(x: CGFloat(b.minX + b.maxX) / 2 * size.width, y: (flipped ? CGFloat(b.maxY) : 1 - CGFloat(b.maxY)) * size.height)
    }

    /// `pivot`을 고정한 채 `scale`배 하는 레이어 변환. 레이어 앵커 포인트를 기준으로 계산한다.
    static func scaling(_ scale: CGFloat, pivot: CGPoint, size: CGSize, anchor: CGPoint) -> CATransform3D {
        let r = CGPoint(x: pivot.x - anchor.x * size.width, y: pivot.y - anchor.y * size.height)
        let t = CGAffineTransform(translationX: -r.x, y: -r.y)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: r.x, y: r.y))
        return CATransform3DMakeAffineTransform(t)
    }
}
