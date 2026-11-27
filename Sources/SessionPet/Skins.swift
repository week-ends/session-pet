import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// 레이어에 넣어 재생할 프레임 묶음. `keyTimes`가 nil이면 프레임 간격이 같다.
struct PetAnimation {
    var frames: [CGImage]
    var keyTimes: [NSNumber]?
    var duration: Double

    /// 재생 시작 후 `t`초에 보일 프레임 번호.
    func frameIndex(at t: Double) -> Int {
        guard frames.count > 1, duration > 0 else { return 0 }
        let p = t.truncatingRemainder(dividingBy: duration) / duration
        if let keys = keyTimes, keys.count >= frames.count {
            var i = 0
            while i + 1 < frames.count && keys[i + 1].doubleValue <= p { i += 1 }
            return i
        }
        return min(frames.count - 1, Int(p * Double(frames.count)))
    }
}

/// 스킨 폴더의 `skin.json`. 모든 값은 선택이다. 1.x 형식(version 없음)도 그대로 읽고, 저장할 때만 2로 쓴다.
struct SkinManifest: Codable, Equatable, Hashable {
    static let currentVersion = 2
    /// 형식 버전. 1.x 스킨은 nil이다.
    var version: Int?
    /// 메뉴에 보일 이름. 없으면 폴더 이름을 쓴다.
    var name: String?
    /// 펫 크기 대비 배율. 0.3~2.0, 기본 1.
    var scale: Double?
    /// 좌우 반전 여부. 기본 false.
    var flip: Bool?
    /// 칸별 이미지 파일 이름. 키는 `SkinSlot` 이름(idle, working, waiting, permission, answer, subagent, done, usage). 없으면 `idle.gif` 같은 예전 파일 이름을 찾는다.
    var states: [String: [String]]?
    /// 한 칸에 이미지가 여러 장일 때 바꿔 보여 주는 간격(초). 기본 1.2.
    var interval: Double?
    /// 파일 이름별 원본 URL.
    var sources: [String: String]?
    /// 모든 칸에 쓰는 기본 움직임과 이미지 조정.
    var style: SlotStyle?
    /// 칸별 움직임과 이미지 조정. 키는 `SkinSlot` 이름.
    var slots: [String: SlotStyle]?
    /// 대기 수 배지 위치. 기본 오른쪽 위.
    var badge: BadgePosition?
    /// 말풍선 강조색 `#RRGGBB`. 없으면 기본 주황.
    var accent: String?
    /// 정규화한 파일 이름별 `sources/` 폴더 안 원본 파일 이름.
    var originals: [String: String]?
    /// 스킨 상점에서 받은 스킨의 상점 id. 직접 만들거나 파일로 가져온 스킨은 nil.
    var storeId: String?
    /// 상점에서 받을 때의 스킨 파일 sha256. 상점 목록의 값과 다르면 업데이트가 있다고 본다.
    var storeSha256: String?
    /// 상점에서 받은 직후 스킨 폴더 내용의 해시. 이 값과 지금 폴더의 해시가 다르면 받은 뒤에 고친 스킨이다. 없으면 고침 여부를 모른다.
    var storeContentHash: String?
    /// 앱에 기본으로 들어 있던 스킨을 설치한 것이면 true. 스킨 관리 창 목록에 "기본 포함"으로 보인다.
    var bundled: Bool?
    /// 이 컴퓨터에서 스킨 위에 얹은 소품. 내보내기와 상점 올리기에는 넣지 않는다.
    var accessory: AccessorySetting?
    /// 칸 이미지를 펫에 맞추는 방식. 비어 있으면 인물 높이 기준(`height`)이다.
    var scaleMode: SkinScaleMode?

    var clampedScale: CGFloat { CGFloat(min(2, max(0.3, scale ?? 1))) }
    var clampedInterval: Double { min(10, max(0.3, interval ?? 1.2)) }
    var badgePosition: BadgePosition { badge ?? .topRight }
    var accentColor: RGBColor? { accent.flatMap(RGBColor.init(hex:)) }
}

/// 설치된 스킨 한 개.
struct SkinInfo: Equatable, Identifiable {
    let id: String
    let name: String
    let manifest: SkinManifest
    let folder: URL

    /// 그 칸에 직접 넣은 파일. 다른 칸으로 대체하지 않는다.
    func files(for slot: SkinSlot) -> [URL] {
        let fm = FileManager.default
        if let states = manifest.states {
            return (states[slot.key] ?? []).compactMap { name in
                guard SkinStore.isSafeFileName(name) else { return nil }
                let url = folder.appendingPathComponent(name)
                return fm.fileExists(atPath: url.path) ? url : nil
            }
        }
        guard SkinSlot.basic.contains(slot) else { return [] }
        let url = folder.appendingPathComponent(SkinStore.legacyFileName(slot))
        return fm.fileExists(atPath: url.path) ? [url] : []
    }

    /// 움직임과 조정을 가져올 칸. 비어 있는 권한 요청·답 기다림은 대기, 서브에이전트는 작업 칸을 쓴다.
    /// 비어 있는 반응 칸(완료 직후, 사용량 경고)은 nil이다.
    func styleSlot(for slot: SkinSlot) -> SkinSlot? {
        if !files(for: slot).isEmpty { return slot }
        if slot.isReaction { return nil }
        return slot.fallback ?? slot
    }

    /// 재생할 파일. 칸이 비어 있으면 대체 칸, 그것도 비면 다른 기본 칸의 파일을 쓴다. 쓸 파일이 없으면 빈 배열.
    func resolvedFiles(for slot: SkinSlot) -> [URL] {
        guard let s = styleSlot(for: slot) else { return [] }
        let order: [SkinSlot]
        switch s {
        case .idle: order = [.idle, .working, .waiting]
        case .working: order = [.working, .idle, .waiting]
        case .waiting: order = [.waiting, .idle, .working]
        default: order = [s]
        }
        for o in order {
            let f = files(for: o)
            if !f.isEmpty { return f }
        }
        return []
    }

    /// 정규화한 파일의 원본. 없으면 nil.
    func originalURL(for file: String) -> URL? {
        guard let name = manifest.originals?[file], SkinStore.isSafeFileName(name) else { return nil }
        let url = folder.appendingPathComponent(SkinStore.originalsFolder, isDirectory: true).appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var isEmpty: Bool { SkinSlot.allCases.allSatisfy { files(for: $0).isEmpty } }
}

extension SessionState {
    /// 유휴, 작업, 대기 순서.
    static let ordered: [SessionState] = [.idle, .working, .waiting]
}

/// 스킨 폴더(`~/Library/Application Support/SessionPet/skins/<이름>/`)를 읽고 쓴다.
enum SkinStore {
    static let maxFrames = 200
    static let maxPixel = 512
    /// 정지 이미지는 큰 크기에서도 또렷하도록 더 크게 보관한다. GIF는 프레임 수가 많아 `maxPixel`을 쓴다.
    static let maxStillPixel = 1024
    static let maxFileBytes = 30 * 1024 * 1024
    static let maxArchiveBytes = 100 * 1024 * 1024
    static let fileExtension = "sessionpet-skin"
    /// `.sessionpet-skin` 안에 둘 수 있는 이미지 확장자.
    static let archiveImageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp"]
    static let maxManifestBytes = 1_000_000
    static let changedNotification = Notification.Name(AppIdentity.notificationName("skins-changed"))
    /// 실행 중인 펫에게 칸 미리 보기를 요청하는 알림 이름.
    static let previewNotification = AppIdentity.notificationName("preview-state")

    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: "\(NSHomeDirectory())/Library/Application Support")
        return base.appendingPathComponent("SessionPet/skins", isDirectory: true)
    }

    /// 원본 이미지를 보존하는 하위 폴더 이름.
    static let originalsFolder = "sources"
    /// 앱 번들 `Resources` 아래 견본 스킨 폴더 이름.
    static let bundledSamplesFolder = "Samples"
    /// 번들 견본 id의 접두어.
    static let bundledSamplePrefix = "sample:"

    static func legacyFileName(_ s: SkinSlot) -> String { "\(s.key).gif" }

    /// 경로 구분자, 숨김 파일, 상위 폴더 참조가 없는 파일 이름이면 true.
    static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\") && name != ".." && name.count <= 80
    }

    @discardableResult
    static func ensureRoot() -> URL {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// 스킨 폴더 목록. 이름순. `includeEmpty`가 false면 이미지가 하나도 없는 스킨은 뺀다.
    static func list(includeEmpty: Bool = false) -> [SkinInfo] {
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        return dirs.compactMap { skin(folder: $0) }
            .filter { includeEmpty || !$0.isEmpty }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func skin(id: String) -> SkinInfo? {
        guard !id.isEmpty, sanitize(id) == id else { return nil }
        return skin(folder: root.appendingPathComponent(id, isDirectory: true))
    }

    private static func skin(folder: URL) -> SkinInfo? {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &dir), dir.boolValue else { return nil }
        let id = folder.lastPathComponent
        let manifest = readManifest(folder: folder, label: id) ?? SkinManifest()
        return SkinInfo(id: id, name: manifest.name ?? id, manifest: manifest, folder: folder)
    }

    private static func readManifest(folder: URL, label: String) -> SkinManifest? {
        let jsonURL = folder.appendingPathComponent("skin.json")
        guard let size = (try? jsonURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 1_000_000,
              let data = try? Data(contentsOf: jsonURL) else { return nil }
        guard let m = try? JSONDecoder().decode(SkinManifest.self, from: data) else {
            petLog("skin.json 해석 실패 skin=\(label), 기본값 사용")
            return nil
        }
        return m
    }

    /// 번들 기본 스킨 폴더와 저장소 `bundled-skins/`는 쓰기 대상이 아니다. 그런 폴더면 던진다.
    static func ensureWritable(_ folder: URL) throws {
        if BundledSkins.isSourcePath(folder) { throw SkinError.readOnlySource(folder.lastPathComponent) }
    }

    /// skin.json을 쓴다. 형식 버전은 항상 2로 쓴다.
    static func writeManifest(_ m: SkinManifest, folder: URL) throws {
        try ensureWritable(folder)
        var out = m
        out.version = SkinManifest.currentVersion
        if out.slots?.isEmpty == true { out.slots = nil }
        if out.style?.isEmpty == true { out.style = nil }
        if out.originals?.isEmpty == true { out.originals = nil }
        if out.accessory?.isEmpty == true { out.accessory = nil }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(out).write(to: folder.appendingPathComponent("skin.json"), options: .atomic)
    }

    /// 스킨 폴더 내용의 해시. 최상위 파일과 `sources/` 아래 파일의 이름과 내용을 쓰고, skin.json은 상점 항목(`storeId`, `storeSha256`, `storeContentHash`)과 소품(`accessory`)을 뺀 값을 키 순서대로 쓴다.
    static func contentHash(folder: URL) -> String? {
        let fm = FileManager.default
        var names: [String] = []
        func collect(_ dir: URL, prefix: String) {
            let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
            for item in items {
                let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values?.isRegularFile == true, values?.isSymbolicLink != true { names.append(prefix + item.lastPathComponent) }
            }
        }
        collect(folder, prefix: "")
        collect(folder.appendingPathComponent(originalsFolder, isDirectory: true), prefix: originalsFolder + "/")
        var hasher = SHA256()
        for name in names.sorted() {
            guard var data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
            if name == "skin.json" {
                guard var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
                for key in ["storeId", "storeSha256", "storeContentHash", "accessory"] { obj[key] = nil }
                guard let canonical = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
                data = canonical
            }
            hasher.update(data: Data(name.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(SHA256.hash(data: data)))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 폴더 이름으로 쓸 수 있게 경로 구분자와 앞쪽 점을 뺀다.
    static func sanitize(_ name: String) -> String {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }
        var out = String(cleaned)
        while out.hasPrefix(".") { out.removeFirst() }
        return String(out.prefix(60))
    }

    /// 같은 이름의 폴더가 있으면 뒤에 숫자를 붙인 폴더 이름.
    static func uniqueId(_ name: String) -> String {
        let base = sanitize(name).isEmpty ? "스킨" : sanitize(name)
        var id = base
        var n = 2
        while FileManager.default.fileExists(atPath: root.appendingPathComponent(id).path) {
            id = "\(base) \(n)"
            n += 1
        }
        return id
    }

    /// 빈 스킨을 만든다. `replace`가 true면 같은 이름 폴더를 지우고 새로 만든다.
    static func create(name: String, replace: Bool = false) throws -> SkinInfo {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitize(trimmed).isEmpty else { throw SkinError.invalidName }
        let id: String
        if replace {
            id = sanitize(trimmed)
            let old = root.appendingPathComponent(id, isDirectory: true)
            if FileManager.default.fileExists(atPath: old.path) { try FileManager.default.removeItem(at: old) }
        } else {
            id = uniqueId(trimmed)
        }
        let folder = ensureRoot().appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try writeManifest(SkinManifest(name: trimmed, states: [:]), folder: folder)
        guard let info = skin(folder: folder) else { throw SkinError.invalidName }
        return info
    }

    /// 예전 형식(`idle.gif` 등)의 스킨을 칸별 파일 목록이 있는 형식으로 옮긴다. 파일은 그대로 둔다.
    private static func upgraded(_ info: SkinInfo) -> SkinManifest {
        var m = info.manifest
        if m.states == nil {
            var states: [String: [String]] = [:]
            for s in SkinSlot.basic {
                let f = info.files(for: s).map(\.lastPathComponent)
                if !f.isEmpty { states[s.key] = f }
            }
            m.states = states
        }
        if m.name == nil { m.name = info.name }
        return m
    }

    /// 정규화한 이미지를 그 칸 끝에 덧붙인다. 원본이 있으면 `sources/` 아래에 그대로 보존한다.
    @discardableResult
    static func add(_ images: [PreparedImage], to id: String, state slot: SkinSlot) throws -> SkinInfo {
        guard let info = skin(id: id) else { throw SkinError.notFound }
        try ensureWritable(info.folder)
        var m = upgraded(info)
        var list = m.states?[slot.key] ?? []
        var sources = m.sources ?? [:]
        var originals = m.originals ?? [:]
        let fm = FileManager.default
        for img in images {
            var n = 1
            var name = "\(slot.key)-\(n).\(img.fileExtension)"
            while fm.fileExists(atPath: info.folder.appendingPathComponent(name).path) {
                n += 1
                name = "\(slot.key)-\(n).\(img.fileExtension)"
            }
            try img.data.write(to: info.folder.appendingPathComponent(name), options: .atomic)
            list.append(name)
            if let src = img.source { sources[name] = src }
            if let raw = img.original, let ext = img.originalExtension {
                let dir = info.folder.appendingPathComponent(originalsFolder, isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let origName = "\((name as NSString).deletingPathExtension).\(ext)"
                try raw.write(to: dir.appendingPathComponent(origName), options: .atomic)
                originals[name] = origName
            }
        }
        m.states?[slot.key] = list
        m.sources = sources.isEmpty ? nil : sources
        m.originals = originals.isEmpty ? nil : originals
        try writeManifest(m, folder: info.folder)
        return skin(id: id) ?? info
    }

    /// 그 칸에서 파일 한 개를 빼고 지운다. 보존한 원본도 함께 지운다.
    static func remove(file name: String, from id: String, state slot: SkinSlot) throws {
        guard let info = skin(id: id) else { throw SkinError.notFound }
        try ensureWritable(info.folder)
        var m = upgraded(info)
        m.states?[slot.key]?.removeAll { $0 == name }
        let stillUsed = m.states?.values.contains { $0.contains(name) } ?? false
        if !stillUsed, isSafeFileName(name) {
            try? FileManager.default.removeItem(at: info.folder.appendingPathComponent(name))
            m.sources?[name] = nil
            if let orig = info.originalURL(for: name) { try? FileManager.default.removeItem(at: orig) }
            m.originals?[name] = nil
        }
        try writeManifest(m, folder: info.folder)
    }

    /// 움직임, 조정, 배지, 강조색, 간격, 소품만 `draft` 값으로 바꾼다. 파일 목록은 건드리지 않는다.
    static func updateLook(_ id: String, from draft: SkinManifest) throws {
        guard let info = skin(id: id) else { throw SkinError.notFound }
        var m = upgraded(info)
        m.style = draft.style
        m.slots = draft.slots
        m.badge = draft.badge
        m.accent = draft.accent
        m.interval = draft.interval
        m.flip = draft.flip
        m.scale = draft.scale
        m.accessory = draft.accessory
        try writeManifest(m, folder: info.folder)
    }

    /// 원본이 보존된 파일을 새 배경 제거 설정으로 다시 정규화한다. 다시 처리한 파일 수를 돌려준다.
    static func reprocess(_ id: String, slot: SkinSlot, mode: BackgroundMode, tolerance: Int) throws -> Int {
        guard let info = skin(id: id) else { throw SkinError.notFound }
        try ensureWritable(info.folder)
        var count = 0
        for url in info.files(for: slot) {
            guard url.pathExtension.lowercased() == "png", let orig = info.originalURL(for: url.lastPathComponent),
                  let data = try? Data(contentsOf: orig) else { continue }
            let img = try SkinImageKit.prepare(data: data, label: orig.lastPathComponent, source: nil, removal: mode, tolerance: tolerance)
            guard !img.isAnimated else { continue }
            try img.data.write(to: url, options: .atomic)
            count += 1
        }
        return count
    }

    /// 시트를 행×열 격자로 잘라 그 칸에 프레임으로 넣고, 프레임 애니메이션 재생(fps)으로 설정한다. 시트 원본은 `sources/`에 보존한다.
    @discardableResult
    static func addGrid(data: Data, label: String, rows: Int, cols: Int, fps: Double, to id: String, slot: SkinSlot,
                        removal: BackgroundMode = .auto, tolerance: Int = 30) throws -> Int {
        let frames = try SkinImageKit.prepareGrid(data: data, label: label, rows: rows, cols: cols, removal: removal, tolerance: tolerance)
        let info = try add(frames, to: id, state: slot)
        var m = info.manifest
        var style = m.slots?[slot.key] ?? SlotStyle()
        style.playback = .frames
        style.fps = min(30, max(1, fps))
        var slots = m.slots ?? [:]
        slots[slot.key] = style
        m.slots = slots
        let dir = info.folder.appendingPathComponent(originalsFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = SkinImageKit.originalExtension(data) ?? "png"
        var n = 1
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(slot.key)-sheet-\(n).\(ext)").path) { n += 1 }
        try data.write(to: dir.appendingPathComponent("\(slot.key)-sheet-\(n).\(ext)"), options: .atomic)
        try writeManifest(m, folder: info.folder)
        return frames.count
    }

    /// 표시 이름만 바꾼다. 폴더 이름은 그대로 둔다.
    static func rename(_ id: String, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SkinError.invalidName }
        guard let info = skin(id: id) else { throw SkinError.notFound }
        var m = info.manifest
        m.name = String(trimmed.prefix(60))
        try writeManifest(m, folder: info.folder)
    }

    /// 스킨 폴더를 복사해 "<이름> 복사본"으로 만든다.
    static func duplicate(_ id: String) throws -> SkinInfo {
        guard let info = skin(id: id) else { throw SkinError.notFound }
        let name = "\(info.name) 복사본"
        let newId = uniqueId(name)
        let dst = root.appendingPathComponent(newId, isDirectory: true)
        try FileManager.default.copyItem(at: info.folder, to: dst)
        var m = info.manifest
        m.name = name
        m.storeId = nil
        m.storeSha256 = nil
        m.storeContentHash = nil
        m.bundled = nil
        try writeManifest(m, folder: dst)
        guard let out = skin(folder: dst) else { throw SkinError.notFound }
        return out
    }

    /// 앱에 들어 있는 견본 스킨을 읽는다. 앱 번들의 `Resources/Samples/<이름>/`이며 읽기 전용으로만 쓴다.
    /// 사용자 스킨과 겹치지 않게 id는 `sample:<이름>`이다(`:`는 사용자 스킨 id에 쓸 수 없다).
    static func bundledSamples() -> [SkinInfo] {
        guard let base = Bundle.main.resourceURL?.appendingPathComponent(bundledSamplesFolder, isDirectory: true),
              let dirs = try? FileManager.default.contentsOfDirectory(
                at: base, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        return dirs.compactMap { folder -> SkinInfo? in
            guard let info = skin(folder: folder), !info.isEmpty else { return nil }
            return SkinInfo(id: bundledSamplePrefix + info.id, name: info.name, manifest: info.manifest, folder: info.folder)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 견본 스킨을 가져오기 검사 경로로 복사해 새 스킨 "<이름> 복사본"을 만든다. 견본 폴더는 읽기만 한다.
    static func duplicateSample(_ sample: SkinInfo) throws -> SkinInfo {
        let base = sample.name.replacingOccurrences(of: "(견본)", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = "\(base.isEmpty ? sample.name : base) 복사본"
        return try importFolder(sample.folder, fallbackName: name, name: name)
    }

    /// 스킨을 지운다. `toTrash`가 true면 휴지통으로 옮긴다.
    static func delete(_ id: String, toTrash: Bool) throws {
        guard let info = skin(id: id) else { throw SkinError.notFound }
        try ensureWritable(info.folder)
        if toTrash {
            try FileManager.default.trashItem(at: info.folder, resultingItemURL: nil)
        } else {
            try FileManager.default.removeItem(at: info.folder)
        }
        SkinFavorites.remove(id)
    }

    /// 스킨 폴더를 `.sessionpet-skin`(zip) 파일로 저장한다. skin.json, 허용 확장자 이미지, `sources/` 아래 원본 이미지만 담아 가져오기 검사를 통과하게 한다.
    /// `compat`이 true면 1.7.3 이하 앱이 읽도록 `sources/`를 빼고, skin.json에서 `originals` 항목을 지운다.
    /// 소품(`accessory`)은 어느 경우에도 skin.json에서 지운다. `stripKeys`는 `compat`일 때 함께 지울 항목이다.
    static func export(_ id: String, to file: URL, compat: Bool = false, stripKeys: [String] = []) throws {
        guard let info = skin(id: id) else { throw SkinError.notFound }
        var dst = file
        if dst.pathExtension != fileExtension { dst.appendPathExtension(fileExtension) }
        let fm = FileManager.default
        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
        let stageRoot = fm.temporaryDirectory.appendingPathComponent("sessionpet-export-\(UUID().uuidString)", isDirectory: true)
        let stage = stageRoot.appendingPathComponent(info.id, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stageRoot) }
        try copyExportable(from: info.folder, to: stage, allowManifest: true)
        if compat {
            try stripManifestKeys(stage.appendingPathComponent("skin.json"), keys: ["originals", "accessory"] + stripKeys)
            try runDitto(["-c", "-k", "--norsrc", "--noextattr", "--keepParent", stage.path, dst.path])
            return
        }
        try stripManifestKeys(stage.appendingPathComponent("skin.json"), keys: ["accessory"])
        let origins = info.folder.appendingPathComponent(originalsFolder, isDirectory: true)
        var dir: ObjCBool = false
        let values = try? origins.resourceValues(forKeys: [.isSymbolicLinkKey])
        if fm.fileExists(atPath: origins.path, isDirectory: &dir), dir.boolValue, values?.isSymbolicLink != true {
            let target = stage.appendingPathComponent(originalsFolder, isDirectory: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            try copyExportable(from: origins, to: target, allowManifest: false)
            if ((try? fm.contentsOfDirectory(atPath: target.path)) ?? []).isEmpty { try fm.removeItem(at: target) }
        }
        try runDitto(["-c", "-k", "--norsrc", "--noextattr", "--keepParent", stage.path, dst.path])
    }

    /// skin.json에서 지정한 항목만 지운다. 나머지 항목은 그대로 둔다.
    static func stripManifestKeys(_ manifest: URL, keys: [String]) throws {
        guard let data = try? Data(contentsOf: manifest),
              var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              keys.contains(where: { obj[$0] != nil }) else { return }
        for key in keys { obj[key] = nil }
        let out = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try out.write(to: manifest, options: .atomic)
    }

    private static func copyExportable(from folder: URL, to stage: URL, allowManifest: Bool) throws {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
        for item in items {
            let name = item.lastPathComponent
            let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true, isSafeFileName(name),
                  (allowManifest && name == "skin.json") || archiveImageExtensions.contains(item.pathExtension.lowercased()) else { continue }
            let target = stage.appendingPathComponent(name)
            try fm.copyItem(at: item, to: target)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
        }
    }

    /// `.sessionpet-skin` 파일이나 스킨 폴더를 가져온다. 같은 이름이 있으면 이름 뒤에 숫자를 붙인다.
    static func importSkin(from url: URL) throws -> SkinInfo {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) else { throw SkinError.notFound }
        if dir.boolValue { return try importFolder(url, fallbackName: url.lastPathComponent) }
        return try importArchive(url)
    }

    /// `.sessionpet-skin`(zip)을 메모리에서만 검사하고 푼다. 압축을 디스크에 풀지 않는다.
    ///
    /// 최상위 폴더 하나 아래의 skin.json과 이미지(png, jpg, jpeg, gif, heic, webp), 그 아래 `sources/` 폴더의 이미지만 허용한다.
    /// 경로 이탈, 링크, 암호화 항목, 실행 권한, 30MB 초과 항목, ImageIO가 읽지 못하는 이미지가 하나라도 있으면 전체를 거부한다.
    /// 통과한 이미지는 기존 정규화 경로로만 스킨 폴더에 쓴다.
    static func importArchive(_ url: URL) throws -> SkinInfo {
        let label = url.lastPathComponent
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs?[.type] as? FileAttributeType == .typeRegular else { throw SkinError.badArchive(label) }
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        guard size <= maxArchiveBytes else { throw SkinError.tooLarge(label, maxArchiveBytes) }
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { throw SkinError.badArchive(label) }
        return try importArchive(data: data, label: label, fallbackName: url.deletingPathExtension().lastPathComponent)
    }

    /// 메모리에 올린 `.sessionpet-skin`을 검사해 가져온다. 파일 가져오기와 스킨 상점 설치가 같은 검사를 쓴다.
    static func importArchive(data: Data, label: String, fallbackName: String) throws -> SkinInfo {
        guard data.count <= maxArchiveBytes else { throw SkinError.tooLarge(label, maxArchiveBytes) }
        let zip: ZipReader
        do {
            zip = try ZipReader(data)
        } catch {
            throw SkinError.badArchive(label)
        }
        let files = try checkArchive(zip, label: label)
        var manifest: SkinManifest?
        if let entry = files["skin.json"] {
            guard let data = try? zip.read(entry, limit: maxManifestBytes),
                  let m = try? JSONDecoder().decode(SkinManifest.self, from: data) else { throw SkinError.unsafeArchive(label, entry.name) }
            manifest = m
        }
        var images: [String: Data] = [:]
        var originals: [String: Data] = [:]
        for (name, entry) in files where name != "skin.json" {
            guard let data = try? zip.read(entry, limit: maxFileBytes) else { throw SkinError.unsafeArchive(label, entry.name) }
            guard SkinImageKit.isDecodableImage(data) else { throw SkinError.notImage(name) }
            if name.hasPrefix(originalsFolder + "/") {
                originals[String(name.dropFirst(originalsFolder.count + 1))] = data
            } else {
                images[name] = data
            }
        }
        var plan: [SkinSlot: [String]] = [:]
        if let states = manifest?.states {
            for (k, names) in states {
                guard let st = SkinSlot(key: k) else { continue }
                plan[st] = names.filter { isSafeFileName($0) && images[$0] != nil }
            }
        } else {
            for st in SkinSlot.basic where images[legacyFileName(st)] != nil {
                plan[st] = [legacyFileName(st)]
            }
            if plan.isEmpty {
                plan = SkinImageKit.assignInOrder(images.keys.sorted())
            }
        }
        var prepared: [SkinSlot: [PreparedImage]] = [:]
        for (st, names) in plan {
            for name in names {
                guard let data = images[name] else { continue }
                var img = try SkinImageKit.prepare(data: data, label: name, source: nil, alreadyNormalized: manifest?.states != nil)
                img.source = manifest?.sources?[name].flatMap { $0.lowercased().hasPrefix("https://") ? $0 : nil }
                if let origName = manifest?.originals?[name], let raw = originals[origName] {
                    img.original = raw
                    img.originalExtension = (origName as NSString).pathExtension.lowercased()
                }
                prepared[st, default: []].append(img)
            }
        }
        let used = Set(manifest?.originals?.values.map { $0 } ?? [])
        let loose = originals.filter { !used.contains($0.key) }
        return try finishImport(prepared, manifest: manifest, looseOriginals: loose, fallbackName: fallbackName)
    }

    /// `.sessionpet-skin`을 설치하지 않고 검사만 한다. 가져오기와 같은 항목 검사에 더해 모든 이미지를 읽을 수 있는지 본다. skin.json이 있으면 돌려준다.
    static func validateArchive(data: Data, label: String) throws -> SkinManifest? {
        guard data.count <= maxArchiveBytes else { throw SkinError.tooLarge(label, maxArchiveBytes) }
        let zip: ZipReader
        do {
            zip = try ZipReader(data)
        } catch {
            throw SkinError.badArchive(label)
        }
        let files = try checkArchive(zip, label: label)
        var manifest: SkinManifest?
        if let entry = files["skin.json"] {
            guard let raw = try? zip.read(entry, limit: maxManifestBytes),
                  let m = try? JSONDecoder().decode(SkinManifest.self, from: raw) else { throw SkinError.unsafeArchive(label, entry.name) }
            manifest = m
        }
        for (name, entry) in files where name != "skin.json" {
            guard let raw = try? zip.read(entry, limit: maxFileBytes) else { throw SkinError.unsafeArchive(label, entry.name) }
            guard SkinImageKit.isDecodableImage(raw) else { throw SkinError.notImage(name) }
        }
        return manifest
    }

    /// `.sessionpet-skin`을 검사해 `folder`에 풀고 그 폴더를 가리키는 `SkinInfo`를 돌려준다. 스킨 목록에는 넣지 않는다.
    /// 가져오기와 같은 항목 검사를 거치며, 원본 폴더(`sources/`)는 풀지 않는다. skin.json에 칸 배정이 없으면 이미지를 이름순으로 칸에 나눠 둔다.
    static func extractPreview(data: Data, label: String, to folder: URL) throws -> SkinInfo {
        guard data.count <= maxArchiveBytes else { throw SkinError.tooLarge(label, maxArchiveBytes) }
        let zip: ZipReader
        do {
            zip = try ZipReader(data)
        } catch {
            throw SkinError.badArchive(label)
        }
        let files = try checkArchive(zip, label: label)
        var manifest = SkinManifest()
        if let entry = files["skin.json"] {
            guard let raw = try? zip.read(entry, limit: maxManifestBytes),
                  let m = try? JSONDecoder().decode(SkinManifest.self, from: raw) else { throw SkinError.unsafeArchive(label, entry.name) }
            manifest = m
        }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var names: [String] = []
        for (name, entry) in files where name != "skin.json" && !name.hasPrefix(originalsFolder + "/") {
            guard let raw = try? zip.read(entry, limit: maxFileBytes) else { throw SkinError.unsafeArchive(label, entry.name) }
            guard SkinImageKit.isDecodableImage(raw) else { throw SkinError.notImage(name) }
            try raw.write(to: folder.appendingPathComponent(name), options: .atomic)
            names.append(name)
        }
        names.sort()
        guard !names.isEmpty else { throw SkinError.noFiles }
        if manifest.states == nil, !SkinSlot.basic.contains(where: { names.contains(legacyFileName($0)) }) {
            manifest.states = Dictionary(uniqueKeysWithValues: SkinImageKit.assignInOrder(names).map { ($0.key.key, $0.value) })
        }
        try writeManifest(manifest, folder: folder)
        return SkinInfo(id: folder.lastPathComponent, name: manifest.name ?? folder.lastPathComponent, manifest: manifest, folder: folder)
    }

    /// `.sessionpet-skin`이 움직이는 스킨인지 본다. GIF·APNG 프레임이 2장 이상이거나 한 칸에 이미지가 2장 이상이면 true다.
    /// 가져오기와 같은 항목 검사를 거치며 설치하지 않는다.
    static func isAnimatedArchive(data: Data, label: String) throws -> Bool {
        guard data.count <= maxArchiveBytes else { throw SkinError.tooLarge(label, maxArchiveBytes) }
        let zip: ZipReader
        do {
            zip = try ZipReader(data)
        } catch {
            throw SkinError.badArchive(label)
        }
        let files = try checkArchive(zip, label: label)
        if let entry = files["skin.json"] {
            guard let raw = try? zip.read(entry, limit: maxManifestBytes),
                  let m = try? JSONDecoder().decode(SkinManifest.self, from: raw) else { throw SkinError.unsafeArchive(label, entry.name) }
            if m.states?.values.contains(where: { $0.count > 1 }) == true { return true }
        }
        for (name, entry) in files where name != "skin.json" && !name.hasPrefix(originalsFolder + "/") {
            guard let raw = try? zip.read(entry, limit: maxFileBytes) else { throw SkinError.unsafeArchive(label, entry.name) }
            guard let src = CGImageSourceCreateWithData(raw as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { continue }
            if GifDecoder.isAnimatable(src) && CGImageSourceGetCount(src) > 1 { return true }
        }
        return false
    }

    /// zip 항목을 검사해 허용 파일 이름별 항목을 돌려준다. 원본은 `sources/이름` 키로 담는다. 허용하지 않는 항목이 하나라도 있으면 던진다.
    private static func checkArchive(_ zip: ZipReader, label: String) throws -> [String: ZipReader.Entry] {
        guard !zip.entries.isEmpty else { throw SkinError.badArchive(label) }
        var top: String?
        var files: [String: ZipReader.Entry] = [:]
        var total = 0
        for e in zip.entries {
            let n = e.name
            let parts = e.parts
            func reject() -> SkinError { SkinError.unsafeArchive(label, n) }
            if n.isEmpty || n.hasPrefix("/") || n.contains("\\") || n.contains("\0")
                || parts.contains("..") || parts.contains(".") || parts.contains("") { throw reject() }
            if e.isLink || e.flags & 1 != 0 || e.flags & 0x40 != 0 { throw reject() }
            let kind = e.mode & 0o170000
            if kind != 0 && kind != 0o100000 && kind != 0o040000 { throw reject() }
            guard let first = parts.first, isSafeFileName(first), first != "__MACOSX" else { throw reject() }
            if let t = top, t != first { throw reject() }
            top = first
            if e.isDirectory {
                guard parts.count == 1 || (parts.count == 2 && parts[1] == originalsFolder) else { throw reject() }
                continue
            }
            guard e.method == 0 || e.method == 8 else { throw reject() }
            let key: String
            let name: String
            if parts.count == 2 {
                name = parts[1]
                key = name
            } else if parts.count == 3 && parts[1] == originalsFolder {
                name = parts[2]
                key = originalsFolder + "/" + name
            } else {
                throw reject()
            }
            let ext = (name as NSString).pathExtension.lowercased()
            let isManifest = parts.count == 2 && name == "skin.json"
            guard isSafeFileName(name), isManifest || archiveImageExtensions.contains(ext) else { throw reject() }
            if e.isExecutable { throw reject() }
            guard e.size <= (isManifest ? maxManifestBytes : maxFileBytes) else { throw SkinError.tooLarge(n, maxFileBytes) }
            total += e.size
            guard total <= maxArchiveBytes else { throw SkinError.tooLarge(label, maxArchiveBytes) }
            guard files.updateValue(e, forKey: key) == nil else { throw reject() }
        }
        guard files.keys.contains(where: { $0 != "skin.json" && !$0.hasPrefix(originalsFolder + "/") }) else { throw SkinError.noFiles }
        return files
    }

    /// 폴더의 skin.json과 이미지를 검사해 새 스킨으로 복사한다. 링크, 숨김 파일, 30MB 초과, 이미지가 아닌 파일은 건너뛴다.
    private static func importFolder(_ folder: URL, fallbackName: String, name nameOverride: String? = nil) throws -> SkinInfo {
        let src = readManifest(folder: folder, label: folder.lastPathComponent)
        var plan: [SkinSlot: [URL]] = [:]
        if let states = src?.states {
            for (k, names) in states {
                guard let st = SkinSlot(key: k) else { continue }
                plan[st] = names.filter(isSafeFileName).map { folder.appendingPathComponent($0) }
            }
        } else {
            for st in SkinSlot.basic {
                let u = folder.appendingPathComponent(legacyFileName(st))
                if FileManager.default.fileExists(atPath: u.path) { plan[st] = [u] }
            }
            if plan.isEmpty {
                let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                let images = items.filter(SkinImageKit.looksLikeImage).sorted { $0.lastPathComponent < $1.lastPathComponent }
                plan = SkinImageKit.assignInOrder(images)
            }
        }
        func regular(_ u: URL) -> Bool {
            let values = try? u.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            return values?.isRegularFile == true && values?.isSymbolicLink != true && (values?.fileSize ?? 0) <= maxFileBytes
        }
        var prepared: [SkinSlot: [PreparedImage]] = [:]
        var skipped: [String] = []
        for (st, urls) in plan {
            for u in urls {
                guard regular(u) else {
                    skipped.append(u.lastPathComponent)
                    continue
                }
                do {
                    var img = try SkinImageKit.prepareFile(u, alreadyNormalized: src?.states != nil)
                    img.source = src?.sources?[u.lastPathComponent].flatMap { $0.lowercased().hasPrefix("https://") ? $0 : nil }
                    if let origName = src?.originals?[u.lastPathComponent], isSafeFileName(origName) {
                        let ou = folder.appendingPathComponent(originalsFolder).appendingPathComponent(origName)
                        if regular(ou), let raw = try? Data(contentsOf: ou), SkinImageKit.isDecodableImage(raw) {
                            img.original = raw
                            img.originalExtension = ou.pathExtension.lowercased()
                        }
                    }
                    prepared[st, default: []].append(img)
                } catch {
                    skipped.append(u.lastPathComponent)
                }
            }
        }
        if !skipped.isEmpty { petLog("가져오기에서 건너뛴 파일: \(skipped.joined(separator: ", "))") }
        return try finishImport(prepared, manifest: src, looseOriginals: [:], fallbackName: fallbackName, nameOverride: nameOverride)
    }

    /// 준비된 이미지로 새 스킨 폴더를 만든다. 움직임과 조정 설정도 옮긴다.
    private static func finishImport(_ prepared: [SkinSlot: [PreparedImage]], manifest src: SkinManifest?,
                                     looseOriginals: [String: Data], fallbackName: String, nameOverride: String? = nil) throws -> SkinInfo {
        guard !prepared.isEmpty else { throw SkinError.noFiles }
        let name = nameOverride ?? src?.name ?? fallbackName
        let info = try create(name: name)
        var m = info.manifest
        m.scale = src?.scale
        m.flip = src?.flip
        m.interval = src?.interval
        m.style = src?.style
        m.slots = src?.slots?.filter { SkinSlot(key: $0.key) != nil }
        m.badge = src?.badge
        m.accent = src?.accentColor?.hex
        try writeManifest(m, folder: info.folder)
        for st in SkinSlot.allCases {
            if let imgs = prepared[st] { try add(imgs, to: info.id, state: st) }
        }
        if !looseOriginals.isEmpty {
            let dir = info.folder.appendingPathComponent(originalsFolder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (n, data) in looseOriginals where isSafeFileName(n) {
                let dst = dir.appendingPathComponent(n)
                if !FileManager.default.fileExists(atPath: dst.path) { try data.write(to: dst, options: .atomic) }
            }
        }
        return skin(id: info.id) ?? info
    }

    private static func runDitto(_ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw SkinError.archiveFailed }
    }

    /// 상태별 GIF를 스킨 폴더에 복사하고 `skin.json`을 쓴다. 같은 이름이 있으면 덮어쓴다.
    static func install(name: String, files: [SkinSlot: URL], manifest: SkinManifest? = nil) throws -> SkinInfo {
        let id = sanitize(name)
        guard !id.isEmpty else { throw SkinError.invalidName }
        guard !files.isEmpty else { throw SkinError.noFiles }
        for (_, url) in files where GifDecoder.validate(url) == false {
            throw SkinError.notGif(url.lastPathComponent)
        }
        let fm = FileManager.default
        let folder = ensureRoot().appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for (state, src) in files {
            let dst = folder.appendingPathComponent(legacyFileName(state))
            if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
            try fm.copyItem(at: src, to: dst)
        }
        var m = manifest ?? SkinManifest()
        if m.name == nil { m.name = name }
        m.states = nil
        try writeManifest(m, folder: folder)
        guard let info = skin(folder: folder), !info.isEmpty else { throw SkinError.noFiles }
        return info
    }

    /// 파일 이름에 상태 이름이 들어 있으면 그 상태에, 아니면 유휴·작업·대기 순으로 배정한다.
    static func guessStates(_ urls: [URL]) -> [SkinSlot: URL] {
        var out: [SkinSlot: URL] = [:]
        var rest: [URL] = []
        let words: [(SkinSlot, [String])] = [
            (.idle, ["idle", "sleep", "유휴"]),
            (.working, ["work", "busy", "run", "작업"]),
            (.waiting, ["wait", "alert", "ask", "대기"])
        ]
        for u in urls {
            let n = u.deletingPathExtension().lastPathComponent.lowercased()
            if let hit = words.first(where: { st, ws in out[st] == nil && ws.contains { n.contains($0) } }) {
                out[hit.0] = u
            } else {
                rest.append(u)
            }
        }
        for st in SkinSlot.basic where out[st] == nil && !rest.isEmpty {
            out[st] = rest.removeFirst()
        }
        return out
    }

    /// 레티나(1pt=2px) 화면에서 스킨 원본이 늘어나 흐려지기 시작하는 펫 크기(pt). 상태별 이미지 중 가장 작은 원본 기준이다.
    /// 읽을 이미지가 없으면 nil.
    static func blurThresholdSide(_ info: SkinInfo) -> Int? {
        var result: Double?
        for st in SkinSlot.basic {
            for url in info.files(for: st) {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                      let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                      let w = props[kCGImagePropertyPixelWidth] as? Double,
                      let h = props[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0 else { continue }
                let isGif = (CGImageSourceGetType(src) as String?) == UTType.gif.identifier
                let cap = Double(isGif ? maxPixel : maxStillPixel)
                let shrink = min(1, cap / max(w, h))
                let side = Double(PetSize.reference) * max(w * shrink / 132, h * shrink / 124) / Double(info.manifest.clampedScale)
                result = min(result ?? side, side)
            }
        }
        return result.map { Int($0.rounded()) }
    }

    /// 실행 중인 펫에게 `slot` 모습을 `seconds`초 보여 달라고 요청한다.
    static func broadcastPreview(_ slot: SkinSlot, seconds: Double) {
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name(previewNotification), object: nil,
            userInfo: ["slot": slot.key, "seconds": NSNumber(value: seconds)], deliverImmediately: true)
    }

    /// 실행 중인 펫에게 스킨이 바뀌었다고 알린다.
    static func broadcastChange() {
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name(changedNotification.rawValue), object: nil, userInfo: nil, deliverImmediately: true)
    }
}

enum SkinError: LocalizedError {
    case invalidName
    case noFiles
    case notGif(String)
    case notFound
    case notImage(String)
    case tooLarge(String, Int)
    case empty(String)
    case badArchive(String)
    case archiveFailed
    case unsafeArchive(String, String)
    case badGrid
    case readOnlySource(String)

    var errorDescription: String? {
        switch self {
        case .invalidName: return "스킨 이름이 비어 있어요"
        case .noFiles: return "넣을 수 있는 이미지가 없어요"
        case .notGif(let f): return "\(f)은(는) 읽을 수 있는 GIF가 아니에요"
        case .notFound: return "스킨을 찾지 못했어요"
        case .notImage(let f): return "\(f)은(는) 읽을 수 있는 이미지가 아니에요. 파일이 손상됐거나 지원하지 않는 형식이에요"
        case .tooLarge(let f, let limit): return "\(f)이(가) \(limit / 1024 / 1024)MB보다 커서 넣지 않았어요"
        case .empty(let f): return "\(f)에 보이는 그림이 없어요(전부 투명)"
        case .badArchive(let f): return "\(f)은(는) 스킨 파일이 아니거나 손상됐어요"
        case .archiveFailed: return "스킨 파일을 만들거나 풀지 못했어요"
        case .unsafeArchive(let f, let entry): return "\(f)에 허용하지 않는 항목이 있어 가져오지 않았어요 (\(entry))"
        case .badGrid: return "행과 열은 1~16이고, 한 칸이 4픽셀 이상이어야 해요"
        case .readOnlySource(let f): return "\(f)은(는) 기본 포함 스킨 원본 폴더라 고칠 수 없어요"
        }
    }
}

/// GIF를 ImageIO로 읽어 펫 크기의 정사각 프레임으로 맞춘다.
enum GifDecoder {
    /// GIF 형식이고 프레임이 한 장 이상이면 true.
    static func validate(_ url: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              (CGImageSourceGetType(src) as String?) == UTType.gif.identifier else { return false }
        return CGImageSourceGetCount(src) > 0 && CGImageSourceCreateImageAtIndex(src, 0, nil) != nil
    }

    /// 움직이는 GIF·APNG의 프레임 수. 그 밖의 형식은 0.
    static func frameCount(_ url: URL) -> Int {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), isAnimatable(src) else { return 0 }
        return CGImageSourceGetCount(src)
    }

    /// GIF이거나 PNG(APNG)이면 true. 프레임 수는 따로 본다.
    static func isAnimatable(_ src: CGImageSource) -> Bool {
        let type = CGImageSourceGetType(src) as String?
        return type == UTType.gif.identifier || type == UTType.png.identifier
    }

    /// 프레임과 프레임별 지연시간을 읽는다. 프레임은 `maxFrames`장과 `keep`장 중 작은 수까지 고르게 골라 읽는다.
    /// 긴 변이 `maxPixel`을 넘으면 줄여서 읽는다. 손상됐거나 움직이는 GIF·APNG가 아니면 nil.
    static func rawFrames(url: URL, keep: Int) -> (frames: [CGImage], delays: [Double])? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            petLog("애니메이션 열기 실패 \(url.path)")
            return nil
        }
        guard isAnimatable(src) else {
            petLog("GIF·APNG 형식 아님 \(url.path)")
            return nil
        }
        let count = CGImageSourceGetCount(src)
        guard count > 0 else {
            petLog("프레임 없음 \(url.path)")
            return nil
        }
        if count > SkinStore.maxFrames {
            petLog("프레임 \(count)장 중 앞 \(SkinStore.maxFrames)장만 사용 \(url.lastPathComponent)")
        }
        let n = min(count, SkinStore.maxFrames)
        let take = max(1, min(n, keep))
        var frames: [CGImage] = []
        var delays: [Double] = []
        frames.reserveCapacity(take)
        let allDelays = (0..<n).map { delay(CGImageSourceCopyPropertiesAtIndex(src, $0, nil) as? [CFString: Any]) }
        for j in 0..<take {
            let first = j * n / take
            let last = max(first + 1, (j + 1) * n / take)
            let props = CGImageSourceCopyPropertiesAtIndex(src, first, nil) as? [CFString: Any]
            guard let raw = decode(src, index: first, props: props) else {
                petLog("프레임 \(first) 해석 실패 \(url.path)")
                return nil
            }
            frames.append(raw)
            delays.append(allDelays[first..<last].reduce(0, +))
        }
        return (frames, delays)
    }

    /// 지연시간 목록으로 레이어용 keyTimes와 전체 길이를 만든다.
    static func keyTimes(_ delays: [Double]) -> (keys: [NSNumber], total: Double) {
        let total = max(0.02, delays.reduce(0, +))
        var acc = 0.0
        var keys: [NSNumber] = [0]
        for d in delays {
            acc += d
            keys.append(NSNumber(value: min(1, acc / total)))
        }
        return (keys, total)
    }

    /// GIF·APNG 프레임을 펫 크기 정사각 프레임으로 맞춘 애니메이션. 크기·위치·회전·반전 조정을 반영한다.
    /// `firstFrameOnly`가 true면 첫 프레임 한 장만 읽는다.
    /// `accessory`가 있으면 첫 프레임의 알파 경계 상자로 정한 한 자리에 소품을 모든 프레임에 겹친다.
    static func animation(url: URL, side: CGFloat, scale: CGFloat, manifest: SkinManifest, style: ResolvedStyle, firstFrameOnly: Bool = false, maxFrames: Int? = nil,
                          accessory: AccessoryRequest? = nil, cell: CellPlacement = .identity) -> PetAnimation? {
        let px = max(1, Int((side * scale).rounded()))
        guard let raw = rawFrames(url: url, keep: firstFrameOnly ? 1 : min(maxFrames ?? Int.max, FrameBudget.limit(px: px))) else { return nil }
        var prop: AccessoryDraw?
        if let accessory, let first = raw.frames.first {
            let rect = fitRect(first, px: px, manifest: manifest, style: style, cell: cell)
            let local = CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height)
            prop = accessory.draw(first: first, imageRect: local, maxTop: CGFloat(px) - 1.5 * CGFloat(px) / 80 - rect.midY)
        }
        var frames: [CGImage] = []
        frames.reserveCapacity(raw.frames.count)
        for f in raw.frames {
            guard let fitted = fit(f, px: px, manifest: manifest, style: style, cell: cell, accessory: prop) else { return nil }
            frames.append(fitted)
        }
        let kt = keyTimes(raw.delays)
        return PetAnimation(frames: frames, keyTimes: kt.keys, duration: kt.total)
    }

    private static func decode(_ src: CGImageSource, index: Int, props: [CFString: Any]?) -> CGImage? {
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        if max(w, h) > SkinStore.maxPixel {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: SkinStore.maxPixel,
                kCGImageSourceShouldCacheImmediately: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, index, opts as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(src, index, nil)
    }

    /// GIF 또는 APNG 프레임 지연(초). 너무 짧은 값은 0.1초로 본다.
    static func delay(_ props: [CFString: Any]?) -> Double {
        if let png = props?[kCGImagePropertyPNGDictionary] as? [CFString: Any],
           let d = (png[kCGImagePropertyAPNGUnclampedDelayTime] as? Double) ?? (png[kCGImagePropertyAPNGDelayTime] as? Double) {
            return d < 0.02 ? 0.1 : d
        }
        let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let d = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        return d < 0.02 ? 0.1 : d
    }

    /// 그림이 캔버스 안에서 차지하는 사각형. 회전과 반전을 적용하기 전 값이다.
    private static func fitRect(_ img: CGImage, px: Int, manifest: SkinManifest, style: ResolvedStyle, cell: CellPlacement) -> CGRect {
        let side = CGFloat(px)
        let full = side * manifest.clampedScale
        let box = full * CGFloat(style.size / 100)
        let w = CGFloat(img.width)
        let h = CGFloat(img.height)
        let k = min(box / w, box / h) * CGFloat(cell.scale)
        let dw = w * k
        let dh = h * k
        let boxY = full <= side ? 0 : (side - full) / 2
        let unit = side / 80
        let shift = unit * CGFloat(style.size / 100)
        return CGRect(x: (side - dw) / 2 + CGFloat(style.offsetX) * unit + CGFloat(cell.dx) * shift,
                      y: boxY + CGFloat(style.offsetY) * unit + CGFloat(cell.dy) * shift, width: dw, height: dh)
    }

    /// 비율을 지킨 채 정사각 캔버스의 가로 가운데, 바닥에 맞춘다. 배율이 1보다 크면 위아래 가운데에 둔다. 투명 배경을 유지한다.
    /// 크기(%), 위치 이동, 회전, 반전을 반영한다. 회전은 그림 가운데를 축으로 한다. `accessory`는 그림 위에 같은 변환으로 겹친다.
    private static func fit(_ img: CGImage, px: Int, manifest: SkinManifest, style: ResolvedStyle, cell: CellPlacement, accessory: AccessoryDraw? = nil) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let rect = fitRect(img, px: px, manifest: manifest, style: style, cell: cell)
        func place(_ c: CGContext) {
            c.translateBy(x: rect.midX, y: rect.midY)
            c.rotate(by: -CGFloat(style.rotation) * .pi / 180)
            if style.flip { c.scaleBy(x: -1, y: 1) }
        }
        ctx.saveGState()
        place(ctx)
        ctx.draw(img, in: CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height))
        ctx.restoreGState()
        guard style.smoothRadius > 0, let drawn = ctx.makeImage(), let smoothed = EdgeSmoother.smooth(drawn, radius: style.smoothRadius) else {
            if let accessory {
                place(ctx)
                AccessoryPainter.draw(ctx, accessory, flip: style.flip)
            }
            return ctx.makeImage()
        }
        guard let out = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return smoothed }
        out.interpolationQuality = .high
        out.draw(smoothed, in: CGRect(x: 0, y: 0, width: px, height: px))
        if let accessory {
            place(out)
            AccessoryPainter.draw(out, accessory, flip: style.flip)
        }
        return out.makeImage()
    }

    /// 프레임을 무한 반복 GIF로 쓴다. 견본 스킨을 만들 때 쓴다.
    static func write(frames: [CGImage], delay: Double, to url: URL) -> Bool {
        guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else { return false }
        CGImageDestinationSetProperties(dst, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary
        for f in frames { CGImageDestinationAddImage(dst, f, frameProps) }
        return CGImageDestinationFinalize(dst)
    }
}

extension SkinManifest {
    /// 항목마다 따로 읽는다. 모르는 배지 위치 같은 값은 그 항목만 비워 기본값을 쓴다. 칸별 설정은 칸마다 따로 읽는다.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = c.lenient(Int.self, forKey: .version)
        name = c.lenient(String.self, forKey: .name)
        scale = c.lenient(Double.self, forKey: .scale)
        flip = c.lenient(Bool.self, forKey: .flip)
        states = c.lenient([String: [String]].self, forKey: .states)
        interval = c.lenient(Double.self, forKey: .interval)
        sources = c.lenient([String: String].self, forKey: .sources)
        style = c.lenient(SlotStyle.self, forKey: .style)
        slots = c.lenient([String: SlotStyle].self, forKey: .slots)
        badge = c.lenient(BadgePosition.self, forKey: .badge)
        accent = c.lenient(String.self, forKey: .accent)
        originals = c.lenient([String: String].self, forKey: .originals)
        storeId = c.lenient(String.self, forKey: .storeId)
        storeSha256 = c.lenient(String.self, forKey: .storeSha256)
        storeContentHash = c.lenient(String.self, forKey: .storeContentHash)
        bundled = c.lenient(Bool.self, forKey: .bundled)
        accessory = c.lenient(AccessorySetting.self, forKey: .accessory)
        scaleMode = c.lenient(SkinScaleMode.self, forKey: .scaleMode)
    }
}
