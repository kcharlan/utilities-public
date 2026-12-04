import SwiftUI
import TripwireCore

/// The only animated indicator: a ring that spins while a check runs, static under Reduce Motion.
struct ActivityRing: View {
  var size: CGFloat = 11
  let label: String
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var spinning = false
  var body: some View {
    ZStack {
      Circle().stroke(Theme.line, lineWidth: 2)
      Circle().trim(from: 0, to: 0.3).stroke(Theme.wire, style: StrokeStyle(lineWidth: 2, lineCap: .round))
        .rotationEffect(.degrees(reduceMotion ? 0 : spinning ? 360 : 0))
        .animation(reduceMotion ? nil : .linear(duration: 1).repeatForever(autoreverses: false), value: spinning)
    }
    .frame(width: size, height: size)
    .onAppear { spinning = !reduceMotion }
    .onChange(of: reduceMotion) { spinning = !reduceMotion }
    .accessibilityElement()
    .accessibilityLabel(label)
  }
}

/// The always-visible line naming the check in progress or the next scheduled check.
struct CheckStatusLine: View {
  let model: PagesModel
  let now: Date
  var text: String {
    ActivityCopy.statusLine(
      current: model.activity.current, nextWake: model.nextWake,
      hasScheduledPages: model.pages.contains { !$0.paused }, now: now, paused: model.checksPaused)
  }
  var body: some View {
    HStack(spacing: 6) {
      if model.activity.current != nil { ActivityRing(label: text).accessibilityHidden(true) }
      Text(text).font(.callout).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
    }.accessibilityElement(children: .combine).accessibilityLabel(text)
  }
}

/// The slim bar across the bottom of the main window.
struct MainFooter: View {
  let model: PagesModel
  let now: Date
  var finished: String { ActivityCopy.footerFinished(model.activity.lastFinished, now: now) }
  var body: some View {
    HStack {
      Text(AppVersion.text())
      Spacer()
      Text(finished).lineLimit(1).truncationMode(.middle)
    }
    .font(.caption).foregroundStyle(Theme.dim)
    .padding(.horizontal, 12).padding(.vertical, 5)
    .background(Theme.side)
  }
}

/// The status sentence for a page in the overview and detail view, including check activity.
struct PageStatusText: View {
  let model: PagesModel
  let page: PageRecord
  let relativeTime: String
  let now: Date
  var alignment: HorizontalAlignment = .leading
  /// Shown in place of the status sentence when no check activity applies, such as a failure detail.
  var idleText: String? = nil
  var body: some View {
    let status = idleText ?? Copy.statusSentence(for: page, relativeTime: relativeTime)
    VStack(alignment: alignment, spacing: 2) {
      if let current = model.activity.current, current.pageID == page.id {
        HStack(spacing: 6) {
          ActivityRing(label: ActivityCopy.checkingSentence(current.stage)).accessibilityHidden(true)
          Text(ActivityCopy.checkingSentence(current.stage))
        }.accessibilityElement(children: .combine)
        Text(ActivityCopy.lastResult(status)).font(.caption).foregroundStyle(Theme.dim)
      } else if let confirming = ActivityCopy.confirming(page, now: now) {
        Text(confirming).foregroundStyle(Theme.warning)
      } else {
        Text(status)
      }
    }
  }
}
