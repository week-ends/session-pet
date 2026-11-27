import AppKit
import CoreGraphics

/// 가장자리 부드럽게 강도 점검(`--check-edge-smooth`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 계단 모양 알파 이미지를 메모리와 임시 폴더에서만 만들고 사용자 스킨과 설정은 건드리지 않는다.
@MainActor
enum EdgeSmoothCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }

        let side = 124
        let stair = staircase(side: side, shift: 0)
        let source = RGBABuffer(stair)
        expect("시험 이미지는 계단 알파라 중간 알파가 없음", source.map { middleCount($0) == 0 && opaqueCount($0) > 1000 } ?? false)

        if let source {
            var previousMiddle = 0
            for radius in [0.5, 1.0, 2.0, 3.0] {
                var buffer = source
                EdgeSmoother.smooth(&buffer, radius: radius)
                let middle = middleCount(buffer)
                expect("강도 \(radius)에서 가장자리에 중간 알파 픽셀이 생김(\(middle))", middle > 20)
                expect("강도가 클수록 중간 알파 픽셀이 늘어남(\(radius): \(previousMiddle) -> \(middle))", middle > previousMiddle)
                previousMiddle = middle
                var interiorSame = true
                var farSame = true
                var validPremultiplied = true
                let reach = Int((2 * radius).rounded(.up)) + 1
                for y in 0..<side {
                    for x in 0..<side {
                        let i = (y * side + x) * 4
                        let a0 = source.pixels[i + 3]
                        let a1 = buffer.pixels[i + 3]
                        if a0 == 255 && a1 == 255 && Array(source.pixels[i..<(i + 4)]) != Array(buffer.pixels[i..<(i + 4)]) { interiorSame = false }
                        if distanceToEdge(source, x: x, y: y, limit: reach) > reach && a0 != a1 { farSame = false }
                        if buffer.pixels[i] > a1 || buffer.pixels[i + 1] > a1 || buffer.pixels[i + 2] > a1 { validPremultiplied = false }
                    }
                }
                expect("강도 \(radius)에서 원래 불투명하고 그대로 불투명한 픽셀의 색은 같음", interiorSame)
                expect("강도 \(radius)에서 가장자리에서 \(reach)픽셀 넘게 떨어진 알파는 같음", farSame)
                expect("강도 \(radius)에서 곱해진 색이 알파를 넘지 않음", validPremultiplied)
                var straightOK = true
                for y in 0..<side {
                    for x in 0..<side {
                        let i = (y * side + x) * 4
                        let a1 = Int(buffer.pixels[i + 3])
                        guard source.pixels[i + 3] == 255, a1 > 0 else { continue }
                        let r = Int(buffer.pixels[i]) * 255 / a1
                        let g = Int(buffer.pixels[i + 1]) * 255 / a1
                        let b = Int(buffer.pixels[i + 2]) * 255 / a1
                        if abs(r - 220) > 4 || abs(g - 90) > 4 || abs(b - 40) > 4 { straightOK = false }
                    }
                }
                expect("강도 \(radius)에서 원래 불투명한 픽셀의 원래 색(곱하기 전)이 유지됨", straightOK)
                let area0 = alphaSum(source)
                let area1 = alphaSum(buffer)
                expect("강도 \(radius)에서 알파 합이 3% 이내로 유지됨(\(area0) -> \(area1))", abs(Double(area1 - area0)) / Double(area0) < 0.03)
            }
            var zero = source
            EdgeSmoother.smooth(&zero, radius: 0)
            expect("강도 0이면 픽셀이 원본과 같음", zero.pixels == source.pixels)
            expect("강도 0이면 이미지 객체를 그대로 돌려줌", EdgeSmoother.smooth(stair, radius: 0) === stair)
            var legacy = source
            EdgeSmoother.smooth(&legacy)
            var one = source
            EdgeSmoother.smooth(&one, radius: 1)
            expect("기본 강도는 종전 [1 4 6 4 1] 결과와 같음", legacy.pixels == one.pixels && EdgeSmoother.kernel(radius: 1) == [1, 4, 6, 4, 1])
            expect("강도 3은 3보다 큰 값도 3으로 자름", EdgeSmoother.kernel(radius: 9) == EdgeSmoother.kernel(radius: 3))
        } else {
            expect("시험 이미지 읽기", false)
        }

        func manifest(_ radius: Double?) -> SkinManifest {
            var style = SlotStyle(motion: SkinMotion.none, shadow: false)
            style.smoothEdges = radius.map { SmoothRadius($0) }
            var m = SkinManifest()
            m.style = style
            return m
        }
        func resolved(_ skin: Double?, global: Double, animated: Bool = false) -> Double {
            ResolvedStyle(slot: .idle, manifest: skin == nil ? SkinManifest() : manifest(skin), animated: animated, smoothGlobal: global).smoothRadius
        }
        expect("스킨 값이 없으면 전체 강도를 씀(1.0)", resolved(nil, global: 1) == 1)
        expect("스킨 값이 없으면 전체 강도를 씀(2.5)", resolved(nil, global: 2.5) == 2.5)
        expect("전체 0이면 스킨 값이 3이어도 끔", resolved(3, global: 0) == 0)
        expect("전체 0이면 스킨 값이 없어도 끔", resolved(nil, global: 0) == 0)
        expect("전체가 0보다 크면 스킨 값을 따름", resolved(2, global: 1) == 2)
        expect("전체가 0보다 크면 스킨 0(끔)을 따름", resolved(0, global: 3) == 0)
        expect("스킨 값이 3보다 크면 3으로 자름", resolved(7, global: 1) == 3)
        expect("전체 값이 음수이면 끔", resolved(nil, global: -2) == 0)

        func decode(_ json: String) -> SlotStyle? {
            try? JSONDecoder().decode(SlotStyle.self, from: Data(json.utf8))
        }
        expect("구버전 true는 기본 강도 1", decode(#"{"smoothEdges":true}"#)?.smoothEdges?.radius == 1)
        expect("구버전 false는 0", decode(#"{"smoothEdges":false}"#)?.smoothEdges?.radius == 0)
        expect("숫자 2.5를 읽음", decode(#"{"smoothEdges":2.5}"#)?.smoothEdges?.radius == 2.5)
        expect("정수 2를 읽음", decode(#"{"smoothEdges":2}"#)?.smoothEdges?.radius == 2)
        expect("범위 밖 숫자는 3으로 자름", decode(#"{"smoothEdges":9}"#)?.smoothEdges?.radius == 3)
        expect("음수는 0으로 자름", decode(#"{"smoothEdges":-1}"#)?.smoothEdges?.radius == 0)
        expect("문자열 값은 그 항목만 비우고 나머지는 읽음", decode(#"{"smoothEdges":"x","size":120}"#).map { $0.smoothEdges == nil && $0.size == 120 } ?? false)
        expect("키가 없으면 비어 있음", decode(#"{"size":120}"#)?.smoothEdges == nil)
        func encoded(_ radius: Double?) -> String {
            var style = SlotStyle()
            style.smoothEdges = radius.map { SmoothRadius($0) }
            return String(decoding: (try? JSONEncoder().encode(style)) ?? Data(), as: UTF8.self)
        }
        expect("0은 구버전이 끔으로 읽게 false로 저장됨", encoded(0).contains(#""smoothEdges":false"#))
        expect("2.5는 숫자로 저장됨", encoded(2.5).contains(#""smoothEdges":2.5"#))
        expect("값이 없으면 저장 문자열에 키가 없음", !encoded(nil).contains("smoothEdges"))
        expect("기본 설정은 저장 문자열에 키가 없음", !String(decoding: (try? JSONEncoder().encode(SkinManifest())) ?? Data(), as: UTF8.self).contains("smoothEdges"))
        for radius in [0.0, 0.5, 1.0, 3.0] {
            if let data = try? JSONEncoder().encode(manifest(radius)), let back = try? JSONDecoder().decode(SkinManifest.self, from: data) {
                expect("강도 \(radius)이 저장 후 복원됨", back.style?.smoothEdges?.radius == radius)
            } else {
                expect("설정 직렬화(\(radius))", false)
            }
        }
        struct LegacyStyle: Decodable {
            var smoothEdges: Bool?
            var size: Double?
            enum CodingKeys: String, CodingKey { case smoothEdges, size }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                smoothEdges = c.lenient(Bool.self, forKey: .smoothEdges)
                size = c.lenient(Double.self, forKey: .size)
            }
        }
        if let old = try? JSONDecoder().decode(LegacyStyle.self, from: Data(#"{"smoothEdges":2.5,"size":120}"#.utf8)) {
            expect("숫자를 모르는 구버전 읽기는 실패하지 않고 그 항목만 비움", old.smoothEdges == nil && old.size == 120)
        } else {
            expect("구버전 읽기 방식이 숫자에서 실패함", false)
        }
        if let old = try? JSONDecoder().decode(LegacyStyle.self, from: Data(encoded(0).utf8)) {
            expect("강도 0은 구버전 읽기에서 끔으로 읽힘", old.smoothEdges == false)
        } else {
            expect("구버전 읽기 방식이 0에서 실패함", false)
        }

        expect("전체 저장값이 없으면 기본 강도 1", EdgeSmoothing.stored(nil) == 1)
        expect("종전 Bool true 저장값은 1", EdgeSmoothing.stored(NSNumber(value: true)) == 1)
        expect("종전 Bool false 저장값은 0", EdgeSmoothing.stored(NSNumber(value: false)) == 0)
        expect("숫자 저장값 2.5를 읽음", EdgeSmoothing.stored(NSNumber(value: 2.5)) == 2.5)
        expect("숫자 저장값 0을 읽음", EdgeSmoothing.stored(NSNumber(value: 0.0)) == 0)
        expect("숫자 저장값 1.0도 1", EdgeSmoothing.stored(NSNumber(value: 1.0)) == 1)
        expect("범위 밖 저장값은 3으로 자름", EdgeSmoothing.stored(NSNumber(value: 8.0)) == 3)
        expect("문자열 저장값은 기본 강도", EdgeSmoothing.stored("x") == 1)
        expect("표시 문자열: 0은 끔", EdgeSmoothing.label(0) == "끔")
        expect("표시 문자열: 1.5", EdgeSmoothing.label(1.5) == "1.5px")

        expect("스킨 강도가 다르면 캐시 키(매니페스트 해시)가 다름", manifest(1).hashValue != manifest(2).hashValue && manifest(0).hashValue != manifest(0.5).hashValue)
        expect("스킨 강도가 다르면 해석된 스타일이 다름", ResolvedStyle(slot: .idle, manifest: manifest(1), animated: false, smoothGlobal: 1) != ResolvedStyle(slot: .idle, manifest: manifest(2), animated: false, smoothGlobal: 1))
        expect("전체 강도가 다르면 해석된 스타일이 다름", ResolvedStyle(slot: .idle, manifest: SkinManifest(), animated: false, smoothGlobal: 1) != ResolvedStyle(slot: .idle, manifest: SkinManifest(), animated: false, smoothGlobal: 2))

        func still(_ radius: Double?, global: Double) -> RGBABuffer? {
            let m = manifest(radius)
            let style = ResolvedStyle(slot: .idle, manifest: m, animated: false, smoothGlobal: global)
            return StillSkinRenderer.animation(source: .alternate([stair], interval: 1), style: style, side: 80, scale: 2, manifest: m, reduced: true)?
                .frames.first.flatMap { RGBABuffer($0) }
        }
        if let src = source, let zero = still(0, global: 1), let mid = still(1, global: 1), let strong = still(3, global: 1), let fromGlobal = still(nil, global: 3), let allOff = still(3, global: 0) {
            expect("정지 이미지 0이면 중간 알파 없음", middleCount(zero) == 0)
            expect("정지 이미지 0이면 불투명 픽셀 수가 원본과 같음", opaqueCount(zero) == opaqueCount(src))
            expect("정지 이미지 중간 강도에서 중간 알파 생김(\(middleCount(mid)))", middleCount(mid) > 20)
            expect("정지 이미지 강도 3은 강도 1보다 중간 알파가 많음(\(middleCount(mid)) -> \(middleCount(strong)))", middleCount(strong) > middleCount(mid))
            expect("스킨 값이 없으면 전체 강도 3으로 그림", fromGlobal.pixels == strong.pixels)
            expect("전체 0이면 스킨 강도 3이어도 중간 알파 없음", middleCount(allOff) == 0 && opaqueCount(allOff) == opaqueCount(src))
            if let again = still(0, global: 1) {
                expect("0이면 같은 입력의 결과가 항상 같음", again.pixels == zero.pixels)
            }
        } else {
            expect("정지 이미지 렌더 생성", false)
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sessionpet-edge-smooth-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let gif = folder.appendingPathComponent("frames.tmp")
        let frames = [staircase(side: 160, shift: 0), staircase(side: 160, shift: 6), staircase(side: 160, shift: 12)]
        if GifDecoder.write(frames: frames, delay: 0.1, to: gif) {
            func gifCounts(_ radius: Double, global: Double = 3) -> [Int]? {
                let m = manifest(radius)
                let style = ResolvedStyle(slot: .idle, manifest: m, animated: true, smoothGlobal: global)
                return GifDecoder.animation(url: gif, side: 80, scale: 2, manifest: m, style: style)?
                    .frames.compactMap { RGBABuffer($0) }.map { middleCount($0) }
            }
            if let off = gifCounts(0), let mid = gifCounts(1), let strong = gifCounts(3), let allOff = gifCounts(3, global: 0) {
                expect("GIF 0이면 모든 프레임에 중간 알파가 없음(\(off))", off.count == 3 && off.allSatisfy { $0 == 0 })
                expect("GIF 중간 강도면 모든 프레임에 중간 알파가 생김(\(mid))", mid.count == 3 && mid.allSatisfy { $0 > 20 })
                expect("GIF 강도 3은 모든 프레임에서 강도 1보다 중간 알파가 많음(\(mid) -> \(strong))", strong.count == 3 && zip(strong, mid).allSatisfy { $0 > $1 })
                expect("GIF 전체 0이면 모든 프레임에 중간 알파가 없음(\(allOff))", allOff.count == 3 && allOff.allSatisfy { $0 == 0 })
            } else {
                expect("GIF 애니메이션 생성", false)
            }
        } else {
            expect("시험 GIF 쓰기", false)
        }

        print(failures == 0 ? "통과: 가장자리 부드럽게" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }

    /// 대각선 경계가 계단으로 남는 원형 알파 이미지. 알파는 0 또는 255뿐이다.
    private static func staircase(side: Int, shift: Int) -> CGImage {
        var b = RGBABuffer(width: side, height: side)
        let c = Double(side) / 2 + Double(shift) / 4
        let r = Double(side) / 2 - 8
        for y in 0..<side {
            for x in 0..<side {
                let dx = Double(x) + 0.5 - c
                let dy = Double(y) + 0.5 - Double(side) / 2
                guard dx * dx + dy * dy <= r * r else { continue }
                let i = (y * side + x) * 4
                b.pixels[i] = 220
                b.pixels[i + 1] = 90
                b.pixels[i + 2] = 40
                b.pixels[i + 3] = 255
            }
        }
        return b.cgImage()!
    }

    private static func middleCount(_ b: RGBABuffer) -> Int {
        var n = 0
        for i in stride(from: 3, to: b.pixels.count, by: 4) where b.pixels[i] > 8 && b.pixels[i] < 247 { n += 1 }
        return n
    }

    private static func opaqueCount(_ b: RGBABuffer) -> Int {
        var n = 0
        for i in stride(from: 3, to: b.pixels.count, by: 4) where b.pixels[i] >= 247 { n += 1 }
        return n
    }

    private static func alphaSum(_ b: RGBABuffer) -> Int {
        var n = 0
        for i in stride(from: 3, to: b.pixels.count, by: 4) { n += Int(b.pixels[i]) }
        return n
    }

    private static func distanceToEdge(_ b: RGBABuffer, x: Int, y: Int, limit: Int) -> Int {
        let a = b.alpha(x, y)
        for d in 1...limit {
            for dy in -d...d {
                for dx in -d...d where max(abs(dx), abs(dy)) == d {
                    let xx = x + dx, yy = y + dy
                    guard xx >= 0, yy >= 0, xx < b.width, yy < b.height else { continue }
                    if b.alpha(xx, yy) != a { return d }
                }
            }
        }
        return limit + 1
    }
}
