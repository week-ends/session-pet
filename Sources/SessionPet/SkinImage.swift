import AppKit
import ImageIO
import UniformTypeIdentifiers

/// 스킨 폴더에 넣을 준비가 끝난 이미지 한 장. 정지 이미지는 PNG, 움직이는 GIF·APNG는 원본 그대로다.
struct PreparedImage: Identifiable {
    let id = UUID()
    var data: Data
    var isGif: Bool
    var preview: CGImage
    var source: String?
    /// 움직이는 GIF나 APNG면 true.
    var isAnimated = false
    /// 정규화 전 원본. 스킨 폴더의 `sources/`에 그대로 보존한다.
    var original: Data?
    /// 원본 확장자(소문자).
    var originalExtension: String?

    var fileExtension: String { isGif ? "gif" : "png" }
}

/// 8비트 RGBA(premultiplied) 픽셀 버퍼.
struct RGBABuffer {
    var width: Int
    var height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
    }

    init?(_ img: CGImage) {
        width = img.width
        height = img.height
        guard width > 0, height > 0 else { return nil }
        pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let ok: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
    }

    func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * width + x) * 4 + 3] }

    func cgImage() -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// 사각형 영역만 잘라낸 새 버퍼.
    func cropped(x: Int, y: Int, w: Int, h: Int) -> RGBABuffer {
        var out = RGBABuffer(width: w, height: h)
        for row in 0..<h {
            let src = ((y + row) * width + x) * 4
            let dst = row * w * 4
            out.pixels.replaceSubrange(dst..<(dst + w * 4), with: pixels[src..<(src + w * 4)])
        }
        return out
    }
}

/// 이미지 파일을 스킨용으로 정규화한다. 배경 제거, 여백 자르기, 시트 분할, 크기 줄이기를 맡는다.
enum SkinImageKit {
    /// 처리 중 긴 변의 상한. 원본이 더 크면 이 크기로 줄여 읽는다.
    static let workPixel = 2048
    /// 이 값보다 투명한 픽셀은 그림으로 보지 않는다.
    static let solidAlpha: UInt8 = 32

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "tif", "tiff", "bmp"]

    static func looksLikeImage(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// 파일을 순서대로 유휴, 작업, 대기에 배정한다. 1장이면 세 상태 모두 그 이미지, 4장 이상이면 남은 파일을 차례로 덧붙인다.
    static func assignInOrder<T>(_ items: [T]) -> [SkinSlot: [T]] {
        guard !items.isEmpty else { return [:] }
        if items.count == 1 { return [.idle: items, .working: items, .waiting: items] }
        var out: [SkinSlot: [T]] = [:]
        for (i, item) in items.enumerated() {
            out[SkinSlot.basic[i % 3], default: []].append(item)
        }
        return out
    }

    /// 데이터를 ImageIO로 열어 첫 프레임을 실제로 디코드할 수 있으면 true. 파일에 쓰지 않는다.
    static func isDecodableImage(_ data: Data) -> Bool {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(src) as String?,
              UTType(type)?.conforms(to: .image) == true,
              CGImageSourceGetCount(src) > 0,
              CGImageSourceCreateImageAtIndex(src, 0, nil) != nil else { return false }
        return true
    }

    /// 파일을 읽어 스킨용 이미지 한 장으로 만든다. `alreadyNormalized`면 배경 제거와 자르기를 건너뛴다.
    static func prepareFile(_ url: URL, alreadyNormalized: Bool = false) throws -> PreparedImage {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= SkinStore.maxFileBytes else { throw SkinError.tooLarge(url.lastPathComponent, SkinStore.maxFileBytes) }
        guard let data = try? Data(contentsOf: url) else { throw SkinError.notImage(url.lastPathComponent) }
        return try prepare(data: data, label: url.lastPathComponent, source: nil, alreadyNormalized: alreadyNormalized)
    }

    /// 데이터를 스킨용 이미지 한 장으로 만든다. 움직이는 GIF·APNG는 그대로 둔다. 원본은 `original`에 담는다.
    /// `alreadyNormalized`면 배경 제거와 자르기를 건너뛰고 원본을 담지 않는다.
    static func prepare(data: Data, label: String, source: String?, alreadyNormalized: Bool = false,
                        removal: BackgroundMode = .auto, tolerance: Int = 30) throws -> PreparedImage {
        let src = try open(data: data, label: label)
        if let kind = animatedKind(src) {
            guard let first = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw SkinError.notImage(label) }
            return PreparedImage(data: data, isGif: kind == .gif, preview: downsample(first) ?? first, source: source, isAnimated: true)
        }
        var buf = try decode(src, label: label)
        if !alreadyNormalized { removeBackground(&buf, mode: removal, tolerance: tolerance) }
        var out = try finish(buf, label: label, source: source)
        if !alreadyNormalized {
            out.original = data
            out.originalExtension = originalExtension(data) ?? "png"
        }
        return out
    }

    /// 한 장에 캐릭터가 여러 개 있는 시트를 조각으로 나눈다. 조각이 2개 미만이면 한 장짜리 결과를 돌려준다.
    static func prepareSheet(data: Data, label: String, source: String?) throws -> [PreparedImage] {
        let src = try open(data: data, label: label)
        if animatedKind(src) != nil { return [try prepare(data: data, label: label, source: source)] }
        var buf = try decode(src, label: label)
        removeBackground(&buf)
        let pieces = split(buf)
        if pieces.count < 2 {
            var one = try finish(buf, label: label, source: source)
            one.original = data
            one.originalExtension = originalExtension(data) ?? "png"
            return [one]
        }
        return try pieces.map { try finish($0, label: label, source: source) }
    }

    /// 시트를 행×열 격자로 똑같이 나눠 프레임으로 만든다. 완전히 투명한 칸은 뺀다.
    /// 프레임마다 따로 자르면 위치가 흔들리므로, 모든 칸의 그림을 덮는 같은 영역으로 자른다.
    static func prepareGrid(data: Data, label: String, rows: Int, cols: Int, removal: BackgroundMode = .auto, tolerance: Int = 30) throws -> [PreparedImage] {
        guard (1...16).contains(rows), (1...16).contains(cols) else { throw SkinError.badGrid }
        let src = try open(data: data, label: label)
        var buf = try decode(src, label: label)
        removeBackground(&buf, mode: removal, tolerance: tolerance)
        let cw = buf.width / cols
        let ch = buf.height / rows
        guard cw >= 4, ch >= 4 else { throw SkinError.badGrid }
        var cells: [RGBABuffer] = []
        for r in 0..<rows {
            for c in 0..<cols {
                cells.append(buf.cropped(x: c * cw, y: r * ch, w: cw, h: ch))
            }
        }
        var minX = cw, minY = ch, maxX = -1, maxY = -1
        var keep: [RGBABuffer] = []
        for cell in cells {
            var any = false
            for y in 0..<ch {
                for x in 0..<cw where cell.alpha(x, y) > solidAlpha {
                    any = true
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
            if any { keep.append(cell) }
        }
        guard !keep.isEmpty, maxX >= minX, maxY >= minY else { throw SkinError.empty(label) }
        let x0 = max(0, minX - 2)
        let y0 = max(0, minY - 2)
        let x1 = min(cw - 1, maxX + 2)
        let y1 = min(ch - 1, maxY + 2)
        return try keep.map { cell in
            let part = cell.cropped(x: x0, y: y0, w: x1 - x0 + 1, h: y1 - y0 + 1)
            guard let img = part.cgImage(), let small = downsample(img, maxPixel: SkinStore.maxPixel), let png = pngData(small) else {
                throw SkinError.empty(label)
            }
            return PreparedImage(data: png, isGif: false, preview: small, source: nil)
        }
    }

    /// 원본 데이터의 형식에 맞는 확장자. 스킨 파일에 허용한 형식이 아니면 nil.
    static func originalExtension(_ data: Data) -> String? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(src) as String?, let ut = UTType(type) else { return nil }
        if ut.conforms(to: .png) { return "png" }
        if ut.conforms(to: .jpeg) { return "jpg" }
        if ut.conforms(to: .gif) { return "gif" }
        if ut.conforms(to: .heic) || ut.conforms(to: .heif) { return "heic" }
        if ut.conforms(to: .webP) { return "webp" }
        return nil
    }

    private static func open(data: Data, label: String) throws -> CGImageSource {
        guard data.count <= SkinStore.maxFileBytes else { throw SkinError.tooLarge(label, SkinStore.maxFileBytes) }
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(src) != nil, CGImageSourceGetCount(src) > 0 else { throw SkinError.notImage(label) }
        return src
    }

    private enum AnimatedKind { case gif, png }

    /// 프레임이 여러 장인 GIF·APNG면 그 종류. 정지 이미지면 nil.
    private static func animatedKind(_ src: CGImageSource) -> AnimatedKind? {
        guard CGImageSourceGetCount(src) > 1 else { return nil }
        switch CGImageSourceGetType(src) as String? {
        case UTType.gif.identifier?: return .gif
        case UTType.png.identifier?: return .png
        default: return nil
        }
    }

    /// 첫 프레임을 방향(EXIF)을 반영해 `workPixel` 이하로 읽는다.
    private static func decode(_ src: CGImageSource, label: String) throws -> RGBABuffer {
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        guard w > 0, h > 0 else { throw SkinError.notImage(label) }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(workPixel, max(w, h)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) ?? CGImageSourceCreateImageAtIndex(src, 0, nil),
              let buf = RGBABuffer(img) else { throw SkinError.notImage(label) }
        return buf
    }

    private static func finish(_ buf: RGBABuffer, label: String, source: String?) throws -> PreparedImage {
        guard let trimmed = trim(buf), let img = trimmed.cgImage(), let small = downsample(img, maxPixel: SkinStore.maxStillPixel),
              let png = pngData(small) else { throw SkinError.empty(label) }
        return PreparedImage(data: png, isGif: false, preview: small, source: source)
    }

    /// 네 모서리가 불투명하고 같은 색이면 가장자리에서 이어진 그 색을 투명하게 만든다. 이미 투명한 이미지는 건드리지 않는다.
    /// 경계 픽셀은 색 차이에 비례해 반투명하게 남겨 테두리가 거칠어지지 않게 한다.
    /// `strong`은 모서리 색이 조금 달라도 가장 흔한 모서리 색을 배경으로 보고, 허용 오차를 1.6배로 넓힌다. `off`는 아무것도 하지 않는다.
    static func removeBackground(_ b: inout RGBABuffer, mode: BackgroundMode = .auto, tolerance base: Int = 30) {
        guard mode != .off else { return }
        let tolerance = mode == .strong ? base * 8 / 5 : base
        let w = b.width
        let h = b.height
        guard w > 2, h > 2 else { return }
        var corners = [0, w - 1, (h - 1) * w, h * w - 1]
        if mode == .strong {
            corners = corners.filter { b.pixels[$0 * 4 + 3] >= 250 }
            guard !corners.isEmpty else { return }
            func near(_ i: Int, _ j: Int) -> Bool {
                (0..<3).allSatisfy { abs(Int(b.pixels[i * 4 + $0]) - Int(b.pixels[j * 4 + $0])) <= tolerance }
            }
            let best = corners.max { a, c in corners.filter { near(a, $0) }.count < corners.filter { near(c, $0) }.count } ?? corners[0]
            corners = corners.filter { near(best, $0) }
        } else {
            guard corners.allSatisfy({ b.pixels[$0 * 4 + 3] >= 250 }) else { return }
        }
        let ref = (0..<3).map { c in corners.map { Int(b.pixels[$0 * 4 + c]) }.reduce(0, +) / corners.count }
        for i in corners {
            let d = (0..<3).map { abs(Int(b.pixels[i * 4 + $0]) - ref[$0]) }.max() ?? 0
            if d > tolerance { return }
        }
        func dist(_ i: Int) -> Int {
            let p = i * 4
            return max(abs(Int(b.pixels[p]) - ref[0]), abs(Int(b.pixels[p + 1]) - ref[1]), abs(Int(b.pixels[p + 2]) - ref[2]))
        }
        var bg = [Bool](repeating: false, count: w * h)
        var stack: [Int] = []
        func seed(_ i: Int) {
            if !bg[i] && b.pixels[i * 4 + 3] >= 250 && dist(i) <= tolerance {
                bg[i] = true
                stack.append(i)
            }
        }
        for x in 0..<w { seed(x); seed((h - 1) * w + x) }
        for y in 0..<h { seed(y * w); seed(y * w + w - 1) }
        while let i = stack.popLast() {
            let x = i % w
            let y = i / w
            if x > 0 { seed(i - 1) }
            if x < w - 1 { seed(i + 1) }
            if y > 0 { seed(i - w) }
            if y < h - 1 { seed(i + w) }
        }
        let soft = tolerance * 5 / 2
        for i in 0..<(w * h) {
            if bg[i] {
                b.pixels.replaceSubrange((i * 4)..<(i * 4 + 4), with: [0, 0, 0, 0])
                continue
            }
            let x = i % w
            let y = i / w
            let edge = (x > 0 && bg[i - 1]) || (x < w - 1 && bg[i + 1]) || (y > 0 && bg[i - w]) || (y < h - 1 && bg[i + w])
            guard edge else { continue }
            let d = dist(i)
            guard d < soft else { continue }
            let a = Double(max(0, d - tolerance)) / Double(soft - tolerance)
            for c in 0..<4 { b.pixels[i * 4 + c] = UInt8(Double(b.pixels[i * 4 + c]) * a) }
        }
    }

    /// 그림이 없는 가장자리를 잘라낸다. 픽셀 몇 개짜리 반투명 잔여물이 있는 줄은 빈 줄로 본다. 전부 비면 nil.
    static func trim(_ b: RGBABuffer) -> RGBABuffer? {
        var cols = [Int](repeating: 0, count: b.width)
        var rows = [Int](repeating: 0, count: b.height)
        for y in 0..<b.height {
            for x in 0..<b.width where b.alpha(x, y) > solidAlpha {
                cols[x] += 1
                rows[y] += 1
            }
        }
        let colMin = max(1, b.height / 300)
        let rowMin = max(1, b.width / 300)
        guard let x0 = cols.firstIndex(where: { $0 >= colMin }), let x1 = cols.lastIndex(where: { $0 >= colMin }),
              let y0 = rows.firstIndex(where: { $0 >= rowMin }), let y1 = rows.lastIndex(where: { $0 >= rowMin }) else { return nil }
        let pad = 2
        let ax = max(0, x0 - pad)
        let ay = max(0, y0 - pad)
        let bx = min(b.width - 1, x1 + pad)
        let by = min(b.height - 1, y1 + pad)
        return b.cropped(x: ax, y: ay, w: bx - ax + 1, h: by - ay + 1)
    }

    /// 긴 변이 `SkinStore.maxPixel`을 넘으면 비율을 지켜 줄인다.
    static func downsample(_ img: CGImage, maxPixel: Int = SkinStore.maxPixel) -> CGImage? {
        let longSide = max(img.width, img.height)
        guard longSide > maxPixel else { return img }
        let k = Double(maxPixel) / Double(longSide)
        let w = max(1, Int((Double(img.width) * k).rounded()))
        let h = max(1, Int((Double(img.height) * k).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    static func pngData(_ img: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, img, nil)
        return CGImageDestinationFinalize(dst) ? out as Data : nil
    }

    /// 스킨 폴더의 이미지 첫 프레임을 읽는다. 크면 줄여 읽는다.
    static func loadStill(_ url: URL) -> CGImage? {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= SkinStore.maxFileBytes,
              let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) > 0 else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: SkinStore.maxStillPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// 투명 간격이나 깊은 골짜기로 떨어진 캐릭터를 조각으로 나눈다. 가로·세로 중 조각이 많이 나오는 쪽을 쓴다.
    /// 조각 경계는 알파 투영으로 정하고, 경계를 넘는 머리카락 같은 덩어리는 연결 요소 단위로 한쪽 조각에 붙인다.
    static func split(_ b: RGBABuffer) -> [RGBABuffer] {
        let w = b.width
        let h = b.height
        var cols = [Int](repeating: 0, count: w)
        var rows = [Int](repeating: 0, count: h)
        for y in 0..<h {
            for x in 0..<w where b.alpha(x, y) > solidAlpha {
                cols[x] += 1
                rows[y] += 1
            }
        }
        let byCols = bands(cols)
        let byRows = bands(rows)
        let horizontal = byCols.count >= byRows.count
        let found = horizontal ? byCols : byRows
        guard found.count >= 2 else { return [] }
        var cuts: [Int] = []
        for i in 1..<found.count {
            cuts.append((found[i - 1].upperBound + found[i].lowerBound) / 2)
        }
        let centers = found.map { ($0.lowerBound + $0.upperBound) / 2 }
        func band(of c: Int) -> Int { cuts.firstIndex { c < $0 } ?? cuts.count }

        let labels = components(b)
        var minC = [Int](repeating: Int.max, count: labels.count)
        var maxC = [Int](repeating: Int.min, count: labels.count)
        var sumC = [Int](repeating: 0, count: labels.count)
        var cnt = [Int](repeating: 0, count: labels.count)
        for i in 0..<(w * h) {
            let l = Int(labels.ids[i])
            guard l > 0 else { continue }
            let c = horizontal ? i % w : i / w
            minC[l - 1] = min(minC[l - 1], c)
            maxC[l - 1] = max(maxC[l - 1], c)
            sumC[l - 1] += c
            cnt[l - 1] += 1
        }
        var owner = [Int](repeating: -1, count: labels.count)
        for l in 0..<labels.count where cnt[l] > 0 {
            let spans = centers.filter { minC[l] <= $0 && $0 <= maxC[l] }.count
            if spans < 2 { owner[l] = band(of: sumC[l] / cnt[l]) }
        }
        var pieces = found.map { _ in (buf: RGBABuffer(width: w, height: h), x0: Int.max, y0: Int.max, x1: -1, y1: -1, mass: 0) }
        for i in 0..<(w * h) {
            let a = b.pixels[i * 4 + 3]
            guard a > 0 else { continue }
            let x = i % w
            let y = i / w
            let l = Int(labels.ids[i])
            let p = l > 0 && owner[l - 1] >= 0 ? owner[l - 1] : band(of: horizontal ? x : y)
            pieces[p].buf.pixels.replaceSubrange((i * 4)..<(i * 4 + 4), with: b.pixels[(i * 4)..<(i * 4 + 4)])
            if a > solidAlpha {
                pieces[p].x0 = min(pieces[p].x0, x)
                pieces[p].y0 = min(pieces[p].y0, y)
                pieces[p].x1 = max(pieces[p].x1, x)
                pieces[p].y1 = max(pieces[p].y1, y)
                pieces[p].mass += 1
            }
        }
        let biggest = pieces.map(\.mass).max() ?? 0
        return pieces.filter { $0.mass > 0 && Double($0.mass) >= Double(biggest) * 0.08 }
            .map { $0.buf.cropped(x: $0.x0, y: $0.y0, w: $0.x1 - $0.x0 + 1, h: $0.y1 - $0.y0 + 1) }
    }

    /// 투영값 배열에서 그림이 있는 구간을 찾는다. 작은 틈은 메우고, 양쪽이 큰 깊은 골짜기는 나누고, 작은 구간은 버린다.
    static func bands(_ m: [Int]) -> [ClosedRange<Int>] {
        let n = m.count
        guard let peak = m.max(), peak > 0 else { return [] }
        let occupied = max(2, peak / 50)
        var runs: [ClosedRange<Int>] = []
        var start = -1
        for i in 0..<n {
            if m[i] >= occupied {
                if start < 0 { start = i }
            } else if start >= 0 {
                runs.append(start...(i - 1))
                start = -1
            }
        }
        if start >= 0 { runs.append(start...(n - 1)) }
        let gap = max(3, n / 100)
        var merged: [ClosedRange<Int>] = []
        for r in runs {
            if let last = merged.last, r.lowerBound - last.upperBound - 1 < gap {
                merged[merged.count - 1] = last.lowerBound...r.upperBound
            } else {
                merged.append(r)
            }
        }
        let splitRuns = merged.flatMap { valleySplit(m, $0) }
        let mass = splitRuns.map { r in r.reduce(0) { $0 + m[$1] } }
        let top = mass.max() ?? 0
        let minLen = max(4, n / 50)
        return zip(splitRuns, mass).filter { $0.0.count >= minLen && Double($0.1) >= Double(top) * 0.08 }.map(\.0)
    }

    /// 구간 안에 양쪽 봉우리보다 훨씬 낮은 골짜기가 있으면 그 자리에서 나눈다. 나뉜 쪽도 다시 검사한다.
    private static func valleySplit(_ m: [Int], _ r: ClosedRange<Int>) -> [ClosedRange<Int>] {
        let a = r.lowerBound
        let b = r.upperBound
        let minSide = max(6, (b - a) / 8)
        guard b - a >= minSide * 2 + 2 else { return [r] }
        let peak = m[r].max() ?? 0
        var left = [Int](repeating: 0, count: b - a + 1)
        var right = [Int](repeating: 0, count: b - a + 1)
        var acc = 0
        for i in a...b { acc = max(acc, m[i]); left[i - a] = acc }
        acc = 0
        for i in stride(from: b, through: a, by: -1) { acc = max(acc, m[i]); right[i - a] = acc }
        var best = -1
        for x in (a + minSide)...(b - minSide) {
            let l = left[x - a]
            let rr = right[x - a]
            guard Double(l) >= Double(peak) * 0.5, Double(rr) >= Double(peak) * 0.5,
                  Double(m[x]) <= Double(min(l, rr)) * 0.15 else { continue }
            if best < 0 || m[x] < m[best] { best = x }
        }
        guard best > a, best < b else { return [r] }
        return valleySplit(m, a...(best - 1)) + valleySplit(m, (best + 1)...b)
    }

    /// 불투명 픽셀의 8방향 연결 요소. `ids`는 픽셀별 번호(0은 배경), `count`는 요소 수.
    private static func components(_ b: RGBABuffer) -> (ids: [Int32], count: Int) {
        let w = b.width
        let h = b.height
        var ids = [Int32](repeating: 0, count: w * h)
        var next: Int32 = 0
        var stack: [Int] = []
        for start in 0..<(w * h) where ids[start] == 0 && b.pixels[start * 4 + 3] > solidAlpha {
            next += 1
            ids[start] = next
            stack.append(start)
            while let i = stack.popLast() {
                let x = i % w
                let y = i / w
                for dy in -1...1 {
                    let ny = y + dy
                    guard ny >= 0, ny < h else { continue }
                    for dx in -1...1 {
                        let nx = x + dx
                        guard nx >= 0, nx < w else { continue }
                        let j = ny * w + nx
                        if ids[j] == 0 && b.pixels[j * 4 + 3] > solidAlpha {
                            ids[j] = next
                            stack.append(j)
                        }
                    }
                }
            }
        }
        return (ids, Int(next))
    }
}
