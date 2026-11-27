import AppKit
import SwiftUI

/// 앱 아이콘 원본 한 장(1024x1024 PNG)을 그린다. 기본 캐릭터는 앱의 `PetFrameView`를 그대로 쓴다.
struct AppIconArt: View {
    static let canvas: CGFloat = 1024
    static let body: CGFloat = 824
    static let radius: CGFloat = 185
    static let characterSide: CGFloat = 640

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color(red: 0.16, green: 0.60, blue: 0.50), Color(red: 0.07, green: 0.36, blue: 0.30)],
                    startPoint: .top, endPoint: .bottom))
                .frame(width: Self.body, height: Self.body)
                .shadow(color: .black.opacity(0.28), radius: 14, y: 10)
            PetFrameView(state: .working, t: 0.2, side: Self.characterSide, plain: true)
                .shadow(color: Color(red: 0.0, green: 0.15, blue: 0.12).opacity(0.45), radius: 16, y: 12)
                .offset(y: 10)
        }
        .frame(width: Self.canvas, height: Self.canvas)
    }
}

guard CommandLine.arguments.count > 1 else {
    FileHandle.standardError.write(Data("사용법: make-icon-art <출력.png>\n".utf8))
    exit(2)
}

let outPath = CommandLine.arguments[1]
let ok: Bool = MainActor.assumeIsolated {
    _ = NSApplication.shared
    NSApp.appearance = NSAppearance(named: .aqua)
    let renderer = ImageRenderer(content: AppIconArt())
    renderer.scale = 1
    guard let cg = renderer.cgImage else { return false }
    let rep = NSBitmapImageRep(cgImage: cg)
    rep.size = NSSize(width: AppIconArt.canvas, height: AppIconArt.canvas)
    guard let png = rep.representation(using: .png, properties: [:]) else { return false }
    do { try png.write(to: URL(fileURLWithPath: outPath)) } catch { return false }
    return true
}
if !ok {
    FileHandle.standardError.write(Data("아이콘 PNG를 만들지 못했습니다.\n".utf8))
    exit(1)
}
print(outPath)
