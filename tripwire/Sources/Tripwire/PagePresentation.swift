import Foundation
import TripwireCore

struct PagePresentation {
  enum OverviewKind { case change, warning, quiet }
  let page: PageRecord
  init(_ page: PageRecord) { self.page = page }
  var hasSecondaryFailure: Bool { (page.status == .changed || page.status == .paused) && page.consecutiveFailures > 0 }
  var overviewKind: OverviewKind {
    if page.openChange != nil { return .change }
    if !page.paused && page.auth.episode != nil { return .warning }
    if !page.paused && page.consecutiveFailures > 0 && !page.failureAcknowledged { return .warning }
    return .quiet
  }
  static func openLinkLabel(_ destination: String) -> String { "Open link, \(destination)" }
  var pendingDescription: String? {
    let count = page.pendingLinks.count
    return count == 0 ? nil : "\(count) \(count == 1 ? "link" : "links") awaiting confirmation"
  }
  var accessibilityLabel: String {
    let primary = Copy.statusSentence(for: page, relativeTime: "recently")
    return [page.name, primary, pendingDescription, Copy.authWarning(page), hasSecondaryFailure ? Copy.failureDetail(for: page) : nil].compactMap { $0 }.joined(separator: ", ")
  }
}
