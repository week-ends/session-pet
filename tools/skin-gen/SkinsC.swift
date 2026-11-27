import AppKit


func batteryDraw(_ c: Canvas, s: CGFloat = 1, tx: CGFloat = 0, rot: CGFloat = 0, lit: [Bool], color: String,
                 eyes: Canvas.Eye = .open, look: Pt = (0, 0), mouth: Canvas.Mouth = .none, bigTerminal: Bool = false, eyeR: CGFloat = 12) {
    let ink = c.ink
    c.ground(256 + tx, 456, 120 * s, 14 * s)
    c.tf(256, 442, rot: rot, sx: s, sy: s, dx: tx) {
        if bigTerminal {
            c.sh(rr(214, 108, 84, 66, 12), ink, ink, 8)
            c.sh(rr(228, 118, 56, 12, 4), C("#475569"))
        } else {
            c.sh(rr(222, 136, 68, 40, 10), ink, ink, 8)
        }
        c.sh(rr(150, 170, 212, 272, 36), C("#F1F5F9"), ink, 10)
        for i in 0..<5 {
            let y = 190 + CGFloat(i) * 46
            let on = lit[i]
            c.sh(rr(172, y, 168, 38, 10), on ? C(color) : C("#E2E8F0"), ink, 5)
        }
        c.eye(212, 209, eyeR, eyes, look: look)
        c.eye(300, 209, eyeR, eyes, look: look)
        c.mouth(256, 262, 32, mouth)
    }
}

func levelLit(_ n: Int) -> [Bool] { (0..<5).map { (4 - $0) < n } }

func levelColor(_ n: Int) -> String { n >= 4 ? "#22C55E" : (n >= 2 ? "#FACC15" : "#EF4444") }

func bolt(_ c: Canvas, _ x: CGFloat, _ y: CGFloat, _ k: CGFloat) {
    let p = poly([(x + 8 * k, y - 50 * k), (x - 26 * k, y + 6 * k), (x - 2 * k, y + 6 * k), (x - 10 * k, y + 50 * k), (x + 26 * k, y - 8 * k), (x + 2 * k, y - 8 * k)])
    c.sh(p, C("#FACC15"), c.ink, 6)
}

func skinBattery() -> SkinDef {
    let yellow = C("#FACC15"), white = C("#FFFFFF")
    return SkinDef(
        id: "limit-battery", name: "한도 배터리", desc: "눈금 색으로 남은 한도를 보여 주는 배터리. 90% 경고에서는 빨간 눈금이 깜빡이며 자리비움을 알립니다.",
        tags: ["사물", "배터리", "한도"], ink: "#1E293B", accent: "#22C55E",
        texts: [.idle: "충전됨", .working: "전력 소모", .waiting: "대기전력", .permission: "연결해도?", .answer: "숨 고르기", .subagent: "병렬 가동", .done: "한 칸 충전", .usage: "자리비움"],
        frames: [.working: 4, .waiting: 2, .usage: 2], delay: [.working: 0.4, .waiting: 0.6, .usage: 0.45], motion: [:],
        palette: ["#1E293B", "#22C55E", "#FACC15", "#EF4444"]
    ) { c, s, f in
        switch s {
        case .idle:
            batteryDraw(c, lit: levelLit(5), color: "#22C55E", eyes: .closed, mouth: .smile)
        case .working:
            let lv = [4, 3, 2, 3][f]
            batteryDraw(c, lit: levelLit(lv), color: levelColor(lv), eyes: .open, look: (0, 3))
        case .waiting:
            var l = levelLit(3)
            if f == 1 { l[2] = false }
            batteryDraw(c, lit: l, color: "#FACC15", eyes: .half, mouth: .flat)
        case .permission:
            batteryDraw(c, lit: levelLit(4), color: "#22C55E", eyes: .open, mouth: .o, bigTerminal: true)
            c.line([(190, 118), (168, 96)], yellow, 8)
            c.line([(322, 118), (344, 96)], yellow, 8)
            c.line([(180, 144), (150, 142)], yellow, 8)
            c.line([(332, 144), (362, 142)], yellow, 8)
        case .answer:
            batteryDraw(c, lit: levelLit(3), color: "#FACC15", eyes: .half, mouth: .smile)
            bolt(c, 430, 300, 1.2)
            c.line([(396, 360), (396, 392)], c.ink, 7)
            c.line([(414, 360), (414, 392)], c.ink, 7)
        case .subagent:
            let lv = [3, 5, 4]
            for (i, dx) in [-140.0, 0.0, 140.0].enumerated() {
                batteryDraw(c, s: 0.5, tx: CGFloat(dx), lit: levelLit(lv[i]), color: levelColor(lv[i]), eyes: .open, eyeR: 13)
            }
            c.line([(116, 286), (116, 262), (396, 262), (396, 286)], c.ink, 7)
            c.line([(256, 286), (256, 262)], c.ink, 7)
        case .done:
            batteryDraw(c, lit: levelLit(5), color: "#22C55E", eyes: .happy, mouth: .big)
            bolt(c, 110, 240, 1.2)
            c.sparkle(410, 200, 26, yellow)
            c.sparkle(430, 320, 16, yellow)
            c.sparkle(100, 370, 14, white)
        case .usage:
            var l = levelLit(1)
            if f == 1 { l[4] = false }
            batteryDraw(c, lit: l, color: "#EF4444", eyes: .big, look: (0, -2), mouth: .wavy)
            c.drop(124, 250, 12, white)
            c.drop(396, 232, 12, white)
        }
    }
}


enum TipStyle { case ball, ring, cross }

func bugDraw(_ c: Canvas, s: CGFloat = 0.88, tx: CGFloat = 0, ty: CGFloat = 0, antL: Pt = (196, 66), antR: Pt = (316, 66),
             tipL: TipStyle = .ball, tipR: TipStyle = .ball, eyes: Canvas.Eye = .open, look: Pt = (0, 0),
             spots: [Bool]? = nil, checks: Bool = false, split: Bool = false, legs: Bool = true, shadow: Bool = true) {
    let red = C("#D62828"), cream = C("#F7E7CE"), dark = c.ink
    if shadow { c.ground(256 + tx, 458, 130 * s, 12 * s) }
    c.tf(256, 440, sx: s, sy: s, dx: tx, dy: ty) {
        func tip(_ p: Pt, _ st: TipStyle) {
            switch st {
            case .ball: c.sh(ci(p.0, p.1, 12), dark)
            case .ring: c.sh(ci(p.0, p.1, 20), nil, dark, 9)
            case .cross: c.cross(p.0, p.1, 34, dark, 9)
            }
        }
        c.bez((236, 140), (230, 110), (antL.0 + 20, antL.1 + 30), antL, dark, 7)
        c.bez((276, 140), (282, 110), (antR.0 - 20, antR.1 + 30), antR, dark, 7)
        tip(antL, tipL)
        tip(antR, tipR)
        if legs {
            for sg in [-1.0, 1.0] {
                let g = CGFloat(sg)
                c.line([(256 + g * 128, 320), (256 + g * 168, 336)], dark, 10)
                c.line([(256 + g * 134, 366), (256 + g * 176, 392)], dark, 10)
                c.line([(256 + g * 110, 408), (256 + g * 140, 438)], dark, 10)
            }
        }
        let body = ci(256, 305, 135)
        if split {
            c.sh(body, cream, dark, 10)
            let l = body.intersection(CGPath(rect: CGRect(x: 0, y: 0, width: 253, height: 512), transform: nil))
            let r = body.intersection(CGPath(rect: CGRect(x: 259, y: 0, width: 253, height: 512), transform: nil))
            c.tf(256, 430, rot: -13, dx: -16) {
                c.sh(l, red, dark, 10)
                if spots != nil { c.sh(ci(205, 262, 23), dark, nil) }
            }
            c.tf(256, 430, rot: 13, dx: 16) { c.sh(r, red, dark, 10) }
        } else {
            c.sh(body, red, dark, 10)
            c.line([(256, 240), (256, 440)], dark, 7)
        }
        let pts: [Pt] = [(205, 262), (307, 262), (256, 330), (180, 340), (332, 340), (222, 392), (290, 392)]
        for (i, p) in pts.enumerated() {
            if let m = spots, !m[i] { continue }
            if split { continue }
            c.sh(ci(p.0, p.1, 23), dark, nil)
            if checks { c.check(p.0, p.1, 28, cream, 6) }
        }
        c.sh(ov(256, 186, 80, 58), dark, nil)
        c.eye(228, 190, 12, eyes == .open ? .big : eyes, eyes == .open ? cream : cream, look: look)
        c.eye(284, 190, 12, eyes == .open ? .big : eyes, eyes == .open ? cream : cream, look: look)
    }
}

func leaf(_ c: Canvas) {
    c.sh(ov(256, 442, 215, 30), C("#6A994E"), c.ink, 7)
    c.line([(70, 442), (440, 442)], C("#F7E7CE"), 4)
}

func skinLadybug() -> SkinDef {
    let cream = C("#F7E7CE"), green = C("#6A994E"), red = C("#D62828")
    return SkinDef(
        id: "ladybug", name: "무당벌레", desc: "점 일곱 개로 버그를 사냥하는 무당벌레. 완료하면 점이 모두 체크 표시로 바뀝니다.",
        tags: ["동물", "곤충", "디버깅"], ink: "#1B1B1E", accent: "#D62828",
        texts: [.idle: "잎 위에서", .working: "버그 사냥", .waiting: "직접 짜?", .permission: "써도 될까", .answer: "탐색 중", .subagent: "수색대", .done: "버그 0", .usage: "점 다 썼다"],
        frames: [.working: 2, .waiting: 2, .answer: 2], delay: [.working: 0.5, .waiting: 0.4, .answer: 0.4], motion: [:],
        palette: ["#D62828", "#1B1B1E", "#F7E7CE", "#6A994E"]
    ) { c, s, f in
        switch s {
        case .idle:
            leaf(c)
            bugDraw(c, eyes: .open, shadow: false)
        case .working:
            leaf(c)
            c.sh(rr(318, 262, 168, 140, 12), cream, c.ink, 7)
            for (i, w) in [110.0, 80.0, 124.0, 64.0].enumerated() {
                let y = 288 + CGFloat(i) * 30
                c.line([(336, y), (336 + CGFloat(w), y)], i % 2 == 0 ? green : c.ink, 8)
            }
            let ay: CGFloat = f == 0 ? 262 : 322
            bugDraw(c, s: 0.82, tx: -92, antR: (396, ay), tipR: .ball, look: (4, 3), shadow: false)
            let wx = 256 + (396 - 256) * 0.82 - 92
            let wy = 440 + (ay - 440) * 0.82
            c.line([(wx, wy), (wx + 22, wy + 8)], c.ink, 8)
            c.sh(ci(wx + 54, wy + 16, 32), C("#F7E7CE", 0.55), c.ink, 8)
        case .waiting:
            leaf(c)
            c.line([(130, 340), (96, 270 + CGFloat(f) * 24)], c.ink, 10)
            c.line([(126, 290), (84, 226 - CGFloat(f) * 12)], c.ink, 10)
            c.line([(150, 244), (130, 180 + CGFloat(f) * 22)], c.ink, 10)
            c.line([(382, 340), (416, 270 + CGFloat(1 - f) * 24)], c.ink, 10)
            c.line([(386, 290), (428, 226 - CGFloat(1 - f) * 12)], c.ink, 10)
            c.line([(362, 244), (382, 180 + CGFloat(1 - f) * 22)], c.ink, 10)
            c.sh(ci(256, 296, 132), cream, c.ink, 10)
            for y in [250.0, 300.0, 350.0] { c.line(arcPts(256, CGFloat(y) - 150 + 150, 118 - abs(CGFloat(y) - 296) * 0.3, 10, 0, 180, 10), c.ink, 5) }
            c.sh(ov(256, 420, 78, 54), c.ink, nil)
            c.eye(230, 416, 12, .big, cream, look: (0, -3))
            c.eye(282, 416, 12, .big, cream, look: (0, -3))
            c.line([(236, 170), (226, 150)], c.ink, 7)
        case .permission:
            leaf(c)
            bugDraw(c, antL: (180, 70), antR: (336, 70), tipL: .ring, tipR: .cross, shadow: false)
        case .answer:
            leaf(c)
            let a: Pt = f == 0 ? (150, 90) : (210, 56)
            let b: Pt = f == 0 ? (322, 56) : (362, 90)
            bugDraw(c, antL: a, antR: b, look: (f == 0 ? -3 : 3, 0), shadow: false)
        case .subagent:
            leaf(c)
            for (i, dx) in [-196.0, -98.0, 0.0, 98.0, 196.0].enumerated() {
                bugDraw(c, s: 0.34, tx: CGFloat(dx), ty: -6, antL: (210, 100), antR: (302, 100), eyes: .open, look: (CGFloat(i) * 0 + 3, 0), shadow: false)
            }
        case .done:
            leaf(c)
            bugDraw(c, antL: (196, 66), antR: (316, 66), eyes: .happy, checks: true, shadow: false)
            c.sparkle(88, 190, 22, green)
            c.sparkle(432, 150, 26, cream)
            c.sparkle(450, 300, 14, green)
        case .usage:
            leaf(c)
            var m = [Bool](repeating: false, count: 7)
            m[0] = true
            bugDraw(c, antL: (206, 80), antR: (306, 96), eyes: .open, look: (0, -3), spots: m, split: true, shadow: false)
            c.drop(140, 230, 12, cream)
            c.drop(386, 214, 12, cream)
            _ = red
        }
    }
}


func pyShape(_ cut: CGFloat = 170) -> CGPath {
    let half = (cut - 170) / 260 * 170
    return poly([(256 - half, cut), (256 + half, cut), (426, 430), (86, 430)])
}

func pyDraw(_ c: Canvas, s: CGFloat = 1, tx: CGFloat = 0, cut: CGFloat = 170, eyes: Canvas.Eye = .open, look: Pt = (0, 0), mouth: Canvas.Mouth = .smile, shape: CGPath? = nil, shadow: Bool = true) {
    let sand = C("#D9B26F"), dk = C("#8A6A2F")
    if shadow { c.ground(256 + tx, 446, 215 * s, 14 * s) }
    c.tf(256, 430, sx: s, sy: s, dx: tx) {
        c.sh(ov(256, 436, 214, 24), mixC("#D9B26F", "#8A6A2F", 0.45), nil)
        let sp = shape ?? pyShape(cut)
        c.sh(sp, sand)
        c.clip(sp) {
            c.sh(poly([(256, 160), (440, 440), (256, 440)]), mixC("#D9B26F", "#8A6A2F", 0.35))
            for (i, y) in [235.0, 295.0, 355.0, 415.0].enumerated() {
                c.line([(60, CGFloat(y)), (452, CGFloat(y))], dk, 5)
                let off: CGFloat = i % 2 == 0 ? 0 : 36
                for k in 0..<7 { c.line([(80 + off + CGFloat(k) * 72, CGFloat(y) - 60), (80 + off + CGFloat(k) * 72, CGFloat(y))], dk, 5) }
            }
        }
        c.sh(sp, nil, c.ink, 10)
        c.eye(212, 322, 13, eyes, look: look)
        c.eye(300, 322, 13, eyes, look: look)
        c.mouth(256, 372, 36, mouth)
    }
}

func skinPyramid() -> SkinDef {
    let sky = C("#A7C4D6"), sand = C("#D9B26F"), dk = C("#8A6A2F"), white = C("#FFFFFF")
    return SkinDef(
        id: "pyramid", name: "피라미드", desc: "천 년째 같은 자리에 서 있는 피라미드. 악플이 달려도 한 칸씩 다시 쌓습니다.",
        tags: ["사물", "건축물", "악플"], ink: "#2B2D42", accent: "#D9B26F",
        texts: [.idle: "천년째", .working: "한 칸 더", .waiting: "별만 본다", .permission: "들어가도?", .answer: "모래바람", .subagent: "삼형제", .done: "다 지었다", .usage: "악플 달림"],
        frames: [.working: 2, .answer: 2], delay: [.working: 0.5, .answer: 0.45], motion: [:],
        palette: ["#D9B26F", "#8A6A2F", "#2B2D42", "#A7C4D6"]
    ) { c, s, f in
        switch s {
        case .idle:
            pyDraw(c, eyes: .closed)
            let sun = mixC("#D9B26F", "#FFFFFF", 0.55)
            c.sh(ci(412, 190, 34), sun, c.ink, 6)
            for i in 0..<8 {
                let a = CGFloat(i) * .pi / 4
                c.line([(412 + 46 * cos(a), 190 + 46 * sin(a)), (412 + 62 * cos(a), 190 + 62 * sin(a))], dk, 6)
            }
        case .working:
            pyDraw(c, cut: 235, eyes: .big, look: (0, -3))
            c.sh(rr(214, 170 + CGFloat(f) * 24, 84, 36, 5), sand, c.ink, 7)
            c.line([(256, 170 + CGFloat(f) * 24), (256, 206 + CGFloat(f) * 24)], dk, 4)
        case .waiting:
            pyDraw(c, eyes: .open, look: (0, -4), mouth: .flat)
            c.sparkle(104, 160, 22, sky)
            c.sparkle(150, 250, 12, sky)
            c.sparkle(436, 120, 14, sky)
            c.sparkle(392, 210, 46, sky, 5)
            c.text("?", 392, 212, 40)
        case .permission:
            pyDraw(c)
            c.line([(268, 172), (268, 106)], c.ink, 7)
            c.sh(rr(268, 100, 100, 50, 8), white, c.ink, 7)
            c.text("입장?", 318, 125, 28)
        case .answer:
            pyDraw(c, eyes: .half, mouth: .flat)
            let o = CGFloat(f) * 24
            for (y, w) in [(250.0, 1.0), (320.0, 0.8), (388.0, 1.0)] {
                let yy = CGFloat(y)
                let pts = bezPts((486 - o, yy - 10), (420 - o, yy - 40), (400 - o, yy + 30), (330 - o * 1.5, yy))
                c.line(pts, c.ink, 14 * CGFloat(w))
                c.line(pts, sky, 7 * CGFloat(w))
            }
            for (x, y) in [(440.0, 280.0), (400.0, 350.0), (460.0, 420.0)] { c.sh(ci(CGFloat(x) - o, CGFloat(y), 5), sand, c.ink, 3) }
        case .subagent:
            pyDraw(c, s: 0.52, tx: -158, eyes: .open, mouth: .smile, shadow: false)
            pyDraw(c, s: 0.52, tx: 158, eyes: .open, mouth: .smile, shadow: false)
            pyDraw(c, s: 0.7, tx: 0, shadow: true)
        case .done:
            pyDraw(c, eyes: .happy, mouth: .big)
            c.sparkle(256, 150, 30, mixC("#D9B26F", "#FFFFFF", 0.55))
            for sg in [-1.0, 1.0] {
                let g = CGFloat(sg)
                c.line([(256 + g * 60, 140), (256 + g * 84, 124)], c.ink, 6)
                c.line([(256 + g * 66, 160), (256 + g * 96, 156)], c.ink, 6)
            }
            c.sparkle(96, 300, 16, sky)
            c.sparkle(430, 300, 20, sky)
        case .usage:
            let gap = pyShape().subtracting(poly([(316, 292), (372, 286), (360, 356), (330, 350)]))
            pyDraw(c, eyes: .big, look: (0, 3), mouth: .wavy, shape: gap)
            c.tf(400, 416, rot: 18) { c.sh(rr(380, 396, 48, 32, 4), sand, c.ink, 6) }
            c.tf(450, 428, rot: -14) { c.sh(rr(436, 414, 38, 26, 4), sand, c.ink, 6) }
            c.chip("별로", 420, 218, 30, tail: (366, 288))
            c.drop(150, 290, 11, white)
        }
    }
}


func breadColors(_ lv: Int) -> (CGColor, CGColor) {
    switch lv {
    case 0: return (C("#E9C46A"), C("#FFF3D6"))
    case 1: return (mixC("#E9C46A", "#B07D3E", 0.5), mixC("#FFF3D6", "#E9C46A", 0.55))
    case 2: return (C("#B07D3E"), C("#E9C46A"))
    default: return (C("#6D4C41"), C("#B07D3E"))
    }
}

func breadPath() -> CGPath {
    rr(142, 262, 228, 178, 30).union(ov(194, 254, 58, 62)).union(ov(318, 254, 58, 62)).union(rr(194, 210, 124, 70, 10))
}

func breadDraw(_ c: Canvas, s: CGFloat = 1, tx: CGFloat = 0, dy: CGFloat = 0, lv: Int, eyes: Canvas.Eye = .open, look: Pt = (0, 0), mouth: Canvas.Mouth = .smile) {
    let (crust, crumb) = breadColors(lv)
    c.tf(256, 440, sx: s, sy: s, dx: tx, dy: dy) {
        let outer = breadPath()
        c.sh(outer, crust)
        var t = CGAffineTransform(translationX: 256, y: 350).scaledBy(x: 0.86, y: 0.86).translatedBy(x: -256, y: -350)
        if let inner = outer.copy(using: &t) { c.sh(inner, crumb) }
        c.sh(outer, nil, c.ink, 10)
        let ec: CGColor? = (lv >= 3 && eyes != .big) ? C("#FFF3D6") : nil
        c.eye(220, 330, 12, eyes, ec, look: look)
        c.eye(292, 330, 12, eyes, ec, look: look)
        c.cheek(186, 362, 16, C("#B07D3E", 0.35))
        c.cheek(326, 362, 16, C("#B07D3E", 0.35))
        c.mouth(256, 372, 30, mouth, ec)
    }
}

func toasterDraw(_ c: Canvas, x: CGFloat = 90, y: CGFloat = 345, w: CGFloat = 332, h: CGFloat = 112, lever: CGFloat = 1) {
    let cream = C("#FFF3D6"), brown = C("#B07D3E")
    c.sh(rr(x, y, w, h, 34), cream, c.ink, 10)
    c.sh(rr(x + 36, y - 6, w - 72, 24, 12), c.ink, nil)
    c.sh(rr(x + w - 52, y + 38, 16, 62, 8), c.ink, nil)
    c.sh(ci(x + w - 44, y + 46 + lever * 40, 14), brown, c.ink, 5)
    c.sh(ci(x + 40, y + 70, 15), brown, c.ink, 5)
    c.line([(x + 40, y + 70), (x + 40, y + 60)], c.ink, 4)
}

func skinBread() -> SkinDef {
    let brown = C("#B07D3E"), cream = C("#FFF3D6"), gold = C("#E9C46A"), ink = C("#6D4C41")
    return SkinDef(
        id: "bread-loaf", name: "식빵", desc: "출근 전에는 하얗고 일하면 노릇해지는 식빵. 한도가 가까워지면 가장자리가 타기 시작합니다.",
        tags: ["음식", "식빵", "토스터"], ink: "#6D4C41", accent: "#E9C46A",
        texts: [.idle: "출근 전", .working: "노릇노릇", .waiting: "식는 중", .permission: "여쭙니다", .answer: "예열 중", .subagent: "세 장 투입", .done: "퇴근 후", .usage: "탄다 탄다"],
        frames: [.working: 2], delay: [.working: 0.45], motion: [:],
        palette: ["#E9C46A", "#B07D3E", "#FFF3D6", "#6D4C41"]
    ) { c, s, f in
        switch s {
        case .idle:
            c.ground(256, 452, 140, 14)
            breadDraw(c, lv: 0, eyes: .closed)
        case .working:
            c.ground(256, 462, 190, 14)
            breadDraw(c, dy: -48, lv: 1, eyes: .big, look: (0, 2))
            toasterDraw(c, lever: 1)
            for k in 0..<3 {
                let x = 190 + CGFloat(k) * 66
                let o: CGFloat = (k + f) % 2 == 0 ? 0 : 8
                c.bez((x, 140 - o * 0.5), (x - 14, 124), (x + 14, 112), (x, 92 + o), brown, 6)
            }
        case .waiting:
            c.ground(256, 456, 160, 14)
            c.sh(ov(256, 436, 175, 24), cream, c.ink, 8)
            breadDraw(c, dy: -8, lv: 2, eyes: .half, mouth: .flat)
            for (k, a) in [(0, 0.55), (1, 0.32), (2, 0.15)] {
                let x = 200 + CGFloat(k) * 56
                c.bez((x, 160), (x - 14, 140), (x + 14, 128), (x, 108), C("#6D4C41", CGFloat(a)), 6)
            }
        case .permission:
            c.ground(256, 452, 140, 14)
            breadDraw(c, dy: -10, lv: 2, eyes: .open, mouth: .smile)
            c.thick([(142, 345), (150, 392)], fill: brown, 20)
            c.thick([(370, 345), (362, 392)], fill: brown, 20)
            c.sh(ci(154, 398, 18), brown, c.ink, 7)
            c.sh(ci(358, 398, 18), brown, c.ink, 7)
            c.sh(rr(214, 392, 84, 50, 8), mixC("#FFF3D6", "#E9C46A", 0.4), c.ink, 7)
            c.line([(226, 404), (286, 404)], C("#FFF3D6"), 6)
        case .answer:
            c.ground(256, 462, 190, 14)
            breadDraw(c, dy: -48, lv: 0, eyes: .open, mouth: .o)
            toasterDraw(c, lever: 0.45)
        case .subagent:
            c.ground(256, 466, 220, 14)
            for dx in [-150.0, 0.0, 150.0] { breadDraw(c, s: 0.6, tx: CGFloat(dx), dy: -90, lv: 1, eyes: .big, mouth: .smile) }
            toasterDraw(c, x: 24, y: 352, w: 464, h: 108, lever: 1)
        case .done:
            c.ground(256, 462, 170, 14)
            toasterDraw(c, x: 100, y: 386, w: 312, h: 76, lever: 0)
            breadDraw(c, dy: -92, lv: 2, eyes: .happy, mouth: .big)
            for x in [200.0, 256.0, 312.0] { c.line([(CGFloat(x), 372), (CGFloat(x), 384)], c.ink, 6) }
            c.sparkle(100, 250, 24, gold)
            c.sparkle(420, 200, 28, gold)
            for (x, y) in [(120.0, 340.0), (400.0, 330.0), (440.0, 270.0)] { c.sh(ci(CGFloat(x), CGFloat(y), 7), gold, c.ink, 3) }
        case .usage:
            c.ground(256, 452, 140, 14)
            breadDraw(c, dy: -4, lv: 3, eyes: .big, mouth: .wavy)
            c.drop(124, 330, 12, cream)
            c.drop(400, 300, 12, cream)
            for (k, a) in [(0, 0.5), (1, 0.4), (2, 0.3)] {
                let x = 210 + CGFloat(k) * 46
                c.bez((x, 190), (x - 18, 170), (x + 18, 150), (x, 120), C("#6D4C41", CGFloat(a)), 9)
            }
            _ = ink; _ = gold
        }
    }
}
