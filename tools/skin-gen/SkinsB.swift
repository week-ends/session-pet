import AppKit


struct DuckOpt {
    var s: CGFloat = 1
    var tx: CGFloat = 0
    var dy: CGFloat = 0
    var headRot: CGFloat = 0
    var eyes: Canvas.Eye = .open
    var look: Pt = (0, 0)
    var wingUp = false
    var beakOpen = false
}

func duckBody(_ c: Canvas, _ o: DuckOpt) {
    let white = C("#F8F4E8"), amber = C("#E0A82E")
    c.tf(256, 440, sx: o.s, sy: o.s, dx: o.tx, dy: o.dy) {
        if o.wingUp {
            c.tf(215, 320, rot: -35) { c.sh(ov(205, 262, 30, 74), white, c.ink, 8) }
        }
        c.sh(poly([(135, 300), (92, 262), (148, 346)]), white, c.ink, 8)
        c.sh(ov(240, 330, 126, 92), white, c.ink, 10)
        if o.wingUp {
            c.tf(300, 320, rot: 35) { c.sh(ov(300, 262, 30, 74), white, c.ink, 8) }
        } else {
            c.sh(ov(220, 338, 62, 42), white, c.ink, 7)
            c.line(arcPts(215, 335, 40, 24, 190, 310, 10), c.ink, 4)
        }
        c.tf(320, 290, rot: o.headRot) {
            c.sh(ov(318, 282, 46, 56), white, nil)
            c.sh(ci(328, 224, 66), white, c.ink, 10)
            if o.beakOpen {
                c.sh(ov(398, 236, 40, 11), amber, c.ink, 6)
                c.sh(ov(398, 258, 36, 11), amber, c.ink, 6)
            } else {
                c.sh(ov(402, 246, 44, 17), amber, c.ink, 7)
            }
            c.eye(344, 212, 10, o.eyes, look: o.look)
            c.sh(ov(318, 285, 56, 15), amber, c.ink, 6)
            c.sh(poly([(338, 292), (366, 330), (338, 334)]), amber, c.ink, 6)
        }
    }
}

func duckWater(_ c: Canvas, _ f: Int = 0, alpha: CGFloat = 0.9) {
    let w = C("#CAD2C5", alpha)
    c.sh(ov(256, 418, 205, 36), w, c.ink, 6)
    for (x, y, l) in [(120.0, 412.0, 50.0), (330.0, 426.0, 70.0), (210.0, 430.0, 40.0)] {
        let o = CGFloat(f) * 10
        c.line([(CGFloat(x) + o, CGFloat(y)), (CGFloat(x) + CGFloat(l) + o, CGFloat(y))], c.ink, 4)
    }
}

func skinDuck() -> SkinDef {
    let amber = C("#E0A82E"), white = C("#F8F4E8"), water = C("#CAD2C5"), ink = C("#2F3E46")
    return SkinDef(
        id: "flipflop-duck", name: "번복 오리", desc: "할까 말까 계속 마음이 바뀌는 흰 오리. 권한 요청에서는 고개를 저으며 말풍선 문구가 바뀝니다.",
        tags: ["동물", "오리", "번복"], ink: "#2F3E46", accent: "#E0A82E",
        texts: [.idle: "둥둥", .working: "첨벙첨벙", .waiting: "읽었나", .permission: "할까 말까", .answer: "잠시만요", .subagent: "졸졸", .done: "진행합니다", .usage: "포기할까"],
        frames: [.working: 2, .permission: 2], delay: [.working: 0.25, .permission: 0.7],
        motion: [.idle: ("float", 1, 0.7)],
        palette: ["#F8F4E8", "#E0A82E", "#2F3E46", "#CAD2C5"]
    ) { c, s, f in
        switch s {
        case .idle:
            duckBody(c, DuckOpt(dy: -6))
            duckWater(c)
        case .working:
            c.sh(ov(202, 444 + CGFloat(f) * 6, 24, 9), amber, c.ink, 5)
            c.sh(ov(270, 450 - CGFloat(f) * 6, 24, 9), amber, c.ink, 5)
            duckBody(c, DuckOpt(eyes: .big, look: (2, 0)))
            duckWater(c, f, alpha: 0.78)
            let pos: [(CGFloat, CGFloat)] = f == 0 ? [(80, 380), (60, 405), (440, 384), (462, 408)] : [(96, 372), (70, 392), (428, 376), (452, 398)]
            for (x, y) in pos { c.sh(ci(x, y, 9), water, c.ink, 4) }
        case .waiting:
            duckBody(c, DuckOpt(headRot: 10, eyes: .open, look: (3, 5)))
            c.tf(400, 340, rot: 14) {
                c.sh(rr(372, 292, 58, 96, 10), c.ink, c.ink, 6)
                c.sh(rr(380, 302, 42, 70, 4), water)
                c.sh(ci(401, 380, 4), C("#F8F4E8"))
            }
            c.sh(ov(376, 352, 26, 17), white, c.ink, 7)
            duckWater(c)
        case .permission:
            var o = DuckOpt(); o.headRot = f == 0 ? -12 : 12; o.eyes = .open; o.look = (f == 0 ? -3 : 3, 0)
            duckBody(c, o)
            duckWater(c)
            c.chip(f == 0 ? "할게요" : "말게요", 150, 170, 30, tail: (222, 204))
        case .answer:
            c.ground(256, 452, 125, 14)
            c.line([(205, 395), (205, 438)], amber, 11)
            c.line([(205, 438), (232, 438)], amber, 11)
            c.line([(275, 395), (300, 418), (345, 408)], amber, 11)
            duckBody(c, DuckOpt(dy: -22, eyes: .open, look: (2, -2)))
        case .subagent:
            duckBody(c, DuckOpt(s: 0.62, tx: 108, dy: -4))
            for dx in [-168.0, -98.0, -28.0] { duckBody(c, DuckOpt(s: 0.3, tx: CGFloat(dx), dy: -4)) }
            duckWater(c)
        case .done:
            duckBody(c, DuckOpt(dy: -10, eyes: .happy, wingUp: true, beakOpen: true))
            duckWater(c)
            c.sparkle(92, 210, 24, amber)
            c.sparkle(428, 120, 26, amber)
            c.sparkle(450, 300, 16, amber)
        case .usage:
            duckBody(c, DuckOpt(eyes: .closed))
            c.tf(335, 240, rot: -22) { c.sh(ov(338, 238, 40, 58), white, c.ink, 8) }
            duckWater(c)
            c.tf(110, 400, rot: -18) {
                c.sh(rr(76, 340, 68, 112, 12), ink, ink, 6)
                c.sh(rr(84, 350, 52, 80, 5), water)
                c.line([(94, 372), (126, 372)], ink, 5)
                c.line([(94, 388), (118, 388)], ink, 5)
            }
            c.sh(ci(146, 340, 17), amber, c.ink, 5)
            c.text("!", 146, 340, 24, c.ink)
        }
    }
}


func agentDraw(_ c: Canvas, s: CGFloat = 1, tx: CGFloat = 0, rot: CGFloat = 0, glassesUp: Bool = false, arms: [[Pt]]? = nil, hands: [Pt]? = nil, lensGlint: Bool = true, bag: Bool = false) {
    let suit = C("#1F2937"), gray = C("#9CA3AF"), red = C("#DC2626"), yellow = C("#FBBF24")
    c.ground(256 + tx, 452, 110 * s, 14 * s)
    c.tf(256, 444, rot: rot, sx: s, sy: s, dx: tx) {
        func limb(_ pts: [Pt], _ w: CGFloat) {
            c.line(pts, gray, w + 8)
            c.line(pts, suit, w)
        }
        c.sh(ov(220, 444, 30, 13), suit, gray, 5)
        c.sh(ov(292, 444, 30, 13), suit, gray, 5)
        c.sh(rr(176, 262, 160, 182, 52), suit, gray, 6)
        c.sh(poly([(236, 264), (276, 264), (256, 314)]), gray, nil)
        c.sh(rr(196, 304, 22, 14, 3), red)
        let a = arms ?? [[(188, 290), (168, 380)], [(324, 290), (344, 380)]]
        let h = hands ?? [(166, 394), (346, 394)]
        for pts in a { limb(pts, 30) }
        for p in h { c.sh(ci(p.0, p.1, 16), gray, c.ink, 6) }
        c.sh(ci(256, 192, 62), gray, c.ink, 9)
        if glassesUp {
            c.eye(232, 196, 8, .open)
            c.eye(280, 196, 8, .open)
            c.sh(rr(210, 118, 36, 24, 10), suit, nil)
            c.sh(rr(266, 118, 36, 24, 10), suit, nil)
            c.line([(246, 128), (266, 128)], suit, 6)
        } else {
            c.sh(rr(212, 178, 36, 26, 10), suit, nil)
            c.sh(rr(264, 178, 36, 26, 10), suit, nil)
            c.line([(246, 188), (266, 188)], suit, 6)
            if lensGlint {
                c.line([(220, 186), (230, 186)], yellow, 4)
                c.line([(272, 186), (282, 186)], yellow, 4)
            }
        }
        if bag { briefcase(c, 344, 408, 1) }
    }
}

func briefcase(_ c: Canvas, _ x: CGFloat, _ y: CGFloat, _ k: CGFloat) {
    c.tf(x, y, sx: k, sy: k) {
        c.line(arcPts(x, y - 28, 24, 22, 180, 360, 12), c.ink, 8)
        c.sh(rr(x - 46, y - 30, 92, 62, 10), C("#DC2626"), c.ink, 7)
        c.line([(x - 46, y - 4), (x + 46, y - 4)], c.ink, 5)
        c.sh(rr(x - 10, y - 12, 20, 16, 4), C("#FBBF24"), c.ink, 4)
    }
}

func skinAgent() -> SkinDef {
    let gray = C("#9CA3AF"), red = C("#DC2626"), yellow = C("#FBBF24"), suit = C("#1F2937"), white = C("#FFFFFF")
    return SkinDef(
        id: "the-agent", name: "조직원", desc: "선글라스와 서류가방의 얼굴 없는 요원. 작업을 조용히 처리하고 일이 끝나면 엄지를 세웁니다.",
        tags: ["사람형", "요원", "직업"], ink: "#1F2937", accent: "#DC2626",
        texts: [.idle: "조용히", .working: "작업 개시", .waiting: "연락 대기", .permission: "허가증", .answer: "때를 본다", .subagent: "조직 출동", .done: "일 끝", .usage: "자금 바닥"],
        frames: [:], delay: [:], motion: [:],
        palette: ["#1F2937", "#9CA3AF", "#DC2626", "#FBBF24"]
    ) { c, s, f in
        switch s {
        case .idle:
            c.sh(rr(416, 120, 60, 336, 4), gray, c.ink, 6)
            agentDraw(c, rot: 5, arms: [[(184, 296), (206, 340), (298, 336)], [(328, 296), (310, 348), (214, 346)]], hands: [(300, 336), (212, 346)])
            briefcase(c, 100, 420, 1)
        case .working:
            agentDraw(c, arms: [[(186, 290), (176, 340), (206, 392)], [(326, 290), (336, 340), (306, 392)]], hands: [(208, 394), (304, 394)])
            c.tf(210, 340, rot: -8) { c.sh(rr(196, 312, 44, 58, 4), gray, c.ink, 5); c.line([(204, 326), (232, 326)], c.ink, 4); c.line([(204, 340), (228, 340)], c.ink, 4) }
            c.tf(300, 340, rot: 8) { c.sh(rr(276, 308, 44, 58, 4), gray, c.ink, 5); c.line([(284, 322), (312, 322)], c.ink, 4); c.line([(284, 336), (308, 336)], c.ink, 4) }
            c.sh(rr(184, 368, 144, 62, 10), red, c.ink, 7)
            c.sh(rr(246, 380, 20, 16, 4), yellow, c.ink, 4)
            c.sh(rr(168, 292, 22, 30, 4), gray, c.ink, 4)
            c.tf(420, 190, rot: 14) { c.sh(rr(404, 160, 36, 46, 4), gray, c.ink, 5); c.line([(412, 174), (432, 174)], c.ink, 4) }
        case .waiting:
            agentDraw(c, arms: [[(188, 290), (168, 380)], [(326, 290), (366, 292), (350, 226)]], hands: [(166, 394), (342, 214)])
            c.tf(346, 190, rot: 8) { c.sh(rr(334, 162, 28, 58, 8), yellow, c.ink, 6); c.sh(rr(340, 170, 16, 30, 3), suit) }
            c.sh(ci(342, 214, 16), gray, c.ink, 6)
            for r in [20.0, 34.0] { c.line(arcPts(360, 188, CGFloat(r), CGFloat(r), -50, 50, 10), gray, 5) }
        case .permission:
            agentDraw(c, arms: [[(188, 290), (168, 380)], [(326, 292), (380, 316), (416, 304)]], hands: [(166, 394), (420, 302)])
            c.sh(rr(396, 196, 92, 116, 6), gray, c.ink, 6)
            for y in [214.0, 230.0, 246.0] { c.line([(408, CGFloat(y)), (472, CGFloat(y))], c.ink, 4) }
            c.line([(410, 288), (424, 270), (436, 292), (448, 272), (466, 284)], red, 6)
            c.sh(ci(420, 302, 16), gray, c.ink, 6)
        case .answer:
            agentDraw(c, arms: [[(186, 292), (146, 304), (162, 232)], [(326, 290), (346, 380)]], hands: [(164, 214), (348, 394)])
            c.sh(ci(156, 262, 19), yellow, c.ink, 6)
            c.line([(156, 262), (156, 250)], c.ink, 4)
            c.line([(156, 262), (166, 266)], c.ink, 4)
        case .subagent:
            agentDraw(c, s: 0.58, tx: -150)
            agentDraw(c, s: 0.58, tx: 150)
            agentDraw(c, s: 0.76, tx: 0)
        case .done:
            agentDraw(c, glassesUp: true, arms: [[(188, 290), (168, 380)], [(326, 290), (372, 272), (382, 222)]], hands: [(166, 394), (384, 208)])
            c.sh(rr(376, 160, 18, 44, 9), gray, c.ink, 6)
            c.sparkle(110, 210, 24, yellow)
            c.sparkle(436, 140, 22, yellow)
            c.sparkle(100, 330, 14, yellow)
        case .usage:
            agentDraw(c, arms: [[(188, 290), (150, 330)], [(324, 290), (362, 330)]], hands: [(148, 334), (364, 334)])
            c.drop(160, 206, 12, white)
            c.drop(350, 200, 12, white)
            c.sh(rr(170, 394, 172, 54, 10), red, c.ink, 7)
            c.sh(rr(182, 402, 148, 30, 4), suit)
            c.tf(256, 412, rot: -12) { c.sh(rr(236, 392, 40, 30, 3), gray, c.ink, 4) }
            c.tf(440, 300, rot: 22) { c.sh(rr(420, 268, 40, 50, 4), gray, c.ink, 5); c.line([(428, 282), (452, 282)], c.ink, 4) }
            c.line([(404, 260), (380, 250)], c.ink, 5)
            c.line([(412, 290), (384, 290)], c.ink, 5)
        }
    }
}


func bubbleDraw(_ c: Canvas, s: CGFloat = 1, tx: CGFloat = 0, ty: CGFloat = 0, eyes: Canvas.Eye = .open, eyeY: CGFloat = 285, look: Pt = (0, 0), mouth: Canvas.Mouth = .none, cheeks: Bool = true, eyeR: CGFloat = 13, shadow: Bool = true) {
    let fill = C("#F2F4F7"), orange = C("#F97316")
    if shadow { c.ground(256 + tx, 456 + ty, 130 * s, 14 * s) }
    c.tf(256, 400, sx: s, sy: s, dx: tx, dy: ty) {
        c.sh(ov(200, 402, 26, 12), C("#6B7280"), c.ink, 5)
        c.sh(ov(314, 402, 26, 12), C("#6B7280"), c.ink, 5)
        let body = rr(106, 200, 300, 200, 100)
        let tail = poly([(166, 384), (146, 448), (240, 396)])
        c.sh(body, nil, c.ink, 12)
        c.sh(tail, nil, c.ink, 12)
        c.sh(body, fill)
        c.sh(tail, fill)
        c.eye(210, eyeY, eyeR, eyes, look: look)
        c.eye(302, eyeY, eyeR, eyes, look: look)
        if cheeks {
            c.cheek(168, eyeY + 36, 18, orange.copy(alpha: 0.35)!)
            c.cheek(344, eyeY + 36, 18, orange.copy(alpha: 0.35)!)
        }
        c.mouth(256, eyeY + 48, 30, mouth)
    }
}

func skinBubble() -> SkinDef {
    let green = C("#34D399"), gray = C("#6B7280"), orange = C("#F97316"), fill = C("#F2F4F7")
    return SkinDef(
        id: "read-bubble", name: "읽씹 말풍선", desc: "답장을 기다리는 둥근 말풍선. 입력 중 점 세 개가 튀고, 한도 근처에서는 금이 갑니다.",
        tags: ["추상", "메신저", "읽씹"], ink: "#6B7280", accent: "#34D399",
        texts: [.idle: "…", .working: "입력 중", .waiting: "연락 없네", .permission: "보내도?", .answer: "전송 중", .subagent: "단톡 개설", .done: "잘 살아", .usage: "끊기기 직전"],
        frames: [.working: 3], delay: [.working: 0.3], motion: [:],
        palette: ["#F2F4F7", "#6B7280", "#34D399", "#F97316"]
    ) { c, s, f in
        switch s {
        case .idle:
            bubbleDraw(c, mouth: .flat)
        case .working:
            bubbleDraw(c, eyes: .happy, eyeY: 262)
            for i in 0..<3 {
                let up = i == f
                c.sh(ci(206 + CGFloat(i) * 50, 345 - (up ? 18 : 0), up ? 16 : 13), up ? green : gray, nil)
            }
        case .waiting:
            bubbleDraw(c, tx: -34, eyes: .open, look: (6, 3), mouth: .flat)
            c.sh(ci(420, 340, 11), orange, c.ink, 4)
        case .permission:
            bubbleDraw(c, eyeY: 258, cheeks: false)
            c.sh(rr(148, 318, 94, 50, 25), green, c.ink, 6)
            c.check(195, 343, 34, C("#FFFFFF"), 8)
            c.sh(rr(270, 318, 94, 50, 25), fill, c.ink, 6)
            c.cross(317, 343, 22, gray, 8)
        case .answer:
            bubbleDraw(c, eyes: .half, look: (0, 0), mouth: .flat)
            c.hourglass(256, 150, 1.0, orange, C("#FFFFFF"))
        case .subagent:
            bubbleDraw(c, s: 0.55, tx: -125, ty: 0)
            bubbleDraw(c, s: 0.34, tx: 40, ty: 0, cheeks: false, eyeR: 14, shadow: false)
            bubbleDraw(c, s: 0.34, tx: 120, ty: -80, cheeks: false, eyeR: 14, shadow: false)
            bubbleDraw(c, s: 0.34, tx: 200, ty: -160, cheeks: false, eyeR: 14, shadow: false)
        case .done:
            bubbleDraw(c, eyes: .happy, eyeY: 262, cheeks: true)
            c.line([(204, 340), (240, 372), (312, 306)], c.ink, 30)
            c.line([(204, 340), (240, 372), (312, 306)], green, 18)
        case .usage:
            bubbleDraw(c, eyes: .open, mouth: .wavy)
            c.line([(280, 200), (252, 252), (292, 294), (258, 340), (284, 398)], c.ink, 7)
            c.sh(ci(302, 285, 13), fill, nil)
            c.sh(ci(302, 285, 5), c.ink, nil)
            c.drop(140, 252, 12, orange)
        }
    }
}
