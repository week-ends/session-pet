import AppKit
import Foundation

/// 스킨 관리 명령줄 모드. 결과를 표준 출력에 쓰고 종료 코드를 돌려준다.
enum SkinCli {
    static func run(_ args: [String]) -> Int32? {
        func value(_ flag: String, _ offset: Int = 1) -> String? {
            guard let i = args.firstIndex(of: flag), args.count > i + offset else { return nil }
            return args[i + offset]
        }
        func rest(_ flag: String, from offset: Int) -> [String] {
            guard let i = args.firstIndex(of: flag), args.count > i + offset else { return [] }
            return Array(args[(i + offset)...])
        }
        do {
            if args.contains("--import-skin"), let name = value("--import-skin") {
                let files = rest("--import-skin", from: 2).map { URL(fileURLWithPath: $0) }
                guard !files.isEmpty else { return fail("이미지 파일을 1개 이상 지정해 주세요") }
                let images = try files.map { try SkinImageKit.prepareFile($0) }
                for (f, img) in zip(files, images) {
                    print("\(f.lastPathComponent) → \(img.preview.width)x\(img.preview.height) \(img.isAnimated ? (img.isGif ? "GIF" : "APNG") : "PNG")")
                }
                let named = files.map { f -> SkinSlot? in
                    let base = f.deletingPathExtension().lastPathComponent.lowercased()
                    return SkinSlot(key: String(base.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? ""))
                }
                if named.allSatisfy({ $0 != nil }) {
                    var plan: [SkinSlot: [PreparedImage]] = [:]
                    for (slot, img) in zip(named, images) { plan[slot!, default: []].append(img) }
                    return try install(name: name, plan: plan)
                }
                return try install(name: name, plan: SkinImageKit.assignInOrder(images))
            }
            if args.contains("--import-skin-sheet"), let name = value("--import-skin-sheet"), let path = value("--import-skin-sheet", 2) {
                let url = URL(fileURLWithPath: path)
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                guard size <= SkinStore.maxFileBytes else { throw SkinError.tooLarge(url.lastPathComponent, SkinStore.maxFileBytes) }
                guard let data = try? Data(contentsOf: url) else { throw SkinError.notImage(url.lastPathComponent) }
                let t0 = Date()
                let pieces = try SkinImageKit.prepareSheet(data: data, label: url.lastPathComponent, source: nil)
                print("조각 \(pieces.count)개 (\(Int(Date().timeIntervalSince(t0) * 1000))ms)")
                for (i, p) in pieces.enumerated() { print("  \(i + 1): \(p.preview.width)x\(p.preview.height)") }
                let tokens = (value("--import-skin-sheet", 3) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                var plan: [SkinSlot: [PreparedImage]] = [:]
                if tokens.isEmpty {
                    plan = SkinImageKit.assignInOrder(pieces)
                } else {
                    if tokens.count != pieces.count { print("경고: 배정 \(tokens.count)개, 조각 \(pieces.count)개. 앞에서부터 맞춥니다") }
                    for (p, tok) in zip(pieces, tokens) {
                        if let st = SkinSlot(key: tok) { plan[st, default: []].append(p) }
                    }
                }
                return try install(name: name, plan: plan)
            }
            if args.contains("--import-skin-url"), let name = value("--import-skin-url"), let link = value("--import-skin-url", 2) {
                var outcome: Result<[PreparedImage], Error>?
                SkinDownloader.fetchImage(link) { outcome = $0 }
                while outcome == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
                switch outcome! {
                case .failure(let e): return fail(e.localizedDescription)
                case .success(let images):
                    print("받음: \(images[0].preview.width)x\(images[0].preview.height)")
                    return try install(name: name, plan: SkinImageKit.assignInOrder(images))
                }
            }
            if args.contains("--import-skin-grid"), let id = value("--import-skin-grid"), let path = value("--import-skin-grid", 2),
               let rows = value("--import-skin-grid", 3).flatMap(Int.init), let cols = value("--import-skin-grid", 4).flatMap(Int.init) {
                guard let info = find(id) else { return fail("스킨을 찾지 못했어요: \(id)") }
                let slot = value("--import-skin-grid", 5).flatMap { SkinSlot(key: $0) } ?? .idle
                let fps = value("--import-skin-grid", 6).flatMap(Double.init) ?? 8
                let url = URL(fileURLWithPath: path)
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                guard size <= SkinStore.maxFileBytes else { throw SkinError.tooLarge(url.lastPathComponent, SkinStore.maxFileBytes) }
                guard let data = try? Data(contentsOf: url) else { throw SkinError.notImage(url.lastPathComponent) }
                let n = try SkinStore.addGrid(data: data, label: url.lastPathComponent, rows: rows, cols: cols, fps: fps, to: info.id, slot: slot)
                SkinStore.broadcastChange()
                print("격자 \(rows)x\(cols) → 프레임 \(n)장 slot=\(slot.key) fps=\(min(30, max(1, fps)))")
                return 0
            }
            if args.contains("--preview-state"), let key = value("--preview-state") {
                guard let slot = SkinSlot(key: key) else {
                    return fail("상태 이름은 \(SkinSlot.allCases.map(\.key).joined(separator: ", ")) 중 하나예요")
                }
                let seconds = value("--preview-state", 2).flatMap(Double.init) ?? 5
                SkinStore.broadcastPreview(slot, seconds: seconds)
                print("미리 보기 요청 slot=\(slot.key) 초=\(seconds)")
                return 0
            }
            if args.contains("--list-skins") {
                let current = UserDefaults.standard.string(forKey: "skin") ?? ""
                print("\(current.isEmpty ? "*" : " ") default\t기본 캐릭터")
                for s in SkinStore.list(includeEmpty: true) {
                    let counts = SkinSlot.allCases.map { "\($0.key)=\(s.files(for: $0).count)" }.joined(separator: " ")
                    print("\(s.id == current ? "*" : " ") \(s.id)\t\(s.name)\t\(counts)\(s.manifest.bundled == true ? "\t기본 포함" : "")")
                }
                return 0
            }
            if args.contains("--delete-skin"), let id = value("--delete-skin") {
                guard let info = find(id) else { return fail("스킨을 찾지 못했어요: \(id)") }
                try SkinStore.delete(info.id, toTrash: false)
                if UserDefaults.standard.string(forKey: "skin") == info.id { UserDefaults.standard.removeObject(forKey: "skin") }
                SkinStore.broadcastChange()
                print("삭제함 \(info.id)")
                return 0
            }
            if args.contains("--export-skin"), let id = value("--export-skin"), let path = value("--export-skin", 2) {
                guard let info = find(id) else { return fail("스킨을 찾지 못했어요: \(id)") }
                var url = URL(fileURLWithPath: path)
                if url.pathExtension != SkinStore.fileExtension { url.appendPathExtension(SkinStore.fileExtension) }
                let compat = args.contains("--compat")
                try SkinStore.export(info.id, to: url, compat: compat)
                print("내보냄 \(url.path)\(compat ? " (이전 버전 호환, 원본 제외)" : "")")
                return 0
            }
            if args.contains("--import-skin-file"), let path = value("--import-skin-file") {
                let info = try SkinStore.importSkin(from: URL(fileURLWithPath: path))
                SkinStore.broadcastChange()
                print("가져옴 id=\(info.id) 이름=\(info.name)")
                return 0
            }
            if args.contains("--set-size") {
                guard let text = value("--set-size"), let raw = Int(text) else { return fail("크기는 정수(pt)로 지정해 주세요. 예: --set-size 128") }
                let side = PetSize.clamped(raw)
                guard PetSize.saveVerified(side) else { return fail("크기를 저장하지 못했어요") }
                PetSize.broadcastChange()
                print("크기 \(side) pt\(side == raw ? "" : " (\(PetSize.minimum)~\(PetSize.maximum) 범위로 맞춤)")")
                return 0
            }
            if args.contains("--read-size") {
                let raw = UserDefaults.standard.object(forKey: PetSize.defaultsKey)
                print("저장값=\(raw.map { "\($0)" } ?? "없음") 읽은 크기=\(PetSize.load()) pt")
                return 0
            }
            if args.contains("--set-skin"), let id = value("--set-skin") {
                if id == "default" {
                    UserDefaults.standard.removeObject(forKey: "skin")
                } else {
                    guard let info = find(id), !info.isEmpty else { return fail("이미지가 있는 스킨을 찾지 못했어요: \(id)") }
                    UserDefaults.standard.set(info.id, forKey: "skin")
                }
                UserDefaults.standard.synchronize()
                SkinStore.broadcastChange()
                print("적용 \(id)")
                return 0
            }
        } catch {
            return fail(error.localizedDescription)
        }
        return nil
    }

    private static func find(_ idOrName: String) -> SkinInfo? {
        SkinStore.skin(id: idOrName) ?? SkinStore.list(includeEmpty: true).first { $0.name == idOrName }
    }

    private static func install(name: String, plan: [SkinSlot: [PreparedImage]]) throws -> Int32 {
        guard !plan.isEmpty else { return fail("배정된 이미지가 없어요") }
        let info = try SkinStore.create(name: name, replace: true)
        for st in SkinSlot.allCases {
            if let imgs = plan[st], !imgs.isEmpty { try SkinStore.add(imgs, to: info.id, state: st) }
        }
        SkinStore.broadcastChange()
        let done = SkinStore.skin(id: info.id) ?? info
        let counts = SkinSlot.allCases.map { "\($0.key)=\(done.files(for: $0).count)" }.joined(separator: " ")
        print("설치됨 id=\(done.id) \(counts) 폴더=\(done.folder.path)")
        return 0
    }

    private static func fail(_ text: String) -> Int32 {
        print("실패: \(text)")
        return 1
    }
}
