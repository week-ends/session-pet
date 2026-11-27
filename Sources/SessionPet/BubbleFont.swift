import AppKit
import CoreText
import SwiftUI

/// 앱에 넣어 배포하는 무료 글꼴. 모두 SIL Open Font License 1.1이고 Google Fonts 저장소의 원본 파일을 그대로 쓴다.
enum BubbleBundledFont: String, CaseIterable, Sendable {
    case jua
    case cutefont
    case poorstory
    case singleday
    case gaegu
    case nanumpen
    case dohyeon
    case yeonsung
    case sunflower
    case nanumgothic
    case songmyung

    /// 설정 창에 보이는 이름.
    var label: String {
        switch self {
        case .jua: return "주아"
        case .cutefont: return "큐트폰트"
        case .poorstory: return "푸어스토리"
        case .singleday: return "싱글데이"
        case .gaegu: return "개구"
        case .nanumpen: return "나눔손글씨 펜"
        case .dohyeon: return "도현"
        case .yeonsung: return "연성"
        case .sunflower: return "해바라기"
        case .nanumgothic: return "나눔고딕"
        case .songmyung: return "송명"
        }
    }

    /// `Resources/Fonts` 아래 하위 폴더 이름.
    var folder: String {
        switch self {
        case .jua: return "Jua"
        case .cutefont: return "CuteFont"
        case .poorstory: return "PoorStory"
        case .singleday: return "SingleDay"
        case .gaegu: return "Gaegu"
        case .nanumpen: return "NanumPenScript"
        case .dohyeon: return "DoHyeon"
        case .yeonsung: return "YeonSung"
        case .sunflower: return "Sunflower"
        case .nanumgothic: return "NanumGothic"
        case .songmyung: return "SongMyung"
        }
    }

    /// 원본 글꼴 파일 이름. 바꾸지 않는다.
    var fileName: String {
        switch self {
        case .jua: return "Jua-Regular.ttf"
        case .cutefont: return "CuteFont-Regular.ttf"
        case .poorstory: return "PoorStory-Regular.ttf"
        case .singleday: return "SingleDay-Regular.ttf"
        case .gaegu: return "Gaegu-Regular.ttf"
        case .nanumpen: return "NanumPenScript-Regular.ttf"
        case .dohyeon: return "DoHyeon-Regular.ttf"
        case .yeonsung: return "YeonSung-Regular.ttf"
        case .sunflower: return "Sunflower-Medium.ttf"
        case .nanumgothic: return "NanumGothic-Regular.ttf"
        case .songmyung: return "SongMyung-Regular.ttf"
        }
    }

    /// 파일 안에 적힌 PostScript 이름.
    var postScriptName: String {
        switch self {
        case .jua: return "Jua-Regular"
        case .cutefont: return "CuteFont-Regular"
        case .poorstory: return "PoorStory-Regular"
        case .singleday: return "SingleDay-Regular"
        case .gaegu: return "Gaegu-Regular"
        case .nanumpen: return "NanumPen-Regular"
        case .dohyeon: return "DoHyeon-Regular"
        case .yeonsung: return "YeonSung-Regular"
        case .sunflower: return "Sunflower-Medium"
        case .nanumgothic: return "NanumGothic"
        case .songmyung: return "SongMyung-Regular"
        }
    }

    /// 시스템 글꼴과 시각 크기를 맞추는 보정 계수. 한글 글리프 잉크 높이와 폭의 시스템 대비 비율 평균을 0.05 단위로 맞춘 값이고, 차이가 5% 이내면 1.0이다.
    /// 측정 기준(100pt, 높이/폭): 시스템 85.3/75.7, 주아 81.2/76.3(1.02), 도현 77.3/68.9(1.10), 나눔손글씨 펜 62.8/59.2(1.32, 높이 1.36 기준 1.35), 나눔고딕 90.0/79.9(0.95), 개구 65.1/67.2(높이 1.31, 폭 1.13, 보정 뒤 한글 높이 차 10% 이내가 되도록 1.25), 해바라기 83.1/72.9(1.03), 송명 83.3/80.1(0.98). 추가 4종은 같은 방식으로 글리프 경계 상자를 잰 값(높이/폭)이고 Jua 80.2/75.2, 시스템 85.3/75.7 기준이다. 큐트폰트 57.2/49.8(1.50), 푸어스토리 76.9/68.4(1.10), 싱글데이 74.8/69.5(1.10), 연성 86.7/62.1(높이 0.98, 폭 1.22, 높이 기준 1.0).
    var sizeCorrection: CGFloat {
        switch self {
        case .jua: return 1.0
        case .cutefont: return 1.50
        case .poorstory: return 1.10
        case .singleday: return 1.10
        case .gaegu: return 1.25
        case .nanumpen: return 1.35
        case .dohyeon: return 1.10
        case .yeonsung: return 1.0
        case .sunflower: return 1.0
        case .nanumgothic: return 0.95
        case .songmyung: return 1.0
        }
    }

    static let licenseFileName = "OFL.txt"
}

/// 말풍선 글꼴 선택. 시스템 기본, 앱에 넣은 무료 글꼴, 사용자가 추가한 글꼴 중 하나다.
/// 저장 문자열은 `system`, 번들 글꼴 11종의 rawValue(`jua`, `cutefont`, `poorstory`, `singleday`, `gaegu`, `nanumpen`, `dohyeon`, `yeonsung`, `sunflower`, `nanumgothic`, `songmyung`), `custom:<파일 이름>`이다.
enum BubbleFontChoice: Hashable, Sendable {
    case system
    case bundled(BubbleBundledFont)
    case custom(String)

    static let customPrefix = "custom:"

    var stored: String {
        switch self {
        case .system: return "system"
        case .bundled(let font): return font.rawValue
        case .custom(let fileName): return Self.customPrefix + fileName
        }
    }

    /// 저장 문자열을 읽는다. 모르는 값이나 폴더를 벗어나는 파일 이름이면 nil이다.
    init?(stored: String) {
        if stored == "system" {
            self = .system
        } else if let font = BubbleBundledFont(rawValue: stored) {
            self = .bundled(font)
        } else if stored.hasPrefix(Self.customPrefix) {
            let name = String(stored.dropFirst(Self.customPrefix.count))
            guard BubbleFonts.isPlainFileName(name) else { return nil }
            self = .custom(name)
        } else {
            return nil
        }
    }

    /// 글꼴별 크기 보정 계수. 시스템과 개인 글꼴은 1.0이다.
    var sizeCorrection: CGFloat {
        switch self {
        case .system, .custom: return 1.0
        case .bundled(let font): return font.sizeCorrection
        }
    }

    /// 진단 정보에 적는 글꼴 종류. 사용자가 추가한 글꼴은 파일 이름 없이 "내 글꼴"만 적는다.
    var diagnosticsName: String {
        switch self {
        case .system: return "시스템"
        case .bundled(let font): return font.label
        case .custom: return "내 글꼴"
        }
    }
}

extension BubbleFontChoice: Codable {
    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let choice = BubbleFontChoice(stored: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "알 수 없는 글꼴"))
        }
        self = choice
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(stored)
    }
}

/// 말풍선 글자 크기 3단계. 기본 크기에 곱하는 배율이다.
enum BubbleFontSize: String, Codable, CaseIterable, Sendable {
    case small
    case normal
    case large

    var label: String {
        switch self {
        case .small: return "작게"
        case .normal: return "보통"
        case .large: return "크게"
        }
    }

    var scale: CGFloat {
        switch self {
        case .small: return 0.9
        case .normal: return 1
        case .large: return 1.15
        }
    }
}

/// 글꼴 파일을 찾고 등록하는 곳. 앱에 넣은 글꼴과 사용자가 추가한 글꼴을 `.process` 범위로만 등록하므로 시스템 글꼴 목록은 바뀌지 않는다.
@MainActor
final class BubbleFonts: ObservableObject {
    /// 사용자가 추가한 글꼴 한 건.
    struct CustomFont: Equatable, Identifiable {
        var fileName: String
        var displayName: String
        var id: String { fileName }
    }

    /// 글꼴 가져오기를 거절하는 사유.
    enum ImportError: Error, Equatable {
        case unsupportedType
        case tooLarge
        case unreadable
        case duplicate
        case copyFailed

        var message: String {
            switch self {
            case .unsupportedType: return "ttf, otf, ttc 파일만 추가할 수 있어요."
            case .tooLarge: return "글꼴 파일이 너무 커요. 30MB 이하만 추가할 수 있어요."
            case .unreadable: return "글꼴로 읽을 수 없는 파일이에요."
            case .duplicate: return "같은 이름의 글꼴이 이미 있어요."
            case .copyFailed: return "글꼴 파일을 복사하지 못했어요."
            }
        }
    }

    static let shared = BubbleFonts()
    static let maxFileBytes = 30 * 1024 * 1024
    static let allowedExtensions: Set<String> = ["ttf", "otf", "ttc"]
    static let customHint = "직접 추가한 글꼴은 이 Mac에서만 쓰여요. 사용 권한은 직접 확인해 주세요."

    /// 앱 번들 `Resources/Fonts`. 번들 밖에서 실행하면 없을 수 있다.
    let bundledRoot: URL?
    /// 사용자가 추가한 글꼴을 복사해 두는 폴더.
    let customFolder: URL
    @Published private(set) var customFonts: [CustomFont] = []
    private var registered: [String: String] = [:]

    nonisolated static var defaultBundledRoot: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("Fonts", isDirectory: true)
    }

    nonisolated static var defaultCustomFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: "\(NSHomeDirectory())/Library/Application Support")
        return base.appendingPathComponent("SessionPet/Fonts", isDirectory: true)
    }

    init(bundledRoot: URL? = BubbleFonts.defaultBundledRoot, customFolder: URL = BubbleFonts.defaultCustomFolder) {
        self.bundledRoot = bundledRoot
        self.customFolder = customFolder
        refreshCustomFonts()
    }

    /// 폴더를 벗어나지 않는 단순 파일 이름인지 확인한다.
    nonisolated static func isPlainFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\") && !name.contains(":") && name.utf8.count <= 255
    }

    func bundledURL(_ font: BubbleBundledFont) -> URL? {
        guard let root = bundledRoot else { return nil }
        let url = root.appendingPathComponent(font.folder, isDirectory: true).appendingPathComponent(font.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 번들에 들어 있는 OFL.txt 위치들.
    func licenseURLs() -> [URL] {
        guard let root = bundledRoot else { return [] }
        return BubbleBundledFont.allCases
            .map { root.appendingPathComponent($0.folder, isDirectory: true).appendingPathComponent(BubbleBundledFont.licenseFileName) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func customURL(_ fileName: String) -> URL? {
        guard Self.isPlainFileName(fileName) else { return nil }
        let url = customFolder.appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 파일에서 읽히는 글꼴 설명자. 읽히지 않으면 빈 배열이다.
    static func descriptors(at url: URL) -> [CTFontDescriptor] {
        (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]) ?? []
    }

    private static func postScriptName(of descriptor: CTFontDescriptor) -> String? {
        CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String
    }

    private static func displayName(of descriptor: CTFontDescriptor) -> String? {
        (CTFontDescriptorCopyAttribute(descriptor, kCTFontDisplayNameAttribute) as? String)
            ?? (CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String)
    }

    /// 파일을 `.process` 범위로 등록하고 PostScript 이름을 돌려준다. 이미 등록돼 있어도 성공으로 본다.
    func register(_ url: URL) -> String? {
        if let name = registered[url.path] { return name }
        guard let name = Self.descriptors(at: url).first.flatMap(Self.postScriptName(of:)) else { return nil }
        var error: Unmanaged<CFError>?
        if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
            let code = error.map { CFErrorGetCode($0.takeRetainedValue()) } ?? 0
            let tolerated = [CTFontManagerError.alreadyRegistered.rawValue, CTFontManagerError.duplicatedName.rawValue]
            guard tolerated.contains(code) else { return nil }
        }
        registered[url.path] = name
        return name
    }

    /// 이 선택이 가리키는 글꼴의 PostScript 이름. 시스템이거나 파일이 없으면 nil이다.
    func postScriptName(for choice: BubbleFontChoice) -> String? {
        switch choice {
        case .system: return nil
        case .bundled(let font): return bundledURL(font).flatMap { register($0) }
        case .custom(let fileName): return customURL(fileName).flatMap { register($0) }
        }
    }

    /// 쓸 수 없는 글꼴(번들에 없거나 개인 글꼴 파일이 사라짐)이면 시스템 기본으로 되돌린 선택.
    func resolved(_ choice: BubbleFontChoice) -> BubbleFontChoice {
        choice == .system || postScriptName(for: choice) != nil ? choice : .system
    }

    /// 말풍선 글자에 쓸 글꼴. 기본 크기에 단계 배율과 글꼴별 보정 계수를 곱한다. 굵기는 시스템 글꼴에만 적용하고 추가 글꼴은 파일 하나의 굵기 그대로 쓴다.
    func font(_ choice: BubbleFontChoice, size: CGFloat, step: BubbleFontSize, weight: Font.Weight = .regular) -> Font {
        let points = size * step.scale * choice.sizeCorrection
        guard let name = postScriptName(for: choice) else { return .system(size: points, weight: weight) }
        return .custom(name, fixedSize: points)
    }

    /// 앱에 넣은 글꼴을 모두 등록한다. 등록에 성공한 글꼴만 돌려준다.
    @discardableResult
    func registerBundled() -> [BubbleBundledFont] {
        BubbleBundledFont.allCases.filter { postScriptName(for: .bundled($0)) != nil }
    }

    /// 사용자 글꼴 폴더를 다시 읽어 목록을 갱신한다.
    func refreshCustomFonts() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: customFolder.path)) ?? []
        customFonts = names
            .filter { Self.isPlainFileName($0) && Self.allowedExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .compactMap { name in
                guard let descriptor = Self.descriptors(at: customFolder.appendingPathComponent(name)).first else { return nil }
                return CustomFont(fileName: name, displayName: Self.displayName(of: descriptor) ?? name)
            }
    }

    /// 확장자와 크기만으로 가져오기를 거절할 사유. 통과하면 nil이다.
    static func precheck(pathExtension: String, size: Int) -> ImportError? {
        guard allowedExtensions.contains(pathExtension.lowercased()) else { return .unsupportedType }
        guard size > 0 else { return .unreadable }
        guard size <= maxFileBytes else { return .tooLarge }
        return nil
    }

    /// 글꼴 파일 하나를 사용자 글꼴 폴더로 복사하고 등록한다. 읽히지 않거나 30MB를 넘거나 같은 이름이 있으면 거절한다.
    func importFont(from source: URL) -> Result<CustomFont, ImportError> {
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if let rejected = Self.precheck(pathExtension: source.pathExtension, size: size) { return .failure(rejected) }
        guard let descriptor = Self.descriptors(at: source).first, let postScript = Self.postScriptName(of: descriptor) else {
            return .failure(.unreadable)
        }
        let fileName = source.lastPathComponent
        guard Self.isPlainFileName(fileName) else { return .failure(.unreadable) }
        let destination = customFolder.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: destination.path) { return .failure(.duplicate) }
        let sameFont = customFonts.contains { existing in
            Self.descriptors(at: customFolder.appendingPathComponent(existing.fileName)).first.flatMap(Self.postScriptName(of:)) == postScript
        }
        if sameFont { return .failure(.duplicate) }
        do {
            try FileManager.default.createDirectory(at: customFolder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            return .failure(.copyFailed)
        }
        guard register(destination) != nil else {
            try? FileManager.default.removeItem(at: destination)
            return .failure(.unreadable)
        }
        refreshCustomFonts()
        let name = customFonts.first { $0.fileName == fileName }?.displayName ?? fileName
        return .success(CustomFont(fileName: fileName, displayName: name))
    }

    /// 사용자 글꼴 하나를 등록 해제하고 파일을 지운다.
    func removeCustom(fileName: String) {
        guard let url = customURL(fileName) else {
            refreshCustomFonts()
            return
        }
        CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
        registered[url.path] = nil
        try? FileManager.default.removeItem(at: url)
        refreshCustomFonts()
    }
}
