import AppKit
import SwiftUI
import TripwireCore

enum Theme {
  static func appearance(_ value: Appearance) -> NSAppearance? {
    switch value { case .system: nil; case .light: NSAppearance(named: .aqua); case .dark: NSAppearance(named: .darkAqua) }
  }
  private static func color(_ name: String, _ light: Int, _ dark: Int) -> Color {
    Color(nsColor: NSColor(name: name) { appearance in
      let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    })
  }
  static let paper = color("TripwirePaper", 0xF3F5F2, 0x1B211E)
  static let side = color("TripwireSide", 0xE5EAE6, 0x151A18)
  static let card = color("TripwireCard", 0xFFFFFF, 0x232B27)
  static let ink = color("TripwireInk", 0x17201C, 0xE8EEEA)
  static let dim = color("TripwireDim", 0x55625C, 0xA9B5AF)
  static let line = color("TripwireLine", 0xCDD5D0, 0x35403A)
  static let wire = color("TripwireWire", 0x2B6B5A, 0x5FB79E)
  static let flag = color("TripwireFlag", 0xD6246E, 0xF0559A)
  static let warning = color("TripwireWarning", 0xB26A00, 0xF0B45A)
  static let addedBackground = color("TripwireAddedBackground", 0xE2EFEA, 0x1F3A32)
  static let modifiedBackground = color("TripwireModifiedBackground", 0xFBE3ED, 0x4A1930)
}
