import AppKit

/// 펫, 말풍선, 목록 패널의 배치 계산. 모두 펫 크기 배율 `k = 한 변 / 80`에 비례한다.
enum PetLayout {
    /// 말풍선과 목록 패널이 그림자용으로 두른 바깥 여백.
    static let bubblePad: CGFloat = 12
    static let bubbleTail: CGFloat = 8
    static let screenInset: CGFloat = 4

    static func scale(_ side: CGFloat) -> CGFloat { side / PetSize.reference }

    /// 배지가 80pt일 때 크기보다 커질 수 있는 최대 배율.
    static let badgeScaleCap: CGFloat = 2

    /// 배지 크기 배율. 펫 크기에 비례해 커지고 `badgeScaleCap`을 넘지 않는다.
    static func badgeScale(_ side: CGFloat) -> CGFloat { min(badgeScaleCap, 0.6 + 0.4 * scale(side)) }

    /// 대기 수 배지의 오른쪽 끝이 펫 오른쪽 끝에서 안쪽으로 들어간 거리와 위쪽 끝이 펫 위쪽 끝에서 내려온 거리.
    /// 80pt에서의 배지 중심 위치(오른쪽 위 귀 옆)를 크기가 바뀌어도 같은 비율로 유지한다.
    static func waitingBadgeInset(side: CGFloat) -> (right: CGFloat, top: CGFloat) {
        let k = scale(side)
        let s = badgeScale(side)
        return (max(2 * k, 12 * k - 10 * s), max(6 * k, 16 * k - 10 * s))
    }

    /// 작업 수 배지의 왼쪽 끝이 펫 왼쪽 끝에서 들어간 거리와 아래쪽 끝이 펫 아래쪽 끝에서 올라간 거리.
    static func workingBadgeInset(side: CGFloat) -> (left: CGFloat, bottom: CGFloat) {
        let k = scale(side)
        let s = badgeScale(side)
        return (max(0, 15.5 * (k - s)), max(2 * k, 9 * k - 7 * s))
    }

    /// 대기 수 배지가 차지하는 영역(두 자리 수 기준 상한). 펫 오른쪽 위에 놓인다.
    static func waitingBadgeRect(pet: NSRect) -> NSRect {
        let s = badgeScale(pet.width)
        let inset = waitingBadgeInset(side: pet.width)
        let w = 26 * s
        let h = 20 * s
        return NSRect(x: pet.maxX - inset.right - w, y: pet.maxY - inset.top - h, width: w, height: h)
    }

    /// 작업 수 배지가 차지하는 영역(두 자리 수 기준 상한). 펫 왼쪽 아래에 놓인다.
    static func workingBadgeRect(pet: NSRect) -> NSRect {
        let s = badgeScale(pet.width)
        let inset = workingBadgeInset(side: pet.width)
        return NSRect(x: pet.minX + inset.left, y: pet.minY + inset.bottom, width: 34 * s, height: 14 * s)
    }

    /// 펫을 둘러싼 패널이 화면 안에 들어오도록 원점을 보정한다.
    static func clampedOrigin(_ origin: NSPoint, side: CGFloat, in vf: NSRect) -> NSPoint {
        NSPoint(x: min(max(origin.x, vf.minX), max(vf.minX, vf.maxX - side)),
                y: min(max(origin.y, vf.minY), max(vf.minY, vf.maxY - side)))
    }

    /// 화면(보이는 영역)에 통째로 들어가는 가장 큰 펫 한 변.
    static func fitSide(in vf: NSRect) -> Int {
        Int(min(vf.width, vf.height).rounded(.down))
    }

    /// 크기를 바꿀 때 발 아래 가운데를 고정한 새 펫 프레임. 화면 밖으로 나가면 안으로 들여온다.
    static func resizedPetFrame(old: NSRect, side: CGFloat, in vf: NSRect) -> NSRect {
        let origin = clampedOrigin(NSPoint(x: old.midX - side / 2, y: old.minY), side: side, in: vf)
        return NSRect(origin: origin, size: NSSize(width: side, height: side))
    }

    /// 말풍선 패널 프레임. 위에 들어가면 위에, 아니면 아래에 두고 화면 안으로 자른다.
    /// 꼬리 끝이 펫 머리 위쪽 가까이에 닿고 몸통은 배지를 가리지 않는다.
    static func bubbleFrame(pet: NSRect, vf: NSRect, size: NSSize) -> (frame: NSRect, tailOnBottom: Bool) {
        let k = scale(pet.width)
        let overlapAbove = bubblePad + 6 * k
        let overlapBelow = bubblePad + min(6 * k, 8 + 2 * k)
        let aboveY = pet.maxY - overlapAbove
        let belowY = pet.minY - size.height + overlapBelow
        let fitsAbove = aboveY + size.height <= vf.maxY + bubblePad - screenInset
        let fitsBelow = belowY >= vf.minY - bubblePad + screenInset
        let above: Bool
        if fitsAbove { above = true }
        else if fitsBelow { above = false }
        else { above = vf.maxY - pet.maxY >= pet.minY - vf.minY }
        var x = pet.midX - size.width / 2
        x = min(max(x, vf.minX + screenInset), max(vf.minX + screenInset, vf.maxX - size.width - screenInset))
        var y = above ? aboveY : belowY
        y = min(max(y, vf.minY - bubblePad + screenInset), max(vf.minY, vf.maxY - size.height + bubblePad - screenInset))
        return (NSRect(x: x, y: y, width: size.width, height: size.height), above)
    }

    /// 목록 패널 프레임. 펫이 화면 아래쪽 절반이면 위로, 위쪽 절반이면 아래로 펼친다.
    /// 목록 본문은 위쪽일 때 대기 배지 위쪽 끝, 아래쪽일 때 작업 배지 위쪽 끝에서 시작한다.
    static func listFrame(pet: NSRect, vf: NSRect, size: NSSize, margin m: CGFloat) -> NSRect {
        let k = scale(pet.width)
        var f = NSRect(origin: .zero, size: size)
        let wantAbove = pet.midY < vf.midY
        let inset = wantAbove ? 6 * k : 2 * k
        f.origin.y = wantAbove ? pet.maxY - inset - m : pet.minY + inset + m - f.height
        if pet.midX > vf.midX {
            f.origin.x = pet.maxX - f.width + m - 6
        } else {
            f.origin.x = pet.minX - m + 6
        }
        f.origin.x = min(max(f.origin.x, vf.minX - m + 4), vf.maxX - f.width + m - 4)
        f.origin.y = min(max(f.origin.y, vf.minY - m + 4), vf.maxY - f.height + m - 4)
        return f
    }

    /// 말풍선 본문(그림자 여백과 꼬리를 뺀 사각형).
    static func bubbleBody(_ frame: NSRect, tailOnBottom: Bool) -> NSRect {
        var r = frame.insetBy(dx: bubblePad, dy: bubblePad)
        if tailOnBottom { r.origin.y += bubbleTail }
        r.size.height -= bubbleTail
        return r
    }

    /// 목록 본문(그림자 여백을 뺀 사각형).
    static func listBody(_ frame: NSRect, margin m: CGFloat) -> NSRect {
        frame.insetBy(dx: m, dy: m)
    }
}

/// 배치 점검 명령(`--check-layout`). 가상 화면에서 크기와 위치별로 겹침과 화면 이탈을 계산해 출력한다.
enum PetLayoutCheck {
    static func run() -> Int32 {
        let vf = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let bubbleSize = NSSize(width: BubbleView.width + BubbleView.margin * 2, height: 96)
        let listSize = NSSize(width: ListMetrics.width + ListMetrics.margin * 2, height: 420)
        var failures = 0
        func inside(_ r: NSRect, pad: CGFloat = 0) -> Bool {
            r.minX >= vf.minX - pad - 0.01 && r.maxX <= vf.maxX + pad + 0.01 && r.minY >= vf.minY - pad - 0.01 && r.maxY <= vf.maxY + pad + 0.01
        }
        let spots: [(String, NSPoint)] = [
            ("우하단", NSPoint(x: 1440, y: 0)), ("좌상단", NSPoint(x: 0, y: 875)),
            ("좌하단", NSPoint(x: 0, y: 0)), ("우상단", NSPoint(x: 1440, y: 875)), ("중앙", NSPoint(x: 720, y: 437))
        ]
        for side in [48, 80, 104, 200, 320, 640] {
            for (name, corner) in spots {
                let s = CGFloat(side)
                var seed = NSRect(x: corner.x - s, y: corner.y - s, width: s, height: s)
                if name == "중앙" { seed = NSRect(x: 720 - s / 2, y: 437, width: s, height: s) }
                let pet = PetLayout.resizedPetFrame(old: seed, side: s, in: vf)
                let b = PetLayout.bubbleFrame(pet: pet, vf: vf, size: bubbleSize)
                let body = PetLayout.bubbleBody(b.frame, tailOnBottom: b.tailOnBottom)
                let l = PetLayout.listFrame(pet: pet, vf: vf, size: listSize, margin: ListMetrics.margin)
                let lbody = PetLayout.listBody(l, margin: ListMetrics.margin)
                let waiting = PetLayout.waitingBadgeRect(pet: pet)
                let working = PetLayout.workingBadgeRect(pet: pet)
                let petIn = inside(pet)
                let bubbleIn = inside(body)
                let listIn = inside(lbody)
                let bubbleRoom = max(vf.maxY - pet.maxY, pet.minY - vf.minY) >= bubbleSize.height
                let listRoom = max(vf.maxY - pet.maxY, pet.minY - vf.minY) >= listSize.height
                let bubbleHits = bubbleRoom && (body.intersects(waiting) || body.intersects(working))
                let listHits = listRoom && (lbody.intersects(waiting) || lbody.intersects(working))
                let ok = petIn && bubbleIn && listIn && !bubbleHits && !listHits
                if !ok { failures += 1 }
                print("\(ok ? "OK  " : "FAIL") \(side)pt \(name) 펫화면안=\(petIn) 말풍선화면안=\(bubbleIn)(\(b.tailOnBottom ? "위" : "아래")) 목록화면안=\(listIn) 말풍선배지겹침=\(bubbleHits) 목록배지겹침=\(listHits) 펫옆공간 말풍선=\(bubbleRoom) 목록=\(listRoom)")
            }
        }
        print("실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}

/// 큰 펫에서 미리 그려 둘 프레임의 메모리 상한. 한 변 픽셀과 프레임 수를 함께 제한한다.
enum FrameBudget {
    /// 프레임 한 장의 한 변 최대 픽셀. 이보다 크게 보여야 하면 레이어가 늘여 그린다.
    static let maxPixel: CGFloat = 768
    /// 애니메이션 하나의 프레임 총 바이트 상한.
    static let bytes = 80 * 1024 * 1024
    static let minFrames = 12
    /// 한 변이 이 픽셀 이하일 때만 세 상태의 프레임을 함께 보관한다. 더 크면 보이는 상태 하나만 둔다.
    static let keepAllStatesPixel = 400

    static func renderScale(side: CGFloat, scale: CGFloat) -> CGFloat {
        min(scale, maxPixel / max(1, side))
    }

    /// 한 변이 `px`인 프레임을 상한 안에서 둘 수 있는 장 수.
    static func limit(px: Int) -> Int {
        max(minFrames, bytes / max(1, px * px * 4))
    }
}
