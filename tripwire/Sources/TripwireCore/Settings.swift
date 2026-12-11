// Port: telltale/Sources/TelltaleCore/Settings.swift, SettingKey and Appearance.
public struct SettingKey<Value: Codable & Sendable>: Sendable {
  public let name: String
  public let defaultValue: Value
  public init(name: String, defaultValue: Value) {
    self.name = name
    self.defaultValue = defaultValue
  }
}
public enum Appearance: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
  case dark, light, system
}
extension SettingKey where Value == Int {
  public static var defaultIntervalSeconds: Self {
    Self(name: "defaultIntervalSeconds", defaultValue: 3600)
  }
  public static var failuresBeforeAlert: Self { Self(name: "failuresBeforeAlert", defaultValue: 3) }
}
extension SettingKey where Value == Appearance {
  public static var appearance: Self { Self(name: "appearance", defaultValue: .system) }
}
extension SettingKey where Value == Double {
  /// The main window's sidebar width in points, clamped by the window when restored.
  public static var sidebarWidth: Self { Self(name: "sidebarWidth", defaultValue: 210) }
}

extension SettingKey where Value == Int {
  /// How many pages are checked at the same time. Each check loads its page twice, overlapping.
  public static var checksAtOnce: Self { Self(name: "checksAtOnce", defaultValue: 4) }
  public static var checksAtOnceRange: ClosedRange<Int> { 1...8 }
}
