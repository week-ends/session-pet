import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 설정 창 꾸미기 탭의 글꼴 고르기. 기본 부분은 글꼴 선택과 크기 3단계이고, 자세히 부분은 내 글꼴 추가·지우기와 글꼴 사용 조건 보기다.
struct BubbleFontControls: View {
    enum Part { case basic, details }

    @ObservedObject var bubble: BubbleStyleSettings
    @ObservedObject var fonts: BubbleFonts
    var part: Part = .basic
    @State private var message: String?

    var body: some View {
        switch part {
        case .basic: basic
        case .details: details
        }
    }

    private var basic: some View {
        let current = fonts.resolved(bubble.style.font)
        return VStack(alignment: .leading, spacing: 8) {
            Picker(SettingLabel.bubbleFont, selection: Binding(get: { current }, set: { choose($0) })) {
                Text("시스템 기본").tag(BubbleFontChoice.system)
                ForEach(BubbleBundledFont.allCases.filter { fonts.bundledURL($0) != nil }, id: \.self) {
                    Text($0.label).tag(BubbleFontChoice.bundled($0))
                }
                if !fonts.customFonts.isEmpty {
                    Divider()
                    ForEach(fonts.customFonts) {
                        Text("내 글꼴 · \($0.displayName)").tag(BubbleFontChoice.custom($0.fileName))
                    }
                }
            }
            Picker(SettingLabel.bubbleFontSize, selection: Binding(get: { bubble.style.fontSize }, set: { var next = bubble.style; next.fontSize = $0; bubble.set(next) })) {
                ForEach(BubbleFontSize.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("내 글꼴 추가…") { addFont() }
                Spacer()
                Button(SettingLabel.fontLicense) { showLicenses() }
                    .buttonStyle(.link)
                    .font(.caption)
                    .disabled(fonts.licenseURLs().isEmpty)
                    .help("앱에 들어 있는 글꼴 11종의 사용 조건 파일을 Finder에서 보여 줘요.")
            }
            ForEach(fonts.customFonts) { font in
                HStack {
                    Text(font.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("지우기") { remove(font) }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(Color(red: 1.0, green: 0.52, blue: 0.2))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(BubbleFonts.customHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func choose(_ choice: BubbleFontChoice) {
        var next = bubble.style
        next.font = choice
        bubble.set(next)
    }

    private func showLicenses() {
        let urls = fonts.licenseURLs()
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func addFont() {
        let panel = NSOpenPanel()
        panel.title = "내 글꼴 추가"
        panel.message = "ttf, otf, ttc 글꼴 파일을 고르세요. 이 Mac에서만 쓰여요."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = BubbleFonts.allowedExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        switch fonts.importFont(from: url) {
        case .success(let added):
            message = nil
            choose(.custom(added.fileName))
        case .failure(let error):
            message = error.message
        }
    }

    private func remove(_ font: BubbleFonts.CustomFont) {
        let wasSelected = bubble.style.font == .custom(font.fileName)
        fonts.removeCustom(fileName: font.fileName)
        message = nil
        if wasSelected { choose(.system) }
    }
}
