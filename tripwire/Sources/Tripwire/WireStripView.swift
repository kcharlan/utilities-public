import SwiftUI
import TripwireCore

struct WireStripView: View {
  let model: PagesModel
  func accessibilityLabel(for page: PageRecord) -> String {
    ActivityCopy.accessibilityLabel(for: page, activity: model.activity, now: Date())
  }
  var ordered: [PageRecord] { model.pages.sorted { let a = PagePresentation($0).group, b = PagePresentation($1).group; return a == b ? $0.id < $1.id : a < b } }
  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      let step = width / CGFloat(max(ordered.count, 1))
      Path { path in
        path.move(to: CGPoint(x: 0, y: 22))
        for (index, page) in ordered.enumerated() {
          let x = (CGFloat(index) + 0.5) * step
          if page.openChange != nil {
            let span = min(26, step / 3)
            path.addLine(to: CGPoint(x: x - span, y: 22))
            path.addLine(to: CGPoint(x: x, y: 42))
            path.addLine(to: CGPoint(x: x + span, y: 22))
          } else { path.addLine(to: CGPoint(x: x, y: 22)) }
        }
        path.addLine(to: CGPoint(x: width, y: 22))
      }.stroke(Theme.wire, lineWidth: 1)
      HStack(alignment: .top, spacing: 0) {
        ForEach(ordered) { page in
          Button { model.selection = page.id } label: {
            VStack(spacing: 0) {
              StatusMark(page: page)
                .overlay {
                  // The page being checked: a dashed ring around its mark.
                  if model.activity.isChecking(page.id) {
                    Circle().stroke(Theme.wire, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])).frame(width: 24, height: 24)
                  }
                }
                .frame(height: 44, alignment: page.openChange == nil ? .center : .bottom)
              if ordered.count <= 12 { Text(page.name).font(.caption).lineLimit(2).multilineTextAlignment(.center).padding(.top, 8) }
            }.frame(maxWidth: .infinity)
          }.buttonStyle(.plain).accessibilityLabel(accessibilityLabel(for: page))
        }
      }
    }.frame(height: ordered.count <= 12 ? 90 : 54)
  }
}
