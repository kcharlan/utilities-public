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
