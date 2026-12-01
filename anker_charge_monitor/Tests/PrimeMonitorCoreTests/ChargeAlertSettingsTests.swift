import Foundation
import Testing
@testable import PrimeMonitorCore

@Test func chargeAlertSettingsDefaultsAndFormatting() throws {
    let settings = try JSONDecoder().decode(ChargeAlertSettings.self, from: Data("{}".utf8))
    #expect(settings.thresholdCentiwatts == 20)
    #expect(settings.holdSeconds == 120)
    #expect(DisplayFormatter.duration(seconds: 90) == "1 min 30 s")
    #expect(DisplayFormatter.doneAge(3600) == "Done 1 h")
}

@Test func chargeAlertSettingsPartialRecoveryAndRoundTrip() throws {
    let json = #"{"notify":"bad","thresholdCentiwatts":0,"holdSeconds":31,"ports":{"c1":{"rule":"custom","thresholdCentiwatts":44},"c2":{"rule":"custom","thresholdCentiwatts":1001},"c3":{"rule":"off"},"a1":42,"unknown":{"rule":"off"}}}"#
    let settings = try JSONDecoder().decode(ChargeAlertSettings.self, from: Data(json.utf8))
    #expect(settings.notify)
    #expect(settings.thresholdCentiwatts == 20)
    #expect(settings.holdSeconds == 120)
    #expect(settings.ports[.c1] == .custom(44))
    #expect(settings.ports[.c2] == nil)
    #expect(settings.ports[.c3] == .off)
    #expect(settings.rule(for: .c1)?.source == .custom)
    #expect(settings.rule(for: .c3) == nil)
    let copy = try JSONDecoder().decode(ChargeAlertSettings.self, from: JSONEncoder().encode(settings))
    #expect(copy == settings)
    #expect(DisplayFormatter.duration(seconds: 30) == "30 seconds")
    #expect(DisplayFormatter.duration(seconds: 60) == "1 minute")
    #expect(DisplayFormatter.doneAge(59) == "Done just now")
    #expect(DisplayFormatter.doneAge(60) == "Done 1 min")
    #expect(DisplayFormatter.doneAge(3599) == "Done 59 min")
    #expect(DisplayFormatter.doneAge(3660) == "Done 1 h 1 min")
}

@Test func offRuleIgnoresMalformedUnusedThreshold() throws {
    let json = #"{"notify":false,"thresholdCentiwatts":35,"holdSeconds":60,"ports":{"c1":{"rule":"off","thresholdCentiwatts":"invalid"},"c2":{"rule":"custom","thresholdCentiwatts":42},"c3":{"rule":"custom","thresholdCentiwatts":"invalid"}}}"#
    let settings = try JSONDecoder().decode(ChargeAlertSettings.self, from: Data(json.utf8))
    #expect(settings.notify == false)
    #expect(settings.thresholdCentiwatts == 35)
    #expect(settings.holdSeconds == 60)
    #expect(settings.ports[.c1] == .off)
    #expect(settings.ports[.c2] == .custom(42))
    #expect(settings.ports[.c3] == nil)
}

@Test func chargeAlertMalformedFieldPreservesValidSiblings() throws {
    let json = #"{"notify":false,"thresholdCentiwatts":"invalid","holdSeconds":300,"ports":{"c1":{"rule":"custom","thresholdCentiwatts":42},"c2":{"rule":"off"}}}"#
    let settings = try JSONDecoder().decode(ChargeAlertSettings.self, from: Data(json.utf8))
    #expect(settings.notify == false)
    #expect(settings.thresholdCentiwatts == 20)
    #expect(settings.holdSeconds == 300)
    #expect(settings.ports[.c1] == .custom(42))
    #expect(settings.ports[.c2] == .off)
}
