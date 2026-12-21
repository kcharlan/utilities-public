import Charts
import SwiftUI
import PrimeMonitorCore

/// Shared gap-aware curve for the history window and compact port panel.
struct HistoryCurveView: View {
    let preview: HistoryCurvePreview
    let capture: HistoryCapture
    var height: CGFloat = 120
    var showPreviewLabel = true
    var cut: Date?
    var choose: ((Date) -> Void)?
    var visibleEdges: [Date] {
        var dates: [Date] = []
        if capture.leadingBreak && (choose == nil || preview.segments.first?.first?.at == capture.started) { dates.append(capture.started) }
        if capture.trailingBreak && (choose == nil || preview.segments.last?.last?.at == capture.lastSample) { dates.append(capture.lastSample) }
        return dates
    }
    var body: some View {
        VStack(alignment: .leading) {
            if preview.omittedPrefix && showPreviewLabel { Text("Recent curve preview").font(.caption).foregroundStyle(.secondary) }
            Chart {
                if let cut {
                    RuleMark(x: .value("Later session starts", cut)).foregroundStyle(Color.primary).lineStyle(StrokeStyle(lineWidth: 2))
                }
                ForEach(Array(preview.segments.enumerated()), id: \.offset) { index, segment in
                    ForEach(segment, id: \.at) { point in
                        if segment.count == 1 { PointMark(x: .value("Time", point.at), y: .value("Power", Double(point.powerCenti) / 100)) }
                        else { LineMark(x: .value("Time", point.at), y: .value("Power", Double(point.powerCenti) / 100), series: .value("Segment", index)) }
                    }
                }
            }.chartYAxisLabel("W").foregroundStyle(Color.accentColor).frame(height: height)
                .chartYAxis {
                    if height < 100 { AxisMarks(values: .automatic(desiredCount: 3)) }
                    else { AxisMarks() }
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        if let anchor = proxy.plotFrame {
                            let frame = geometry[anchor]
                            Canvas { context, _ in
                                for (earlier, later) in zip(preview.segments, preview.segments.dropFirst()) {
                                    guard let start = earlier.last?.at, let end = later.first?.at,
                                          let x1 = proxy.position(forX: start), let x2 = proxy.position(forX: end) else { continue }
                                    let rect = CGRect(x: frame.minX + x1, y: frame.minY, width: max(1, x2 - x1), height: frame.height)
                                    var gapContext = context; gapContext.clip(to: Path(rect))
                                    var hatch = Path()
                                    for x in stride(from: rect.minX - frame.height, through: rect.maxX, by: 8) {
                                        hatch.move(to: CGPoint(x: x, y: rect.maxY)); hatch.addLine(to: CGPoint(x: x + frame.height, y: rect.minY))
                                    }
                                    gapContext.stroke(hatch, with: .color(.secondary.opacity(0.45)), lineWidth: 0.7)
                                }
                                for date in visibleEdges {
                                    guard let x = proxy.position(forX: date) else { continue }
                                    let point = CGPoint(x: frame.minX + x, y: frame.minY + frame.height / 2)
                                    context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)), with: .color(.primary))
                                }
                            }.allowsHitTesting(false)
                            if let choose {
                                Color.clear.contentShape(Rectangle()).onTapGesture { location in
                                    guard frame.contains(location),
                                          let date: Date = proxy.value(atX: location.x - frame.minX) else { return }
                                    choose(date)
                                }
                            }
                        }
                    }
                }
            if preview.segments.count > 1 { Text("Hatching: readings interrupted").font(.caption).foregroundStyle(.secondary) }
            if !visibleEdges.isEmpty { Text("Dot: uncovered edge").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// Counted-time band geometry and labels shared by both history surfaces.
struct HistoryBandsView: View {
    let stats: HistoryStats
    var bands: [(label: String, seconds: TimeInterval, color: Color)] {
        [("Full speed", stats.fullSpeedSeconds, .accentColor),
         ("Tapering", stats.taperingSeconds, .accentColor.opacity(0.4)),
         ("Holding full", stats.holdingSeconds, .green)]
    }
    var legend: String {
        bands.map { "\($0.label): \(DisplayFormatter.shortDuration(seconds: $0.seconds))" }.joined(separator: " · ")
    }
    var spokenSummary: String {
        bands.map { "\($0.label) \(DisplayFormatter.shortDuration(seconds: $0.seconds))" }.joined(separator: ", ")
    }

    var body: some View {
        if stats.meetsMinimums {
            if stats.observedSeconds > 0 {
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        ForEach(bands, id: \.label) { band in
                            band.color.frame(width: geometry.size.width * band.seconds / stats.observedSeconds)
                        }
                    }
                }.frame(height: 7).accessibilityHidden(true)
            }
            Text(legend)
        }
    }
}
