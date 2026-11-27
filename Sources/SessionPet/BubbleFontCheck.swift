import AppKit
import SwiftUI

/// 말풍선 글꼴 점검(`--check-font [결과 폴더]`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 사용자 글꼴 폴더는 임시 폴더 아래 `custom`으로 바꿔 쓰고 Application Support에는 쓰지 않는다. 디스크에는 가져오기로 복사하는 글꼴 파일 1개만 쓰고 끝나면 지운다. 결과 폴더를 주면 12개 글꼴 미리보기 `fonts.png`를 남긴다.
@MainActor
enum BubbleFontCheck {
    static func run(_ args: [String]) -> Int32 {
        var failures = 0
        func expect(_ name: String, _ actual: Bool) {
            if !actual {
                failures += 1
                print("실패: \(name)")
            }
        }
        _ = NSApplication.shared
        let shared = BubbleFonts.shared
        guard shared.bundledRoot != nil else {
            print("실패: 앱 번들 Resources/Fonts 를 찾지 못함(빌드한 앱으로 실행해야 함)")
            return 1
        }
        let folder = outputFolder(args)

        expect("번들 글꼴 11종 파일이 있음", BubbleBundledFont.allCases.allSatisfy { shared.bundledURL($0) != nil })
        expect("번들 글꼴 11종이 모두 등록됨", Set(shared.registerBundled()) == Set(BubbleBundledFont.allCases))
        for font in BubbleBundledFont.allCases {
            guard let url = shared.bundledURL(font) else { continue }
            let name = BubbleFonts.descriptors(at: url).first.flatMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
            expect("\(font.label) PostScript 이름 \(font.postScriptName)", name == font.postScriptName)
            expect("\(font.label) 이름으로 글꼴을 만들 수 있음", NSFont(name: font.postScriptName, size: 13) != nil)
            expect("\(font.label) 한글 문장 렌더 폭이 0보다 큼", textWidth(shared.font(.bundled(font), size: 13, step: .normal)) > 0)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            expect("\(font.label) 파일 크기가 0.5MB 이상 4MB 이하", size > 500_000 && size < 4_000_000)
            let license = shared.bundledRoot?.appendingPathComponent(font.folder).appendingPathComponent(BubbleBundledFont.licenseFileName)
            let text = license.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
            expect("\(font.label) OFL.txt 첫 줄이 Copyright", text.hasPrefix("Copyright"))
            expect("\(font.label) OFL.txt에 OFL 1.1 문구", text.contains("SIL OPEN FONT LICENSE Version 1.1"))
        }
        expect("번들 글꼴 11종 등록", BubbleBundledFont.allCases.count == 11)
        expect("라이선스 파일 11개를 찾음", shared.licenseURLs().count == 11)
        expect("번들 글꼴 이름", BubbleBundledFont.allCases.map(\.label) == ["주아", "큐트폰트", "푸어스토리", "싱글데이", "개구", "나눔손글씨 펜", "도현", "연성", "해바라기", "나눔고딕", "송명"])
        expect("번들 글꼴 PostScript 이름", BubbleBundledFont.allCases.map(\.postScriptName) == ["Jua-Regular", "CuteFont-Regular", "PoorStory-Regular", "SingleDay-Regular", "Gaegu-Regular", "NanumPen-Regular", "DoHyeon-Regular", "YeonSung-Regular", "Sunflower-Medium", "NanumGothic", "SongMyung-Regular"])
        expect("번들 글꼴 파일 이름", BubbleBundledFont.allCases.map(\.fileName) == ["Jua-Regular.ttf", "CuteFont-Regular.ttf", "PoorStory-Regular.ttf", "SingleDay-Regular.ttf", "Gaegu-Regular.ttf", "NanumPenScript-Regular.ttf", "DoHyeon-Regular.ttf", "YeonSung-Regular.ttf", "Sunflower-Medium.ttf", "NanumGothic-Regular.ttf", "SongMyung-Regular.ttf"])
        expect("글꼴 선택 목록은 시스템 포함 12종", 1 + BubbleBundledFont.allCases.count == 12)

        expect("글자 크기 3단계", BubbleFontSize.allCases.count == 3)
        expect("글자 크기 이름", BubbleFontSize.allCases.map(\.label) == ["작게", "보통", "크게"])
        expect("글자 크기 배율이 작게 < 보통(1) < 크게", BubbleFontSize.small.scale < 1 && BubbleFontSize.normal.scale == 1 && BubbleFontSize.large.scale > 1)
        for choice in [BubbleFontChoice.system, .bundled(.jua)] {
            let widths = BubbleFontSize.allCases.map { step in textWidth(shared.font(choice, size: 13, step: step)) }
            expect("\(choice.stored) 글자 크기가 단계마다 커짐", widths[0] < widths[1] && widths[1] < widths[2])
        }

        expect("보정 계수 표", BubbleFontChoice.system.sizeCorrection == 1 && BubbleFontChoice.bundled(.jua).sizeCorrection == 1 && BubbleFontChoice.bundled(.dohyeon).sizeCorrection == 1.10 && BubbleFontChoice.bundled(.nanumpen).sizeCorrection == 1.35 && BubbleFontChoice.bundled(.nanumgothic).sizeCorrection == 0.95 && BubbleFontChoice.bundled(.gaegu).sizeCorrection == 1.25 && BubbleFontChoice.bundled(.sunflower).sizeCorrection == 1 && BubbleFontChoice.bundled(.songmyung).sizeCorrection == 1 && BubbleFontChoice.bundled(.cutefont).sizeCorrection == 1.50 && BubbleFontChoice.bundled(.poorstory).sizeCorrection == 1.10 && BubbleFontChoice.bundled(.singleday).sizeCorrection == 1.10 && BubbleFontChoice.bundled(.yeonsung).sizeCorrection == 1 && BubbleFontChoice.custom("a.ttf").sizeCorrection == 1)
        let sampleChoices: [BubbleFontChoice] = [.system] + BubbleBundledFont.allCases.map { .bundled($0) }
        var normalHeights: [Double] = []
        for choice in sampleChoices {
            let heights = BubbleFontSize.allCases.map { step in inkHeight(shared.font(choice, size: 13, step: step)) }
            expect("\(choice.stored) 크기 3단계가 렌더 높이 단조 증가(\(heights))", heights[0] < heights[1] && heights[1] < heights[2])
            expect("\(choice.stored) 작게와 크게의 높이 차가 20% 이상(\(heights))", heights[2] / heights[0] >= 1.2)
            normalHeights.append(heights[1])
        }
        expect("시스템과 번들 11종 높이를 모두 측정", normalHeights.count == 12 && normalHeights.allSatisfy { $0 > 0 })
        if let low = normalHeights.min(), let high = normalHeights.max() {
            expect("보정 뒤 12글꼴 한글 높이 차 10% 이내(\(normalHeights))", (high - low) / high <= 0.10)
        }

        expect("기본 스타일 글꼴은 시스템, 크기는 보통", BubbleStyle.standard.font == .system && BubbleStyle.standard.fontSize == .normal)
        expect("글꼴을 쓰지 않으면 직렬화에 글꼴 항목이 없음", BubbleStyle.standard.serialized == #"{"bordered":true,"color":"standard","shape":"roundedBox"}"#)
        expect("글꼴 항목이 없는 이전 저장값은 시스템과 보통", BubbleStyle(stored: #"{"bordered":false,"color":"pink","shape":"cloud"}"#) == BubbleStyle(shape: .cloud, color: .pink, bordered: false))
        expect("이전 저장값을 다시 직렬화해도 같은 글자열", BubbleStyle(stored: #"{"bordered":false,"color":"pink","shape":"cloud"}"#).serialized == #"{"bordered":false,"color":"pink","shape":"cloud"}"#)
        expect("글꼴 저장 문자열", BubbleStyle(font: .bundled(.jua), fontSize: .large).serialized == #"{"bordered":true,"color":"standard","font":"jua","fontSize":"large","shape":"roundedBox"}"#)
        var roundTrips = true
        let choices: [BubbleFontChoice] = [.system] + BubbleBundledFont.allCases.map { .bundled($0) } + [.custom("My Font.ttf")]
        for font in choices {
            for size in BubbleFontSize.allCases {
                let style = BubbleStyle(shape: .speech, color: .mint, bordered: false, font: font, fontSize: size)
                if BubbleStyle(stored: style.serialized) != style { roundTrips = false }
            }
        }
        expect("모든 글꼴과 크기 직렬화 후 복원", roundTrips)
        expect("모르는 글꼴은 그 항목만 시스템", BubbleStyle(stored: #"{"shape":"memo","color":"dark","font":"hand","fontSize":"large"}"#) == BubbleStyle(shape: .memo, color: .dark, bordered: true, font: .system, fontSize: .large))
        expect("모르는 글꼴 크기는 그 항목만 보통", BubbleStyle(stored: #"{"shape":"memo","font":"dohyeon","fontSize":"huge"}"#) == BubbleStyle(shape: .memo, font: .bundled(.dohyeon), fontSize: .normal))
        expect("글꼴 항목이 문자열이 아니면 시스템", BubbleStyle(stored: #"{"shape":"cloud","font":3}"#) == BubbleStyle(shape: .cloud))
        expect("폴더를 벗어나는 개인 글꼴 이름은 시스템", BubbleStyle(stored: #"{"font":"custom:../x.ttf"}"#).font == .system && BubbleStyle(stored: #"{"font":"custom:"}"#).font == .system && BubbleStyle(stored: #"{"font":"custom:a/b.ttf"}"#).font == .system)
        expect("개인 글꼴 이름 복원", BubbleStyle(stored: #"{"font":"custom:abc.otf"}"#).font == .custom("abc.otf"))
        expect("단순 파일 이름 판정", BubbleFonts.isPlainFileName("a.ttf") && !BubbleFonts.isPlainFileName("../a.ttf") && !BubbleFonts.isPlainFileName(".hidden.ttf") && !BubbleFonts.isPlainFileName("") && !BubbleFonts.isPlainFileName("a/b.ttf"))

        expect("진단 줄 기본", BubbleStyle.diagnosticsLine(stored: nil) == "말풍선: 둥근 상자/기본 흰색/글꼴 시스템")
        expect("진단 줄 기본 글꼴", BubbleStyle.diagnosticsLine(stored: BubbleStyle(font: .bundled(.nanumpen)).serialized) == "말풍선: 둥근 상자/기본 흰색/글꼴 나눔손글씨 펜")
        let customLine = BubbleStyle.diagnosticsLine(stored: BubbleStyle(font: .custom("Secret Name.ttf")).serialized)
        expect("진단 줄 개인 글꼴은 종류만", customLine == "말풍선: 둥근 상자/기본 흰색/글꼴 내 글꼴" && !customLine.contains("Secret"))

        let off = [BubbleStyle.defaultsKey: ""]
        let onBundled = [BubbleStyle.defaultsKey: BubbleStyle(font: .bundled(.jua)).serialized]
        let onCustom = [BubbleStyle.defaultsKey: BubbleStyle(font: .custom("Secret Name.ttf"), fontSize: .large).serialized]
        expect("글꼴을 바꾸면 setting_changed bubble-style 한 건", Telemetry.settingChangeEvents(old: off, new: onBundled, ts: 1).map(\.feature) == ["bubble-style"])
        expect("크기만 바뀌어도 한 건", Telemetry.settingChangeEvents(old: onBundled, new: [BubbleStyle.defaultsKey: BubbleStyle(font: .bundled(.jua), fontSize: .small).serialized], ts: 1).count == 1)
        if let body = Telemetry.settingChangeBody(old: off, new: onCustom, ts: 1), let text = String(data: body, encoding: .utf8) {
            expect("페이로드에 글꼴 이름과 파일 이름이 없음", !text.contains("Secret") && !text.contains("jua") && !text.contains("font") && !text.contains("large"))
            expect("페이로드에 bubble-style이 있음", text.contains("\"bubble-style\""))
        } else {
            expect("페이로드 생성", false)
        }

        checkCustomImport(shared: shared, expect: expect)

        let item = BubbleItem(sessionId: "demo", title: "결제 취소 API 리뷰 반영", phrase: "답 기다려요", since: Date().addingTimeInterval(-150), notice: false, next: "방식 A·B 중 선택해 답하기")
        NSApp.appearance = NSAppearance(named: .aqua)
        var renders: [BubbleFontChoice: RGBABuffer] = [:]
        let rendered: [BubbleFontChoice] = [.system] + BubbleBundledFont.allCases.map { .bundled($0) }
        for choice in rendered {
            let view = BubbleView(model: BubbleModel(style: BubbleStyle(font: choice), item: item), tailX: 160, tailOnBottom: true, onTap: {})
            for _ in 0..<2 { _ = render(view) }
            if let buffer = render(view) { renders[choice] = buffer }
        }
        expect("12개 글꼴 렌더 생성", renders.count == 12)
        expect("12개 글꼴의 말풍선 그림이 서로 다름", Set(renders.values.map { $0.pixels }).count == 12)
        let systemView = BubbleView(model: BubbleModel(style: BubbleStyle(font: .system), item: item), tailX: 160, tailOnBottom: true, onTap: {})
        let missing = BubbleView(model: BubbleModel(style: BubbleStyle(font: .custom("missing-\(UUID().uuidString).ttf")), item: item), tailX: 160, tailOnBottom: true, onTap: {})
        for _ in 0..<3 {
            _ = render(systemView)
            _ = render(missing)
        }
        let systemBuffer = render(systemView)
        let missingBuffer = render(missing)
        expect("없는 개인 글꼴은 시스템 글꼴과 같은 그림", missingBuffer != nil && missingBuffer?.pixels == systemBuffer?.pixels)
        NSApp.appearance = nil

        if let folder {
            expect("미리보기 PNG 저장", writePreview(to: folder, item: item))
        }

        print(failures == 0 ? "통과: 말풍선 글꼴" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }

    /// 개인 글꼴 가져오기를 임시 폴더에서 확인한다. 번들 글꼴 파일을 원본으로 쓰고, 디스크에 쓰는 글꼴 파일은 가져오기로 복사하는 1개뿐이다.
    /// 확장자와 크기에 따른 거절은 `precheck`를 직접 부르고, 깨진 파일은 쓰기 없이 이미 있는 비글꼴 파일을 읽어 확인한다.
    private static func checkCustomImport(shared: BubbleFonts, expect: (String, Bool) -> Void) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sessionpet-font-check-\(UUID().uuidString)", isDirectory: true)
        let customFolder = root.appendingPathComponent("custom", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            expect("시험 폴더 만들기", false)
            return
        }
        let fonts = BubbleFonts(bundledRoot: shared.bundledRoot, customFolder: customFolder)
        expect("시험용 글꼴 폴더는 Application Support가 아님", !customFolder.path.contains("Application Support") && fonts.customFonts.isEmpty)
        guard let jua = shared.bundledURL(.jua) else {
            expect("번들 Jua 파일", false)
            return
        }
        let fileName = jua.lastPathComponent

        let imported = fonts.importFont(from: jua)
        expect("번들 글꼴 파일을 가져옴", (try? imported.get().fileName) == fileName)
        expect("가져온 파일이 사용자 글꼴 폴더에 있음", fm.fileExists(atPath: customFolder.appendingPathComponent(fileName).path))
        expect("목록에 내 글꼴 한 건", fonts.customFonts.count == 1 && fonts.customFonts.first?.fileName == fileName && !(fonts.customFonts.first?.displayName.isEmpty ?? true))
        expect("개인 글꼴 PostScript 이름", fonts.postScriptName(for: .custom(fileName)) == BubbleBundledFont.jua.postScriptName)
        expect("개인 글꼴 선택이 그대로 유지됨", fonts.resolved(.custom(fileName)) == .custom(fileName))
        expect("원본 파일은 그대로 남음", fm.fileExists(atPath: jua.path))

        if case .failure(let error) = fonts.importFont(from: jua) {
            expect("같은 파일 이름은 덮어쓰지 않고 거절", error == .duplicate)
        } else {
            expect("같은 파일 이름은 덮어쓰지 않고 거절", false)
        }

        let hosts = URL(fileURLWithPath: "/etc/hosts")
        expect("깨진 파일은 글꼴로 읽히지 않음", BubbleFonts.descriptors(at: hosts).first == nil)
        expect("글꼴 확장자가 아니면 거절", BubbleFonts.precheck(pathExtension: "txt", size: 4) == .unsupportedType)
        expect("빈 파일은 거절", BubbleFonts.precheck(pathExtension: "otf", size: 0) == .unreadable)
        expect("30MB를 넘으면 거절", BubbleFonts.precheck(pathExtension: "ttf", size: BubbleFonts.maxFileBytes + 1) == .tooLarge)
        expect("30MB 이하 글꼴 확장자는 통과", BubbleFonts.precheck(pathExtension: "TTF", size: BubbleFonts.maxFileBytes) == nil)
        expect("거절한 뒤에도 폴더에는 내 글꼴 한 건만 있음", fonts.customFonts.count == 1 && ((try? fm.contentsOfDirectory(atPath: customFolder.path))?.count == 1))

        fonts.removeCustom(fileName: fileName)
        expect("지우기는 파일과 목록을 함께 지움", !fm.fileExists(atPath: customFolder.appendingPathComponent(fileName).path) && fonts.customFonts.isEmpty)
        expect("개인 글꼴 파일이 사라지면 시스템 기본으로 복귀", fonts.resolved(.custom(fileName)) == .system && fonts.postScriptName(for: .custom(fileName)) == nil)

        let outside = root.appendingPathComponent("outside.tmp")
        fm.createFile(atPath: outside.path, contents: Data("x".utf8))
        fonts.removeCustom(fileName: "../outside.tmp")
        expect("폴더 밖 파일은 지우지 않음", fm.fileExists(atPath: outside.path))
    }

    private static func outputFolder(_ args: [String]) -> String? {
        guard let i = args.firstIndex(of: "--check-font"), args.count > i + 1, !args[i + 1].hasPrefix("--") else { return nil }
        return args[i + 1]
    }

    private static func render<V: View>(_ view: V) -> RGBABuffer? {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
        renderer.scale = 2
        return renderer.cgImage.flatMap { RGBABuffer($0) }
    }

    /// 한글 음절 하나씩 그려 잉크가 닿은 세로 픽셀 수(배율 4)를 구하고 평균을 낸다. 손글씨 글꼴은 글자마다 높낮이가 달라 한 줄 전체의 최대 높이로는 눈에 보이는 크기를 비교할 수 없다.
    private static func inkHeight(_ font: Font) -> Double {
        var total = 0.0
        var counted = 0.0
        for syllable in "결제취소리뷰반영답기다려요방식" {
            let view = Text(String(syllable)).font(font).fixedSize().padding(4).foregroundStyle(Color.black)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 4
            guard let buffer = renderer.cgImage.flatMap({ RGBABuffer($0) }) else { continue }
            var top = buffer.height
            var bottom = -1
            for y in 0..<buffer.height {
                for x in 0..<buffer.width where buffer.pixels[(y * buffer.width + x) * 4 + 3] > 40 {
                    top = min(top, y)
                    bottom = max(bottom, y)
                    break
                }
            }
            if bottom >= top {
                total += Double(bottom - top + 1)
                counted += 1
            }
        }
        return counted > 0 ? total / counted : 0
    }

    private static func textWidth(_ font: Font) -> Int {
        let view = Text("결제 취소 API 리뷰 반영").font(font).fixedSize().foregroundStyle(Color.black)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.cgImage?.width ?? 0
    }

    private static func writePreview(to folder: String, item: BubbleItem) -> Bool {
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        } catch {
            return false
        }
        let item = item.spoken(as: "노노카")
        let rows: [(String, BubbleFontChoice)] = [("시스템 기본", .system)] + BubbleBundledFont.allCases.map { ($0.label, .bundled($0)) }
        let sizes: [BubbleFontSize] = [.small, .normal, .large]
        let scene = VStack(spacing: 4) {
            HStack(spacing: 20) {
                Color.clear.frame(width: 110, height: 1)
                ForEach(sizes, id: \.self) { size in
                    Text(size.label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.black.opacity(0.7))
                        .frame(width: BubbleView.width + BubbleView.margin * 2)
                }
            }
            ForEach(rows, id: \.0) { row in
                HStack(spacing: 20) {
                    Text(row.0)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.black.opacity(0.7))
                        .frame(width: 110, alignment: .trailing)
                    ForEach(sizes, id: \.self) { size in
                        BubbleView(model: BubbleModel(style: BubbleStyle(font: row.1, fontSize: size), item: item), tailX: 160, tailOnBottom: true, onTap: {})
                    }
                }
            }
        }
        .padding(24)
        .background(Color(red: 0.86, green: 0.88, blue: 0.92))
        .environment(\.colorScheme, .light)
        NSApp.appearance = NSAppearance(named: .aqua)
        defer { NSApp.appearance = nil }
        let renderer = ImageRenderer(content: scene)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
        let path = folder + "/fonts.png"
        guard BundledSkins.writeOutput(png, toPath: path) else { return false }
        print(path)
        return true
    }
}
