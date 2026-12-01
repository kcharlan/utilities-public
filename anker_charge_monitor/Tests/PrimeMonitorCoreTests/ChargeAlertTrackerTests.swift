import Foundation
import Testing
@testable import PrimeMonitorCore

@Test func chargeAlertBaselineAndTopUp() {
    var tracker = ChargeAlertTracker()
    let settings = ChargeAlertSettings()
    func snapshot(_ seconds: Double, _ watts: Int) -> ChargerSnapshot {
        ChargerSnapshot(receivedAt: Date(timeIntervalSince1970: seconds), readings: PortID.allCases.map {
            PortReading(port: $0, active: $0 == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 ? watts : 0)
        })
    }
    tracker.receive(snapshot(0, 20), settings: settings, closed: .m1)
    tracker.receive(snapshot(120, 20), settings: settings, closed: .m1)
    #expect(tracker.doneEpisodes.count == 1)
    #expect(tracker.doneEpisodes[0].acknowledged)
    let originalEpisode = tracker.doneEpisodes[0]
    tracker.receive(snapshot(130, 21), settings: settings, closed: .m1)
    tracker.receive(snapshot(140, 20), settings: settings, closed: .m1)
    #expect(tracker.doneEpisodes.count == 1)
    #expect(tracker.state(for: .c1) == .done(originalEpisode))
    #expect(tracker.doneEpisodes[0].token == originalEpisode.token)
    #expect(tracker.doneEpisodes[0].acknowledged == originalEpisode.acknowledged)
}

private func alertSnapshot(_ time: Double, power: [PortID: Int] = [:], active: Set<PortID> = [], identities: [PortID: PortIdentity] = [:], switches: [PortSwitch: Bool] = [:]) -> ChargerSnapshot {
    let details = ChargerDetails(faultBits: nil, identitySupport: nil, identities: identities, rawFields: [:], switches: switches)
    return ChargerSnapshot(receivedAt: Date(timeIntervalSince1970: time), readings: PortID.allCases.map {
        PortReading(port: $0, active: active.contains($0), voltageMilli: 0, currentMilli: 0, powerCenti: power[$0] ?? 0)
    }, details: details)
}

@Test func chargeAlertConnectionAndMalformedSnapshots() {
    var tracker = ChargeAlertTracker()
    let settings = ChargeAlertSettings()
    let snap = alertSnapshot(0, power: [.c2: 1, .c3: 1, .a1: 1], active: [.c4], identities: [.c1: .identifying, .c3: .identifying], switches: [.c3: false])
    let accepted = tracker.receive(snap, settings: settings, closed: .m1)
    #expect(accepted)
    for port in [PortID.c1, .c2, .c4, .a1] { if case .settlingDone = tracker.state(for: port) {} else { Issue.record("Expected connected port \(port)") } }
    #expect(tracker.state(for: .c3) == .unwatched)
    #expect(tracker.state(for: .a2) == .unwatched)
    let invalid = ChargerSnapshot(receivedAt: Date(timeIntervalSince1970: 1000), readings: Array(snap.readings.dropLast()))
    let acceptedInvalid = tracker.receive(invalid, settings: settings, closed: .m1)
    #expect(!acceptedInvalid)
    let acceptedNext = tracker.receive(alertSnapshot(120, power: [.c2: 1]), settings: settings, closed: .m1)
    #expect(acceptedNext)
    #expect(tracker.state(for: .c2).episode != nil)
    let duplicate = ChargerSnapshot(receivedAt: Date(), readings: Array(snap.readings.dropLast()) + [snap.readings[0]])
    #expect(duplicate.readings.count == PortID.allCases.count)
    let acceptedDuplicate = tracker.receive(duplicate, settings: settings, closed: .m1)
    #expect(!acceptedDuplicate)
}

@Test func chargeAlertHoldsRulesIdentityAndOrdering() {
    var tracker = ChargeAlertTracker()
    var settings = ChargeAlertSettings(holdSeconds: 30)
    let key1 = PortIdentity.identified(vendorID: 1, productID: 2, brandClass: nil, modelCode: nil)
    let key1Changed = PortIdentity.identified(vendorID: 1, productID: 2, brandClass: 5, modelCode: 6)
    let key2 = PortIdentity.identified(vendorID: 3, productID: 4, brandClass: nil, modelCode: nil)
    tracker.receive(alertSnapshot(0, power: [.c1: 50], identities: [.c1: .identifying]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(10, power: [.c1: 20, .c2: 20], identities: [.c1: key1]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(39, power: [.c1: 20, .c2: 20], identities: [.c1: key1Changed]), settings: settings, closed: .s30)
    #expect(tracker.doneEpisodes.isEmpty)
    tracker.receive(alertSnapshot(40, power: [.c1: 20, .c2: 20]), settings: settings, closed: .s30)
    #expect(tracker.doneEpisodes.map(\.port) == [.c1, .c2])
    let token = tracker.doneEpisodes[0].token
    tracker.receive(alertSnapshot(41, power: [.c1: 21], identities: [.c1: key1]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(70, power: [.c1: 21]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1).episode?.token == token)
    tracker.receive(alertSnapshot(71, power: [.c1: 21]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1) == .charging)
    tracker.receive(alertSnapshot(72, power: [.c1: 20], identities: [.c1: key2]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(102, power: [.c1: 20]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1).episode?.token != token)
    #expect(tracker.state(for: .c1).episode?.acknowledged == false)
    settings.devices[DeviceKey(vendorID: 3, productID: 4)] = .off
    tracker.apply(settings: settings)
    #expect(tracker.state(for: .c1) == .unwatched)
}

@Test func chargeAlertRestartsHoldsWithoutLosingBaselineOrEpisode() {
    var tracker = ChargeAlertTracker()
    var settings = ChargeAlertSettings(holdSeconds: 30)
    tracker.receive(alertSnapshot(0, power: [.c1: 20]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(71, power: [.c1: 20]), settings: settings, closed: .s30)
    #expect(tracker.doneEpisodes.isEmpty)
    tracker.receive(alertSnapshot(101, power: [.c1: 20]), settings: settings, closed: .s30)
    #expect(tracker.doneEpisodes.first?.acknowledged == true)
    let token = tracker.doneEpisodes.first?.token
    tracker.receive(alertSnapshot(102, power: [.c1: 21]), settings: settings, closed: .s30)
    settings.thresholdCentiwatts = 19
    tracker.receive(alertSnapshot(120, power: [.c1: 21]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(149, power: [.c1: 21]), settings: settings, closed: .s30)
    #expect(tracker.doneEpisodes.first?.token == token)
    tracker.receive(alertSnapshot(150, power: [.c1: 21]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1) == .charging)
}

@Test func chargeAlertUnplugAndBaselineInterruptions() {
    let settings = ChargeAlertSettings(holdSeconds: 30)
    for stage in 0...3 {
        var tracker = ChargeAlertTracker()
        tracker.receive(alertSnapshot(0), settings: settings, closed: .s30)
        tracker.receive(alertSnapshot(1, power: [.c1: 21]), settings: settings, closed: .s30)
        if stage >= 1 { tracker.receive(alertSnapshot(2, power: [.c1: 20]), settings: settings, closed: .s30) }
        if stage >= 2 { tracker.receive(alertSnapshot(32, power: [.c1: 20]), settings: settings, closed: .s30) }
        if stage >= 3 { tracker.receive(alertSnapshot(33, power: [.c1: 21]), settings: settings, closed: .s30) }
        tracker.receive(alertSnapshot(34), settings: settings, closed: .s30)
        #expect(tracker.state(for: .c1) == .unwatched)
    }
    var tracker = ChargeAlertTracker()
    tracker.receive(alertSnapshot(0, power: [.c1: 20]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(10, power: [.c1: 21]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(11, power: [.c1: 20]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(41, power: [.c1: 20]), settings: settings, closed: .s30)
    #expect(tracker.doneEpisodes.first?.acknowledged == false)
    let token = tracker.doneEpisodes.first!.token
    tracker.acknowledge(tokens: [UUID()])
    #expect(tracker.eligibleEpisodes.count == 1)
    tracker.acknowledge(tokens: [token])
    #expect(tracker.eligibleEpisodes.isEmpty)
    tracker.reset()
    #expect(tracker.doneEpisodes.isEmpty)
}

@Test func chargeAlertGapThresholdAndClockBoundaries() {
    var tracker = ChargeAlertTracker()
    var settings = ChargeAlertSettings(holdSeconds: 30)
    tracker.receive(alertSnapshot(0), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(1, power: [.c1: 20]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(71, power: [.c1: 20]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1).episode != nil) // exact 70 second gap is continuous
    tracker.receive(alertSnapshot(72, power: [.c1: 21]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(143, power: [.c1: 21]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1).episode != nil)
    tracker.receive(alertSnapshot(142, power: [.c1: 21]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(171, power: [.c1: 21]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1).episode != nil)
    tracker.receive(alertSnapshot(172, power: [.c1: 21]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1) == .charging)
    tracker.receive(alertSnapshot(173, power: [.c1: 19]), settings: settings, closed: .s30)
    settings.thresholdCentiwatts = 19
    tracker.receive(alertSnapshot(190, power: [.c1: 19]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(219, power: [.c1: 19]), settings: settings, closed: .s30)
    #expect(tracker.doneEpisodes.isEmpty)
    settings.holdSeconds = 60
    tracker.receive(alertSnapshot(220, power: [.c1: 19]), settings: settings, closed: .s30)
    #expect(tracker.doneEpisodes.isEmpty)
    tracker.receive(alertSnapshot(250, power: [.c1: 19]), settings: settings, closed: .s30)
    #expect(tracker.doneEpisodes.count == 1)
}

@Test func chargeAlertReplacementClearsDoneAcrossMissingIdentity() {
    var tracker = ChargeAlertTracker()
    let settings = ChargeAlertSettings(holdSeconds: 30)
    let first = PortIdentity.identified(vendorID: 0x1111, productID: 0x2222, brandClass: nil, modelCode: nil)
    let replacement = PortIdentity.identified(vendorID: 0x3333, productID: 0x4444, brandClass: nil, modelCode: nil)
    tracker.receive(alertSnapshot(0), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(1, power: [.c1: 20], identities: [.c1: first]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(31, power: [.c1: 20]), settings: settings, closed: .s30)
    let old = tracker.state(for: .c1).episode
    #expect(old != nil)
    tracker.receive(alertSnapshot(32, power: [.c1: 20], identities: [.c1: .identifying]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1).episode?.token == old?.token)
    tracker.receive(alertSnapshot(33, power: [.c1: 20], identities: [.c1: replacement]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1).episode == nil)
    tracker.receive(alertSnapshot(62, power: [.c1: 20]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1).episode == nil)
    tracker.receive(alertSnapshot(63, power: [.c1: 20]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1).episode?.token != old?.token)
    #expect(tracker.state(for: .c1).episode?.since == Date(timeIntervalSince1970: 33))
    #expect(tracker.state(for: .c1).episode?.acknowledged == false)
}

@Test func plugInPresenceSurvivesGapAndSwitchOffButNotUnplugOrReset() {
    var tracker = ChargeAlertTracker()
    let settings = ChargeAlertSettings(holdSeconds: 30)
    let absent = tracker.setPlugInRule(.off, for: .c1, settings: settings)
    #expect(!absent)
    tracker.receive(alertSnapshot(0, power: [.c1: 10]), settings: settings, closed: .s30)
    let id = tracker.connectionID(for: .c1)
    let applied = tracker.setPlugInRule(.custom(50), for: .c1, settings: settings)
    #expect(applied)
    tracker.receive(alertSnapshot(1000, power: [.c1: 10]), settings: settings, closed: .s30)
    #expect(tracker.connectionID(for: .c1) == id && tracker.resolution(for: .c1, settings: settings).thresholdCentiwatts == 50)
    tracker.receive(alertSnapshot(1030, power: [.c1: 10]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1).episode != nil)
    tracker.receive(alertSnapshot(1031, switches: [.c1: false]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1).episode == nil && tracker.isPresent(.c1) && tracker.connectionID(for: .c1) == id)
    #expect(tracker.resolution(for: .c1, settings: settings).thresholdCentiwatts == 50)
    tracker.receive(alertSnapshot(1032), settings: settings, closed: .s30)
    #expect(!tracker.isPresent(.c1) && tracker.resolution(for: .c1, settings: settings).source == .default)
    tracker.receive(alertSnapshot(1033, power: [.c1: 10]), settings: settings, closed: .s30)
    tracker.setPlugInRule(.off, for: .c1, settings: settings)
    tracker.reset()
    #expect(!tracker.isPresent(.c1) && tracker.resolution(for: .c1, settings: settings).source == .default)
}

@Test func profileFollowsDeviceAndLateIdentificationRestartsHold() {
    let key = DeviceKey(vendorID: 1, productID: 2)
    let identity = PortIdentity.identified(vendorID: 1, productID: 2, brandClass: nil, modelCode: nil)
    var tracker = ChargeAlertTracker()
    let settings = ChargeAlertSettings(holdSeconds: 30, devices: [key: .custom(30)])
    tracker.receive(alertSnapshot(0, power: [.c1: 10]), settings: settings, closed: .s30)
    tracker.setPlugInRule(.custom(25), for: .c1, settings: settings)
    let id = tracker.connectionID(for: .c1)
    tracker.receive(alertSnapshot(20, power: [.c1: 10], identities: [.c1: identity]), settings: settings, closed: .s30)
    #expect(tracker.connectionID(for: .c1) == id && tracker.resolution(for: .c1, settings: settings).source == .device)
    tracker.receive(alertSnapshot(30, power: [.c1: 10], identities: [.c1: identity]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1).episode == nil)
    tracker.receive(alertSnapshot(50, power: [.c1: 10], identities: [.c1: identity]), settings: settings, closed: .s30)
    #expect(tracker.state(for: .c1).episode != nil)
    tracker.receive(alertSnapshot(51, power: [.c2: 10], identities: [.c2: identity]), settings: settings, closed: .s30)
    #expect(tracker.resolution(for: .c1, settings: settings).source == .default)
    #expect(tracker.resolution(for: .c2, settings: settings).thresholdCentiwatts == 30)
}

@Test func offRulesRemoveDoneEpisodes() {
    let key = DeviceKey(vendorID: 1, productID: 2)
    let identity = PortIdentity.identified(vendorID: 1, productID: 2, brandClass: nil, modelCode: nil)
    var tracker = ChargeAlertTracker()
    var settings = ChargeAlertSettings(holdSeconds: 30)
    tracker.receive(alertSnapshot(0, power: [.c1: 10, .c2: 10], identities: [.c1: identity]), settings: settings, closed: .s30)
    tracker.receive(alertSnapshot(30, power: [.c1: 10, .c2: 10], identities: [.c1: identity]), settings: settings, closed: .s30)
    #expect(tracker.doneEpisodes.count == 2)
    tracker.setPlugInRule(.off, for: .c2, settings: settings)
    settings.devices[key] = .off; tracker.apply(settings: settings)
    #expect(tracker.doneEpisodes.isEmpty)
}

@Test func disconnectBeforeOrAfterSwitchOffControlsPresence() {
    let settings = ChargeAlertSettings()
    for disconnectFirst in [true, false] {
        var tracker = ChargeAlertTracker()
        tracker.receive(alertSnapshot(0, power: [.c1: 10]), settings: settings, closed: .s30)
        tracker.setPlugInRule(.off, for: .c1, settings: settings)
        if disconnectFirst {
            tracker.receive(alertSnapshot(1), settings: settings, closed: .s30)
            tracker.receive(alertSnapshot(2, switches: [.c1: false]), settings: settings, closed: .s30)
            #expect(!tracker.isPresent(.c1))
        } else {
            tracker.receive(alertSnapshot(1, switches: [.c1: false]), settings: settings, closed: .s30)
            #expect(tracker.isPresent(.c1) && tracker.resolution(for: .c1, settings: settings).mode == .off)
            tracker.receive(alertSnapshot(2), settings: settings, closed: .s30)
            #expect(!tracker.isPresent(.c1))
        }
    }
}
