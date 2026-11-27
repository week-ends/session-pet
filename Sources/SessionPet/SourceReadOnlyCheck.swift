import AppKit
import CoreGraphics
import CryptoKit
import Foundation

/// 기본 스킨 원본 폴더 읽기 전용 점검(`--check-source-readonly`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 임시 폴더 안 `bundled-skins/nonoka`를 원본 폴더 역할로 두고, 스킨을 읽는 경로와 쓰기 가드를 돌린 뒤
/// 파일 목록, 수정 시각, 속성 변경 시각, 내용 해시가 그대로인지 비교한다.
/// 저장소의 `bundled-skins/`와 사용자 스킨 폴더, 설정은 열지 않는다. 이미지 파일은 확장자 `dat`로 만든다.
@MainActor
enum SourceReadOnlyCheck {
    private struct Stamp: Equatable {
        var modified: Date?
        var changed: Date?
        var size: Int?
        var hash: String
    }

    private static func stamps(_ base: URL) -> [String: Stamp] {
        var out: [String: Stamp] = [:]
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .attributeModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: Array(keys))
        while let url = walker?.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: keys)
            guard values?.isRegularFile == true else { continue }
            let data = (try? Data(contentsOf: url)) ?? Data()
            out[url.path.replacingOccurrences(of: base.path, with: "")] = Stamp(
                modified: values?.contentModificationDate, changed: values?.attributeModificationDate, size: values?.fileSize,
                hash: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        }
        return out
    }

    private static func picture(shade: UInt8) -> Data? {
        var buffer = RGBABuffer(width: 100, height: 100)
        for y in 10..<60 {
            for x in 20..<80 {
                let i = (y * 100 + x) * 4
                buffer.pixels[i] = shade
                buffer.pixels[i + 1] = 120
                buffer.pixels[i + 2] = 120
                buffer.pixels[i + 3] = 255
            }
        }
        return buffer.cgImage().flatMap { SkinImageKit.pngData($0) }
    }

    static func run() -> Int32 {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sessionpet-source-readonly-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("bundled-skins", isDirectory: true)
        let folder = source.appendingPathComponent("nonoka", isDirectory: true)
        let destination = root.appendingPathComponent("dst", isDirectory: true)
        let control = root.appendingPathComponent("control", isDirectory: true)
        var failures = 0
        func check(_ label: String, _ ok: Bool, _ detail: String = "") {
            print("\(ok ? "통과" : "실패")\t\(label)\(detail.isEmpty ? "" : "\t\(detail)")")
            if !ok { failures += 1 }
        }

        let names = ["idle-1.dat": UInt8(200), "idle-2.dat": 150, "working-1.dat": 120, "waiting-1.dat": 90]
        let manifest = SkinManifest(name: "nonoka", states: ["idle": ["idle-1.dat", "idle-2.dat"], "working": ["working-1.dat"], "waiting": ["waiting-1.dat"]])
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            try fm.createDirectory(at: control, withIntermediateDirectories: true)
            for (name, shade) in names {
                guard let data = picture(shade: shade) else { throw SkinError.archiveFailed }
                try data.write(to: folder.appendingPathComponent(name))
            }
            try JSONEncoder().encode(manifest).write(to: folder.appendingPathComponent("skin.json"))
            try Data("a".utf8).write(to: control.appendingPathComponent("c.dat"))
        } catch {
            print("임시 원본 폴더를 만들지 못했습니다: \(error.localizedDescription)")
            return 2
        }

        let controlBefore = stamps(control)
        try? Data("b".utf8).write(to: control.appendingPathComponent("c.dat"))
        check("(0) 비교 방식이 다시 쓴 파일을 알아챔", stamps(control) != controlBefore)

        let before = stamps(source)
        check("(0) 시험 원본 파일 5개", before.count == 5, "count=\(before.count)")

        var recorded: [String] = []
        var hashes: [String: String] = [:]
        let ext: Set<String> = ["dat"]
        let intoSource = BundledSkins.install(source: source, destination: source, recorded: &recorded, hashes: &hashes, extensions: ext)
        check("(1) 원본 폴더 안으로는 설치하지 않음", intoSource.installed.isEmpty && intoSource.updated.isEmpty && intoSource.copiedFiles.isEmpty && recorded.isEmpty)

        var recordedOut: [String] = []
        var hashesOut: [String: String] = [:]
        let toDestination = BundledSkins.install(source: source, destination: destination, recorded: &recordedOut, hashes: &hashesOut, extensions: ext)
        check("(2) 다른 폴더로 설치하면 원본은 읽기만 함", toDestination.installed == ["nonoka"] && toDestination.copiedFiles.count == 4,
              "installed=\(toDestination.installed)")
        let again = BundledSkins.install(source: source, destination: destination, recorded: &recordedOut, hashes: &hashesOut, extensions: ext)
        check("(2) 같은 내용이면 쓰기 0", again.installed.isEmpty && again.updated.isEmpty && again.copiedFiles.isEmpty && again.skipped == ["nonoka"])

        let info = AccessoryCheck.bundledSkin("nonoka", roots: [source])
        check("(3) 원본 폴더에서 스킨 정보를 읽음", info != nil && info?.folder.lastPathComponent == "nonoka")
        if let info {
            let crowned = SkinInfo(id: info.id, name: info.name, manifest: {
                var m = info.manifest
                m.accessory = AccessorySetting(prop: .crown, placement: .headTop, size: .normal)
                return m
            }(), folder: info.folder)
            let slots = SkinSlot.allCases.map { SkinAnimator.animation(info: crowned, slot: $0, side: 80, scale: 2, reduced: true)?.frames.first }
            let basic = [SkinSlot.idle, .working, .waiting].map { SkinAnimator.animation(info: crowned, slot: $0, side: 80, scale: 2, reduced: true)?.frames.first }
            check("(3) 기본 3칸을 소품과 함께 그림", basic.allSatisfy { $0 != nil } && slots.contains { $0 != nil })
            check("(3) 유휴 칸을 움직임 켠 채 그림", SkinAnimator.animation(info: info, slot: .idle, side: 80, scale: 2)?.frames.isEmpty == false)
            check("(3) 흐려지는 크기 계산", SkinStore.blurThresholdSide(info) != nil)
            check("(3) 폴더 내용 해시 계산", SkinStore.contentHash(folder: info.folder) != nil)
            let idle = info.files(for: .idle)
            check("(3) 유휴 이미지 2장 확인", idle.count == 2 && idle.allSatisfy { GifDecoder.frameCount($0) <= 1 })
            if let first = idle.first, let still = SkinImageKit.loadStill(first) {
                check("(3) 가장자리 부드럽게는 메모리 복사본에만 적용", EdgeSmoother.smooth(still) != nil)
                let prepared = NotificationThumbnail.Prepared(source: .file(first), slot: .idle, skin: nil)
                check("(3) 알림 썸네일 PNG를 메모리로 만듦", NotificationThumbnail.pngData(prepared) != nil)
            } else {
                check("(3) 유휴 첫 이미지 읽기", false)
            }
        }

        let skinFolder = folder
        var manifestRefused = false
        do { try SkinStore.writeManifest(SkinManifest(), folder: skinFolder) } catch SkinError.readOnlySource { manifestRefused = true } catch {}
        check("(4) skin.json 쓰기 거부", manifestRefused)
        var outsideAllowed = true
        do { try SkinStore.ensureWritable(destination) } catch { outsideAllowed = false }
        check("(4) 원본이 아닌 폴더는 쓰기 허용", outsideAllowed)

        let target = folder.appendingPathComponent("out.dat")
        let refused = BundledSkins.writeOutput(Data("x".utf8), toPath: target.path)
        check("(5) 출력 파일 쓰기 거부", !refused && !fm.fileExists(atPath: target.path))
        let outFolder = folder.appendingPathComponent("out", isDirectory: true)
        let samples = AccessoryCheck.writeSamples(into: outFolder.path, roots: [source])
        check("(5) 소품 합성 PNG 쓰기 거부", !samples && !fm.fileExists(atPath: outFolder.path))
        let allowed = BundledSkins.writeOutput(Data("x".utf8), toPath: control.appendingPathComponent("ok.dat").path)
        check("(5) 원본이 아닌 폴더에는 출력 파일을 씀", allowed)

        let after = stamps(source)
        check("(6) 원본 파일 목록이 그대로", Set(after.keys) == Set(before.keys), "before=\(before.count) after=\(after.count)")
        let changed = before.keys.filter { after[$0] != before[$0] }.sorted()
        check("(6) 수정 시각, 속성 변경 시각, 크기, 내용 해시가 그대로", changed.isEmpty, changed.joined(separator: ","))
        let extra = (try? fm.contentsOfDirectory(atPath: folder.path))?.sorted() ?? []
        check("(6) 폴더에 새 파일이나 폴더가 없음", extra == (names.keys + ["skin.json"]).sorted(), extra.joined(separator: ","))

        print(failures == 0 ? "모두 통과" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
