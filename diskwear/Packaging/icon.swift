import AppKit

// A brushed drive, with write pulses etched into its face and an iris activity light.
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let pixels = size * scale
    let image = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.current = context
    let factor = CGFloat(pixels) / 1024
    context.cgContext.scaleBy(x: factor, y: factor)
    func color(_ rgb: Int) -> NSColor {
      NSColor(
        srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
        blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    func plate(
      _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ colors: [Int]
    ) {
      let path = NSBezierPath(
        roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
      NSGradient(colors: colors.map(color))!.draw(in: path, angle: 90)
    }
    plate(91, 76, 842, 852, 184, [0x152D46, 0x497D96, 0xBDDDE8])
    plate(91, 112, 842, 820, 184, [0x153D58, 0x216D91, 0x52B9CD])
    plate(187, 252, 650, 520, 78, [0x9FBCCD, 0xF6F9FC])
    plate(209, 278, 606, 472, 58, [0xEAF3F7, 0xFFFFFF])
    for (i, height) in [100, 200, 138, 310, 234, 155].enumerated() {
      plate(
        CGFloat(273 + 84 * i), 352, 53, CGFloat(height), 24,
        i == 3 ? [0x7956B3, 0xAD8DE2] : [0x164E72, 0x349DB3])
    }
    plate(654, 164, 135, 35, 17, [0x9E74D7, 0xEDDAFF])
    NSGraphicsContext.restoreGraphicsState()
    let file = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try image.representation(using: .png, properties: [:])!.write(to: folder.appending(path: file))
  }
}
