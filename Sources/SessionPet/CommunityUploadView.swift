import AppKit
import Combine
import SwiftUI

/// "상점에 올리기" 입력창의 상태. 열 때 올릴 묶음을 백그라운드에서 만들어 크기와 미리보기를 먼저 확인한다.
@MainActor
final class CommunityUploadModel: ObservableObject, Identifiable {
    enum Phase: Equatable {
        case preparing
        case ready
        case uploading
    }

    let id = UUID()
    let skin: SkinInfo
    @Published var name: String
    @Published var author: String
    @Published var description = ""
    @Published var tagsText = ""
    /// 고른 공식 캐릭터 id. nil이면 "없음"이다.
    @Published var character: String?
    /// 같은 캐릭터 안에서 이 스킨을 구별하는 버전 이름.
    @Published var versionText = ""
    /// 고를 수 있는 공식 캐릭터. 공식 상점 목록에서 읽은 것만 들어온다.
    @Published private(set) var characters: [SkinStoreCharacter] = []
    private var characterFollow: AnyCancellable?
    @Published private(set) var phase: Phase = .preparing
    @Published private(set) var package: CommunityPackage?
    @Published private(set) var previewImage: NSImage?
    /// 올릴 수 없는 이유. 있으면 올리기 버튼이 꺼진다.
    @Published private(set) var blocker: String?
    /// 칸 사이 인물 크기 차 경고. 올리기를 막지 않는다.
    @Published private(set) var proportionWarning: String?
    @Published private(set) var progress = 0.0
    @Published var errorText: String?

    /// 올리기에 성공하면 메인 큐에서 부른다.
    var onPublished: ((CommunityPublisher.Published) -> Void)?
    /// 창을 닫을 때 부른다.
    var onClose: (() -> Void)?

    init(skin: SkinInfo) {
        self.skin = skin
        name = String(skin.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
        author = CommunityUploads.author
        if let why = CommunityPublisher.placeholderProblem { blocker = why }
        prepare()
    }

    var tags: [String] { CommunityPublisher.parseTags(tagsText) }

    /// 공식 상점 모델의 캐릭터 목록을 따라간다. 목록이 바뀌어 고른 캐릭터가 없어지면 "없음"으로 돌린다.
    func follow(_ store: SkinStoreModel) {
        characterFollow = store.$characters.sink { [weak self] list in
            MainActor.assumeIsolated { self?.setCharacters(list) }
        }
    }

    func setCharacters(_ list: [SkinStoreCharacter]) {
        characters = list
        if let character, !list.contains(where: { $0.id == character }) { self.character = nil }
    }

    /// 보낼 버전 이름. 공백을 정리하고 비면 nil.
    var version: String? { SkinCharacterKit.normalizedVersion(versionText) }

    var inputProblem: String? {
        CommunityPublisher.problem(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            author: author.trimmingCharacters(in: .whitespacesAndNewlines),
            description: description.trimmingCharacters(in: .whitespacesAndNewlines), tags: tags,
            character: character, version: versionText, characters: characters)
    }

    var canSubmit: Bool { phase == .ready && blocker == nil && inputProblem == nil }

    var sizeText: String { package.map { CommunityPublisher.sizeText($0.skin.count) } ?? "-" }

    private func prepare() {
        let skinId = skin.id
        let info = skin
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result<CommunityPackage, Error> { try CommunityPublisher.build(skinId: skinId) }
            let warning = CellScale.warningText(CellScale.warnings(info: info))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.proportionWarning = warning
                    self?.finishPrepare(result)
                }
            }
        }
    }

    private func finishPrepare(_ result: Result<CommunityPackage, Error>) {
        switch result {
        case .success(let pkg):
            package = pkg
            previewImage = NSImage(data: pkg.preview)
            if let why = CommunityPublisher.sizeProblem(pkg.skin.count) {
                blocker = why
            }
        case .failure(let error):
            blocker = blocker ?? error.localizedDescription
        }
        phase = .ready
    }

    /// 확인 창을 거쳐 올린다.
    func submit() {
        guard canSubmit, let package else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "'\(name.trimmingCharacters(in: .whitespacesAndNewlines))' 스킨을 상점에 올릴까요?"
        alert.informativeText = "공개 상점에 올라가 누구나 받을 수 있어요. 다른 사람의 사진이나 개인정보가 담긴 이미지는 올리지 마세요."
        alert.addButton(withTitle: "올리기")
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        errorText = nil
        progress = 0
        phase = .uploading
        let fields = CommunityClient.UploadFields(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            author: author.trimmingCharacters(in: .whitespacesAndNewlines),
            description: description.trimmingCharacters(in: .whitespacesAndNewlines), tags: tags,
            character: character, version: character == nil ? nil : version)
        CommunityPublisher.send(package, fields: fields, skinId: skin.id, progress: { [weak self] value in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.progress = value } }
        }, completion: { [weak self] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch result {
                    case .success(let published):
                        self.onPublished?(published)
                        self.onClose?()
                    case .failure(let error):
                        self.errorText = CommunityPublisher.uploadErrorText(error)
                        self.phase = .ready
                    }
                }
            }
        })
    }
}

/// "상점에 올리기" 입력창.
struct CommunityUploadView: View {
    @ObservedObject var model: CommunityUploadModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("상점에 올리기")
                .font(.system(size: 18, weight: .semibold))
            SkinCreatorSummaryLine()
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06))
                    if let image = model.previewImage {
                        Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit).padding(6)
                    } else if model.phase == .preparing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "photo").foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 112, height: 112)
                VStack(alignment: .leading, spacing: 8) {
                    field("이름 (1~20자)", text: $model.name)
                    field("닉네임 (1~20자, 상점에 그대로 보여요)", text: $model.author)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("설명 (선택, \(model.description.count)/120자)").font(.system(size: 11.5)).foregroundStyle(.secondary)
                TextField("", text: $model.description, axis: .vertical)
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
            }
            field("태그 (선택, 쉼표로 구분, 3개까지)", text: $model.tagsText)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("캐릭터 (선택)").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Picker("", selection: $model.character) {
                        Text("없음").tag(String?.none)
                        ForEach(model.characters) { c in Text(c.name).tag(Optional(c.id)) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(model.characters.isEmpty)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("버전 (선택, 1~20자, 예: 무한상사)").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    TextField("", text: $model.versionText).textFieldStyle(.roundedBorder)
                        .disabled(model.character == nil)
                }
            }
            if model.characters.isEmpty {
                Text("공식 캐릭터 목록을 아직 받지 못해 캐릭터는 \"없음\"으로 올라가요. 상점 탭을 열어 목록을 받으면 고를 수 있어요.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text("올라가는 것: 스킨 이미지와 설정, 미리보기 이미지, 위에 적은 이름·닉네임·설명·태그와 고른 캐릭터·버전. 사용자 이름, 파일 경로, 기기 정보는 보내지 않아요. 원본 사진은 빼고 올려요. 파일 크기 \(model.sizeText)")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let blocker = model.blocker {
                notice(blocker)
            } else if let problem = model.inputProblem {
                Text(problem).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            if let text = model.errorText { notice(text) }
            if let text = model.proportionWarning { notice(text) }
            if model.phase == .uploading {
                HStack(spacing: 8) {
                    ProgressView(value: model.progress).frame(maxWidth: .infinity)
                    Text("올리는 중 \(Int(model.progress * 100))%").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("닫기") { model.onClose?() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.phase == .uploading)
                Button("올리기…") { model.submit() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canSubmit)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11.5)).foregroundStyle(.secondary)
            TextField("", text: text).textFieldStyle(.roundedBorder)
        }
    }

    private func notice(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.orange)
            Text(text).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.14)))
    }
}
