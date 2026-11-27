import AppKit

/// 업데이트 확인 창. 본문(`notes`)은 높이에 상한을 둔 스크롤 영역에 넣어, 본문이 길어도 버튼이 화면 안에 남게 한다.
@MainActor
enum UpdateNoticeAlert {
    static let notesWidth: CGFloat = 420
    static let notesMaxHeight: CGFloat = 300
    static let notesMaxScreenRatio: CGFloat = 0.4
    private static let inset = NSSize(width: 8, height: 8)
    private static let scrollerSpace: CGFloat = 16

    /// 본문 영역의 높이 상한. 화면 보이는 높이의 40%와 300pt 중 작은 값이다.
    static func notesHeightLimit(screenHeight: CGFloat) -> CGFloat {
        min(notesMaxHeight, screenHeight * notesMaxScreenRatio)
    }

    /// 지금 창을 띄울 화면의 보이는 높이. 화면을 알 수 없으면 800으로 본다.
    static var currentScreenHeight: CGFloat {
        (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
    }

    /// 확인 창을 만든다. `header`는 짧은 안내만 담고, 본문은 스크롤 영역으로 붙인다. 본문이 비면 스크롤 영역을 붙이지 않는다.
    static func make(title: String, header: String, notes: String, buttons: [String], screenHeight: CGFloat) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = header
        for b in buttons { alert.addButton(withTitle: b) }
        let text = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            alert.accessoryView = notesView(text, limit: notesHeightLimit(screenHeight: screenHeight))
        }
        alert.layout()
        return alert
    }

    private static func notesView(_ text: String, limit: CGFloat) -> NSScrollView {
        let textWidth = notesWidth - scrollerSpace
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: textWidth, height: limit))
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        tv.textColor = .labelColor
        tv.textContainerInset = inset
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.containerSize = NSSize(width: textWidth, height: .greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        tv.string = text
        let font = tv.font ?? .systemFont(ofSize: NSFont.smallSystemFontSize)
        let measured = (text as NSString).boundingRect(
            with: NSSize(width: textWidth - inset.width * 2 - 10, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        let content = ceil(measured.height) + inset.height * 2
        let height = min(content, limit)
        tv.setFrameSize(NSSize(width: textWidth, height: max(content, height)))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: notesWidth, height: height))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = false
        scroll.documentView = tv
        return scroll
    }
}
