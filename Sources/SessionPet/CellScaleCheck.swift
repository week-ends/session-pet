import AppKit
import CoreGraphics

/// 칸 크기 맞춤 명령. `--check-cell-scale`은 `SESSIONPET_TEST_HOOKS=1`이 있어야 하고, `--lint-skin-cells 경로...`는 늘 쓸 수 있다.
enum CellScaleCli {
    /// 해당 인자가 있으면 종료 코드, 없으면 nil.
    static func run(_ args: [String]) -> Int32? {
        if UpdateKit.testHooksEnabled, args.contains("--check-cell-scale") { return CellScaleCheck.run() }
        if let i = args.firstIndex(of: "--lint-skin-cells") { return lint(Array(args[(i + 1)...])) }
        return nil
    }

    /// 스킨 폴더나 `.sessionpet-skin` 파일마다 칸 크기 경고를 출력한다. 경고는 막지 않으므로 늘 0으로 끝난다.
    /// 스킨 파일은 임시 폴더에 풀어 읽고 끝나면 지운다.
    static func lint(_ paths: [String]) -> Int32 {
        let fm = FileManager.default
        for path in paths where !path.hasPrefix("--") {
            let url = URL(fileURLWithPath: path)
            var temp: URL?
            defer { if let temp { try? fm.removeItem(at: temp) } }
            var info: SkinInfo?
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                if let data = try? Data(contentsOf: url.appendingPathComponent("skin.json")),
                   let manifest = try? JSONDecoder().decode(SkinManifest.self, from: data) {
                    info = SkinInfo(id: url.lastPathComponent, name: manifest.name ?? url.lastPathComponent, manifest: manifest, folder: url)
                }
            } else if let data = try? Data(contentsOf: url) {
                let folder = fm.temporaryDirectory.appendingPathComponent("sessionpet-lint-\(UUID().uuidString)", isDirectory: true)
                temp = folder
                info = try? SkinStore.extractPreview(data: data, label: url.lastPathComponent, to: folder)
            }
            guard let info else {
                print("칸 크기 검사: \(url.lastPathComponent)을(를) 읽지 못해 건너뜀")
                continue
            }
            if let text = CellScale.warningText(CellScale.warnings(info: info)) {
                print("칸 크기 경고 \(url.lastPathComponent): \(text)")
            }
        }
        return 0
    }
}

/// 칸 크기 맞춤과 칸 전환 보간 점검. 임시 폴더에 만든 가짜 이미지만 읽고, 사용자 스킨 폴더와 설정은 열지 않는다.
enum CellScaleCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ actual: Bool) {
            if !actual {
                failures += 1
                print("실패: \(name)")
            }
        }
        func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) <= eps }

        let still = CellFrame.still(scale: 1)
        let idle = CellSubject(aspect: 450.0 / 600.0, bounds: AlphaBounds(minX: 0.1, maxX: 0.9, minY: 0.05, maxY: 1.0))
        let team = CellSubject(aspect: 1000.0 / 600.0, bounds: AlphaBounds(minX: 0.15, maxX: 0.85, minY: 0.05, maxY: 1.0))
        let wide = CellSubject(aspect: 2400.0 / 578.0, bounds: AlphaBounds(minX: 0.01, maxX: 0.99, minY: 0.05, maxY: 1.0))
        let ref = CellScale.reference(idle, frame: still)

        let teamFit = CellScale.fitSubjectHeight(team, frame: still) / ref.height
        let teamPlace = CellScale.placement(team, frame: still, reference: ref, flip: false)
        let teamShown = CellScale.shownSubjectHeight(team, frame: still, placement: teamPlace) / ref.height
        expect("세 명 합성 칸은 맞춤 방식에서 인물 높이가 유휴의 85% 미만(현행 문제 재현)", teamFit < 0.85)
        expect("세 명 합성 칸의 표시 인물 높이는 유휴와 5% 이내", abs(teamShown - 1) <= 0.05)
        let teamH = CellScale.fitHeight(aspect: team.aspect, frame: still) * teamPlace.scale
        expect("세 명 합성 칸의 인물 바닥은 유휴 인물 바닥과 같음",
               near(still.baseline + teamPlace.dy + (1 - team.bounds.maxY) * teamH, ref.bottom))
        expect("가운데 놓인 인물은 가로로 옮기지 않음", near(teamPlace.dx, 0))

        let widePlace = CellScale.placement(wide, frame: still, reference: ref, flip: false)
        let wideH = CellScale.fitHeight(aspect: wide.aspect, frame: still) * widePlace.scale
        let wideWidth = wide.bounds.width * wide.aspect * wideH
        expect("가로로 긴 칸의 표시 폭은 허용 폭 이하", wideWidth <= still.allowance + 1e-9)
        expect("가로로 긴 칸의 표시 폭은 유휴 인물 폭의 2배 이하", wideWidth <= CellScale.widthFactor * ref.width + 1e-9)
        expect("가로로 긴 칸은 맞춤 방식보다 작아지지 않음", widePlace.scale >= 1)

        let side = CellSubject(aspect: 1000.0 / 600.0, bounds: AlphaBounds(minX: 0.55, maxX: 1.0, minY: 0.3, maxY: 1.0))
        for flip in [false, true] {
            let p = CellScale.placement(side, frame: still, reference: ref, flip: flip)
            let w = CellScale.fitHeight(aspect: side.aspect, frame: still) * p.scale * side.aspect
            var lo = (side.bounds.minX - 0.5) * w
            var hi = (side.bounds.maxX - 0.5) * w
            if flip { (lo, hi) = (-hi, -lo) }
            let half = still.allowance / 2
            expect("한쪽으로 치우친 인물도 허용 폭 안에 머묾(반전 \(flip))", lo + p.dx >= -half - 1e-9 && hi + p.dx <= half + 1e-9)
        }

        func scaled(_ ratio: Double) -> CellSubject {
            let h = ref.height * ratio / CellScale.fitHeight(aspect: idle.aspect, frame: still)
            return CellSubject(aspect: idle.aspect, bounds: AlphaBounds(minX: 0.1, maxX: 0.9, minY: 1.0 - h, maxY: 1.0))
        }
        expect("인물 높이 차 10%는 그대로 둠", CellScale.placement(scaled(0.9), frame: still, reference: ref, flip: false) == .identity)
        expect("인물 높이 차 14.9%는 그대로 둠", CellScale.placement(scaled(0.851), frame: still, reference: ref, flip: false) == .identity)
        expect("인물 높이 차 15.1%는 맞춤", CellScale.placement(scaled(0.849), frame: still, reference: ref, flip: false) != .identity)

        expect("경고: 높이 비 0.61은 경고 아님", !CellScale.warns(heightRatio: 0.61, aspect: 1))
        expect("경고: 높이 비 0.59는 경고", CellScale.warns(heightRatio: 0.59, aspect: 1))
        expect("경고: 높이 비 1.39는 경고 아님", !CellScale.warns(heightRatio: 1.39, aspect: 1))
        expect("경고: 높이 비 1.41은 경고", CellScale.warns(heightRatio: 1.41, aspect: 1))
        expect("경고: 가로세로비 2.5는 경고 아님", !CellScale.warns(heightRatio: 1, aspect: 2.5))
        expect("경고: 가로세로비 2.6은 경고", CellScale.warns(heightRatio: 1, aspect: 2.6))

        let unit = AlphaBounds(minX: 0, maxX: 1, minY: 0, maxY: 1)
        func area(_ ratio: Double) -> AlphaBounds { AlphaBounds(minX: 0, maxX: ratio.squareRoot(), minY: 0, maxY: ratio.squareRoot()) }
        expect("전환: 면적 비 1.29는 즉시 바꿈", CellTransition.startScale(from: area(1.29), to: unit, reduced: false) == nil)
        if let s = CellTransition.startScale(from: area(1.3), to: unit, reduced: false) {
            expect("전환: 면적 비 1.3의 시작 배율은 변 비율", near(Double(s), 1.3.squareRoot(), 1e-6))
        } else {
            expect("전환: 면적 비 1.3은 크기 보간", false)
        }
        expect("전환: 작아지는 방향도 보간", CellTransition.startScale(from: unit, to: area(1.3), reduced: false) != nil)
        expect("전환: 움직임 줄이기면 즉시 바꿈", CellTransition.startScale(from: area(2), to: unit, reduced: true) == nil)
        expect("전환: 경계 상자가 없으면 즉시 바꿈", CellTransition.startScale(from: nil, to: unit, reduced: false) == nil)
        let size = CGSize(width: 160, height: 160)
        let anchor = CGPoint(x: 0.5, y: 0.5)
        let pivot = CellTransition.pivot(AlphaBounds(minX: 0.2, maxX: 0.6, minY: 0.1, maxY: 0.9), size: size, flipped: false)
        expect("전환: 기준점은 인물 바닥 가운데", near(Double(pivot.x), 64, 1e-6) && near(Double(pivot.y), 16, 1e-6))
        let t = CATransform3DGetAffineTransform(CellTransition.scaling(1.7, pivot: pivot, size: size, anchor: anchor))
        let r = CGPoint(x: pivot.x - anchor.x * size.width, y: pivot.y - anchor.y * size.height)
        let moved = r.applying(t)
        expect("전환: 확대해도 인물 바닥 가운데는 제자리", near(Double(moved.x), Double(r.x), 1e-6) && near(Double(moved.y), Double(r.y), 1e-6))

        for start in [0.33, 0.6, 1.4, 3.0] as [CGFloat] {
            let samples = CellTransition.samples(from: start)
            var worst = 0.0
            for (a, b) in zip(samples, samples.dropFirst()) {
                let grow = Double(a.scale + b.scale) / 2
                let hold = Double(1 / a.scale + 1 / b.scale) / 2
                worst = max(worst, abs(grow * hold - 1))
            }
            expect("전환: 시작 배율 \(start)에서 앞 그림 보정 오차 1% 이내(\(worst))", worst <= 0.01)
            expect("전환: 시작 배율 \(start) 표본은 시작값에서 1로 끝남", samples.first?.scale == start && samples.last?.scale == 1)
        }

        failures += rendered(expect: expect)

        print(failures == 0 ? "칸 크기 점검 통과" : "칸 크기 점검 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }

    static func person(width: Int, height: Int, _ b: AlphaBounds) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let w = Double(width)
        let h = Double(height)
        ctx.setFillColor(CGColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h))
        return ctx.makeImage().flatMap(SkinImageKit.pngData)
    }

    private static func rendered(expect: (String, Bool) -> Void) -> Int {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("sessionpet-cell-check-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            print("실패: 임시 폴더를 만들지 못함")
            return 1
        }
        let files: [(String, Int, Int, AlphaBounds)] = [
            ("idle.png", 450, 600, AlphaBounds(minX: 0.1, maxX: 0.9, minY: 0.05, maxY: 1.0)),
            ("team.png", 1000, 600, AlphaBounds(minX: 0.15, maxX: 0.85, minY: 0.05, maxY: 1.0)),
            ("wide.png", 2400, 578, AlphaBounds(minX: 0.01, maxX: 0.99, minY: 0.05, maxY: 1.0)),
            ("near.png", 500, 600, AlphaBounds(minX: 0.1, maxX: 0.9, minY: 0.12, maxY: 1.0)),
        ]
        for (name, w, h, b) in files {
            guard let data = person(width: w, height: h, b), (try? data.write(to: folder.appendingPathComponent(name))) != nil else {
                print("실패: 시험 이미지 \(name)을 만들지 못함")
                return 1
            }
        }
        func info(_ mode: String) -> SkinInfo? {
            let json = """
            {"name":"cell-check","scaleMode":"\(mode)","states":{"idle":["idle.png"],"subagent":["team.png"],"working":["wide.png"],"waiting":["near.png"]},
             "style":{"motion":"none","halo":false,"shadow":false,"smoothEdges":false}}
            """
            guard let manifest = try? JSONDecoder().decode(SkinManifest.self, from: Data(json.utf8)) else { return nil }
            return SkinInfo(id: "cell-check-\(mode)", name: "cell-check", manifest: manifest, folder: folder)
        }
        guard let height = info("height"), let fit = info("fit") else {
            print("실패: 시험 스킨 skin.json을 읽지 못함")
            return 1
        }
        expect("skin.json scaleMode 기본값은 height", SkinManifest().resolvedScaleMode == .height)
        expect("skin.json scaleMode fit을 읽음", fit.manifest.resolvedScaleMode == .fit)
        let px = 160.0
        func shown(_ info: SkinInfo, _ slot: SkinSlot) -> AlphaBounds? {
            guard let frame = SkinAnimator.animation(info: info, slot: slot, side: 80, scale: 2, reduced: true)?.frames.first else { return nil }
            return AccessoryBounds.compute(frame)
        }
        guard let idleH = shown(height, .idle), let teamH = shown(height, .subagent), let teamF = shown(fit, .subagent),
              let wideH = shown(height, .working), let nearH = shown(height, .waiting), let nearF = shown(fit, .waiting),
              let idleF = shown(fit, .idle) else {
            print("실패: 시험 스킨을 그리지 못함")
            return 1
        }
        expect("그림: 유휴 칸은 두 방식이 같음", idleH == idleF)
        expect("그림: 세 명 합성 칸의 인물 높이는 유휴와 5% 이내", abs(teamH.height / idleH.height - 1) <= 0.05)
        expect("그림: 맞춤 방식의 세 명 합성 칸은 유휴의 85% 미만(현행 재현)", teamF.height / idleH.height < 0.85)
        expect("그림: 세 명 합성 칸의 인물 바닥이 유휴와 1.5px 이내", abs(teamH.maxY - idleH.maxY) * px <= 1.5)
        expect("그림: 세 명 합성 칸은 가운데 정렬", abs((teamH.minX + teamH.maxX) / 2 - 0.5) * px <= 1.5)
        expect("그림: 가로로 긴 칸의 폭은 76단위 이하", wideH.width * 80 <= 76 + 2 * 80 / px)
        expect("그림: 높이 차 15% 이내 칸은 맞춤 방식과 같음", nearH == nearF)
        expect("시험 스킨의 경고 칸은 가로로 긴 작업 칸 하나", CellScale.warnings(info: height).map(\.slot) == [.working])
        expect("경고 문구에 크기 조정과 1.8 안내가 있음",
               CellScale.warningText(CellScale.warnings(info: height)).map { $0.contains("\"크기\"") && $0.contains("1.8") } ?? false)
        for (slot, b) in [(SkinSlot.idle, idleH), (.subagent, teamH), (.working, wideH)] {
            let inset = CellScale.restingBottomInset(info: height, slot: slot, side: CGFloat(px)).map(Double.init) ?? -100
            expect("바닥 여백 함수가 그린 결과와 1.5px 이내(\(slot.key))", abs(inset - (1 - b.maxY) * px) <= 1.5)
        }
        return 0
    }
}
