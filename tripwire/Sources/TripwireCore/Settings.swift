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
