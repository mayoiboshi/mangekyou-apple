import AppKit

// Render the independent desktop launcher mark at native iconset scales.
@MainActor
func icon(_ pixels: Int, square: Bool = false) throws -> Data {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                    isPlanar: false, colorSpaceName: .deviceRGB,
                                    bytesPerRow: 0, bitsPerPixel: 0),
          let ctx = NSGraphicsContext(bitmapImageRep: rep) else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    defer { NSGraphicsContext.restoreGraphicsState() }
    let g = ctx.cgContext
    let scale = CGFloat(pixels) / 1024
    g.scaleBy(x: scale, y: scale)
    func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    func gradient(_ a: Int, _ b: Int, _ c: Int, in path: NSBezierPath) {
        NSGradient(colors: [color(a), color(b), color(c)])?.draw(in: path, angle: 90)
    }
    func circle(_ center: CGPoint, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius*2, height: radius*2))
    }
    let rect = square ? CGRect(x: 0, y: 0, width: 1024, height: 1024) : CGRect(x: 95, y: 95, width: 834, height: 834)
    let tile = square ? NSBezierPath(rect: rect) : NSBezierPath(roundedRect: rect, xRadius: 187, yRadius: 187)
    g.saveGState()
    g.setShadow(offset: CGSize(width: 0, height: -8), blur: 24, color: color(0x10081b, 0.32).cgColor)
    color(0x10142b).setFill()
    tile.fill()
    g.restoreGState()
    tile.addClip()
    gradient(0x760a38, 0x21132f, 0x111a33, in: tile)
    let center = CGPoint(x: 512, y: 515)
    let gold = color(0xfce5b0)
    if pixels > 48 {
        let rim = circle(center, 321)
        rim.lineWidth = 4
        color(0xffeec5, 0.85).setStroke()
        rim.stroke()
        let second = circle(center, 335)
        second.lineWidth = 2
        color(0xffd5ae, 0.35).setStroke()
        second.stroke()
        for i in 0..<24 {
            let a = CGFloat(i) * .pi / 12
            let dot = CGPoint(x: center.x + cos(a)*335, y: center.y + sin(a)*335)
            gold.setFill()
            circle(dot, i % 6 == 0 ? 7 : 2).fill()
        }
    }
    g.saveGState()
    g.translateBy(x: 512, y: 489)
    g.rotate(by: -.pi / 14)
    let wing = NSBezierPath()
    wing.move(to: CGPoint(x: -10, y: 22))
    wing.curve(to: CGPoint(x: -303, y: 232), controlPoint1: CGPoint(x: -86, y: 126), controlPoint2: CGPoint(x: -255, y: 291))
    wing.curve(to: CGPoint(x: -163, y: -26), controlPoint1: CGPoint(x: -324, y: 167), controlPoint2: CGPoint(x: -270, y: -19))
    wing.curve(to: CGPoint(x: -10, y: 22), controlPoint1: CGPoint(x: -114, y: -28), controlPoint2: CGPoint(x: -67, y: -6))
    wing.close()
    let tail = NSBezierPath()
    tail.move(to: CGPoint(x: -22, y: -20))
    tail.curve(to: CGPoint(x: -210, y: -141), controlPoint1: CGPoint(x: -111, y: -29), controlPoint2: CGPoint(x: -234, y: -59))
    tail.curve(to: CGPoint(x: -147, y: -237), controlPoint1: CGPoint(x: -204, y: -207), controlPoint2: CGPoint(x: -167, y: -175))
    tail.curve(to: CGPoint(x: -22, y: -20), controlPoint1: CGPoint(x: -78, y: -212), controlPoint2: CGPoint(x: -27, y: -124))
    tail.close()
    for _ in 0..<2 {
        gradient(0xee1447, 0xff5862, 0xffce9d, in: wing)
        gradient(0xc6073b, 0xea0e45, 0xff6a64, in: tail)
        if pixels > 32 {
            color(0xffecd2, 0.86).setStroke()
            wing.lineWidth = 4
            wing.stroke()
            tail.lineWidth = 4
            tail.stroke()
            let vein = NSBezierPath()
            vein.move(to: CGPoint(x: -41, y: 15))
            vein.curve(to: CGPoint(x: -274, y: 201), controlPoint1: CGPoint(x: -146, y: 40), controlPoint2: CGPoint(x: -250, y: 191))
            vein.curve(to: CGPoint(x: -41, y: 15), controlPoint1: CGPoint(x: -218, y: 91), controlPoint2: CGPoint(x: -165, y: 21))
            color(0xb8053c, 0.77).setFill()
            vein.fill()
            let thread = NSBezierPath()
            thread.move(to: CGPoint(x: -5, y: 59))
            thread.curve(to: CGPoint(x: -91, y: 208), controlPoint1: CGPoint(x: -11, y: 135), controlPoint2: CGPoint(x: -56, y: 209))
            thread.lineWidth = 6
            gold.setStroke()
            thread.stroke()
            gold.setFill()
            circle(CGPoint(x: -91, y: 208), 8).fill()
            circle(CGPoint(x: -141, y: -130), 21).fill()
        }
        g.scaleBy(x: -1, y: 1)
    }
    gold.setFill()
    NSBezierPath(ovalIn: CGRect(x: -13, y: -127, width: 26, height: 172)).fill()
    circle(CGPoint(x: 0, y: 53), 18).fill()
    g.restoreGState()
    if !square {
        tile.lineWidth = 8
        color(0xfff0ed, 0.12).setStroke()
        tile.stroke()
    } else {
        guard let opaque = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                  bytesPerRow: 4 * pixels, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let drawing = rep.cgImage else {
            throw CocoaError(.fileWriteUnknown)
        }
        opaque.draw(drawing, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        let result = NSMutableData()
        guard let image = opaque.makeImage(),
              let writer = CGImageDestinationCreateWithData(result, "public.png" as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
        return result as Data
    }
    guard let bytes = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    return bytes
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
if CommandLine.arguments.contains("--ipad-assets") {
    let group = directory.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
    let mark = directory.appendingPathComponent("PadMark.imageset", isDirectory: true)
    let accent = directory.appendingPathComponent("AccentColor.colorset", isDirectory: true)
    for folder in [group, mark, accent] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let info: [String: Any] = ["author": "xcode", "version": 1]
    let components = ["red": "0.680", "green": "0.130", "blue": "0.300", "alpha": "1.000"]
    let color: [String: Any] = ["color-space": "srgb", "components": components]
    let swatch: [String: Any] = ["idiom": "universal", "color": color]
    try JSONSerialization.data(withJSONObject: ["colors": [swatch], "info": info], options: .sortedKeys)
        .write(to: accent.appendingPathComponent("Contents.json"), options: .atomic)
    let images: [[String: String]] = [["filename": "Icon.png", "idiom": "universal",
        "platform": "ios", "size": "1024x1024"]]
    let marks: [[String: String]] = [["filename": "Mark.png", "idiom": "universal", "scale": "2x"]]
    for (folder, maps) in [(directory, []), (group, images), (mark, marks)] {
        var object: [String: Any] = ["info": info]
        if !maps.isEmpty { object["images"] = maps }
        try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
            .write(to: folder.appendingPathComponent("Contents.json"), options: .atomic)
    }
    try icon(1024, square: true).write(to: group.appendingPathComponent("Icon.png"), options: .atomic)
    try icon(192, square: true).write(to: mark.appendingPathComponent("Mark.png"), options: .atomic)
    exit(0)
}
for size in [16, 32, 128, 256, 512] {
    for factor in 1...2 {
        let suffix = factor == 1 ? "" : "@2x"
        let url = directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try icon(size * factor).write(to: url, options: .withoutOverwriting)
    }
}
