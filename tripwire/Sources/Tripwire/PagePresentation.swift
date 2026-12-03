import Foundation
import TripwireCore

struct PagePresentation {
  enum OverviewKind { case change, warning, quiet }
  let page: PageRecord
  init(_ page: PageRecord) { self.page = page }
  var hasSecondaryFailure: Bool { (page.status == .changed || page.status == .paused) && page.consecutiveFailures > 0 }
  var overviewKind: OverviewKind {
    if page.openChange != nil { return .change }
    if !page.paused && page.consecutiveFailures > 0 && !page.failureAcknowledged { return .warning }
    return .quiet
  }
  var accessibilityLabel: String {
    let primary = Copy.statusSentence(for: page, relativeTime: "recently")
    return [page.name, primary, hasSecondaryFailure ? Copy.failureDetail(for: page) : nil].compactMap { $0 }.joined(separator: ", ")
  }
  var group: Int {
    switch page.status {
    case .changed: 0
    case .couldntCheck, .refused: 1
    case .watching, .starting: 2
    case .paused: 3
    }
  }
}
