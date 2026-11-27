import AppKit
import Compression
import CryptoKit
import Foundation

/// 업데이트 파일 안의 `manifest.json` 형식.
struct UpdateManifest: Codable {
    var bundleId: String
    var version: String
    var minVersion: String?
    var notes: String
    var appSha256: String
}

/// 업데이트 파일 검증과 설치 실패 사유.
enum UpdateError: LocalizedError {
    case noPublicKey
    case tooLarge
    case unsafeEntry(String)
    case badArchive
    case missingPart(String)
    case badSignature
    case hashMismatch
    case wrongBundle(String)
    case versionMismatch(String, String)
    case tooOld(String)
    case keyMissing(String)
    case keyExists(String)
    case keyInvalid
    case spawnFailed(Int32)
    case noUpdateInZip

    var errorDescription: String? {
        switch self {
        case .noPublicKey: return "이 빌드에는 업데이트 공개키가 없어 업데이트 파일을 확인할 수 없어요"
        case .tooLarge: return "업데이트 파일이 500MB를 넘어 설치하지 않았어요"
        case .unsafeEntry(let n): return "업데이트 파일에 허용하지 않는 항목이 있어 설치하지 않았어요 (\(n))"
        case .badArchive: return "업데이트 파일을 읽지 못했어요"
        case .missingPart(let n): return "업데이트 파일에 \(n) 항목이 없어요"
        case .badSignature: return "확인되지 않은 업데이트 파일이라 설치하지 않았어요"
        case .hashMismatch: return "앱 내용이 manifest의 해시와 달라 설치하지 않았어요"
        case .wrongBundle(let id): return "다른 앱(\(id))이라 설치하지 않았어요"
        case .versionMismatch(let m, let a): return "manifest 버전(\(m))과 앱 버전(\(a))이 달라 설치하지 않았어요"
        case .tooOld(let min): return "현재 버전이 낮아 이 업데이트를 설치할 수 없어요. \(min) 이상으로 먼저 올려 주세요"
        case .keyMissing(let p): return "서명 비밀키가 없습니다: \(p)"
        case .keyExists(let p): return "서명 비밀키가 이미 있어 새로 만들지 않았습니다: \(p)"
        case .keyInvalid: return "서명 비밀키 형식이 올바르지 않습니다"
        case .spawnFailed(let rc): return "업데이트 스크립트를 실행하지 못했어요 (오류 \(rc))"
        case .noUpdateInZip: return "업데이트가 들어 있지 않은 파일이에요"
        }
    }
}

/// 메모리 검증을 통과한 업데이트 한 건. 디스크에는 아무것도 풀지 않았다. 교체 스크립트가 `source`를 다시 확인한 뒤 푼다.
struct UpdateCandidate {
    /// 사용자가 고른 파일. 설치 zip이거나 업데이트 파일이다.
    let source: URL
    /// `source`가 설치 zip이면 그 안의 업데이트 파일 항목 경로. 업데이트 파일이면 nil.
    let innerEntry: String?
    /// 검증할 때 읽은 `source` 전체의 SHA256.
    let sourceSha256: String
    let manifest: UpdateManifest
    let current: String

    /// 새 버전이 현재보다 높으면 1, 같으면 0, 낮으면 -1.
    var relation: Int { UpdateKit.compare(manifest.version, current) }
}

/// 메모리에 올린 zip을 읽는다. 중앙 디렉터리로 항목을 찾고, 항목 내용은 메모리로만 푼다. zip64와 암호화 항목은 거부한다.
struct ZipReader {
    /// 중앙 디렉터리 항목 하나.
    struct Entry {
        let name: String
        let method: Int
        let flags: Int
        let compressedSize: Int
        let size: Int
        let localOffset: Int
        let mode: UInt32

        var isDirectory: Bool { name.hasSuffix("/") || mode & 0o170000 == 0o040000 }
        var isLink: Bool { mode & 0o170000 == 0o120000 }
        var isExecutable: Bool { mode & 0o111 != 0 }
        /// 끝의 `/`를 뺀 경로 조각.
        var parts: [String] {
            let trimmed = name.hasSuffix("/") ? String(name.dropLast()) : name
            return trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        }
    }

    let data: Data
    let entries: [Entry]
    private let base: Int

    init(_ data: Data) throws {
        self.data = data
        base = data.startIndex
        let n = data.count
        guard n >= 22 else { throw UpdateError.badArchive }
        let b = base
        func u16(_ o: Int) -> Int { Int(data[b + o]) | Int(data[b + o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        var eocd = -1
        var i = n - 22
        let low = max(0, n - 22 - 65535)
        while i >= low {
            if u32(i) == 0x0605_4b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw UpdateError.badArchive }
        let count = u16(eocd + 10)
        let cdSize = u32(eocd + 12)
        let cdStart = u32(eocd + 16)
        guard u16(eocd + 4) == 0, u16(eocd + 6) == 0, u16(eocd + 8) == count,
              count != 0xFFFF, cdSize != 0xFFFF_FFFF, cdStart != 0xFFFF_FFFF, cdStart + cdSize <= eocd else { throw UpdateError.badArchive }
        var p = cdStart
        var out: [Entry] = []
        out.reserveCapacity(count)
        for _ in 0..<count {
            guard p + 46 <= n, u32(p) == 0x0201_4b50 else { throw UpdateError.badArchive }
            let madeBy = u16(p + 4) >> 8
            let flags = u16(p + 8)
            let method = u16(p + 10)
            let csize = u32(p + 20)
            let size = u32(p + 24)
            let nameLen = u16(p + 28)
            let extraLen = u16(p + 30)
            let commentLen = u16(p + 32)
            let ext = u32(p + 38)
            let local = u32(p + 42)
            guard csize != 0xFFFF_FFFF, size != 0xFFFF_FFFF, local != 0xFFFF_FFFF, p + 46 + nameLen <= n else { throw UpdateError.badArchive }
            let start = b + p + 46
            let name = String(decoding: data[start..<(start + nameLen)], as: UTF8.self)
            let mode = madeBy == 3 ? UInt32(truncatingIfNeeded: ext >> 16) : 0
            out.append(Entry(name: name, method: method, flags: flags, compressedSize: csize, size: size, localOffset: local, mode: mode))
            p += 46 + nameLen + extraLen + commentLen
        }
        entries = out
    }

    private func dataStart(_ e: Entry) throws -> Int {
        let o = e.localOffset
        guard o + 30 <= data.count else { throw UpdateError.badArchive }
        func u16(_ x: Int) -> Int { Int(data[base + x]) | Int(data[base + x + 1]) << 8 }
        guard u16(o) == 0x4b50, u16(o + 2) == 0x0403 else { throw UpdateError.badArchive }
        let start = o + 30 + u16(o + 26) + u16(o + 28)
        guard start + e.compressedSize <= data.count else { throw UpdateError.badArchive }
        return start
    }

    /// 항목 내용을 64KB 단위로 풀어 `body`에 넘긴다. 풀린 크기가 중앙 디렉터리 값과 다르면 거부한다.
    func stream(_ e: Entry, _ body: (Data) throws -> Void) throws {
        guard e.flags & 1 == 0 else { throw UpdateError.badArchive }
        let start = base + (try dataStart(e))
        let raw = data[start..<(start + e.compressedSize)]
        let chunk = 1 << 16
        var produced = 0
        switch e.method {
        case 0:
            guard e.compressedSize == e.size else { throw UpdateError.badArchive }
            var i = raw.startIndex
            while i < raw.endIndex {
                let j = min(i + chunk, raw.endIndex)
                try body(raw[i..<j])
                i = j
            }
            produced = e.size
        case 8:
            try withoutActuallyEscaping(body) { sink in
                let filter = try OutputFilter(.decompress, using: .zlib, bufferCapacity: chunk) { out in
                    guard let out, !out.isEmpty else { return }
                    produced += out.count
                    guard produced <= e.size else { throw UpdateError.badArchive }
                    try sink(out)
                }
                var i = raw.startIndex
                while i < raw.endIndex {
                    let j = min(i + chunk, raw.endIndex)
                    try filter.write(raw[i..<j])
                    i = j
                }
                try filter.finalize()
            }
        default:
            throw UpdateError.badArchive
        }
        guard produced == e.size else { throw UpdateError.badArchive }
    }

    /// 항목 전체를 메모리로 푼다. `limit` 바이트를 넘으면 거부한다.
    func read(_ e: Entry, limit: Int) throws -> Data {
        guard e.size <= limit else { throw UpdateError.tooLarge }
        var out = Data(capacity: e.size)
        try stream(e) { out.append($0) }
        return out
    }
}

/// `.sessionpet-update` 파일의 생성, 검증, 설치를 맡는다. 앱 프로세스는 검증할 때 파일을 메모리로만 읽고, 앱을 디스크에 푸는 일은 교체 스크립트가 한다.
enum UpdateKit {
    static let bundleId = AppIdentity.bundleId
    /// 업데이트 파일의 manifest와 Info.plist에 허용하는 번들 ID. 옛 ID는 옛 ID로 만든 되돌림 릴리스를 받기 위해 남긴다.
    static let acceptedBundleIds = AppIdentity.knownBundleIds
    static let fileExtension = "sessionpet-update"
    static let innerName = "update.sessionpet-update"
    static let maxBytes: UInt64 = 500 * 1024 * 1024
    /// 설치 zip 안의 업데이트 파일을 메모리로 풀 때의 상한.
    static let maxInnerBytes = 200 * 1024 * 1024
    static let quitNotification = AppIdentity.notificationName("quitForUpdate")
    /// 시험용 진입점. `SESSIONPET_TEST_HOOKS=1`일 때만 받는다. object는 업데이트 파일 경로다.
    static let testApplyNotification = AppIdentity.notificationName("test.applyUpdate")
    static let allowedTop: Set<String> = ["SessionPet.app", "manifest.json", "manifest.sig"]
    static let appDir = "SessionPet.app"

    static var home: String { NSHomeDirectory() }
    static var installedApp: URL { URL(fileURLWithPath: "\(home)/Applications/SessionPet.app", isDirectory: true) }
    static var supportDir: URL { URL(fileURLWithPath: "\(home)/Library/Application Support/SessionPet", isDirectory: true) }
    static var resultFile: URL { supportDir.appendingPathComponent("update-result.json") }
    static var logFile: URL { URL(fileURLWithPath: "\(home)/Library/Logs/SessionPet-update.log") }
    static var defaultKeyPath: String { "\(home)/.config/sessionpet/update-signing.key" }
    static var testHooksEnabled: Bool { ProcessInfo.processInfo.environment["SESSIONPET_TEST_HOOKS"] == "1" }

    /// 점으로 나눈 숫자 버전을 비교한다. a가 크면 1, 같으면 0, 작으면 -1.
    static func compare(_ a: String, _ b: String) -> Int {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0
            let q = i < y.count ? y[i] : 0
            if p != q { return p < q ? -1 : 1 }
        }
        return 0
    }

    /// 설치 위치(`~/Applications/SessionPet.app`)의 버전. 없으면 실행 중인 번들 버전.
    static func currentVersion() -> String {
        if let v = plistValue(installedApp, "CFBundleShortVersionString") { return v }
        return runningVersion
    }

    static var runningVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static func plistValue(_ app: URL, _ key: String) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?[key] as? String
    }

    /// 업데이트 로그 파일에 한 줄을 덧붙인다.
    static func log(_ line: String) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let text = "\(f.string(from: Date())) \(line)\n"
        try? FileManager.default.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: logFile) {
            h.seekToEndOfFile()
            h.write(Data(text.utf8))
            try? h.close()
        } else {
            try? Data(text.utf8).write(to: logFile)
        }
    }

    private static func hex<D: Sequence>(_ d: D) -> String where D.Element == UInt8 {
        d.map { String(format: "%02x", $0) }.joined()
    }

    private static func hashLine(file rel: String, executable: Bool, digest: SHA256.Digest) -> Data {
        Data("F \(rel) \(executable ? 1 : 0) \(hex(digest))\n".utf8)
    }

    /// 디스크에 있는 앱 폴더의 해시. 상대 경로를 UTF-8 바이트 순으로 정렬해 폴더는 `D 경로`, 파일은 `F 경로 실행비트 내용SHA256` 줄을 이어 SHA256을 낸다. 심볼릭 링크가 있으면 거부한다. 업데이트 파일을 만들 때와 교체 스크립트가 푼 앱을 다시 확인할 때 쓴다.
    static func appHash(_ app: URL) throws -> String {
        let fm = FileManager.default
        guard let en = fm.enumerator(atPath: app.path) else { throw UpdateError.missingPart(appDir) }
        var paths: [String] = []
        while let rel = en.nextObject() as? String { paths.append(rel) }
        paths.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var h = SHA256()
        for rel in paths {
            let full = app.appendingPathComponent(rel).path
            let attrs = try fm.attributesOfItem(atPath: full)
            let type = attrs[.type] as? FileAttributeType
            if type == .typeDirectory {
                h.update(data: Data("D \(rel)\n".utf8))
            } else if type == .typeRegular {
                let perm = (attrs[.posixPermissions] as? Int) ?? 0
                let digest = SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: full), options: .alwaysMapped))
                h.update(data: hashLine(file: rel, executable: perm & 0o111 != 0, digest: digest))
            } else {
                throw UpdateError.unsafeEntry(rel)
            }
        }
        return hex(h.finalize())
    }

    /// zip 안의 앱 해시. `appHash`와 같은 줄을 만들되 파일 내용은 하나씩 메모리 스트림으로 풀어 해시한다. 디스크에는 쓰지 않는다.
    private static func appHash(in zip: ZipReader) throws -> String {
        var files: [String: ZipReader.Entry] = [:]
        var dirs: Set<String> = []
        for e in zip.entries {
            let parts = e.parts
            guard parts[0] == appDir, parts.count > 1 else { continue }
            let rel = parts.dropFirst().joined(separator: "/")
            if parts.count > 2 {
                for k in 1..<(parts.count - 1) { dirs.insert(parts[1...k].joined(separator: "/")) }
            }
            if e.isDirectory {
                dirs.insert(rel)
            } else {
                files[rel] = e
            }
        }
        if let both = dirs.first(where: { files[$0] != nil }) { throw UpdateError.unsafeEntry(both) }
        guard files["Contents/Info.plist"] != nil else { throw UpdateError.missingPart(appDir) }
        let paths = (Array(dirs) + Array(files.keys)).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var h = SHA256()
        for rel in paths {
            if let e = files[rel] {
                var fh = SHA256()
                try zip.stream(e) { fh.update(data: $0) }
                h.update(data: hashLine(file: rel, executable: e.isExecutable, digest: fh.finalize()))
            } else {
                h.update(data: Data("D \(rel)\n".utf8))
            }
        }
        return hex(h.finalize())
    }

    /// 경로 이탈, 절대 경로, `.` 조각, 빈 조각, 링크, 같은 이름 항목, 500MB 초과를 거부한다.
    private static func checkSafe(_ zip: ZipReader) throws {
        var total: UInt64 = 0
        var names: Set<String> = []
        for e in zip.entries {
            let n = e.name
            let parts = e.parts
            let bad = n.isEmpty || n.hasPrefix("/") || n.contains("\\") || n.contains("\0")
                || parts.contains("..") || parts.contains(".") || parts.contains("")
            if bad || e.isLink { throw UpdateError.unsafeEntry(n) }
            guard names.insert(parts.joined(separator: "/")).inserted else { throw UpdateError.unsafeEntry(n) }
            total += UInt64(e.size)
            if total > maxBytes { throw UpdateError.tooLarge }
        }
    }

    /// 번들 ID 접두어로 시작하는 분산 알림 이름을 허용 번들 ID마다 바꿔 돌려준다. 접두어가 없으면 `name` 하나다.
    static func notificationAliases(_ name: String) -> [String] {
        guard let own = acceptedBundleIds.first(where: { name.hasPrefix($0 + ".") }) else { return [name] }
        let suffix = name.dropFirst(own.count)
        return acceptedBundleIds.sorted().map { $0 + suffix }
    }

    static func publicKey() throws -> Curve25519.Signing.PublicKey {
        guard let b64 = Bundle.main.object(forInfoDictionaryKey: "SPUpdatePublicKey") as? String,
              let raw = Data(base64Encoded: b64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
        else { throw UpdateError.noPublicKey }
        return key
    }

    /// 파일을 읽기 전용으로 매핑하고 전체 SHA256을 낸다. 500MB를 넘으면 거부한다.
    private static func load(_ url: URL) throws -> (data: Data, sha256: String) {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else { throw UpdateError.badArchive }
        guard (attrs[.size] as? UInt64 ?? 0) <= maxBytes else { throw UpdateError.tooLarge }
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        return (data, hex(SHA256.hash(data: data)))
    }

    /// 업데이트 파일, 설치 zip, 설치 zip을 자동으로 푼 폴더를 받아 메모리에서 검증한다. zip과 폴더는 안의 `update.sessionpet-update`를 쓴다. 디스크에는 아무것도 쓰지 않는다.
    /// `key`가 없으면 앱에 들어 있는 공개키로 서명을 확인한다.
    static func verify(_ url: URL, key: Curve25519.Signing.PublicKey? = nil) throws -> UpdateCandidate {
        var isDir: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if isDir.boolValue {
            let inner = url.appendingPathComponent(innerName)
            guard (try? FileManager.default.attributesOfItem(atPath: inner.path)[.type] as? FileAttributeType) == .typeRegular else { throw UpdateError.noUpdateInZip }
            let (data, sha) = try load(inner)
            return try verifyPackage(data, source: inner, innerEntry: nil, sourceSha256: sha, key: key)
        }
        let (data, sha) = try load(url)
        guard url.pathExtension.lowercased() == "zip" else {
            return try verifyPackage(data, source: url, innerEntry: nil, sourceSha256: sha, key: key)
        }
        let outer = try ZipReader(data)
        try checkSafe(outer)
        guard let e = outer.entries.first(where: {
            let p = $0.parts
            return !$0.isDirectory && p.count == 2 && p[1] == innerName && p[0] != "__MACOSX"
        }) else { throw UpdateError.noUpdateInZip }
        let inner = try outer.read(e, limit: maxInnerBytes)
        return try verifyPackage(inner, source: url, innerEntry: e.name, sourceSha256: sha, key: key)
    }

    /// 메모리에 있는 업데이트 파일을 검증한다. manifest 서명, 번들 ID, 버전, 최소 버전, 앱 해시 순으로 확인한다.
    /// 번들 ID는 manifest와 Info.plist가 서로 같고 `acceptedBundleIds` 안에 있어야 한다.
    private static func verifyPackage(_ data: Data, source: URL, innerEntry: String?, sourceSha256: String,
                                      key injected: Curve25519.Signing.PublicKey?) throws -> UpdateCandidate {
        let key = try injected ?? publicKey()
        let zip = try ZipReader(data)
        try checkSafe(zip)
        for e in zip.entries where !allowedTop.contains(e.parts[0]) { throw UpdateError.unsafeEntry(e.name) }
        func entry(_ name: String) throws -> ZipReader.Entry {
            guard let e = zip.entries.first(where: { $0.name == name && !$0.isDirectory }) else { throw UpdateError.missingPart(name) }
            return e
        }
        let manifestData = try zip.read(try entry("manifest.json"), limit: 1 << 20)
        let sigData = try zip.read(try entry("manifest.sig"), limit: 4096)
        guard let sigText = String(data: sigData, encoding: .utf8),
              let sig = Data(base64Encoded: sigText.trimmingCharacters(in: .whitespacesAndNewlines)),
              key.isValidSignature(sig, for: manifestData) else { throw UpdateError.badSignature }
        guard let manifest = try? JSONDecoder().decode(UpdateManifest.self, from: manifestData) else { throw UpdateError.missingPart("manifest.json") }
        guard acceptedBundleIds.contains(manifest.bundleId) else { throw UpdateError.wrongBundle(manifest.bundleId) }
        let plistData = try zip.read(try entry("\(appDir)/Contents/Info.plist"), limit: 1 << 20)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else { throw UpdateError.missingPart("Info.plist") }
        let id = plist["CFBundleIdentifier"] as? String ?? "-"
        guard id == manifest.bundleId else { throw UpdateError.wrongBundle(id) }
        let appVersion = plist["CFBundleShortVersionString"] as? String ?? "-"
        guard appVersion == manifest.version else { throw UpdateError.versionMismatch(manifest.version, appVersion) }
        let current = currentVersion()
        if let min = manifest.minVersion, compare(current, min) < 0 { throw UpdateError.tooOld(min) }
        guard try appHash(in: zip) == manifest.appSha256.lowercased() else { throw UpdateError.hashMismatch }
        return UpdateCandidate(source: source, innerEntry: innerEntry, sourceSha256: sourceSha256, manifest: manifest, current: current)
    }

    private static func runTool(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// 교체 스크립트를 `bash -c` 인자로 넘겨 새 세션(setsid)으로 띄운다. 스크립트 파일도 쓰지 않는다. LaunchAgent 프로세스 그룹 밖에서 돌아 앱이 끝나도 계속 실행된다.
    static func launchInstaller(_ c: UpdateCandidate, waitPid: pid_t) throws {
        let hasher = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? CommandLine.arguments[0]
        log("검증 통과 \(c.current) -> \(c.manifest.version), 교체 스크립트 시작 (기다릴 pid \(waitPid), 파일 \(c.source.lastPathComponent))")
        let argv = ["/usr/bin/nohup", "/bin/bash", "-c", installerScript, "sessionpet-apply",
                    String(waitPid), c.source.path, c.innerEntry ?? "", c.sourceSha256, c.manifest.appSha256.lowercased(),
                    c.current, c.manifest.version, hasher, AppIdentity.activeLaunchAgentLabel(), c.manifest.bundleId]
        let rc = spawnDetached(argv)
        guard rc == 0 else { throw UpdateError.spawnFailed(rc) }
    }

    /// `argv`를 새 세션(setsid)으로 띄우고 기다리지 않는다. 표준 입출력은 /dev/null이다. posix_spawn 결과 코드를 돌려준다.
    static func spawnDetached(_ argv: [String]) -> Int32 {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
        var fa: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fa)
        defer { posix_spawn_file_actions_destroy(&fa) }
        posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&fa, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)
        var cargs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        var pid: pid_t = 0
        return posix_spawn(&pid, argv[0], &fa, &attr, &cargs, environ)
    }

    /// 앱 밖에서 도는 교체 스크립트. 인자는 기다릴 pid, 업데이트 파일 경로, 설치 zip 안 항목 경로(없으면 빈 값), 파일 SHA256, 앱 해시, 옛 버전, 새 버전, 해시를 다시 낼 SessionPet 실행 파일, 지금 LaunchAgent 라벨, 새 앱의 번들 ID.
    /// 새 앱의 번들 ID가 지금 라벨과 다르면 LaunchAgent plist를 새 라벨로 옮기고 새 라벨로 건강 검사를 한다. 실패하면 옛 앱과 옛 plist를 함께 되돌린다.
    static let installerScript = #"""
set -u
PID="$1"; SRC="$2"; INNER="$3"; SRCSHA="$4"; APPSHA="$5"; OLDVER="$6"; NEWVER="$7"; HASHER="$8"; LABEL="$9"; NEWID="${10}"
OLD_LABEL=""
SWITCH_FAILED=""
DOMAIN="gui/$(id -u)"
DEST="$HOME/Applications/SessionPet.app"
AGENTS="$HOME/Library/LaunchAgents"
SUPPORT="$HOME/Library/Application Support/SessionPet"
BACKUP_DIR="$SUPPORT/backup"
BACKUP="$BACKUP_DIR/SessionPet-$OLDVER.app"
AGENT_BACKUP="$BACKUP_DIR/$LABEL.plist"
RESULT="$SUPPORT/update-result.json"
LOG="$HOME/Library/Logs/SessionPet-update.log"
TMP=""
mkdir -p "$SUPPORT" "$BACKUP_DIR" "$(dirname "$LOG")" "$HOME/Applications"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }
result() { printf '{"result":"%s","from":"%s","to":"%s","at":%s}\n' "$1" "$OLDVER" "$NEWVER" "$(date +%s)" > "$RESULT.tmp" && mv "$RESULT.tmp" "$RESULT"; }
start_app() { launchctl kickstart -k "$DOMAIN/$LABEL" >/dev/null 2>&1 || open -g "$DEST"; }
job_pid() { launchctl print "$DOMAIN/$LABEL" 2>/dev/null | awk '/^\tstate = /{s=$3} /^\tpid = /{p=$3} END{if (s=="running" && p!="") print p}'; }
wait_gone() { for _ in 1 2 3 4 5 6 7 8 9 10; do launchctl print "$DOMAIN/$1" >/dev/null 2>&1 || break; sleep 0.5; done; }
restart_fresh() {
    local plist="$AGENTS/$LABEL.plist"
    if [ -f "$plist" ]; then
        launchctl bootout "$DOMAIN/$LABEL" >/dev/null 2>&1
        wait_gone "$LABEL"
        launchctl bootstrap "$DOMAIN" "$plist" >/dev/null 2>&1 && return 0
    fi
    start_app
}
switch_agent() {
    local from="$AGENTS/$LABEL.plist" to="$AGENTS/$NEWID.plist"
    OLD_LABEL="$LABEL"
    rm -f "$AGENT_BACKUP"
    { cp "$from" "$to.tmp" && /usr/bin/plutil -replace Label -string "$NEWID" "$to.tmp" && mv "$to.tmp" "$to"; } || { rm -f "$to.tmp"; return 1; }
    launchctl bootout "$DOMAIN/$OLD_LABEL" >/dev/null 2>&1
    wait_gone "$OLD_LABEL"
    mv "$from" "$AGENT_BACKUP" || return 1
    LABEL="$NEWID"
}
restore_agent() {
    [ -n "$OLD_LABEL" ] || return 0
    launchctl bootout "$DOMAIN/$NEWID" >/dev/null 2>&1
    wait_gone "$NEWID"
    rm -f "$AGENTS/$NEWID.plist"
    if [ -f "$AGENT_BACKUP" ]; then mv "$AGENT_BACKUP" "$AGENTS/$OLD_LABEL.plist"; fi
    LABEL="$OLD_LABEL"
    log "LaunchAgent 라벨을 $OLD_LABEL 로 되돌림"
}
healthy() {
    local last="" streak=0 p
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        sleep 1
        p="$(job_pid)"
        if [ -n "$p" ] && [ "$p" = "$last" ]; then streak=$((streak + 1)); elif [ -n "$p" ]; then streak=1; else streak=0; fi
        last="$p"
        if [ "$streak" -ge 3 ]; then echo "$p"; return 0; fi
    done
    return 1
}
abort() {
    log "실패: $1. 기존 앱을 그대로 다시 띄웁니다"
    result failed
    start_app
    [ -n "$TMP" ] && rm -rf "$TMP"
    exit 1
}

log "업데이트 시작 $OLDVER -> $NEWVER (기다릴 pid $PID)"
if [ "$PID" -gt 0 ]; then
    for _ in $(seq 1 100); do kill -0 "$PID" 2>/dev/null || break; sleep 0.2; done
    if kill -0 "$PID" 2>/dev/null; then
        log "pid $PID 가 20초 안에 끝나지 않아 TERM 을 보냅니다"
        kill -TERM "$PID" 2>/dev/null
        sleep 2
    fi
fi

TMP="$(mktemp -d "$HOME/Applications/.SessionPet-update-XXXXXX")" || abort "임시 폴더 생성 실패"
GOTSRC="$(shasum -a 256 "$SRC" | awk '{print $1}')"
[ "$GOTSRC" = "$SRCSHA" ] || abort "업데이트 파일이 검증 뒤 바뀜"
ROOT="$TMP/x"
/usr/bin/ditto -x -k "$SRC" "$ROOT" || abort "업데이트 파일 풀기 실패"
if [ -n "$INNER" ]; then
    /usr/bin/ditto -x -k "$ROOT/$INNER" "$TMP/y" || abort "안쪽 업데이트 파일 풀기 실패"
    ROOT="$TMP/y"
fi
NEW="$ROOT/SessionPet.app"
{ [ -d "$NEW" ] && [ ! -L "$NEW" ]; } || abort "푼 폴더에 SessionPet.app 이 없음"
GOTAPP="$("$HASHER" --app-hash "$NEW" 2>>"$LOG")"
[ "$GOTAPP" = "$APPSHA" ] || abort "푼 앱의 해시가 manifest 와 다름 (${GOTAPP:-없음})"
log "푼 앱 해시 확인 $APPSHA"
xattr -dr com.apple.quarantine "$NEW" 2>/dev/null || true
codesign --verify --strict "$NEW" 2>>"$LOG" || abort "codesign --verify 실패"
rm -rf "$BACKUP_DIR"/SessionPet-*.app
if [ -e "$DEST" ]; then mv "$DEST" "$BACKUP" || abort "기존 앱 백업 실패"; fi
if ! mv "$NEW" "$DEST"; then
    [ -e "$BACKUP" ] && mv "$BACKUP" "$DEST"
    abort "새 앱 교체 실패"
fi
rm -rf "$TMP"
TMP=""
log "교체 완료. 백업 $BACKUP"
result updated
if [ "$NEWID" != "$LABEL" ] && [ -f "$AGENTS/$LABEL.plist" ]; then
    if switch_agent; then
        log "LaunchAgent 라벨 교체 $OLD_LABEL -> $LABEL"
        restart_fresh
    else
        log "실패: LaunchAgent 라벨 교체 ($LABEL -> $NEWID)"
        SWITCH_FAILED=1
    fi
else
    start_app
fi
if [ -z "$SWITCH_FAILED" ] && NEWPID="$(healthy)"; then
    log "성공: $NEWVER running (pid $NEWPID, 라벨 $LABEL)"
else
    if [ -z "$SWITCH_FAILED" ]; then
        log "실패: 새 앱($NEWVER)이 10초 안에 running 이 아닙니다 (라벨 $LABEL)"
        launchctl print "$DOMAIN/$LABEL" 2>/dev/null | grep -E 'last exit' | sed 's/^[[:space:]]*/  /' >> "$LOG"
    fi
    if [ -e "$BACKUP" ]; then
        rm -rf "$DEST"
        mv "$BACKUP" "$DEST"
        result rolledBack
        restore_agent
        restart_fresh
        if P="$(healthy)"; then log "되돌림 완료: $OLDVER running (pid $P)"; else log "되돌린 앱($OLDVER)도 running 이 아닙니다"; fi
    else
        restore_agent
        log "백업이 없어 되돌리지 못했습니다"
    fi
fi
"""#

    /// 지난 업데이트 결과 파일을 읽어 이 버전에 해당하면 말풍선 문구를 돌려주고 파일을 지운다.
    static func takeResultMessage() -> String? {
        guard let data = try? Data(contentsOf: resultFile),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = obj["result"] as? String else { return nil }
        let from = obj["from"] as? String ?? ""
        let to = obj["to"] as? String ?? ""
        let at = (obj["at"] as? NSNumber)?.doubleValue ?? 0
        let me = runningVersion
        if Date().timeIntervalSince1970 - at > 3600 {
            try? FileManager.default.removeItem(at: resultFile)
            return nil
        }
        let message: String?
        switch result {
        case "updated" where to == me: message = "\(me)으로 업데이트했어요"
        case "rolledBack" where from == me: message = "업데이트에 실패해 이전 버전으로 되돌렸어요"
        case "failed" where from == me: message = "업데이트를 설치하지 못했어요. 지금 버전을 그대로 씁니다"
        default: message = nil
        }
        if message != nil { try? FileManager.default.removeItem(at: resultFile) }
        return message
    }

    /// 업데이트용 서명 키 쌍을 만든다. 비밀키가 이미 있으면 거부한다.
    static func generateKey(path: String) throws -> String {
        let fm = FileManager.default
        let dir = (path as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if fm.fileExists(atPath: path) { throw UpdateError.keyExists(path) }
        let key = Curve25519.Signing.PrivateKey()
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw UpdateError.keyExists(path) }
        let body = Data((key.rawRepresentation.base64EncodedString() + "\n").utf8)
        let written = body.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        fchmod(fd, 0o600)
        close(fd)
        guard written == body.count else { throw UpdateError.keyInvalid }
        let pub = pubPath(for: path)
        try (key.publicKey.rawRepresentation.base64EncodedString() + "\n").write(toFile: pub, atomically: true, encoding: .utf8)
        return pub
    }

    static func pubPath(for keyPath: String) -> String {
        keyPath.hasSuffix(".key") ? String(keyPath.dropLast(4)) + ".pub" : keyPath + ".pub"
    }

    static func privateKey(path: String) throws -> Curve25519.Signing.PrivateKey {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw UpdateError.keyMissing(path) }
        guard let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { throw UpdateError.keyInvalid }
        return key
    }

    /// 앱을 담은 업데이트 파일을 만든다. manifest를 비밀키로 서명한다.
    static func makeUpdate(app: URL, out: URL, notes: String, minVersion: String?, keyPath: String) throws -> UpdateManifest {
        let key = try privateKey(path: keyPath)
        let id = plistValue(app, "CFBundleIdentifier") ?? "-"
        guard id == bundleId else { throw UpdateError.wrongBundle(id) }
        guard let version = plistValue(app, "CFBundleShortVersionString") else { throw UpdateError.missingPart("CFBundleShortVersionString") }
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("sessionpet-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        let stagedApp = stage.appendingPathComponent("SessionPet.app", isDirectory: true)
        guard runTool("/usr/bin/ditto", ["--norsrc", "--noextattr", app.path, stagedApp.path]) == 0 else { throw UpdateError.badArchive }
        let manifest = UpdateManifest(bundleId: id, version: version, minVersion: minVersion, notes: notes, appSha256: try appHash(stagedApp))
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try enc.encode(manifest)
        try data.write(to: stage.appendingPathComponent("manifest.json"))
        let sig = try key.signature(for: data)
        try (sig.base64EncodedString() + "\n").write(to: stage.appendingPathComponent("manifest.sig"), atomically: true, encoding: .utf8)
        if fm.fileExists(atPath: out.path) { try fm.removeItem(at: out) }
        guard runTool("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--noextattr", stage.path, out.path]) == 0 else { throw UpdateError.badArchive }
        return manifest
    }
}

extension UpdateKit {
    /// 설치 zip을 설명하는 `latest.json`과 그 서명 `latest.json.sig`(base64)를 만든다. 버전은 zip 이름 `SessionPet-<버전>.zip`에서 읽는다.
    static func makeLatestJSON(zip: URL, out: URL, notes: String, minVersion: String?, keyPath: String) throws -> OnlineRelease {
        let key = try privateKey(path: keyPath)
        let name = zip.lastPathComponent
        guard name.hasPrefix("SessionPet-"), name.hasSuffix(".zip") else { throw UpdateError.missingPart("SessionPet-<버전>.zip 형식의 이름") }
        let version = String(name.dropFirst("SessionPet-".count).dropLast(".zip".count))
        guard OnlineUpdate.isValidZipName(name, version: version) else { throw UpdateError.missingPart("SessionPet-<버전>.zip 형식의 이름") }
        let (data, sha) = try load(zip)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        let release = OnlineRelease(version: version, minVersion: minVersion, zipName: name, zipSha256: sha,
                                    zipSize: data.count, notes: notes, publishedAt: f.string(from: Date()))
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let json = try enc.encode(release)
        try json.write(to: out, options: .atomic)
        let sig = try key.signature(for: json)
        try (sig.base64EncodedString() + "\n").write(to: URL(fileURLWithPath: out.path + ".sig"), atomically: true, encoding: .utf8)
        return release
    }
}

extension DistributedNotificationCenter {
    /// `name`과 그 이름의 번들 ID 접두어를 다른 허용 번들 ID로 바꾼 이름을 모두 받는다. 번들 ID가 바뀌는 업데이트 중 옛 버전과 새 버전이 섞여도 신호를 받는다.
    func observeAliases(_ name: String, queue: OperationQueue?, using block: @escaping @Sendable (Notification) -> Void) {
        for alias in UpdateKit.notificationAliases(name) {
            addObserver(forName: NSNotification.Name(alias), object: nil, queue: queue, using: block)
        }
    }
}

/// 업데이트 명령줄 모드. 해당 인자가 없으면 nil을 돌려준다.
enum UpdateCli {
    static func run(_ args: [String]) -> Int32? {
        func value(_ flag: String, _ offset: Int = 1) -> String? {
            guard let i = args.firstIndex(of: flag), args.count > i + offset else { return nil }
            return args[i + offset]
        }
        let keyPath = value("--key").map { ($0 as NSString).expandingTildeInPath } ?? UpdateKit.defaultKeyPath
        if args.contains("--gen-update-key") {
            do {
                let pub = try UpdateKit.generateKey(path: keyPath)
                print("서명 비밀키를 만들었습니다: \(keyPath) (권한 600)")
                print("공개키: \(pub)")
                print("비밀키를 잃으면 이미 설치된 앱에 업데이트를 보낼 수 없습니다. 비밀키 파일을 1Password 같은 비밀번호 관리자에 백업해 두세요.")
                print("공개키를 앱에 넣으려면 ./build.sh 를 다시 실행하세요.")
                return 0
            } catch {
                return fail(error)
            }
        }
        if args.contains("--make-update"), let app = value("--make-update"), let out = value("--make-update", 2) {
            let notes = value("--notes-file").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            do {
                let m = try UpdateKit.makeUpdate(app: URL(fileURLWithPath: app), out: URL(fileURLWithPath: out), notes: notes, minVersion: value("--min-version"), keyPath: keyPath)
                print("업데이트 파일: \(out) (버전 \(m.version), appSha256 \(m.appSha256))")
                return 0
            } catch {
                return fail(error)
            }
        }
        if args.contains("--make-latest-json"), let zip = value("--make-latest-json"), let out = value("--make-latest-json", 2) {
            let notes = value("--notes-file").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            do {
                let r = try UpdateKit.makeLatestJSON(zip: URL(fileURLWithPath: zip), out: URL(fileURLWithPath: out), notes: notes, minVersion: value("--min-version"), keyPath: keyPath)
                print("latest.json: \(out) (버전 \(r.version), zipSha256 \(r.zipSha256), zipSize \(r.zipSize))")
                print("서명: \(out).sig")
                return 0
            } catch {
                return fail(error)
            }
        }
        if args.contains("--check-online-update") {
            let done = DispatchSemaphore(value: 0)
            var result: OnlineCheckReport?
            OnlineUpdate.check { report in
                result = report
                done.signal()
            }
            done.wait()
            guard let report = result else { return 1 }
            let declined = DownloadsWatcher.declined()
            OnlineUpdate.log(report, trigger: "명령줄", declined: declined)
            print("확인 주소: \(OnlineUpdate.feedURL(report.feed).absoluteString)")
            print("서명 주소: \(report.sigURL?.absoluteString ?? "-")")
            print("서명: \(report.signatureValid.map { $0 ? "통과" : "실패" } ?? "확인 못 함")")
            print("원격 버전: \(report.release?.version ?? "-")")
            print("현재 버전: \(report.current)")
            if let r = report.release, let url = OnlineUpdate.downloadURL(r) { print("받을 주소: \(url.absoluteString)") }
            print("판정: \(report.judge(declined: declined).text)")
            return report.error == nil ? 0 : 1
        }
        if args.contains("--verify-latest-json"), let file = value("--verify-latest-json") {
            guard let json = FileManager.default.contents(atPath: file),
                  let sig = FileManager.default.contents(atPath: file + ".sig") else {
                print("판정: 거부 (\(file) 또는 \(file).sig 를 읽지 못함)")
                return 1
            }
            var report = OnlineCheckReport(feed: URL(fileURLWithPath: file), current: UpdateKit.runningVersion)
            OnlineUpdate.evaluate(json: json, sig: sig, expectedVersion: nil, into: &report)
            guard report.error == nil, let r = report.release else {
                print("판정: 거부 (\(report.error?.localizedDescription ?? "결과 없음"))")
                return 1
            }
            print("서명: 통과")
            print("버전: \(r.version)")
            print("zip: \(r.zipName) (sha256 \(r.zipSha256))")
            print("판정: 통과")
            return 0
        }
        if args.contains("--app-hash"), let app = value("--app-hash") {
            do {
                print(try UpdateKit.appHash(URL(fileURLWithPath: app, isDirectory: true)))
                return 0
            } catch {
                return fail(error)
            }
        }
        if args.contains("--verify-update"), let file = value("--verify-update") {
            do {
                let c = try UpdateKit.verify(URL(fileURLWithPath: file))
                print("서명: 통과")
                print("앱 해시: 통과 (\(c.manifest.appSha256))")
                print("번들 ID: \(c.manifest.bundleId)")
                print("버전: \(c.current) -> \(c.manifest.version) (\(relationText(c.relation)))")
                print("판정: 통과")
                return 0
            } catch {
                print("판정: 거부 (\(error.localizedDescription))")
                return 1
            }
        }
        if args.contains("--apply-update"), let file = value("--apply-update") {
            guard args.contains("--yes") else {
                print("확인 창 없이 교체하려면 --yes 를 붙이세요")
                return 2
            }
            do {
                let c = try UpdateKit.verify(URL(fileURLWithPath: file))
                guard c.relation > 0 else {
                    print("판정: 거부 (\(relationText(c.relation)), 현재 \(c.current), 파일 \(c.manifest.version))")
                    return 1
                }
                let me = ProcessInfo.processInfo.processIdentifier
                let running = AppIdentity.otherRunningInstances()
                    .first { $0.processIdentifier != me }?.processIdentifier ?? 0
                try UpdateKit.launchInstaller(c, waitPid: running)
                if running > 0 {
                    DistributedNotificationCenter.default().postNotificationName(
                        NSNotification.Name(UpdateKit.quitNotification), object: String(running), userInfo: nil, deliverImmediately: true)
                }
                print("교체를 시작했습니다: \(c.current) -> \(c.manifest.version) (기다릴 pid \(running))")
                print("결과: \(UpdateKit.logFile.path)")
                return 0
            } catch {
                return fail(error)
            }
        }
        return nil
    }

    static func relationText(_ r: Int) -> String {
        r > 0 ? "새 버전" : r == 0 ? "이미 최신이에요" : "더 낮은 버전이에요"
    }

    private static func fail(_ error: Error) -> Int32 {
        FileHandle.standardError.write(Data("실패: \(error.localizedDescription)\n".utf8))
        return 1
    }
}
