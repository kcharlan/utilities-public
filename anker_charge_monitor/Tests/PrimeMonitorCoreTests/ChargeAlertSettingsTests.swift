import Foundation
import Testing
@testable import PrimeMonitorCore

@Test func deviceRulesRecoverNormalizeAndRoundTrip() throws {
    let json = #"{"notify":false,"thresholdCentiwatts":35,"holdSeconds":60,"devices":{"abcd:0001":{"rule":"custom","thresholdCentiwatts":44},"ABCD:0001":{"rule":"off"},"0002:0003":{"rule":"off","thresholdCentiwatts":"invalid"},"0003:0004":{"rule":"custom","thresholdCentiwatts":1001},"0004:0005":{"rule":"custom"},"0005:0006":{"rule":"unknown"},"0006:0007":{"rule":"custom","thresholdCentiwatts":42},"0007:0008":42,"invalid":{"rule":"off"}}}"#
    let settings = try JSONDecoder().decode(ChargeAlertSettings.self, from: Data(json.utf8))
    #expect(!settings.notify && settings.thresholdCentiwatts == 35 && settings.holdSeconds == 60)
    #expect(settings.devices == [DeviceKey(vendorID: 0xabcd, productID: 1): .off, DeviceKey(vendorID: 2, productID: 3): .off, DeviceKey(vendorID: 6, productID: 7): .custom(42)])
    let encoded = try JSONEncoder().encode(settings)
    #expect(try JSONDecoder().decode(ChargeAlertSettings.self, from: encoded) == settings)
    let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    let devices = try #require(object["devices"] as? [String: Any])
    #expect(devices["ABCD:0001"] != nil && devices["abcd:0001"] == nil)
}

@Test func resolutionUsesPlugInThenDeviceThenDefault() {
    let key = DeviceKey(vendorID: 0xabcd, productID: 1)
    let settings = ChargeAlertSettings(devices: [key: .custom(40)])
    #expect(settings.resolve(device: nil, plugIn: nil).source == .default)
    #expect(settings.resolve(device: key, plugIn: nil).thresholdCentiwatts == 40)
    #expect(settings.resolve(device: key, plugIn: .custom(50)).source == .plugIn)
    #expect(settings.resolve(device: key, plugIn: .off).mode == .off)
    #expect(ChargeAlertSettings(devices: [key: .off]).resolve(device: key, plugIn: nil).thresholdCentiwatts == nil)
}

@Test func legacyPortRulesAreNotReencoded() throws {
    let json = #"{"notify":false,"thresholdCentiwatts":35,"holdSeconds":60,"ports":{"c1":{"rule":"off"}}}"#
    let settings = try JSONDecoder().decode(ChargeAlertSettings.self, from: Data(json.utf8))
    let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
    #expect(object["ports"] == nil && settings.devices.isEmpty)
    #expect(settings.notify == false && settings.thresholdCentiwatts == 35 && settings.holdSeconds == 60)
}

@Test func malformedAlertFieldsRecoverIndependently() throws {
    let json = #"{"notify":"bad","thresholdCentiwatts":0,"holdSeconds":31,"devices":{"abcd:0001":{"rule":"custom","thresholdCentiwatts":44},"ABCD:0001":{"rule":"custom"}}}"#
    let settings = try JSONDecoder().decode(ChargeAlertSettings.self, from: Data(json.utf8))
    #expect(settings.notify && settings.thresholdCentiwatts == 20 && settings.holdSeconds == 120)
    #expect(settings.devices[DeviceKey(vendorID: 0xabcd, productID: 1)] == .custom(44))
    let encoded = try JSONEncoder().encode(settings)
    let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    let devices = try #require(object["devices"] as? [String: Any])
    #expect(devices["ABCD:0001"] != nil)
    let malformed = try JSONDecoder().decode(ChargeAlertSettings.self, from: Data(#"{"devices":[]}"#.utf8))
    #expect(malformed.devices.isEmpty)
}

@Test func malformedThresholdPreservesValidGlobalAndDeviceSiblings() throws {
    let json = #"{"notify":false,"thresholdCentiwatts":"invalid","holdSeconds":300,"devices":{"0001:0002":{"rule":"custom","thresholdCentiwatts":42},"0003:0004":{"rule":"off"},"0005:0006":{"rule":"custom","thresholdCentiwatts":"invalid"}}}"#
    let settings = try JSONDecoder().decode(ChargeAlertSettings.self, from: Data(json.utf8))
    #expect(!settings.notify && settings.thresholdCentiwatts == 20 && settings.holdSeconds == 300)
    #expect(settings.devices[DeviceKey(vendorID: 1, productID: 2)] == .custom(42))
    #expect(settings.devices[DeviceKey(vendorID: 3, productID: 4)] == .off)
    #expect(settings.devices[DeviceKey(vendorID: 5, productID: 6)] == nil)
}

@Test func chargeAlertSettingsDefaultsAndFormatting() throws {
    let settings = try JSONDecoder().decode(ChargeAlertSettings.self, from: Data("{}".utf8))
    #expect(settings.thresholdCentiwatts == 20 && settings.holdSeconds == 120)
    #expect(DisplayFormatter.duration(seconds: 30) == "30 seconds")
    #expect(DisplayFormatter.duration(seconds: 60) == "1 minute")
    #expect(DisplayFormatter.duration(seconds: 90) == "1 min 30 s")
    #expect(DisplayFormatter.doneAge(59) == "Done just now")
    #expect(DisplayFormatter.doneAge(60) == "Done 1 min")
    #expect(DisplayFormatter.doneAge(3599) == "Done 59 min")
    #expect(DisplayFormatter.doneAge(3600) == "Done 1 h")
    #expect(DisplayFormatter.doneAge(3660) == "Done 1 h 1 min")
}
