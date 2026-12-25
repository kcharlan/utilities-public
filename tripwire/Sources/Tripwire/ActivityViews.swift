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
    if model.sessionPaused { return ActivityCopy.signInPause }
    return ActivityCopy.statusLine(
      checks: model.activity.checks, queued: model.activity.queued, nextWake: model.nextWake,
      hasScheduledPages: model.pages.contains { !$0.paused }, now: now, paused: model.checksPaused)
  }
  var body: some View {
    HStack(spacing: 6) {
      if !model.activity.checks.isEmpty { ActivityRing(label: text).accessibilityHidden(true) }
      Text(text).font(.callout).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
      if model.sessionPaused && !model.sessionBusy {
        Button("Close browsers and resume") { model.closeBrowsers?() }
      }
    }.accessibilityElement(children: .contain)
  }
}

struct MemoryChip: View {
  let model: PagesModel
  @State private var showing = false
  var body: some View {
    Group {
      if let text = ActivityCopy.memoryChip(model.memory),
        let headline = ActivityCopy.memoryHeadline(model.memory, limit: model.checksAtOnce),
        let detail = ActivityCopy.memoryDetail(model.memory, limit: model.checksAtOnce) {
        let slowed = { if case .slowed = model.memory { true } else { false } }()
        Button { showing.toggle() } label: {
          Label { Text(text).foregroundStyle(slowed ? Theme.ink : Theme.dim) } icon: {
            Image(systemName: "memorychip").foregroundStyle(slowed ? Theme.warning : Theme.dim)
          }
            .font(.caption)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(slowed ? Theme.warning.opacity(0.14) : .clear, in: Capsule())
            .overlay { Capsule().stroke(slowed ? .clear : Theme.line) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(text). \(headline) \(detail)")
        .popover(isPresented: $showing) {
          VStack(alignment: .leading, spacing: 8) {
            Text(headline).foregroundStyle(Theme.ink)
            Text(detail).foregroundStyle(Theme.dim)
          }.font(.callout).frame(width: 320, alignment: .leading).padding(14)
        }
      }
    }.onChange(of: model.memory) { if case .normal = model.memory { showing = false } }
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
      MemoryChip(model: model)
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
      if let stage = model.activity.stage(for: page.id) {
        HStack(spacing: 6) {
          ActivityRing(label: ActivityCopy.checkingSentence(stage)).accessibilityHidden(true)
          Text(ActivityCopy.checkingSentence(stage))
        }.accessibilityElement(children: .combine)
        Text(ActivityCopy.lastResult(status)).font(.caption).foregroundStyle(Theme.dim)
      } else if let interruption = model.activity.interruption(for: page, now: now) {
        Text(interruption).foregroundStyle(Theme.warning)
        if page.lastCheckAt != nil {
          Text(ActivityCopy.lastResult(status)).font(.caption).foregroundStyle(Theme.dim)
        }
      } else if let confirming = ActivityCopy.confirming(page, now: now) {
        Text(confirming).foregroundStyle(Theme.warning)
      } else {
        Text(status)
      }
    }
  }
}
