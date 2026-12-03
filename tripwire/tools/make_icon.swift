// Draws Tripwire's app icon and writes the PNG sizes of a macOS iconset.
// Usage: swift tripwire/tools/make_icon.swift <directory ending in .iconset>
// Then: iconutil -c icns -o tripwire/Resources/AppIcon.icns <that directory>
// The README's "App icon" section gives the complete regenerate command.
//
// Motif from tripwire/docs/mockups/tripwire_mockup.html: a pale wire across the app's dark
// green tile, with two watching marks on it, bending down to a pulled magenta diamond.
import AppKit
import CoreGraphics

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
  CGColor(
    srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

// Design coordinates: a 1024-point canvas with the origin at the top left. The tile follows the
// macOS icon grid: 824 points square, inset 100 points, leaving a transparent margin.
let tileOrigin: CGFloat = 100
let tileSize: CGFloat = 824
let tileTop = color(0x317A66)  // --wire, lifted slightly for the top of the gradient
let tileBottom = color(0x23594B)  // --wire, deepened
let pale = color(0xE2EFEA)  // --wire-bg
let flag = color(0xD6246E)  // --flag

/// The continuous-corner (squircle) rounded square of the macOS icon grid: corner radius 22.5%
/// of the tile, drawn with the widely used three-curve approximation of Apple's corner.
func tilePath() -> CGPath {
  let r = tileSize * 0.225
  let minX = tileOrigin
  let minY = tileOrigin
  let maxX = tileOrigin + tileSize
  let maxY = tileOrigin + tileSize
  let path = CGMutablePath()
  // Each corner is described from the end of the edge entering it: `along` runs along that edge
  // toward the corner, `across` runs toward the next edge.
  func corner(_ origin: CGPoint, along: CGVector, across: CGVector) {
    func p(_ a: CGFloat, _ b: CGFloat) -> CGPoint {
      CGPoint(
        x: origin.x + along.dx * a * r + across.dx * b * r,
        y: origin.y + along.dy * a * r + across.dy * b * r)
    }
    path.addLine(to: p(-1.52866483, 0))
    path.addCurve(to: p(-0.63149399, 0.07491100), control1: p(-1.08849296, 0), control2: p(-0.86840694, 0))
    path.addCurve(
      to: p(-0.07491100, 0.63149399), control1: p(-0.37282392, 0.16905899),
      control2: p(-0.16905899, 0.37282392))
    path.addCurve(to: p(0, 1.52866483), control1: p(0, 0.86840694), control2: p(0, 1.08849296))
  }
  path.move(to: CGPoint(x: minX + 1.52866483 * r, y: minY))
  corner(CGPoint(x: maxX, y: minY), along: CGVector(dx: 1, dy: 0), across: CGVector(dx: 0, dy: 1))
  corner(CGPoint(x: maxX, y: maxY), along: CGVector(dx: 0, dy: 1), across: CGVector(dx: -1, dy: 0))
  corner(CGPoint(x: minX, y: maxY), along: CGVector(dx: -1, dy: 0), across: CGVector(dx: 0, dy: -1))
  corner(CGPoint(x: minX, y: minY), along: CGVector(dx: 0, dy: -1), across: CGVector(dx: 1, dy: 0))
  path.closeSubpath()
  return path
}

func draw(_ context: CGContext, pixels: Int) {
  let scale = CGFloat(pixels) / 1024
  // One design point per output pixel at this size; small sizes get proportionally bolder lines.
  let pixel = 1 / scale
  context.translateBy(x: 0, y: CGFloat(pixels))
  context.scaleBy(x: scale, y: -scale)
  let tile = tilePath()

  // Soft drop shadow in the grid's margin, omitted where it would only blur the edge.
  if pixels >= 64 {
    context.saveGState()
    context.setShadow(
      offset: CGSize(width: 0, height: -12 * scale), blur: 28 * scale, color: color(0x000000, 0.35))
    context.addPath(tile)
    context.setFillColor(tileBottom)
    context.fillPath()
    context.restoreGState()
  }

  context.saveGState()
  context.addPath(tile)
  context.clip()
  let gradient = CGGradient(
    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [tileTop, tileBottom] as CFArray,
    locations: [0, 1])!
  context.drawLinearGradient(
    gradient, start: CGPoint(x: 0, y: tileOrigin), end: CGPoint(x: 0, y: tileOrigin + tileSize),
    options: [])

  let wireY: CGFloat = 380
  let pull = CGPoint(x: 668, y: 620)
  // Below 32 pixels the watching marks cannot read as round; leave the wire and the pulled mark.
  let detailed = pixels >= 32
  let wireWidth = max(64, 1.6 * pixel)
  let wire = CGMutablePath()
  wire.move(to: CGPoint(x: 0, y: wireY))
  wire.addLine(to: CGPoint(x: pull.x - 150, y: wireY))
  wire.addLine(to: pull)
  wire.addLine(to: CGPoint(x: pull.x + 150, y: wireY))
  wire.addLine(to: CGPoint(x: 1024, y: wireY))
  context.addPath(wire)
  context.setStrokeColor(pale)
  context.setLineWidth(wireWidth)
  context.setLineJoin(.round)
  context.setLineCap(.butt)
  context.strokePath()

  let markRadius = max(74, 2.4 * pixel)
  for x in (detailed ? [232, 420] : []) as [CGFloat] {
    context.addEllipse(
      in: CGRect(
        x: x - markRadius, y: wireY - markRadius, width: 2 * markRadius, height: 2 * markRadius))
  }
  context.setFillColor(pale)
  context.fillPath()

  // The pulled mark: a diamond hanging from the bend, edged in pale to part it from the tile.
  let reach: CGFloat = detailed ? 172 : 196
  let diamond = CGMutablePath()
  diamond.move(to: CGPoint(x: pull.x, y: pull.y - reach))
  diamond.addLine(to: CGPoint(x: pull.x + reach, y: pull.y))
  diamond.addLine(to: CGPoint(x: pull.x, y: pull.y + reach))
  diamond.addLine(to: CGPoint(x: pull.x - reach, y: pull.y))
  diamond.closeSubpath()
  context.addPath(diamond)
  context.setLineJoin(.round)
  context.setLineWidth(max(40, 1.2 * pixel))
  context.setStrokeColor(pale)
  context.setFillColor(flag)
  context.drawPath(using: .fillStroke)
  context.restoreGState()
}

func png(pixels: Int) -> Data {
  let context = CGContext(
    data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.interpolationQuality = .high
  context.setShouldAntialias(true)
  draw(context, pixels: pixels)
  let image = context.makeImage()!
  return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
}

let arguments = CommandLine.arguments
guard arguments.count == 2, arguments[1].hasSuffix(".iconset") else {
  FileHandle.standardError.write(Data("usage: swift make_icon.swift <directory>.iconset\n".utf8))
  exit(64)
}
let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
do {
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  for points in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
      let name = factor == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
      try png(pixels: points * factor).write(to: directory.appending(path: name))
    }
  }
} catch {
  FileHandle.standardError.write(Data("make_icon: \(error.localizedDescription)\n".utf8))
  exit(1)
}
