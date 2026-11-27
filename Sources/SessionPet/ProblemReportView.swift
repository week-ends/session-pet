import AppKit
import SwiftUI

/// "문제 신고" 창의 상태. 열 때 진단 정보를 백그라운드에서 모아 가린 결과를 보여 주고, 보이는 내용 그대로 보낸다.
@MainActor
final class ProblemReportModel: ObservableObject {
    enum Phase: Equatable {
        case preparing
        case ready
        case sending
        case sent(String)
    }

    @Published var note = ""
    @Published var contact = ""
    @Published private(set) var phase: Phase = .preparing
    @Published private(set) var diagnostics = ""
    /// 보내지 못해 복사로 대신했을 때의 안내.
    @Published private(set) var notice: String?
    /// 복사만 했을 때의 안내.
    @Published private(set) var info: String?

    /// 창을 닫을 때 부른다.
    var onClose: (() -> Void)?

    init() {
        prepare()
    }

    var inputProblem: String? { ProblemReport.problem(note: note, contact: contact) }
    var canSend: Bool { phase == .ready && inputProblem == nil }
    var noteCount: Int { ProblemReport.trimmed(note).unicodeScalars.count }
    var contactCount: Int { ProblemReport.trimmed(contact).unicodeScalars.count }

    private func prepare() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let text = ProblemReport.prepareDiagnostics()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.diagnostics = text
                    self.phase = .ready
                }
            }
        }
    }

    /// 보낸다. 서버 주소가 자리표시 값이거나 보내지 못하면 클립보드 복사로 대신하고 그렇게 알린다.
    func send() {
        guard canSend else { return }
        notice = nil
        info = nil
        if let why = ProblemReport.placeholderProblem {
            copyToClipboard()
            notice = "\(why). 대신 신고 내용을 클립보드에 복사했어요. 도움을 요청하는 메시지에 붙여 넣어 주세요"
            return
        }
        phase = .sending
        ProblemReport.send(note: note, contact: contact, diagnostics: diagnostics) { [weak self] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch result {
                    case .success(let id):
                        Telemetry.track("feature_used", feature: "problem.report")
                        self.phase = .sent(id)
                    case .failure(let error):
                        self.phase = .ready
                        self.copyToClipboard()
                        self.notice = "보내지 못했어요(\(error.text)). 대신 신고 내용을 클립보드에 복사했어요. 도움을 요청하는 메시지에 붙여 넣어 주세요"
                    }
                }
            }
        }
    }

    func copyOnly() {
        notice = nil
        copyToClipboard()
        info = "신고 내용을 클립보드에 복사했어요. 도움을 요청하는 메시지에 붙여 넣어 주세요"
    }

    func copyId() {
        guard case .sent(let id) = phase else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(id, forType: .string)
        info = "접수 번호를 복사했어요"
    }

    private func copyToClipboard() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(ProblemReport.clipboardText(note: note, diagnostics: diagnostics), forType: .string)
    }
}

/// "문제 신고" 창 내용.
struct ProblemReportView: View {
    @ObservedObject var model: ProblemReportModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("문제 신고")
                .font(.system(size: 18, weight: .semibold))
            if case .sent(let id) = model.phase {
                sent(id)
            } else {
                form
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                label("무슨 일이 있었나요? (선택, \(model.noteCount)/\(ProblemReport.noteLimit)자)")
                TextField("", text: $model.note, axis: .vertical)
                    .lineLimit(3...6)
                    .textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 4) {
                label("연락처 (선택, 답을 받을 이메일이나 메신저 ID, \(model.contactCount)/\(ProblemReport.contactLimit)자)")
                TextField("", text: $model.contact).textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 4) {
                label("함께 보낼 진단 정보 (보이는 내용 그대로 보내요)")
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05))
                    if model.phase == .preparing {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("진단 정보를 모으는 중이에요…").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .padding(10)
                    } else {
                        ScrollView {
                            Text(model.diagnostics)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        }
                    }
                }
                .frame(height: 240)
            }
            Text("보내는 것: 위 진단 정보 전부, 적은 설명과 연락처, 앱·macOS 버전, CPU 종류. 대화 제목과 내용, 로그인 정보는 넣지 않아요. 경로의 사용자 이름, 이메일, 토큰처럼 보이는 문자열은 가려서 보내요. 개발자만 볼 수 있고 90일 뒤 지워져요.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem = model.inputProblem {
                Text(problem).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            if let text = model.notice { notice(text) }
            if let text = model.info {
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                if model.phase == .sending {
                    ProgressView().controlSize(.small)
                    Text("보내는 중…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("닫기") { model.onClose?() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.phase == .sending)
                Button("복사만 하기") { model.copyOnly() }
                    .disabled(model.phase != .ready)
                Button("보내기") { model.send() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canSend)
            }
        }
    }

    private func sent(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
                Text("보냈어요. 개발자에게 접수됐어요.").font(.system(size: 13.5))
            }
            HStack(spacing: 6) {
                Text("접수 번호").font(.system(size: 12)).foregroundStyle(.secondary)
                Text(id).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
            }
            Text("다시 문의할 때 이 번호를 알려 주시면 신고를 바로 찾을 수 있어요.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            if let text = model.info {
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("번호 복사") { model.copyId() }
                Button("닫기") { model.onClose?() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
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

/// "문제 신고" 창. 한 번에 하나만 띄운다.
@MainActor
final class ProblemReportWindow: NSObject, NSWindowDelegate {
    static let shared = ProblemReportWindow()

    private var window: NSWindow?
    private var model: ProblemReportModel?

    func show() {
        if let window, window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = ProblemReportModel()
        model.onClose = { [weak self] in self?.window?.close() }
        let host = NSHostingView(rootView: ProblemReportView(model: model))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "문제 신고"
        w.contentView = host
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        self.model = model
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        model = nil
    }
}
