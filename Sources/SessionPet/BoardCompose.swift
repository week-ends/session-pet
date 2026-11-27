import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 새 글 작성창(시트). 아바타와 별칭, 본문, 이미지·GIF 추가, 태그 추가, 아래쪽 게시 버튼으로 이뤄진다.
struct BoardComposeSheet: View {
    @ObservedObject var model: BoardModel
    @State private var dropTargeted = false
    @State private var tagPopoverOpen = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            HStack(alignment: .top, spacing: 10) {
                BoardAvatar(name: model.alias.isEmpty ? "?" : model.alias, tag: model.alias)
                VStack(alignment: .leading, spacing: 6) {
                    nameLine
                    selectedTags
                    editor
                    if !model.attachments.isEmpty { attachmentStrip }
                    toolbar
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)
            Spacer(minLength: 0)
            if let text = model.banner {
                Text(text).font(.system(size: 12)).foregroundStyle(Color.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
            }
            Divider()
            bottomBar
        }
        .frame(width: 480, height: 420)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.accentColor, lineWidth: dropTargeted ? 2 : 0)
                .padding(4)
        )
        .onDrop(of: [UTType.fileURL, UTType.image], isTargeted: $dropTargeted) { providers in
            handleDrop(providers)
        }
        .onPasteCommand(of: [UTType.image, UTType.fileURL]) { _ in
            model.pasteFromClipboard()
        }
    }

    private var topBar: some View {
        HStack {
            Button("취소") { model.composerOpen = false }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
            Spacer()
            Text("새 글").font(.system(size: 15, weight: .semibold))
            Spacer()
            Color.clear.frame(width: 36, height: 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var nameLine: some View {
        Button {
            model.aliasEditorOpen = true
        } label: {
            Text(model.alias.isEmpty ? "별칭 정하기" : model.alias)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(model.alias.isEmpty ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
        .popover(isPresented: Binding(get: { model.aliasEditorOpen && model.composerOpen }, set: { model.aliasEditorOpen = $0 }), arrowEdge: .bottom) {
            BoardAliasEditor(model: model)
        }
        .help("별칭 바꾸기")
    }

    private var selectedTags: some View {
        BoardFlowLayout(spacing: 8) {
            ForEach(model.composeTags, id: \.self) { tag in
                Button {
                    model.toggleComposeTag(tag)
                } label: {
                    HStack(spacing: 3) {
                        Text(verbatim: model.communityLabel(tag)).font(.system(size: 13))
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("태그 빼기")
            }
        }
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $model.composeBody)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 120, maxHeight: 200)
                .padding(.leading, -5)
            if model.composeBody.isEmpty {
                Text("새로운 소식이 있나요?")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
                    .allowsHitTesting(false)
            }
        }
    }

    private var attachmentStrip: some View {
        HStack(spacing: 8) {
            ForEach(model.attachments) { item in
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let thumb = item.thumbnail {
                            Image(nsImage: thumb).resizable().scaledToFill()
                        } else {
                            Color.primary.opacity(0.1)
                        }
                    }
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .bottomLeading) {
                        if item.image.kind == .gif {
                            Text("GIF").font(.system(size: 9, weight: .bold)).padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Capsule().fill(Color.black.opacity(0.6))).foregroundStyle(.white).padding(3)
                        }
                    }
                    Button {
                        model.removeAttachment(item.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.white, Color.black.opacity(0.65))
                    }
                    .buttonStyle(.plain)
                    .offset(x: 5, y: -5)
                    .help("이미지 빼기")
                }
                .padding(.top, 5)
                .padding(.trailing, 5)
            }
            if model.attachBusy { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 16) {
            Button {
                chooseFiles(gifOnly: false)
            } label: {
                Image(systemName: "photo")
            }
            .help("사진 추가 (PNG, JPEG, WebP)")
            .accessibilityLabel("사진 추가")
            Button {
                chooseFiles(gifOnly: true)
            } label: {
                Text("GIF").font(.system(size: 10.5, weight: .bold))
                    .padding(.horizontal, 4).padding(.vertical, 1.5)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary, lineWidth: 1.2))
            }
            .help("GIF 추가")
            .accessibilityLabel("GIF 추가")
            Button {
                model.pasteFromClipboard()
            } label: {
                Image(systemName: "doc.on.clipboard")
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .help("클립보드 이미지 붙이기 (⌘⇧V)")
            Button {
                tagPopoverOpen = true
            } label: {
                Image(systemName: "number")
            }
            .help("태그 추가")
            .accessibilityLabel("태그 추가")
            .popover(isPresented: $tagPopoverOpen, arrowEdge: .bottom) { tagPicker }
            if model.attachBusy || !model.attachments.isEmpty {
                Text("\(model.attachments.count)/\(BoardLimits.images)").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(.plain)
        .font(.system(size: 16))
        .foregroundStyle(.secondary)
        .padding(.top, 4)
    }

    private var tagPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("태그 추가").font(.system(size: 13, weight: .semibold))
            BoardFlowLayout(spacing: 6) {
                ForEach(BoardLimits.defaultTags, id: \.self) { tag in
                    BoardTagChip(tag: tag, title: model.communityLabel(tag), selected: model.composeTags.contains(tag)) { model.toggleComposeTag(tag) }
                }
            }
            TextField("직접 입력 (쉼표나 Return으로 추가, 5개까지)", text: $model.composeTagInput)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .onSubmit { model.commitTagInput() }
                .onChange(of: model.composeTagInput) { _, value in
                    if let last = value.last, last == "," || last == " " { model.commitTagInput() }
                }
        }
        .padding(14)
        .frame(width: 300)
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Text("누구나 볼 수 있어요. 별칭과 6자 표시가 함께 보이고, JPEG는 위치 정보를 지우고 올려요.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text("\(model.composeBodyCount)/\(BoardLimits.bodyChars)")
                .font(.system(size: 11.5))
                .foregroundStyle(model.composeBodyCount > BoardLimits.bodyChars ? Color.red : Color.secondary)
            Button {
                model.sendPost()
            } label: {
                Group {
                    if model.composeBusy { ProgressView().controlSize(.small) } else { Text("게시") }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                .background(Capsule().fill(model.composeBodyCount > 0 ? Color.primary : Color.primary.opacity(0.35)))
            }
            .buttonStyle(.plain)
            .disabled(model.composeBusy || model.attachBusy)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func chooseFiles(gifOnly: Bool) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = gifOnly ? [.gif] : [.png, .jpeg, .webP]
        panel.message = "붙일 \(gifOnly ? "GIF를" : "이미지를") 골라 주세요 (\(BoardLimits.images)장까지, 한 장에 5MB까지)"
        guard panel.runModal() == .OK else { return }
        model.attach(fileURLs: panel.urls)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    Task { @MainActor in model.attach(fileURLs: [url]) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in model.attach(data: data) }
                }
            }
        }
        return accepted
    }
}

/// 별칭 입력 팝오버.
struct BoardAliasEditor: View {
    @ObservedObject var model: BoardModel
    @State private var draft = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("별칭").font(.system(size: 13, weight: .semibold))
            Text("글과 답글에 보이는 이름이에요. 실명을 쓰지 않아도 돼요.").font(.system(size: 11.5)).foregroundStyle(.secondary)
            TextField("1~\(BoardLimits.nameChars)자", text: $draft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { save() }
            if let problem { Text(problem).font(.system(size: 11.5)).foregroundStyle(Color.orange) }
            HStack {
                Spacer()
                Button("취소") { model.aliasEditorOpen = false }
                Button("저장") { save() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(width: 280)
        .onAppear { draft = model.alias }
    }

    private func save() {
        problem = model.saveAlias(draft)
        if problem == nil { model.aliasEditorOpen = false }
    }
}

/// 구독 태그 관리 시트. 구독 중인 태그를 해지하고, 추천 태그나 직접 입력한 태그를 구독한다.
struct BoardManageTagsSheet: View {
    @ObservedObject var model: BoardModel
    @State private var input = ""
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("구독 태그 관리").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("완료") { model.manageTagsOpen = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    sectionTitle("구독 중 \(model.subscribed.count)/\(BoardLimits.filterTags)")
                    if model.subscribed.isEmpty {
                        Text("구독 중인 태그가 없어요").font(.system(size: 12.5)).foregroundStyle(.secondary)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                    }
                    ForEach(model.subscribed, id: \.self) { tag in row(tag) }
                    let rest = model.suggestedTags.filter { !model.isSubscribed($0) }
                    if !rest.isEmpty {
                        sectionTitle("추천 태그")
                        ForEach(rest, id: \.self) { tag in row(tag) }
                    }
                    sectionTitle("태그 직접 추가")
                    HStack(spacing: 8) {
                        TextField("태그 이름", text: $input)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { add() }
                        Button("구독") { add() }.disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    .padding(.horizontal, 16)
                    if let problem {
                        Text(problem).font(.system(size: 11.5)).foregroundStyle(Color.orange).padding(.horizontal, 16).padding(.top, 6)
                    }
                }
                .padding(.bottom, 16)
            }
        }
        .frame(width: 420, height: 460)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
    }

    private func row(_ tag: String) -> some View {
        HStack(spacing: 10) {
            Button {
                model.manageTagsOpen = false
                model.setFilter(tag)
            } label: {
                Text(verbatim: model.communityLabel(tag)).font(.system(size: 14, weight: .medium))
            }
            .buttonStyle(.plain)
            .help("태그 페이지 열기")
            if let count = model.tagCounts[tag] {
                Text("최근 30일 \(count)개").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer()
            let on = model.isSubscribed(tag)
            Button {
                model.toggleSubscription(tag)
            } label: {
                Text(on ? "구독 중" : "구독")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(on ? Color.primary : Color(nsColor: .windowBackgroundColor))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(on ? Color.primary.opacity(0.1) : Color.primary))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    private func add() {
        problem = model.subscribe(typed: input)
        if problem == nil { input = "" }
    }
}
