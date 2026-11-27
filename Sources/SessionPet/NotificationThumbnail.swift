import AppKit
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// 알림에 붙일 썸네일을 만든다. 지금 적용 중인 스킨의 상태 이미지를 쓰고, 기본 캐릭터는 그리기 코드로 렌더한다.
enum NotificationThumbnail {
    /// 알림 종류. 어느 칸의 이미지를 쓸지 정한다.
    enum Kind: String {
        case permission
        case input
        case answer
        case done

        /// 먼저 찾을 칸부터 차례로. 모두 비면 같은 스킨의 idle로 넘어간다.
        var slots: [SkinSlot] {
            switch self {
            case .permission: return [.permission, .waiting]
            case .input: return [.waiting]
            case .answer: return [.answer, .waiting]
            case .done: return [.done, .idle]
            }
        }
    }

    /// 썸네일로 만들 원본.
    enum Source: @unchecked Sendable {
        case file(URL)
        case image(CGImage)
    }

    /// 메인 스레드에서 고른 원본과 칸.
    struct Prepared: @unchecked Sendable {
        let source: Source
        let slot: SkinSlot
        let skin: String?
    }

    static let maxPixel = 256
    static let folderName = "SessionPet-notify"
    static let maxAge: TimeInterval = 24 * 60 * 60

    static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(folderName, isDirectory: true)
    }

    /// 적용 중인 스킨 폴더 이름. 기본 캐릭터면 nil이다.
    static func currentSkin() -> String? {
        let saved = UserDefaults.standard.string(forKey: "skin")
        return saved?.isEmpty == false ? saved : nil
    }

    /// 어느 칸의 어떤 원본을 쓸지 고른다. 쓸 이미지가 없으면 nil이다.
    /// 스킨이 없거나 비어 있으면 펫과 같이 기본 캐릭터를 쓴다. 기본 캐릭터는 메인 스레드에서 한 장만 그린다.
    @MainActor
    static func prepare(kind: Kind, skin: String?) -> Prepared? {
        if let skin, let info = SkinStore.skin(id: skin), !info.isEmpty {
            for slot in kind.slots + [.idle] {
                if let file = info.files(for: slot).first {
                    return Prepared(source: .file(file), slot: slot, skin: skin)
                }
            }
            return nil
        }
        let slot = kind.slots[0]
        guard let image = renderCharacter(state: slot.baseState) else { return nil }
        return Prepared(source: .image(image), slot: slot, skin: nil)
    }

    /// 기본 캐릭터의 한 상태를 `maxPixel` 크기로 그린다.
    @MainActor
    private static func renderCharacter(state: SessionState) -> CGImage? {
        let side = CGFloat(maxPixel) / 2
        let renderer = ImageRenderer(content: PetFrameImage(state: state, t: 0.4, side: side))
        renderer.scale = 2
        return renderer.cgImage
    }

    /// 원본의 첫 프레임을 `maxPixel` 이하 PNG 바이트로 만든다. 스레드에 상관없이 부를 수 있다.
    static func pngData(_ prepared: Prepared, maxPixel: Int = NotificationThumbnail.maxPixel) -> Data? {
        guard let image = thumbnail(prepared.source, maxPixel: maxPixel) else { return nil }
        return SkinImageKit.pngData(image)
    }

    /// 원본의 첫 프레임을 `maxPixel` 이하 PNG로 알림마다 고유한 이름으로 쓴다. 스레드에 상관없이 부를 수 있다.
    static func write(_ prepared: Prepared) -> URL? {
        guard let image = thumbnail(prepared.source, maxPixel: maxPixel), let data = SkinImageKit.pngData(image) else { return nil }
        return store(data)
    }

    /// `write`와 같되 흰 배경에 합성해 알파 채널이 없는 PNG로 쓴다. 알림 시험용이다.
    static func writeOpaque(_ prepared: Prepared) -> URL? {
        guard let image = thumbnail(prepared.source, maxPixel: maxPixel), let flat = flattenOnWhite(image),
              let data = SkinImageKit.pngData(flat) else { return nil }
        return store(data)
    }

    /// 파일의 픽셀 크기와 알파 채널 여부를 읽는다. 읽지 못하면 nil이다.
    static func imageInfo(at url: URL) -> (width: Int, height: Int, hasAlpha: Bool)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h, props[kCGImagePropertyHasAlpha] as? Bool ?? false)
    }

    private static func store(_ data: Data) -> URL? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("notify-\(UUID().uuidString).png")
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            petLog("알림 썸네일 쓰기 실패 code=\((error as NSError).code)")
            return nil
        }
    }

    private static func flattenOnWhite(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }

    private static func thumbnail(_ source: Source, maxPixel: Int) -> CGImage? {
        switch source {
        case .image(let image):
            return SkinImageKit.downsample(image, maxPixel: maxPixel)
        case .file(let url):
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= SkinStore.maxFileBytes,
                  let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(src) > 0 else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceShouldCacheImmediately: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
        }
    }

    /// PNG 파일을 알림 첨부로 만든다. 시스템이 파일을 옮겨 가므로 알림마다 새 파일을 넘겨야 한다. 실패하면 nil.
    static func attachment(for url: URL) -> UNNotificationAttachment? {
        let options: [AnyHashable: Any] = [UNNotificationAttachmentOptionsTypeHintKey: UTType.png.identifier]
        do {
            return try UNNotificationAttachment(identifier: url.deletingPathExtension().lastPathComponent, url: url, options: options)
        } catch {
            petLog("알림 첨부 만들기 실패 code=\((error as NSError).code)")
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    /// 하루 넘게 남은 파일을 지운다. 앱을 시작할 때 부른다.
    static func purgeOld(now: Date = Date()) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                      options: [.skipsHiddenFiles]) else { return }
        for url in files {
            guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  now.timeIntervalSince(modified) > maxAge else { continue }
            try? fm.removeItem(at: url)
        }
    }
}
