import SwiftUI
import TripwireCore

struct StatusMark: View {
  let page: PageRecord
  var body: some View {
    HStack(spacing: 4) {
      switch page.status {
      case .changed: Image(systemName: "diamond.fill").foregroundStyle(Theme.flag)
      case .couldntCheck, .refused: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
      case .paused: Image(systemName: "pause.rectangle").foregroundStyle(Theme.dim)
      case .starting: Image(systemName: "circle").foregroundStyle(Theme.wire)
      case .watching:
        Image(systemName: page.mode == .any ? "circle.fill" : "circle").foregroundStyle(Theme.wire)
      }
      if Copy.authWarning(page) != nil {
        Image(systemName: "lock.fill").foregroundStyle(Theme.warning)
      }
      if PagePresentation(page).hasSecondaryFailure {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
      }
    }.font(.caption).accessibilityHidden(true)
  }
}
