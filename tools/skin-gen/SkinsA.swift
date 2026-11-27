import AppKit

func bezPts(_ a: Pt, _ c1: Pt, _ c2: Pt, _ b: Pt, _ n: Int = 20) -> [Pt] {
    (0...n).map { i in
        let t = CGFloat(i) / CGFloat(n), u = 1 - t
        let x = u * u * u * a.0 + 3 * u * u * t * c1.0 + 3 * u * t * t * c2.0 + t * t * t * b.0
        let y = u * u * u * a.1 + 3 * u * u * t * c1.1 + 3 * u * t * t * c2.1 + t * t * t * b.1
        return (x, y)
    }
}


func mouseBody(_ c: Canvas, s: CGFloat = 1, tx: CGFloat = 0, rot: CGFloat = 0, squash: CGFloat = 1,
               pl: CGColor? = nil, pr: CGColor? = nil, eyes: Canvas.Eye = .open, eyeCol: CGColor? = nil,
               mouth: Canvas.Mouth = .smile, taut: Bool = false, look: Pt = (0, 0)) {
    let bodyC = C("#E8E8EC"), amber = C("#F59E0B")
    c.ground(256 + tx, 452, 120 * s, 16 * s)
    c.tf(256, 440, rot: rot, sx: s, sy: s * squash, dx: tx) {
        if taut {
            c.line([(256, 175), (256, 98)], c.ink, 9)
            c.sh(ov(256, 96, 12, 8), C("#4B5563"), nil)
        } else {
            c.bez((256, 175), (256, 120), (330, 160), (362, 108), c.ink, 9)
        }
        let body = rr(156, 170, 200, 270, 100)
        c.sh(body, bodyC)
        c.clip(body) {
            if let l = pl { c.sh(CGPath(rect: CGRect(x: 150, y: 164, width: 106, height: 126), transform: nil), l) }
            if let r = pr { c.sh(CGPath(rect: CGRect(x: 256, y: 164, width: 106, height: 126), transform: nil), r) }
        }
        c.line([(156, 290), (356, 290)], c.ink, 8)
        c.line([(256, 172), (256, 290)], c.ink, 8)
        c.sh(body, nil, c.ink, 10)
        c.sh(rr(244, 198, 24, 44, 12), amber, c.ink, 6)
        c.eye(206, 248, 12, eyes, eyeCol, look: look)
        c.eye(306, 248, 12, eyes, eyeCol, look: look)
        c.mouth(256, 342, 46, mouth)
    }
}

func skinMouse() -> SkinDef {
    let blue = C("#2563EB"), amber = C("#F59E0B"), red = C("#EF4444"), body = C("#E8E8EC"), white = C("#FFFFFF")
    return SkinDef(
        id: "click-mouse", name: "딸깍 마우스", desc: "버튼 한 번에 일이 끝나는 마우스. 작업 중에는 클릭 파동이 번갈아 퍼집니다.",
        tags: ["사물", "딸깍", "AI"], ink: "#4B5563", accent: "#2563EB",
        texts: [.idle: "딸깍?", .working: "딸깍딸깍", .waiting: "대답은?", .permission: "눌러줘", .answer: "잠깐만", .subagent: "분신술", .done: "딸깍 끝", .usage: "곧 한계"],
        frames: [.idle: 2, .working: 2], delay: [.idle: 0.6, .working: 0.35], motion: [:],
        palette: ["#E8E8EC", "#4B5563", "#2563EB", "#F59E0B"]
    ) { c, s, f in
        switch s {
        case .idle:
            mouseBody(c)
            c.sh(ci(404, 300, 15), f == 0 ? blue : nil, f == 0 ? c.ink : nil, 5)
            if f == 0 { c.sh(ci(404, 300, 28), nil, blue, 4) }
        case .working:
            mouseBody(c, squash: 0.97, pl: f == 0 ? blue : nil, pr: f == 1 ? blue : nil, eyes: .big, eyeCol: c.ink, look: (f == 0 ? -3 : 3, 2))
            let cx: CGFloat = f == 0 ? 206 : 306
            for r in [34.0, 58.0] { c.line(arcPts(cx, 168, CGFloat(r), CGFloat(r), 215, 325, 14), amber, 8) }
        case .waiting:
            mouseBody(c, rot: -9, eyes: .open, mouth: .flat, look: (3, -3))
            c.chip("?", 398, 150, 46, tail: (372, 205))
        case .permission:
            mouseBody(c, tx: -40)
            c.thick([(312, 345), (355, 305)], fill: body, 16)
            c.sh(ci(360, 300, 20), body, c.ink, 8)
            c.line([(360, 282), (360, 232)], c.ink, 8)
            c.sh(rr(296, 150, 130, 84, 14), white, c.ink, 8)
            c.check(361, 192, 60, blue, 14)
        case .answer:
            mouseBody(c, tx: -10, mouth: .flat)
            c.thick([(160, 340), (118, 285)], fill: body, 16)
            c.sh(ci(112, 262, 22), body, c.ink, 8)
            c.hourglass(398, 175, 1.15, amber, white)
        case .subagent:
            mouseBody(c, s: 0.55, tx: -150)
            mouseBody(c, s: 0.55, tx: 150)
            mouseBody(c, s: 0.74, tx: 0, eyes: .open)
        case .done:
            mouseBody(c, squash: 0.93, pl: blue, pr: blue, eyes: .happy, eyeCol: white, mouth: .big)
            c.sparkle(130, 200, 24, amber)
            c.sparkle(392, 170, 28, amber)
            c.sparkle(418, 285, 18, amber)
            c.sparkle(98, 320, 14, amber)
        case .usage:
            mouseBody(c, pl: red, pr: red, eyes: .big, eyeCol: c.ink, mouth: .wavy, taut: true, look: (0, -3))
            c.line([(238, 128), (222, 116)], c.ink, 6)
            c.line([(274, 128), (290, 116)], c.ink, 6)
            c.drop(146, 236, 12, blue)
            c.drop(372, 214, 12, blue)
        }
    }
}


struct CatOpt {
    var s: CGFloat = 1
    var tx: CGFloat = 0
    var headRot: CGFloat = 0
    var eyes: Canvas.Eye = .open
    var look: Pt = (0, 0)
    var mouth: Canvas.Mouth = .smile
    var tail: Int = 0
    var spike = false
    var fur = "#F4E3C1"
    var stripe = "#8C6A4F"
    var sx: CGFloat = 1
    var sy: CGFloat = 1
    var paws = true
    var eyeR: CGFloat = 12
}

func catDraw(_ c: Canvas, _ o: CatOpt) {
    let fur = C(o.fur), stripe = C(o.stripe), coral = C("#E76F51")
    c.ground(256 + o.tx, 452, 140 * o.s, 18 * o.s)
    c.tf(256, 445, rot: 0, sx: o.s * o.sx, sy: o.s * o.sy, dx: o.tx) {
        let tailEnd: Pt = o.tail == 0 ? (432, 330) : (462, 352)
        c.thick(bezPts((380, 425), (445, 435), (470, 380), tailEnd), fill: fur, 26)
        c.line(bezPts((425, 355), (430, 350), (434, 346), (440, 340)), stripe, 8)
        let body = o.spike ? spiky(256, 372, 140, 82, 15, 1.16) : rr(126, 285, 260, 160, 80)
        c.sh(body, fur, c.ink, 10)
        c.tf(256, 345, rot: o.headRot) {
            c.sh(poly([(158, 238), (150, 146), (232, 204)]), fur, c.ink, 10)
            c.sh(poly([(354, 238), (362, 146), (280, 204)]), fur, c.ink, 10)
            c.sh(poly([(171, 222), (166, 172), (210, 204)]), coral)
            c.sh(poly([(341, 222), (346, 172), (302, 204)]), coral)
            let head = o.spike ? spiky(256, 262, 108, 82, 14, 1.2) : ov(256, 262, 112, 86)
            c.sh(head, fur, c.ink, 10)
            for dx in [-26.0, 0.0, 26.0] { c.line([(256 + CGFloat(dx), 192), (256 + CGFloat(dx) * 0.85, 214)], stripe, 8) }
            c.eye(212, 262, o.eyeR, o.eyes, look: o.look)
            c.eye(300, 262, o.eyeR, o.eyes, look: o.look)
            c.sh(poly([(247, 281), (265, 281), (256, 292)]), coral, c.ink, 3)
            c.mouth(256, 308, 34, o.mouth)
            for sgn in [-1.0, 1.0] {
                let g = CGFloat(sgn)
                c.line([(256 + g * 118, 284), (256 + g * 164, 272)], stripe, 5)
                c.line([(256 + g * 118, 298), (256 + g * 164, 304)], stripe, 5)
            }
        }
        if o.paws {
            c.sh(ov(206, 432, 36, 20), fur, c.ink, 8)
            c.sh(ov(306, 432, 36, 20), fur, c.ink, 8)
        }
    }
}

func skinCat() -> SkinDef {
    let fur = C("#F4E3C1"), brown = C("#8C6A4F"), coral = C("#E76F51"), ink = C("#3B3B4F"), white = C("#FFFFFF")
    return SkinDef(
        id: "salary-cat", name: "월루 고양이", desc: "일하는 척 딴생각을 하는 식빵 자세 고양이. 모니터 뒤에서 눈만 내밀고 있습니다.",
        tags: ["동물", "월루", "직장인"], ink: "#3B3B4F", accent: "#E76F51",
        texts: [.idle: "월루중", .working: "집중냥", .waiting: "답장 언제", .permission: "해도 돼?", .answer: "음?", .subagent: "알바 투입", .done: "칼퇴각", .usage: "들켰다"],
        frames: [.waiting: 2], delay: [.waiting: 0.7], motion: [:],
        palette: ["#F4E3C1", "#8C6A4F", "#3B3B4F", "#E76F51"]
    ) { c, s, f in
        func paper(_ x: CGFloat, _ rot: CGFloat) {
            c.tf(x, 420, rot: rot) {
                c.sh(rr(x - 22, 392, 44, 56, 5), white, c.ink, 5)
                c.line([(x - 12, 408), (x + 12, 408)], brown, 4)
                c.line([(x - 12, 420), (x + 12, 420)], brown, 4)
            }
        }
        switch s {
        case .idle:
            var o = CatOpt(); o.eyes = .half; o.paws = false
            catDraw(c, o)
            c.sh(rr(206, 428, 100, 28, 8), brown, c.ink, 8)
            c.sh(rr(112, 296, 288, 142, 20), brown, c.ink, 10)
            c.sh(rr(130, 312, 252, 108, 10), ink, nil)
            for (i, w) in [120.0, 80.0, 150.0, 60.0].enumerated() {
                c.line([(146, 332 + CGFloat(i) * 22), (146 + CGFloat(w), 332 + CGFloat(i) * 22)], i % 2 == 0 ? fur : coral, 7)
            }
        case .working:
            var o = CatOpt(); o.eyes = .big; o.paws = false; o.mouth = .flat
            catDraw(c, o)
            c.sh(rr(116, 396, 280, 52, 12), brown, c.ink, 8)
            for r in 0..<2 { for k in 0..<9 { c.sh(rr(132 + CGFloat(k) * 28, 406 + CGFloat(r) * 18, 20, 12, 3), fur) } }
            c.sh(ov(214, 392, 36, 22), fur, c.ink, 8)
            c.sh(ov(306, 392, 36, 22), fur, c.ink, 8)
        case .waiting:
            var o = CatOpt(); o.eyes = .half; o.mouth = .flat; o.tail = f; o.look = (6, 0)
            catDraw(c, o)
            c.sh(rr(332, 376, 74, 66, 14), coral, c.ink, 8)
            c.line(arcPts(410, 408, 20, 22, -80, 80, 12), c.ink, 9)
        case .permission:
            var o = CatOpt(); o.tx = -30
            catDraw(c, o)
            c.thick([(330, 400), (372, 330)], fill: fur, 30)
            c.sh(ci(376, 318, 24), fur, c.ink, 8)
            c.line([(376, 296), (376, 250)], c.ink, 8)
            c.sh(rr(316, 168, 130, 84, 14), white, c.ink, 8)
            c.text("OK?", 381, 211, 40, coral)
        case .answer:
            var o = CatOpt(); o.headRot = 13; o.look = (4, -3); o.mouth = .o
            catDraw(c, o)
            c.chip("?", 395, 150, 46, tail: (372, 206))
        case .subagent:
            var m = CatOpt(); m.s = 0.8; m.tx = -105
            catDraw(c, m)
            var k1 = CatOpt(); k1.s = 0.4; k1.tx = 98; k1.eyes = .big; k1.eyeR = 13
            catDraw(c, k1)
            var k2 = CatOpt(); k2.s = 0.4; k2.tx = 168; k2.fur = "#8C6A4F"; k2.stripe = "#F4E3C1"; k2.eyeR = 13
            catDraw(c, k2)
            paper(354, -8)
            paper(424, 8)
        case .done:
            var o = CatOpt(); o.eyes = .happy; o.mouth = .big; o.sx = 1.1; o.sy = 0.88; o.paws = false
            catDraw(c, o)
            c.thick([(180, 430), (82, 438)], fill: fur, 30)
            c.sh(ci(70, 438, 22), fur, c.ink, 8)
            c.sparkle(96, 250, 26, coral)
            c.sparkle(420, 200, 30, fur)
            c.sparkle(448, 320, 18, coral)
        case .usage:
            var o = CatOpt(); o.spike = true; o.eyes = .big; o.mouth = .o; o.eyeR = 9
            catDraw(c, o)
            c.drop(150, 230, 12, white)
            c.drop(366, 214, 12, white)
            c.drop(392, 262, 9, white)
        }
    }
}


let cookieSpots: [(CGFloat, CGFloat, CGFloat, Bool)] = [
    (190, 170, 7, true), (330, 180, 6, false), (150, 260, 6, false), (370, 270, 7, true), (180, 380, 6, true),
    (340, 385, 7, false), (256, 150, 5, true), (140, 330, 5, true), (385, 340, 5, false), (230, 400, 5, false), (300, 410, 5, true)
]

func cookieSolid(_ c: Canvas, _ path: CGPath) {
    c.sh(path, C("#5B3A29"))
    c.clip(path) {
        for (x, y, r, g) in cookieSpots { c.sh(ci(x, y, r), g ? C("#D9A441") : C("#F3E9DC")) }
    }
    c.sh(path, nil, c.ink, 10)
}

func cookieMouth(_ c: Canvas, _ cx: CGFloat, _ cy: CGFloat, open: CGFloat, swirl: CGFloat) {
    let cream = C("#F3E9DC"), green = C("#8DB255")
    c.sh(ov(cx, cy, 78 * open + 30, 42 * open + 8), cream, c.ink, 6)
    c.sh(ov(cx, cy, 62 * open + 20, 28 * open + 3), green)
    if open > 0.6 {
        c.tf(cx, cy, sy: 0.45) {
            var pts: [Pt] = []
            for i in 0...60 {
                let a = (CGFloat(i) * 12 + swirl) * .pi / 180
                let r = 4 + CGFloat(i) * 0.9
                pts.append((cx + r * cos(a), cy + r * sin(a)))
            }
            c.line(pts, cream, 6)
        }
    }
}

func cookieDraw(_ c: Canvas, s: CGFloat = 1, tx: CGFloat = 0, eyes: Canvas.Eye = .big, open: CGFloat = 1, swirl: CGFloat = 0, bodyShift: CGFloat = 0, mouthOn: Bool = true, look: Pt = (0, 0)) {
    c.ground(256 + tx, 446, 130 * s, 16 * s)
    c.tf(256, 420, sx: s, sy: s, dx: tx) {
        cookieSolid(c, ci(256, 275 + bodyShift, 145))
        let ec: CGColor? = (eyes == .closed || eyes == .happy || eyes == .half) ? C("#F3E9DC") : nil
        c.eye(205, 245 + bodyShift, 12, eyes, ec, look: look)
        c.eye(307, 245 + bodyShift, 12, eyes, ec, look: look)
        if mouthOn { cookieMouth(c, 256, 335 + bodyShift, open: open, swirl: swirl) }
    }
}

func skinCookie() -> SkinDef {
    let green = C("#8DB255"), cream = C("#F3E9DC"), gold = C("#D9A441"), choc = C("#5B3A29")
    return SkinDef(
        id: "chewy-cookie", name: "쫀득 쿠키", desc: "잘린 단면이 입이 되는 초콜릿 가루 쿠키. 작업 중에는 초록 필링이 소용돌이칩니다.",
        tags: ["음식", "쿠키", "디저트"], ink: "#3A2417", accent: "#8DB255",
        texts: [.idle: "쫀득", .working: "굽는 중", .waiting: "답 줘요", .permission: "먹어도?", .answer: "숙성중", .subagent: "대량생산", .done: "난리났다", .usage: "한 입 남음"],
        frames: [.working: 3], delay: [.working: 0.22], motion: [:],
        palette: ["#5B3A29", "#8DB255", "#F3E9DC", "#D9A441"]
    ) { c, s, f in
        switch s {
        case .idle:
            cookieDraw(c, eyes: .closed, open: 0.2)
        case .working:
            cookieDraw(c, eyes: .big, open: 1, swirl: CGFloat(f) * 40)
        case .waiting:
            cookieDraw(c, eyes: .open, open: 0.35, look: (0, -3))
            c.text("?", 256, 180, 96, gold)
        case .permission:
            cookieDraw(c, eyes: .open, open: 0.5, bodyShift: -14)
            c.sh(ov(256, 418, 160, 30), cream, c.ink, 8)
            c.sh(ov(256, 412, 110, 16), C("#F3E9DC"), nil)
            c.thick([(120, 345), (112, 410)], fill: choc, 22)
            c.thick([(392, 345), (400, 410)], fill: choc, 22)
            c.sh(ci(108, 414, 20), choc, c.ink, 7)
            c.sh(ci(404, 414, 20), choc, c.ink, 7)
        case .answer:
            let bites = CGMutablePath()
            for (x, y, r) in [(350.0, 160.0, 36.0), (392.0, 205.0, 32.0), (405.0, 255.0, 28.0)] { bites.addPath(ci(CGFloat(x), CGFloat(y), CGFloat(r))) }
            let body = ci(256, 275, 145).subtracting(bites)
            c.ground(256, 446, 130, 16)
            cookieSolid(c, body)
            c.eye(205, 245, 12, .half, cream)
            c.eye(307, 245, 12, .half, cream)
            cookieMouth(c, 256, 335, open: 0.2, swirl: 0)
            c.thick([(380, 340), (398, 262)], fill: choc, 22)
            c.sh(ci(400, 250, 22), choc, c.ink, 7)
        case .subagent:
            for (i, dx) in [-142.0, 0.0, 142.0].enumerated() {
                cookieDraw(c, s: 0.48, tx: CGFloat(dx), eyes: .big, open: 0.7, swirl: CGFloat(i) * 50)
            }
        case .done:
            c.ground(256, 446, 150, 16)
            let left = ci(256, 275, 145).intersection(CGPath(rect: CGRect(x: 0, y: 0, width: 252, height: 512), transform: nil))
            let right = ci(256, 275, 145).intersection(CGPath(rect: CGRect(x: 260, y: 0, width: 252, height: 512), transform: nil))
            c.sh(ov(256, 285, 36, 128), green, c.ink, 6)
            c.tf(256, 275, rot: -9, dx: -34) { cookieSolid(c, left); c.eye(190, 245, 12, .happy, cream) }
            c.tf(256, 275, rot: 9, dx: 34) { cookieSolid(c, right); c.eye(322, 245, 12, .happy, cream) }
            for (x, y, r) in [(256.0, 130.0, 18.0), (224.0, 108.0, 10.0), (292.0, 112.0, 12.0), (256.0, 424.0, 16.0)] { c.sh(ci(CGFloat(x), CGFloat(y), CGFloat(r)), green, c.ink, 5) }
            c.sparkle(92, 190, 24, gold)
            c.sparkle(430, 170, 28, gold)
            c.sparkle(440, 330, 16, gold)
        case .usage:
            c.ground(330, 446, 90, 12)
            let piece = ci(256, 275, 145).intersection(ci(335, 375, 82))
            cookieSolid(c, piece)
            c.eye(330, 365, 9, .big)
            c.sh(ov(335, 400, 22, 9), green, cream, 4)
            for (x, y, r) in [(150.0, 420.0, 11.0), (110.0, 400.0, 7.0), (190.0, 436.0, 8.0), (225.0, 420.0, 6.0)] { c.sh(ci(CGFloat(x), CGFloat(y), CGFloat(r)), choc, c.ink, 4) }
            c.drop(400, 322, 10, cream)
        }
    }
}
