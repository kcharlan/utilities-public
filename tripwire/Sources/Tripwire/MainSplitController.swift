import AppKit
import SwiftUI
import TripwireCore

/// The main window's sidebar and content in an AppKit split view with a draggable divider.
/// The sidebar width is saved in the store and restored, clamped, whenever the view appears.
@MainActor final class MainSplitController: NSSplitViewController {
  static let sidebarMinimum: CGFloat = 180
  static let sidebarMaximum: CGFloat = 420
  static let contentMinimum: CGFloat = 480
  private let store: Store
  private let sidebar: NSViewController
  private let content: NSViewController
  private var restoring = true
  init(store: Store, sidebar: NSViewController, content: NSViewController) {
    self.store = store
    self.sidebar = sidebar
    self.content = content
    super.init(nibName: nil, bundle: nil)
    splitView = ThemedSplitView()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
  static func clamp(_ width: Double) -> CGFloat {
    guard width.isFinite else { return CGFloat(SettingKey<Double>.sidebarWidth.defaultValue) }
    return min(max(CGFloat(width), sidebarMinimum), sidebarMaximum)
  }
  override func viewDidLoad() {
    splitView.isVertical = true
    splitView.dividerStyle = .thin
    let side = NSSplitViewItem(viewController: sidebar)
    side.minimumThickness = Self.sidebarMinimum
    side.maximumThickness = Self.sidebarMaximum
    side.canCollapse = false
    side.holdingPriority = NSLayoutConstraint.Priority(260)
    let main = NSSplitViewItem(viewController: content)
    main.minimumThickness = Self.contentMinimum
    main.canCollapse = false
    addSplitViewItem(side)
    addSplitViewItem(main)
    super.viewDidLoad()
  }
  override func viewWillAppear() {
    super.viewWillAppear()
    restoring = true
    view.needsLayout = true
  }
  override func viewDidLayout() {
    super.viewDidLayout()
    guard restoring, splitView.bounds.width > 0 else { return }
    restoring = false
    setSidebarWidth(savedWidth)
  }
  var savedWidth: CGFloat { Self.clamp((try? store.value(.sidebarWidth)) ?? SettingKey<Double>.sidebarWidth.defaultValue) }
  var sidebarWidth: CGFloat { sidebar.view.frame.width }
  func setSidebarWidth(_ width: CGFloat) {
    splitView.setPosition(Self.clamp(Double(width)), ofDividerAt: 0)
    splitView.layoutSubtreeIfNeeded()
  }
  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)
    guard !restoring, splitView.bounds.width > 0 else { return }
    let width = Double(sidebarWidth.rounded())
    guard width > 0, (try? store.value(.sidebarWidth)) != width else { return }
    try? store.set(.sidebarWidth, width)
  }
}

/// Draws the divider in the theme's line color; the system separator is too bright on the dark palette.
private final class ThemedSplitView: NSSplitView {
  override var dividerColor: NSColor { NSColor(Theme.line) }
}

/// Hosts the split controller in the SwiftUI window content, between the toolbar and footer.
struct MainSplit: NSViewControllerRepresentable {
  let model: PagesModel
  func makeNSViewController(context: Context) -> MainSplitController {
    let sidebar = NSHostingController(rootView: SidebarView(model: model))
    sidebar.sizingOptions = []
    let content = NSHostingController(rootView: MainContent(model: model))
    content.sizingOptions = []
    return MainSplitController(store: model.store, sidebar: sidebar, content: content)
  }
  func updateNSViewController(_ controller: MainSplitController, context: Context) {}
}
