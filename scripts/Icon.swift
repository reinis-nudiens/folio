import AppKit

let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let files = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024)
]

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

for (name, size) in files {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let scale = CGFloat(size) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)
    let background = NSBezierPath(roundedRect: NSRect(x: 96, y: 96, width: 832, height: 832), xRadius: 192, yRadius: 192)
    NSGradient(starting: color(0x513489), ending: color(0x8062C9))!.draw(in: background, angle: 62)
    let plate = NSBezierPath(roundedRect: NSRect(x: 244, y: 292, width: 536, height: 439), xRadius: 61, yRadius: 61)
    color(0xFCFAFF).setFill()
    plate.fill()

    NSGraphicsContext.saveGraphicsState()
    plate.addClip()
    color(0xD5C6F2).setFill()
    NSRect(x: 244, y: 609, width: 536, height: 122).fill()
    color(0xEDE6FA).setFill()
    NSRect(x: 435, y: 427, width: 171, height: 182).fill()
    color(0xA991D6).setStroke()
    let rules = NSBezierPath()
    rules.lineWidth = 12
    for x in [CGFloat(414), CGFloat(606)] {
        rules.move(to: NSPoint(x: x, y: 291))
        rules.line(to: NSPoint(x: x, y: 730))
    }
    for y in [CGFloat(438), CGFloat(608)] {
        rules.move(to: NSPoint(x: 244, y: y))
        rules.line(to: NSPoint(x: 780, y: y))
    }
    rules.stroke()
    NSGraphicsContext.restoreGraphicsState()

    color(0xD8CAF4).setStroke()
    plate.lineWidth = 10
    plate.stroke()
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(name + ".png"))
}
