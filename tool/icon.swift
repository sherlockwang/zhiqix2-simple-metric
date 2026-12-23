import AppKit

// 生成各平台图标：swift tool/icon.swift（在仓库根目录运行）

let lime = NSColor(srgbRed: 0xC8 / 255, green: 0xF6 / 255, blue: 0x82 / 255, alpha: 1)
let bodyColor = NSColor(srgbRed: 0x19 / 255, green: 0x1F / 255, blue: 0x1D / 255, alpha: 1)
let screenColor = NSColor(srgbRed: 0x0B / 255, green: 0x10 / 255, blue: 0x0E / 255, alpha: 1)
let barColor = NSColor(srgbRed: 0x5E / 255, green: 0x7A / 255, blue: 0x38 / 255, alpha: 1)
let buttonColor = NSColor(srgbRed: 0x46 / 255, green: 0x50 / 255, blue: 0x46 / 255, alpha: 1)

enum Style { case full, simple, mono }

func round(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}

// ---- 七段数字 ----

let segments: [Character: String] = ["3": "abcdg", "6": "acdefg"]

func segment(_ name: Character, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ t: CGFloat) -> NSBezierPath {
    let gap = t * 0.1, half = t / 2, mid = y + h / 2
    func across(_ cy: CGFloat) -> [NSPoint] {
        let l = x + half + gap, r = x + w - half - gap
        return [
            NSPoint(x: l, y: cy), NSPoint(x: l + half, y: cy - half), NSPoint(x: r - half, y: cy - half),
            NSPoint(x: r, y: cy), NSPoint(x: r - half, y: cy + half), NSPoint(x: l + half, y: cy + half),
        ]
    }
    func down(_ cx: CGFloat, _ from: CGFloat, _ to: CGFloat) -> [NSPoint] {
        let a = from + gap, b = to - gap
        return [
            NSPoint(x: cx, y: a), NSPoint(x: cx + half, y: a + half), NSPoint(x: cx + half, y: b - half),
            NSPoint(x: cx, y: b), NSPoint(x: cx - half, y: b - half), NSPoint(x: cx - half, y: a + half),
        ]
    }
    let left = x + half, right = x + w - half, top = y + half, bottom = y + h - half
    let points: [NSPoint]
    switch name {
    case "a": points = across(top)
    case "g": points = across(mid)
    case "d": points = across(bottom)
    case "f": points = down(left, top, mid)
    case "b": points = down(right, top, mid)
    case "e": points = down(left, mid, bottom)
    default: points = down(right, mid, bottom)
    }
    let path = NSBezierPath()
    path.move(to: points[0])
    points.dropFirst().forEach { path.line(to: $0) }
    path.close()
    return path
}

func digit(_ c: Character, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ t: CGFloat, ghost: Bool) {
    for name in "abcdefg" {
        let on = segments[c]!.contains(name)
        if !on && !ghost { continue }
        lime.withAlphaComponent(on ? 1 : 0.09).setFill()
        segment(name, x, y, w, h, t).fill()
    }
}

// ---- 码表 ----

func computer(_ style: Style) {
    let context = NSGraphicsContext.current!
    if style != .mono {
        barColor.setFill()
        NSRect(x: -600, y: 560, width: 2224, height: 110).fill()
    }
    bodyColor.setFill()
    round(212, 162, 600, 700, 130).fill()
    if style == .simple {
        digit("3", 270, 262, 222, 480, 76, ghost: false)
        digit("6", 532, 262, 222, 480, 76, ghost: false)
        return
    }
    if style == .full {
        screenColor.setFill()
        round(264, 214, 496, 490, 82).fill()
    }
    if style == .mono { context.compositingOperation = .destinationOut }
    digit("3", 312, 262, 184, 316, 54, ghost: style == .full)
    digit("6", 528, 262, 184, 316, 54, ghost: style == .full)
    for i in 0..<5 {
        lime.withAlphaComponent(i < 4 || style == .mono ? 1 : 0.18).setFill()
        round(312 + CGFloat(i) * 82, 622, 72, 32, 10).fill()
    }
    if style == .full { buttonColor.setFill() }
    round(312, 762, 184, 44, 22).fill()
    round(528, 762, 184, 44, 22).fill()
    context.compositingOperation = .sourceOver
}

// ---- 输出 ----

func render(_ pixels: Int, _ draw: () -> Void) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        .retagging(with: .sRGB)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let flip = NSAffineTransform()
    flip.translateX(by: 0, yBy: CGFloat(pixels))
    flip.scaleX(by: CGFloat(pixels) / 1024, yBy: -CGFloat(pixels) / 1024)
    flip.concat()
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func scaled(_ s: CGFloat, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let t = NSAffineTransform()
    t.translateX(by: 512, yBy: 512)
    t.scale(by: s)
    t.translateX(by: -512, yBy: -512)
    t.concat()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

func tile(_ pixels: Int, inset: CGFloat, radius: CGFloat, shadow: Bool = false) -> Data {
    render(pixels) {
        let side = 1024 - inset * 2
        let shape = round(inset, inset, side, side, radius)
        NSGraphicsContext.saveGraphicsState()
        if shadow {
            let s = NSShadow()
            s.shadowColor = NSColor.black.withAlphaComponent(0.3)
            s.shadowBlurRadius = 20 * CGFloat(pixels) / 1024
            s.shadowOffset = NSSize(width: 0, height: -10 * CGFloat(pixels) / 1024)
            s.set()
        }
        lime.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        shape.addClip()
        scaled(side / 1024 * (pixels <= 32 ? 1.15 : 1)) { computer(pixels <= 32 ? .simple : .full) }
    }
}

func write(_ data: Data, _ path: String) {
    let url = URL(fileURLWithPath: path)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! data.write(to: url)
}

func ico(_ sizes: [Int]) -> Data {
    let images = sizes.map { tile($0, inset: 32, radius: 200) }
    var out = Data()
    func put16(_ v: Int) { out.append(contentsOf: [UInt8(v & 255), UInt8(v >> 8 & 255)]) }
    func put32(_ v: Int) { put16(v & 0xFFFF); put16(v >> 16) }
    put16(0); put16(1); put16(sizes.count)
    var offset = 6 + 16 * sizes.count
    for (size, image) in zip(sizes, images) {
        out.append(contentsOf: [UInt8(size & 255), UInt8(size & 255), 0, 0])
        put16(1); put16(32); put32(image.count); put32(offset)
        offset += image.count
    }
    images.forEach { out.append($0) }
    return out
}

for size in [16, 32, 64, 128, 256, 512, 1024] {
    write(tile(size, inset: 100, radius: 185, shadow: true),
          "macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_\(size).png")
}
write(ico([16, 20, 24, 32, 40, 48, 64, 128, 256]), "windows/runner/resources/app_icon.ico")

let res = "android/app/src/main/res"
for (density, factor) in [("mdpi", 1.0), ("hdpi", 1.5), ("xhdpi", 2.0), ("xxhdpi", 3.0), ("xxxhdpi", 4.0)] {
    write(tile(Int(48 * factor), inset: 40, radius: 200), "\(res)/mipmap-\(density)/ic_launcher.png")
    let layer = Int(108 * factor)
    write(render(layer) { scaled(0.72) { computer(.full) } }, "\(res)/mipmap-\(density)/ic_launcher_foreground.png")
    write(render(layer) { scaled(0.72) { computer(.mono) } }, "\(res)/mipmap-\(density)/ic_launcher_monochrome.png")
}
write(tile(512, inset: 0, radius: 0), "local/play-icon-512.png")
