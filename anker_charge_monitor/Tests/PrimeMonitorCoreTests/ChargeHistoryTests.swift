import Foundation
import Testing
@testable import PrimeMonitorCore

@Suite struct ChargeHistoryTests {
    @Test func integrationExcludesExplicitBreaksAndUsesWeightedIntervals() {
        let base = Date(timeIntervalSince1970: 1_000)
        let points = [
            HistoryReading(at: base, powerCenti: 100, gapLimit: 100, afterBreak: false),
            HistoryReading(at: base.addingTimeInterval(10), powerCenti: 300, gapLimit: 100, afterBreak: false),
            HistoryReading(at: base.addingTimeInterval(40), powerCenti: 100, gapLimit: 100, afterBreak: false),
            HistoryReading(at: base.addingTimeInterval(50), powerCenti: -100, gapLimit: 100, afterBreak: true)
        ]
        let stats = HistoryStats.compute(readings: points, threshold: 100, leadingBreak: false, trailingBreak: true)
        #expect(stats.energyCentiwattSeconds == 8000)
        #expect(stats.observedSeconds == 40)
        #expect(stats.hasGaps)
        #expect(stats.peakCentiwatts == 300)
    }
}

extension ChargeHistoryTests {
    @Test func interruptionBreaksNextReadingAndResetClosesWithoutSnapshot() {
        let connection = UUID()
        let now = Date(timeIntervalSince1970: 1000)
        var engine = HistorySegmenter()
        let input = HistoryPortInput(port: .c1, connectionID: connection, device: nil, switchedOn: true, powerCenti: 100, threshold: 20)
        let opened = engine.receive(charger: "synthetic-charger", at: now, gapLimit: 120, ports: [input])
        guard case let .open(id, _, _, _, _, _, _, _, _, _) = opened.first else { Issue.record("missing open"); return }
        #expect(engine.interrupt() == [.interrupt(id)])
        let next = engine.receive(charger: "synthetic-charger", at: now.addingTimeInterval(5), gapLimit: 120, ports: [input])
        #expect(next == [.append(id, HistoryReading(at: now.addingTimeInterval(5), powerCenti: 100, gapLimit: 120, afterBreak: true))])
        #expect(engine.reset() == [.close(id, .monitoringReset)])
    }
}

extension ChargeHistoryTests {
    @Test func gapMarksBothEdgesAndRolloverCarriesCountedPredecessor() {
        let connection = UUID(), now = Date(timeIntervalSince1970: 1000)
        let input = HistoryPortInput(port: .c1, connectionID: connection, device: nil, switchedOn: true, powerCenti: 100, threshold: 20)
        var gapEngine = HistorySegmenter()
        let first = gapEngine.receive(charger: "synthetic-charger", at: now, gapLimit: 120, ports: [input])
        guard case let .open(old, _, _, _, _, _, _, _, _, _) = first.first else { Issue.record("missing open"); return }
        let split = gapEngine.receive(charger: "synthetic-charger", at: now.addingTimeInterval(601), gapLimit: 120, ports: [input])
        #expect(split.prefix(2) == [.interrupt(old), .close(old, .gap)])
        guard case let .open(_, _, _, _, _, _, _, _, predecessor, leadingBreak) = split.last else { Issue.record("missing split"); return }
        #expect(predecessor == nil && leadingBreak)
        var limited = HistorySegmenter(readingCap: PortID.allCases.count)
        _ = limited.receive(charger: "synthetic-charger", at: now, gapLimit: 120, ports: [input])
        let rollover = limited.receive(charger: "synthetic-charger", at: now.addingTimeInterval(10), gapLimit: 120, ports: [input])
        guard case let .open(_, _, _, _, _, _, _, _, predecessorPoint, broken) = rollover.last else { Issue.record("missing rollover"); return }
        #expect(predecessorPoint?.at == now && !broken)
    }
}

extension ChargeHistoryTests {
    @Test func weightedPercentilesAndBandsRespectSignedValuesAndPrecedence() {
        let base = Date(timeIntervalSince1970: 1000)
        let readings = [
            HistoryReading(at: base, powerCenti: -100, gapLimit: 1000, afterBreak: false),
            HistoryReading(at: base.addingTimeInterval(100), powerCenti: -100, gapLimit: 1000, afterBreak: false),
            HistoryReading(at: base.addingTimeInterval(200), powerCenti: 300, gapLimit: 1000, afterBreak: false),
            HistoryReading(at: base.addingTimeInterval(400), powerCenti: 300, gapLimit: 1000, afterBreak: false),
            HistoryReading(at: base.addingTimeInterval(500), powerCenti: 300, gapLimit: 1000, afterBreak: false)
        ]
        let stats = HistoryStats.compute(readings: readings, threshold: 300, leadingBreak: false, trailingBreak: false)
        #expect(stats.energyCentiwattSeconds == 90000)
        #expect(stats.p25 == 100 && stats.p50 == 300 && stats.p75 == 300)
        #expect(stats.holdingSeconds == 500 && stats.fullSpeedSeconds == 0 && stats.meetsMinimums)
    }
}

extension ChargeHistoryTests {
    @Test func tiesSuppressOnlyAppendAndBackwardsClockSplits() {
        let now = Date(timeIntervalSince1970: 1000), firstConnection = UUID(), secondConnection = UUID()
        func input(_ connection: UUID) -> HistoryPortInput { HistoryPortInput(port: .c1, connectionID: connection, device: nil, switchedOn: true, powerCenti: -25, threshold: 20) }
        var engine = HistorySegmenter()
        let first = engine.receive(charger: "synthetic-charger", at: now, gapLimit: 1200, ports: [input(firstConnection)])
        guard case let .open(old, _, _, _, _, _, point, _, _, _) = first.first else { Issue.record("missing open"); return }
        #expect(point.powerCenti == -25)
        #expect(engine.receive(charger: "synthetic-charger", at: now, gapLimit: 1200, ports: [input(firstConnection)]).isEmpty)
        let swap = engine.receive(charger: "synthetic-charger", at: now, gapLimit: 1200, ports: [input(secondConnection)])
        #expect(swap.first == .close(old, .unplugged))
        guard case let .open(current, _, _, _, _, _, _, _, _, _) = swap.last else { Issue.record("missing replacement"); return }
        let back = engine.receive(charger: "synthetic-charger", at: now.addingTimeInterval(-1), gapLimit: 1200, ports: [input(secondConnection)])
        #expect(back.prefix(2) == [.interrupt(current), .close(current, .gap)])
        guard case let .open(_, _, _, _, _, _, _, _, _, leading) = back.last else { Issue.record("missing split"); return }
        #expect(leading)
    }
    @Test func longestPollingGapBoundaryStaysInSegment() {
        let now = Date(timeIntervalSince1970: 1000), connection = UUID()
        let input = HistoryPortInput(port: .c1, connectionID: connection, device: nil, switchedOn: true, powerCenti: 100, threshold: 20)
        let gap = PollPolicy.maxReadingGap(closed: .m5)
        var engine = HistorySegmenter()
        _ = engine.receive(charger: "synthetic-charger", at: now, gapLimit: gap, ports: [input])
        let boundary = engine.receive(charger: "synthetic-charger", at: now.addingTimeInterval(gap), gapLimit: gap, ports: [input])
        guard case .append = boundary.first else { Issue.record("boundary must append"); return }
        let beyond = engine.receive(charger: "synthetic-charger", at: now.addingTimeInterval(gap * 2 + 1), gapLimit: gap, ports: [input])
        #expect(beyond.contains { if case .close(_, .gap) = $0 { true } else { false } })
    }
}

extension ChargeHistoryTests {
    @Test func shortSwitchOffMarksAnExplicitBreak() {
        let at = Date(timeIntervalSince1970: 1000), connection = UUID()
        func input(_ on: Bool) -> HistoryPortInput { HistoryPortInput(port: .c1, connectionID: connection, device: nil, switchedOn: on, powerCenti: 100, threshold: 20) }
        var engine = HistorySegmenter()
        let opened = engine.receive(charger: "synthetic-charger", at: at, gapLimit: 120, ports: [input(true)])
        guard case let .open(id, _, _, _, _, _, _, _, _, _) = opened.first else { Issue.record("missing open"); return }
        #expect(engine.receive(charger: "synthetic-charger", at: at.addingTimeInterval(1), gapLimit: 120, ports: [input(false)]) == [.interrupt(id)])
        let resumed = engine.receive(charger: "synthetic-charger", at: at.addingTimeInterval(2), gapLimit: 120, ports: [input(true)])
        guard case let .append(_, reading) = resumed.first else { Issue.record("missing append"); return }
        #expect(reading.afterBreak)
    }
}

extension ChargeHistoryTests {
    @Test func statsRequireBothCountAndObservedDurationAndRoundTiesAwayFromZero() {
        let base = Date(timeIntervalSince1970: 1000)
        func point(_ seconds: Double, _ power: Int) -> HistoryReading { HistoryReading(at: base.addingTimeInterval(seconds), powerCenti: power, gapLimit: 1000, afterBreak: false) }
        let tooFew = HistoryStats.compute(readings: [point(0, 0), point(100, 1), point(200, 0), point(300, 1)], threshold: 0, leadingBreak: false, trailingBreak: false)
        let tooShort = HistoryStats.compute(readings: [point(0, -1), point(10, 0), point(20, -1), point(30, 0), point(40, -1)], threshold: 0, leadingBreak: false, trailingBreak: false)
        #expect(!tooFew.meetsMinimums && !tooShort.meetsMinimums)
        #expect(tooFew.p50 == 1 && tooShort.p50 == -1)
    }
}

extension ChargeHistoryTests {
    @Test func excludedRolloverIntervalMarksBothEdges() {
        let at = Date(timeIntervalSince1970: 1000), connection = UUID()
        let input = HistoryPortInput(port: .c1, connectionID: connection, device: nil, switchedOn: true, powerCenti: 100, threshold: 20)
        var engine = HistorySegmenter(readingCap: PortID.allCases.count)
        let opened = engine.receive(charger: "synthetic-charger", at: at, gapLimit: 1, ports: [input])
        guard case let .open(id, _, _, _, _, _, _, _, _, _) = opened.first else { Issue.record("missing open"); return }
        let rollover = engine.receive(charger: "synthetic-charger", at: at.addingTimeInterval(2), gapLimit: 1, ports: [input])
        #expect(rollover.prefix(2) == [.interrupt(id), .close(id, .readingLimit)])
        guard case let .open(_, _, _, _, _, _, _, _, predecessor, leadingBreak) = rollover.last else { Issue.record("missing rollover"); return }
        #expect(predecessor == nil && leadingBreak)
    }
}

private struct SwapTrace {
    let base = Date(timeIntervalSinceReferenceDate: 1000)
    let key = DeviceKey(vendorID: 0xFFFF, productID: 0xFFFF)
    var connection = UUID()
    var engine = HistorySegmenter()

    @discardableResult
    mutating func point(_ second: Double, _ power: Int, known: Bool = false, gap: Double = 300,
                        port: PortID = .c1, on: Bool = true) -> [HistoryAction] {
        let input = HistoryPortInput(port: port, connectionID: connection, device: known ? key : nil,
                                     switchedOn: on, powerCenti: power, threshold: known ? 90 : 20)
        return engine.receive(charger: "synthetic-charger", at: base.addingTimeInterval(second), gapLimit: gap, ports: [input])
    }
}

extension ChargeHistoryTests {
    @Test func firstIdentityAtPowerStepBeatsRolloverAndKeepsTrackerConnection() {
        var trace = SwapTrace(engine: HistorySegmenter(readingCap: PortID.allCases.count * 3))
        guard case let .open(id, _, _, _, _, _, _, _, _, _) = trace.point(0, 0).first else { Issue.record(); return }
        trace.point(5, 50, gap: 5)
        trace.point(300, 50, gap: 295)
        let actions = trace.point(305, 1000, known: true, gap: 5)
        guard case let .open(next, _, _, _, _, _, _, _, _, _) = actions.last else { Issue.record(); return }
        let high = HistoryReading(at: trace.base.addingTimeInterval(305), powerCenti: 1000, gapLimit: 5, afterBreak: false)
        #expect(next != id)
        #expect(actions == [.close(id, .suspectedSwap),
                            .open(next, "synthetic-charger", .c1, trace.connection, trace.key, 90, high, nil, nil, false)])
        let appended = trace.point(310, 1200, known: true)
        #expect(appended == [.append(next, HistoryReading(at: trace.base.addingTimeInterval(310), powerCenti: 1200, gapLimit: 300, afterBreak: false))])
    }

    @Test(arguments: [0, 1000], [true, false])
    func duplicateBreaksEvidenceEvenWhenItIdentifies(_ power: Int, _ known: Bool) {
        var trace = SwapTrace()
        guard case let .open(id, _, _, _, _, _, _, _, _, _) = trace.point(0, 10).first else { Issue.record(); return }
        trace.point(300, 10)
        let duplicate = trace.point(300, power, known: known)
        #expect(duplicate == (known ? [.identify(id, trace.key)] : []))
        trace.point(600, 10, known: known) // The discarded point cannot start a new run.
        let high = trace.point(601, 1000, known: true)
        let reading = HistoryReading(at: trace.base.addingTimeInterval(601), powerCenti: 1000, gapLimit: 300, afterBreak: false)
        #expect(high == (known ? [] : [HistoryAction.identify(id, trace.key)]) + [.append(id, reading)])
    }

    @Test(arguments: ["short", "negative", "above", "below", "ramp", "early", "known", "late",
                      "sparse", "highGap", "switch", "interruption", "reset", "clock", "connection", "usbA"])
    func ambiguousStepDoesNotSplit(_ scenario: String) {
        var trace = SwapTrace()
        let port: PortID = scenario == "usbA" ? .a1 : .c1
        trace.point(0, 50, known: scenario == "known", port: port)
        trace.point(150, scenario == "negative" ? -1 : scenario == "above" ? 51 : 10,
                    known: scenario == "early", gap: scenario == "sparse" ? 149 : 150, port: port)
        trace.point(scenario == "short" ? 299 : 300, 50, port: port)
        switch scenario {
        case "ramp": trace.point(301, 500)
        case "late":
            let missing = trace.point(301, 1000)
            guard case .append = missing.first else { Issue.record(); return }
        case "switch": trace.point(301, 0, on: false)
        case "interruption": _ = trace.engine.interrupt()
        case "reset": _ = trace.engine.reset()
        case "clock": trace.point(299, 10)
        case "connection": trace.connection = UUID()
        default: break
        }
        let actions = trace.point(305, scenario == "below" ? 999 : 1000, known: true,
                                  gap: scenario == "highGap" ? 4 : 300, port: port)
        #expect(!actions.contains { if case .close(_, .suspectedSwap) = $0 { true } else { false } })
        if !["reset", "connection", "early", "known"].contains(scenario) {
            guard case .identify = actions.first, case .append = actions.last else { Issue.record(); return }
        }
    }

    @Test func freshLowAfterGapSeedsOnlyItsOwnPort() {
        var trace = SwapTrace()
        trace.point(0, 50)
        trace.point(200, 0, gap: 100)
        trace.point(200, 0, port: .c2)
        trace.point(500, 50)
        trace.point(500, 51, port: .c2)
        let other = trace.point(501, 1100, known: true, port: .c2)
        guard case .identify = other.first else { Issue.record(); return }
        let split = trace.point(501, 1100, known: true)
        guard case .close(_, .suspectedSwap) = split.first else { Issue.record(); return }
    }
}
