import AppKit
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../store-src", isDirectory: true).standardizedFileURL
let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("skin-gen", isDirectory: true)
let fm = FileManager.default
try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
let only = Set(CommandLine.arguments.dropFirst())

let defaults: [Slot: (String, Double, Double)] = [
    .idle: ("breathe", 1, 1), .working: ("bounce", 1, 0.7), .waiting: ("sway", 1, 1), .permission: ("sway", 1, 1),
    .answer: ("sway", 1, 1), .subagent: ("bounce", 1, 0.7), .done: ("pop", 1, 1), .usage: ("blink", 1, 1)
]

let all: [SkinDef] = [
    skinMouse(), skinCat(), skinCookie(), skinDuck(), skinAgent(),
    skinBubble(), skinBattery(), skinLadybug(), skinPyramid(), skinBread()
]

func render(_ d: SkinDef, _ s: Slot, _ f: Int) -> CGImage {
    let c = Canvas(ink: d.ink)
    d.draw(c, s, f)
    if let t = d.texts[s] { c.bubble(t) }
    return c.image
}

var meta: [String: Any] = [:]
var sheetCells: [[CGImage]] = []

for d in all {
    let dir = root.appendingPathComponent(d.id, isDirectory: true)
    var firsts: [CGImage] = []
    if only.isEmpty || only.contains(d.id) {
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    var states: [String: [String]] = [:]
    var slots: [String: [String: Any]] = [:]
    for s in Slot.allCases {
        let n = d.frames[s] ?? 1
        let imgs = (0..<n).map { render(d, s, $0) }
        firsts.append(imgs[0])
        states[s.rawValue] = ["\(s.rawValue).png"]
        if only.isEmpty || only.contains(d.id) {
            let url = dir.appendingPathComponent("\(s.rawValue).png")
            if n == 1 { writePNG(imgs[0], url) } else { writeAPNG(imgs, delay: d.delay[s] ?? 0.4, url) }
        }
        if n == 1 {
            let m = d.motion[s] ?? defaults[s]!
            slots[s.rawValue] = ["motion": m.0, "speed": m.1, "strength": m.2]
        }
    }
    if only.isEmpty || only.contains(d.id) {
        let manifest: [String: Any] = [
            "version": 2, "name": d.name, "states": states,
            "style": ["background": "off", "haloColor": d.accent], "slots": slots, "accent": d.accent
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: dir.appendingPathComponent("skin.json"))
        writePNG(downscale(firsts[0], 256), root.appendingPathComponent("out/\(d.id).png"))
        let bg = CGContext(data: nil, width: 1024, height: 512, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bg.setFillColor(C("#E9E9EE"))
        bg.fill(CGRect(x: 0, y: 0, width: 1024, height: 512))
        for (i, im) in firsts.enumerated() {
            bg.draw(downscale(im, 256), in: CGRect(x: (i % 4) * 256, y: 256 - (i / 4) * 256, width: 256, height: 256))
        }
        writePNG(bg.makeImage()!, tmp.appendingPathComponent("grid-\(d.id).png"))
    }
    meta[d.id] = ["name": d.name, "description": d.desc, "author": "SessionPet", "tags": d.tags]
    sheetCells.append(firsts)
}

let metaData = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
try metaData.write(to: root.appendingPathComponent("meta.json"))

let cell = 128
let sheet = CGContext(data: nil, width: cell * 8, height: cell * all.count, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
sheet.setFillColor(C("#E9E9EE"))
sheet.fill(CGRect(x: 0, y: 0, width: cell * 8, height: cell * all.count))
for (r, row) in sheetCells.enumerated() {
    for (c, im) in row.enumerated() {
        sheet.draw(downscale(im, cell), in: CGRect(x: c * cell, y: (all.count - 1 - r) * cell, width: cell, height: cell))
    }
}
writePNG(sheet.makeImage()!, tmp.appendingPathComponent("skin-sheet.png"))
print("done \(all.count)")
