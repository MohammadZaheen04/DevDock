import AppKit
import Foundation

func renderIcon(size: Int) -> Data? {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let inset = CGFloat(size) * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let radius = CGFloat(size) * 0.22
    let path = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)

    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.11, green: 0.16, blue: 0.24, alpha: 1.0),
        NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.15, alpha: 1.0)
    ])!
    gradient.draw(in: path, angle: -90)

    NSColor(calibratedWhite: 1.0, alpha: 0.14).setStroke()
    path.lineWidth = max(1.0, CGFloat(size) * 0.015)
    path.stroke()

    // Draw terminal prompt glyph ">_"
    let font = NSFont.monospacedSystemFont(ofSize: CGFloat(size) * 0.40, weight: .bold)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor(calibratedRed: 0.34, green: 0.85, blue: 0.62, alpha: 1.0)
    ]
    let str = NSAttributedString(string: ">_", attributes: attrs)
    let strSize = str.size()
    let origin = NSPoint(
        x: (CGFloat(size) - strSize.width) / 2.0,
        y: (CGFloat(size) - strSize.height) / 2.0
    )
    str.draw(at: origin)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let outputDir = CommandLine.arguments[1]
let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in specs {
    if let data = renderIcon(size: px) {
        let url = URL(fileURLWithPath: outputDir).appendingPathComponent(filename)
        try data.write(to: url)
    }
}
