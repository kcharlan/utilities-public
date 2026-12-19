import SwiftUI
import AppKit
import BrewVersionCore

func copyText(_ value: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string) }
func packageCommand(_ listing: Listing, installed: InstalledVersion?) -> String {
    if installed?.needsReinstall(for: listing) == true { return "brew reinstall --cask " + listing.name.rawValue }
    return "brew \(installed == nil ? "install" : "upgrade") " + (listing.kind == .cask ? "--cask " : "") + listing.name.rawValue
}
func statusText(_ listing: Listing, installed: InstalledVersion?, announced: Bool = false) -> String {
    let display = VersionPresentation(listing, previous: installed?.version)
    let installedText = display.old.map { "You have \($0)" } ?? "Installed"
    if announced { return installed == nil ? "Not installed · not in brew yet" : "\(installedText) · not in brew yet" }
    return switch updateStatus(listing: listing, installed: installed) {
    case .upToDate, .ahead: "Installed"
    case .updateAvailable: installedText
    case .notInstalled: "Not installed"
    case .unversioned: "Updates itself"
    }
}
struct PackageUpgradeControl {
    let enabled: Bool
    let action: () -> Void
    func perform() { if enabled { action() } }
}

/// Shared columns and controls for watches, updates, results and suggestions.
struct PackageRow: View {
    let name: PackageName
    let kind: PackageKind?
    var listing: Listing?
    var installed: InstalledVersion?
    var previousVersion: String?
    var amber = false
    var announced = false
    var error: String?
    var compact = false
    var suggestionInstalled = false
    var selected = false
    var watched: Bool? = nil
    var canSave = true
    var canRemove = true
    var watch: (() -> Void)?
    var skip: (() -> Void)?
    var remove: (() -> Void)?
    var upgrade: (() -> Void)? = nil
    var upgradeEnabled = true
    var upgradeResult: String? = nil
    var upgradeFailed = false
    @State private var hovering = false
    var title: String { name.shortName }
    var tapLabel: String? { name.tap?.description }
    var accessibilityName: String { name.rawValue }
    var upgradeControl: PackageUpgradeControl? { upgrade.map { PackageUpgradeControl(enabled: upgradeEnabled, action: $0) } }
    private var actionsVisible: Bool { hovering || selected }
    var reinstall: Bool { listing.map { installed?.needsReinstall(for: $0) == true } ?? false }
    private var actionTitle: String { reinstall ? "Reinstall" : "Upgrade" }
    private var commandTitle: String { reinstall ? "Copy reinstall command" : installed == nil ? "Copy install command" : "Copy upgrade command" }
    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Circle().fill(amber ? Color(nsColor: .systemOrange) : .clear).overlay(Circle().strokeBorder(announced ? Color.secondary : .clear, lineWidth: 1)).frame(width: 7, height: 7).padding(.top, 5).accessibilityHidden(true)
            Image(systemName: kind == .cask ? "macwindow" : "terminal").foregroundStyle(.secondary)
                .frame(width: 15).padding(.top, 2).accessibilityLabel(kind?.rawValue ?? "Package")
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        .help(name.rawValue).accessibilityLabel(accessibilityName).layoutPriority(1)
                    if let tapLabel { Text(tapLabel).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(name.rawValue) }
                    Spacer(minLength: 2)
                    if !compact, let listing {
                        let display = VersionPresentation(listing, previous: (amber || announced) ? installed?.version ?? previousVersion : nil)
                        HStack(spacing: 3) {
                            if (amber || announced), let old = display.old {
                                Text(old).foregroundStyle(.secondary)
                                Text("→").foregroundStyle(.secondary)
                            }
                            Text(display.available).fontWeight(amber ? .semibold : .regular)
                                .foregroundStyle(amber ? Color(nsColor: .systemOrange) : (announced ? Color.secondary : Color.primary))
                        }.font(.system(size: 11)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                            .help(display.detail)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(display.detail)
                    }
                }
                HStack(alignment: .top, spacing: 4) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let upgradeResult { Text(upgradeResult).foregroundStyle(upgradeFailed ? Color.red : Color.secondary).fixedSize(horizontal: false, vertical: true) }
                        else if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                        else if compact { Text((kind?.rawValue ?? "Package") + (suggestionInstalled ? " · Installed" : "")).foregroundStyle(.secondary) }
                        else if let listing { Text(statusText(listing, installed: installed, announced: announced)).foregroundStyle(.secondary) }
                        if reinstall && !compact {
                            Text("App is older than Homebrew’s record.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if let note = installedSourceNote(installed), !compact { Text(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }.font(.system(size: 11)).frame(maxWidth: .infinity, alignment: .leading)
                    if reinstall, let control = upgradeControl {
                        Button(actionTitle, action: control.perform).controlSize(.small).disabled(!control.enabled)
                            .help("Reinstall this app in Terminal. Homebrew may quit and replace it.")
                    }
                    if let watched {
                        if watched { Label("Watching", systemImage: "checkmark").font(.system(size: 11)).foregroundStyle(.secondary) }
                        else if let watch { Button("Watch", action: watch).buttonStyle(.bordered).controlSize(.small).buttonBorderShape(.capsule).clipShape(Capsule()).contentShape(Capsule()).disabled(!canSave) }
                    } else if !compact {
                        HStack(spacing: 8) {
                            if !reinstall, let control = upgradeControl { Button(actionTitle, action: control.perform).disabled(!control.enabled) }
                            if let listing, amber {
                                Button { copyText(packageCommand(listing, installed: installed)) } label: { Image(systemName: "doc.on.doc") }
                                    .help(commandTitle).accessibilityLabel(commandTitle)
                            }
                            if (amber || announced), let skip { Button(action: skip) { Image(systemName: "forward.end") }.help("Skip this version").accessibilityLabel("Skip this version").disabled(!canSave) }
                            if remove != nil {
                                Menu { actions } label: { Image(systemName: "ellipsis") }
                                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                    .help("Actions for \(name.rawValue)").accessibilityLabel("Actions for \(name.rawValue)")
                            }
                        }.buttonStyle(.borderless).font(.system(size: 11))
                            .opacity(actionsVisible ? 1 : 0).allowsHitTesting(actionsVisible).accessibilityHidden(!actionsVisible)
                    }
                }
            }
        }.padding(.vertical, 6).padding(.horizontal, 8)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(selected ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.quaternary))
                    .opacity(actionsVisible ? 1 : 0)
            }
            .contentShape(RoundedRectangle(cornerRadius: 6)).onHover { hovering = $0 }.contextMenu { actions }
    }
    @ViewBuilder private var actions: some View {
        if let control = upgradeControl { Button(actionTitle, action: control.perform).disabled(!control.enabled) }
        if let listing {
            if !announced { Button(commandTitle) { copyText(packageCommand(listing, installed: installed)) } }
            if let homepage = listing.homepage, HomepageAction.isAvailable(homepage) { Button("Open homepage") { HomepageAction().open(homepage) } }
            if (amber || announced), let skip { Button("Skip this version", action: skip).disabled(!canSave) }
        }
        if let remove { Button("Stop watching \(name.rawValue)", action: remove).disabled(!canSave || !canRemove) }
    }
}

struct WatchRowView: View {
    let entry: WatchEntry
    let controller: WatchController
    var canRemove = true
    var selected = false
    let remove: () -> Void
    private var upgradeID: PackageID? { (entry.kind ?? entry.lastListing?.kind).map { PackageID(kind: $0, name: entry.name) } }
    var showsUpgrade: Bool {
        guard controller.upgradeAvailable, !controller.brewBusy, let id = upgradeID,
              !(controller.upgradeRun.map { $0.phase != .finished } ?? false) else { return false }
        return (controller.upgradeTargets + controller.reinstallTargets).contains { $0.kind == id.kind && $0.name == id.name }
    }
    var upgradeAction: (() -> Void)? {
        guard showsUpgrade, let id = upgradeID else { return nil }
        let repair = entry.lastListing.map { entry.installed?.needsReinstall(for: $0) == true } ?? false
        return { Task { await controller.upgrade(repair ? .reinstall(id) : .package(id)) } }
    }
    var packageRow: PackageRow {
        let id = upgradeID
        return PackageRow(name: entry.name, kind: entry.kind, listing: entry.lastListing, installed: entry.installed,
                   previousVersion: entry.lastSeenRelease?.displayVersion, amber: entry.isAmber, announced: entry.isAnnounced, error: entry.lastError,
                   selected: selected, canSave: controller.canSave, canRemove: canRemove,
                   skip: { controller.skip(entry.name) }, remove: remove,
                   upgrade: upgradeAction,
                   upgradeEnabled: controller.canStartUpgrade, upgradeResult: id.flatMap { upgradeRowText(controller.upgradeRun, id: $0) },
                   upgradeFailed: id.map { upgradeRowFailed(controller.upgradeRun, id: $0) } ?? false)
    }
    var body: some View { packageRow }
}

/// Explicit intrinsic height avoids a zero viewport in an AppKit host. The
/// measurement then hugs short content while keeping large lists scrollable.
struct ContentSizedScroll<Content: View>: View {
    /// The popover's own side margin. The scroll view extends into it so the
    /// scroll bar travels in empty space instead of over counts and chevrons,
    /// while the content keeps its alignment with the rest of the popover.
    static var scrollerGutter: CGFloat { 12 }
    var maximum: CGFloat = 390
    var initial: CGFloat = 120
    @ViewBuilder var content: () -> Content
    @State private var measured: CGFloat?
    var body: some View {
        ScrollView {
            content().frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { geometry in Color.clear.preference(key: ContentHeight.self, value: geometry.size.height) })
                .padding(.trailing, Self.scrollerGutter)
        }.padding(.trailing, -Self.scrollerGutter)
            .frame(height: min(maximum, max(1, measured ?? initial)))
            .onPreferenceChange(ContentHeight.self) { measured = $0 }
    }
}

/// A section header that stays at the top of its list while rows scroll
/// beneath it. Its background is the panel's own behind-window material, so
/// rows disappear under it without the header looking like a separate bar.
struct PinnedSectionHeader<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        content().frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .background(PopoverMaterial())
    }
}

struct PopoverMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
private struct ContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
