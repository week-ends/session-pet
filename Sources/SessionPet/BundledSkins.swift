import CryptoKit
import Foundation

/// 앱 번들에 들어 있는 기본 스킨(`Contents/Resources/BundledSkins/<id>/`)을 사용자 스킨 폴더로 설치한다.
///
/// 아래 규칙으로만 복사한다.
/// 사용자 스킨 폴더에 같은 id가 없고, 그 id를 전에 번들에서 설치한 적이 없을 때만 복사한다.
/// 같은 id 폴더가 이미 있으면 덮어쓰지 않고 설치한 것으로만 기록한다.
/// 사용자가 지운 스킨은 기록이 남아 있어 다시 넣지 않는다.
/// 적용 중인 스킨 설정(`skin`)은 건드리지 않는다.
///
/// 번들 스킨 폴더의 내용 해시를 id별로 기록하고, 해시가 기록과 같으면 파일을 쓰지 않는다.
/// 해시가 다르고 사용자 폴더가 번들에서 설치한 것(`bundled: true`)이면 내용이 다른 이미지 파일만 다시 복사한다.
/// 번들 폴더(앱 번들, 저장소 `bundled-skins/`)에는 쓰지 않는다.
enum BundledSkins {
    static let folderName = "BundledSkins"
    /// 번들에서 설치한 적이 있는 스킨 id 목록의 UserDefaults 키.
    static let installedKey = "bundledSkinsInstalled"
    /// 번들 스킨 id별 내용 해시의 UserDefaults 키. 이 값과 같으면 그 스킨은 검사만 하고 쓰지 않는다.
    static let hashesKey = "bundledSkinsHashes"

    struct Outcome: Equatable {
        /// 이번에 새로 복사한 id.
        var installed: [String] = []
        /// 같은 id 폴더가 이미 있어 복사하지 않고 기록만 남긴 id.
        var kept: [String] = []
        /// 전에 설치한 기록이 있어 건너뛴 id.
        var skipped: [String] = []
        /// 복사에 실패한 id. 기록하지 않아 다음 실행 때 다시 시도한다.
        var failed: [String] = []
        /// 번들 내용이 바뀌어 이미지 파일을 다시 복사한 id.
        var updated: [String] = []
        /// 이번에 사용자 폴더에 쓴 이미지 파일(`<id>/<파일>`).
        var copiedFiles: [String] = []
        /// 이번에 쓴 skin.json 개수.
        var manifestWrites = 0
    }

    static var sourceRoot: URL? {
        Bundle.main.resourceURL?.appendingPathComponent(folderName, isDirectory: true)
    }

    /// 번들 스킨 폴더나 저장소 `bundled-skins/` 안쪽이면 true. 이런 경로에는 쓰지 않는다.
    static func isSourcePath(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if let source = sourceRoot?.standardizedFileURL.path, path == source || path.hasPrefix(source + "/") { return true }
        return path.hasSuffix("/bundled-skins") || path.contains("/bundled-skins/")
    }

    /// 시험·스냅샷 출력 파일을 쓴다. `path`가 번들 스킨 폴더나 저장소 `bundled-skins/` 안쪽이면 쓰지 않고 false를 돌려준다. 데이터가 없거나 쓰기에 실패해도 false다.
    @discardableResult
    static func writeOutput(_ data: Data?, toPath path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        if isSourcePath(url) {
            FileHandle.standardError.write(Data("기본 포함 스킨 원본 폴더에는 쓰지 않음: \(path)\n".utf8))
            return false
        }
        guard let data else { return false }
        return (try? data.write(to: url)) != nil
    }

    /// 앱 시작 때 백그라운드 큐에서 부른다. 설치 기록과 내용 해시는 UserDefaults에 남긴다.
    static func installIfNeeded() {
        guard let source = sourceRoot else { return }
        var recorded = UserDefaults.standard.stringArray(forKey: installedKey) ?? []
        var hashes = UserDefaults.standard.dictionary(forKey: hashesKey) as? [String: String] ?? [:]
        let outcome = install(source: source, destination: SkinStore.root, recorded: &recorded, hashes: &hashes)
        UserDefaults.standard.set(recorded, forKey: installedKey)
        UserDefaults.standard.set(hashes, forKey: hashesKey)
        if !outcome.installed.isEmpty {
            petLog("기본 포함 스킨 설치: \(outcome.installed.joined(separator: ", "))")
        }
        if !outcome.updated.isEmpty {
            petLog("기본 포함 스킨 갱신: \(outcome.updated.joined(separator: ", ")) (\(outcome.copiedFiles.count)개 파일)")
        }
        if !outcome.installed.isEmpty || !outcome.updated.isEmpty { SkinStore.broadcastChange() }
        if !outcome.failed.isEmpty { petLog("기본 포함 스킨 설치 실패: \(outcome.failed.joined(separator: ", "))") }
    }

    /// 폴더 안 skin.json과 이미지 파일의 이름별 내용 해시. 읽기만 한다.
    static func fileHashes(_ folder: URL, extensions: Set<String> = SkinStore.archiveImageExtensions) -> [String: String]? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return nil }
        var out: [String: String] = [:]
        for item in items {
            let name = item.lastPathComponent
            let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true, SkinStore.isSafeFileName(name),
                  name == "skin.json" || extensions.contains(item.pathExtension.lowercased()),
                  let data = try? Data(contentsOf: item) else { continue }
            out[name] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        return out
    }

    /// `fileHashes` 결과 전체를 하나로 줄인 해시.
    static func combinedHash(_ files: [String: String]) -> String {
        var hasher = SHA256()
        for name in files.keys.sorted() {
            hasher.update(data: Data("\(name)\0\(files[name] ?? "")\n".utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// `source` 아래 스킨 폴더를 `destination`으로 설치하고 `recorded`에 id를, `hashes`에 내용 해시를 더한다.
    /// `extensions`는 복사할 이미지 확장자이고 시험에서만 바꾼다.
    static func install(source: URL, destination: URL, recorded: inout [String], hashes: inout [String: String],
                        extensions: Set<String> = SkinStore.archiveImageExtensions) -> Outcome {
        var outcome = Outcome()
        let fm = FileManager.default
        guard !isSourcePath(destination) else { return outcome }
        guard let dirs = try? fm.contentsOfDirectory(
            at: source, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return outcome }
        let folders = dirs.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for folder in folders {
            let id = folder.lastPathComponent
            guard SkinStore.isSafeFileName(id), SkinStore.sanitize(id) == id else { continue }
            guard let files = fileHashes(folder, extensions: extensions) else { continue }
            let hash = combinedHash(files)
            let target = destination.appendingPathComponent(id, isDirectory: true)
            if recorded.contains(id) {
                outcome.skipped.append(id)
                if hashes[id] == hash { continue }
                let hadBaseline = hashes[id] != nil
                if hadBaseline, fm.fileExists(atPath: target.path), isBundledInstall(target) {
                    guard let copied = syncChanged(folder, to: target, files: files, id: id, hashes: hashes, extensions: extensions) else { continue }
                    if !copied.isEmpty {
                        outcome.skipped.removeAll { $0 == id }
                        outcome.updated.append(id)
                        outcome.copiedFiles += copied.map { "\(id)/\($0)" }
                    }
                }
                record(id, files, hash, &hashes)
                continue
            }
            if fm.fileExists(atPath: target.path) {
                recorded.append(id)
                record(id, files, hash, &hashes)
                outcome.kept.append(id)
                continue
            }
            switch copy(folder, to: target, in: destination, extensions: extensions, outcome: &outcome) {
            case .copied:
                recorded.append(id)
                record(id, files, hash, &hashes)
                outcome.installed.append(id)
            case .exists:
                recorded.append(id)
                record(id, files, hash, &hashes)
                outcome.kept.append(id)
            case .failed:
                outcome.failed.append(id)
            }
        }
        return outcome
    }

    private enum CopyResult { case copied, exists, failed }

    /// 사용자 폴더의 skin.json에 `bundled: true`가 있으면 번들에서 설치한 스킨이다.
    private static func isBundledInstall(_ folder: URL) -> Bool {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("skin.json")),
              let manifest = try? JSONDecoder().decode(SkinManifest.self, from: data) else { return false }
        return manifest.bundled == true
    }

    /// 스킨 전체 해시는 `id`, 파일별 해시는 `id/파일 이름` 키로 기록한다.
    private static func record(_ id: String, _ files: [String: String], _ hash: String, _ hashes: inout [String: String]) {
        for key in hashes.keys where key.hasPrefix(id + "/") { hashes[key] = nil }
        for (name, value) in files { hashes["\(id)/\(name)"] = value }
        hashes[id] = hash
    }

    /// 지난번 기록과 해시가 다른 번들 이미지 중 사용자 폴더 내용과도 다른 것만 덮어쓴다.
    /// 번들에서 바뀌지 않은 파일은 사용자가 고쳤어도 건드리지 않고, skin.json도 건드리지 않는다.
    /// 복사한 파일 이름 목록을 돌려주고, 쓰다가 실패하면 nil이다.
    private static func syncChanged(_ folder: URL, to target: URL, files: [String: String], id: String,
                                    hashes: [String: String], extensions: Set<String>) -> [String]? {
        var copied: [String] = []
        for name in files.keys.sorted() where name != "skin.json" && extensions.contains((name as NSString).pathExtension.lowercased()) {
            guard hashes["\(id)/\(name)"] != files[name] else { continue }
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { continue }
            let dst = target.appendingPathComponent(name)
            if let existing = try? Data(contentsOf: dst), existing == data { continue }
            do {
                try data.write(to: dst, options: .atomic)
                copied.append(name)
            } catch {
                return nil
            }
        }
        return copied
    }

    /// 숨김 임시 폴더에 skin.json과 이미지만 복사하고 `bundled: true`를 써서 옮긴다. 도중에 실패하면 임시 폴더를 지운다.
    private static func copy(_ folder: URL, to target: URL, in destination: URL, extensions: Set<String>, outcome: inout Outcome) -> CopyResult {
        let fm = FileManager.default
        let stage = destination.appendingPathComponent(".installing-\(UUID().uuidString)", isDirectory: true)
        var staged: [String] = []
        do {
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: stage) }
            let items = try fm.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
            for item in items {
                let name = item.lastPathComponent
                let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isRegularFile == true, values?.isSymbolicLink != true, SkinStore.isSafeFileName(name),
                      name == "skin.json" || extensions.contains(item.pathExtension.lowercased()) else { continue }
                try fm.copyItem(at: item, to: stage.appendingPathComponent(name))
                if name != "skin.json" { staged.append("\(target.lastPathComponent)/\(name)") }
            }
            var manifest = (try? Data(contentsOf: stage.appendingPathComponent("skin.json")))
                .flatMap { try? JSONDecoder().decode(SkinManifest.self, from: $0) } ?? SkinManifest()
            if manifest.name == nil { manifest.name = target.lastPathComponent }
            manifest.bundled = true
            try SkinStore.writeManifest(manifest, folder: stage)
            if fm.fileExists(atPath: target.path) { return .exists }
            try fm.moveItem(at: stage, to: target)
            outcome.copiedFiles += staged
            outcome.manifestWrites += 1
            return .copied
        } catch {
            return .failed
        }
    }

    /// 시험용 진입점 `--check-bundled-skins`. 임시 폴더에 확장자 `dat` 파일로 만든 가짜 번들 스킨으로 규칙을 확인한다.
    /// 보호 확장자(png·json 등) 파일은 번들 스킨 둘의 skin.json 두 개 말고는 쓰지 않는다. 실제 스킨 폴더, UserDefaults, 저장소 `bundled-skins/`는 쓰지 않는다.
    static func runTest() -> Int32 {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sessionpet-bundled-check-\(UUID().uuidString)", isDirectory: true)
        let src = root.appendingPathComponent("bundled-skins", isDirectory: true)
        let dst = root.appendingPathComponent("dst", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let ext: Set<String> = ["dat"]
        var failures = 0
        func check(_ label: String, _ ok: Bool, _ detail: String = "") {
            print("\(ok ? "통과" : "실패")\t\(label)\(detail.isEmpty ? "" : "\t\(detail)")")
            if !ok { failures += 1 }
        }
        func put(_ id: String, _ name: String, _ text: String, in base: URL) {
            let dir = base.appendingPathComponent(id, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: dir.appendingPathComponent(name))
        }
        func stamp(_ base: URL) -> [String: Date] {
            var out: [String: Date] = [:]
            let walker = fm.enumerator(at: base, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])
            while let url = walker?.nextObject() as? URL {
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                if values?.isRegularFile == true, let date = values?.contentModificationDate { out[url.path.replacingOccurrences(of: base.path, with: "")] = date }
            }
            return out
        }
        func names(_ base: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: base.path)) ?? []).sorted() }

        guard (try? fm.createDirectory(at: dst, withIntermediateDirectories: true)) != nil else {
            print("임시 폴더를 만들지 못했습니다")
            return 2
        }
        put("s1", "a.dat", "a1", in: src)
        put("s1", "b.dat", "b1", in: src)
        put("s2", "c.dat", "c1", in: src)
        var recorded: [String] = []
        var hashes: [String: String] = [:]

        let first = install(source: src, destination: dst, recorded: &recorded, hashes: &hashes, extensions: ext)
        check("(a) 빈 폴더에 설치", first.installed == ["s1", "s2"] && names(dst) == ["s1", "s2"], "installed=\(first.installed)")
        check("(a) 이미지 3개와 skin.json 2개만 씀", first.copiedFiles.count == 3 && first.manifestWrites == 2,
              "files=\(first.copiedFiles.count) manifests=\(first.manifestWrites)")
        check("(a) 설치 기록과 해시", recorded.sorted() == ["s1", "s2"] && hashes["s1"] != nil && hashes["s1/a.dat"] != nil)

        let dstBefore = stamp(dst)
        let second = install(source: src, destination: dst, recorded: &recorded, hashes: &hashes, extensions: ext)
        check("(b) 버전 같으면 쓰기 0", second.installed.isEmpty && second.updated.isEmpty && second.copiedFiles.isEmpty
              && second.manifestWrites == 0 && second.skipped == ["s1", "s2"] && stamp(dst) == dstBefore, "skipped=\(second.skipped)")

        put("s1", "b.dat", "b2", in: src)
        Thread.sleep(forTimeInterval: 1.1)
        let third = install(source: src, destination: dst, recorded: &recorded, hashes: &hashes, extensions: ext)
        let after = stamp(dst)
        check("(c) 다르면 바뀐 파일만 복사", third.updated == ["s1"] && third.copiedFiles == ["s1/b.dat"] && third.manifestWrites == 0,
              "updated=\(third.updated) files=\(third.copiedFiles)")
        check("(c) 안 바뀐 파일은 그대로", after["/s1/a.dat"] == dstBefore["/s1/a.dat"] && after["/s2/c.dat"] == dstBefore["/s2/c.dat"]
              && after["/s1/skin.json"] == dstBefore["/s1/skin.json"])
        check("(c) 내용 반영", (try? String(contentsOf: dst.appendingPathComponent("s1/b.dat"), encoding: .utf8)) == "b2")
        let fourth = install(source: src, destination: dst, recorded: &recorded, hashes: &hashes, extensions: ext)
        check("(c) 갱신 뒤 다시 실행하면 쓰기 0", fourth.updated.isEmpty && fourth.copiedFiles.isEmpty)

        try? Data("mine".utf8).write(to: dst.appendingPathComponent("s1/a.dat"))
        put("s1", "b.dat", "b3", in: src)
        let fifth = install(source: src, destination: dst, recorded: &recorded, hashes: &hashes, extensions: ext)
        check("(d) 번들에서 안 바뀐 파일은 사용자가 고쳐도 덮어쓰지 않음",
              fifth.copiedFiles == ["s1/b.dat"] && (try? String(contentsOf: dst.appendingPathComponent("s1/a.dat"), encoding: .utf8)) == "mine",
              "files=\(fifth.copiedFiles)")

        try? fm.removeItem(at: dst.appendingPathComponent("s2"))
        put("s2", "c.dat", "c2", in: src)
        let sixth = install(source: src, destination: dst, recorded: &recorded, hashes: &hashes, extensions: ext)
        check("(e) 사용자가 지운 스킨은 다시 들어오지 않음", !names(dst).contains("s2") && sixth.installed.isEmpty && sixth.copiedFiles.isEmpty)

        put("s3", "d.dat", "d1", in: src)
        put("s3", "mine.dat", "user", in: dst)
        var recordedKept: [String] = []
        var hashesKept: [String: String] = [:]
        let seventh = install(source: src, destination: dst, recorded: &recordedKept, hashes: &hashesKept, extensions: ext)
        check("(f) 같은 id 사용자 폴더는 덮어쓰지 않음", seventh.kept.contains("s3") && names(dst.appendingPathComponent("s3")) == ["mine.dat"],
              "kept=\(seventh.kept)")

        let srcNow = stamp(src)
        let intoSource = install(source: src, destination: src, recorded: &recordedKept, hashes: &hashesKept, extensions: ext)
        check("(g) 번들 폴더 안으로는 설치하지 않음", intoSource.installed.isEmpty && intoSource.copiedFiles.isEmpty && stamp(src) == srcNow)
        let repoLike = URL(fileURLWithPath: "/tmp/x/bundled-skins/nonoka", isDirectory: true)
        check("(g) 저장소 bundled-skins 경로는 쓰기 대상 아님", isSourcePath(repoLike) && !isSourcePath(dst))

        if let real = sourceRoot, fm.fileExists(atPath: real.path) {
            let ids = names(real).filter { !$0.hasPrefix(".") }
            let allHashed = ids.allSatisfy { fileHashes(real.appendingPathComponent($0))?["skin.json"] != nil }
            check("실제 번들 스킨 해시 계산(읽기만)", allHashed, ids.joined(separator: ","))
        } else {
            print("건너뜀\t실제 앱 번들 BundledSkins 폴더 없음(개발 실행)")
        }
        print(failures == 0 ? "모두 통과" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
