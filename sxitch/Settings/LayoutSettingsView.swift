import AppKit
import CoreGraphics
import SwiftUI
import UniformTypeIdentifiers

struct LayoutSettingsView: View, SettingsTab {
    static let tabID = "layout"
    static let tabTitle = "Layout"
    static let tabIcon = "rectangle.grid.2x2"

    @AppStorage("layoutStyle") var layoutStyle: String = "grid"
    @AppStorage("windowPosition") var windowPosition: String = Position.default.rawValue
    @AppStorage(WindowPreviewSettings.enabledKey) private var previewsEnabled = false
    @AppStorage(WindowPreviewSettings.sizeKey) private var previewSize = WindowPreviewSize.medium.rawValue

    @AppStorage(SwatchSettings.showHeaderKey) private var swatchShowHeader = true
    @AppStorage(SwatchSettings.orderKey) private var swatchOrder: SwatchOrder = .alphabetical

    private var appState = userState.shared
    @State private var screenRecordingGranted: Bool = CGPreflightScreenCaptureAccess()

    @State private var wallpaperURL: URL?
    @State private var sampleApps: [PreviewSwitchableApp] = []

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
    ]

    var body: some View {
        Form {
            Section {
                LazyVGrid(columns: columns, spacing: 14) {
                    LayoutShowcaseCard(
                        style: "grid", label: "Grid",
                        isSelected: layoutStyle == "grid",
                        apps: sampleApps, wallpaperURL: wallpaperURL
                    ) {
                        layoutStyle = "grid"
                    }
                    LayoutShowcaseCard(
                        style: "list", label: "List",
                        isSelected: layoutStyle == "list",
                        apps: sampleApps, wallpaperURL: wallpaperURL
                    ) {
                        layoutStyle = "list"
                    }
                    LayoutShowcaseCard(
                        style: "circle", label: "Circle",
                        isSelected: layoutStyle == "circle",
                        apps: sampleApps, wallpaperURL: wallpaperURL
                    ) {
                        layoutStyle = "circle"
                    }
                    LayoutShowcaseCard(
                        style: "scrollList", label: "Scrollable List",
                        isSelected: layoutStyle == "scrollList",
                        apps: sampleApps, wallpaperURL: wallpaperURL
                    ) {
                        layoutStyle = "scrollList"
                    }
                    LayoutShowcaseCard(
                        style: LayoutStyle.arc, label: "Arc",
                        isSelected: layoutStyle == LayoutStyle.arc,
                        apps: sampleApps, wallpaperURL: wallpaperURL
                    ) {
                        layoutStyle = LayoutStyle.arc
                    }
                    LayoutShowcaseCard(
                        style: LayoutStyle.swatches, label: "Swatches",
                        isSelected: layoutStyle == LayoutStyle.swatches,
                        apps: sampleApps, wallpaperURL: wallpaperURL
                    ) {
                        layoutStyle = LayoutStyle.swatches
                    }
                }
                .padding(.vertical, 4)
            } header: {
                InfoTipHeader(
                    title: "Layout",
                    tip: "How apps are arranged inside the switcher panel. Previews use real running apps and your desktop wallpaper."
                )
            }

            if layoutStyle == LayoutStyle.swatches {
                swatchesSection
            }

            Section {
                HStack {
                    Text("Window Position")
                    SettingInfoTip(
                        text: "Where the switcher panel appears on screen. Dragging the switcher anywhere sets a Custom position (Pro)."
                    )
                    Spacer()
                    Picker("Window Position", selection: $windowPosition) {
                        // Custom isn't a pickable preset: it exists only while
                        // the drag-set coordinates are live, staying listed so
                        // the current value is visible until it's switched away.
                        if windowPosition == Position.custom.rawValue {
                            Text(Position.custom.displayName).tag(Position.custom.rawValue)
                        }
                        ForEach(
                            Position.allCases.filter { $0 != .custom },
                            id: \.rawValue
                        ) { pos in
                            Text(pos.displayName).tag(pos.rawValue)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: windowPosition) { oldValue, newValue in
                        guard oldValue == Position.custom.rawValue,
                              newValue != Position.custom.rawValue
                        else { return }
                        confirmLeavingCustom(from: oldValue)
                    }
                }
            }

            windowPreviewsSection
        }
        .formStyle(.grouped)
        .onAppear {
            screenRecordingGranted = CGPreflightScreenCaptureAccess()
            loadWallpaper()
            loadSampleApps()
        }
    }

    private var swatchesSection: some View {
        Section {
            Toggle("Show key", isOn: $swatchShowHeader)
            HStack {
                Text("Swatch Order")
                SettingInfoTip(
                    text: "Alphabetical sorts swatches by letter. App Order places them by their first app, following the switcher's own list: the order you set in a custom mode, with pinned apps that aren't running last elsewhere."
                )
                Spacer()
                Picker("Swatch Order", selection: $swatchOrder) {
                    ForEach(SwatchOrder.allCases, id: \.self) { order in
                        Text(order.displayName).tag(order)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        } header: {
            InfoTipHeader(
                title: "Swatches",
                tip: "Apps are grouped by their first letter, with small letters sharing a swatch so there are never more than five. As you type, they regroup by the letter to press next."
            )
        }
    }

    private var canEnablePreviews: Bool {
        appState.isPro && screenRecordingGranted
    }

    private var windowPreviewsSection: some View {
        Section {
            HStack {
                Toggle("Window Previews", isOn: $previewsEnabled)
                    .disabled(!canEnablePreviews)
                SettingInfoTip(
                    text: "Replace app icons with a snapshot of each app's frontmost window, and show window snapshots in the window picker. Applies to the Grid layout only."
                )
                if !appState.isPro {
                    Spacer()
                    Label("Pro", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("Preview Size")
                SettingInfoTip(
                    text: "How large window snapshots are drawn in the grid and the window picker."
                )
                Spacer()
                Picker("Preview Size", selection: $previewSize) {
                    ForEach(WindowPreviewSize.allCases, id: \.rawValue) { size in
                        Text(size.displayName).tag(size.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            .disabled(!canEnablePreviews || !previewsEnabled)
            if !appState.isPro {
                Text("Upgrade to Pro to see window previews in the switcher.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !screenRecordingGranted {
                Text("Grant Screen Recording in Settings → App to enable window previews.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            InfoTipHeader(
                title: "Window Previews",
                tip: "Snapshots are taken each time the switcher opens. Minimized, hidden or other-Space windows show the app icon."
            )
        }
    }

    /// Switching off Custom discards the drag coordinates for good — warn
    /// first, since the only way back is dragging the panel again.
    private func confirmLeavingCustom(from customValue: String) {
        let alert = NSAlert()
        alert.messageText = "Leave Custom position?"
        alert.informativeText =
            "Your custom placement will be discarded. You'll have to drag the switcher window again to set a custom position later."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Switch anyway")
        alert.addButton(withTitle: "Keep Custom")
        let response = alert.runModal()

        if response == .alertFirstButtonReturn {
            AppDelegate.discardCustomPositionCoordinatesStatic()
        } else {
            windowPosition = customValue
        }
    }

    private func loadWallpaper() {
        let screens = NSScreen.screens
        if let screen = NSScreen.main ?? screens.first {
            wallpaperURL = NSWorkspace.shared.desktopImageURL(for: screen)
        }
    }

    @MainActor
    private func loadSampleApps() {
        // Hard cap of 4 apps in every preview card.
        sampleApps = Array(
            sampleRunningApps(max: 4).prefix(4).map {
                PreviewSwitchableApp(id: $0.id, appName: $0.name, icon: $0.icon)
            }
        )
        if sampleApps.isEmpty {
            // Offline fallback so the previews are never empty.
            let placeholder = NSWorkspace.shared.icon(for: .applicationBundle)
            sampleApps = ["Safari", "Mail", "Notes", "Terminal"].prefix(4).map {
                PreviewSwitchableApp(
                    id: $0, appName: $0,
                    icon: placeholder
                )
            }
        }
    }
}

// MARK: - Sample app conforming to SwitchableApp

/// Lightweight `SwitchableApp` backed by sample data — lets the real layout
/// views render inside settings previews without a live switcher session.
struct PreviewSwitchableApp: SwitchableApp {
    let id: String
    let appName: String

    var realName: String {
        appName
    }

    let icon: NSImage
    var symbolName: String? {
        nil
    }

    var depth: Int {
        0
    }

    /// Set when the preview should show this app's window capture.
    var runningApplication: NSRunningApplication? = nil

    var overrideTap: ((any SwitchableApp) -> Void)? {
        nil
    }

    func activate() {}
    func hideApp() {}
    func quitApp() {}
}

// MARK: - Showcase card

/// Wallpaper-backed preview of one of the layouts, rendered with the
/// real layout views at a fit-to-card scale. Clicking the card selects it.
struct LayoutShowcaseCard: View {
    let style: String
    let label: String
    let isSelected: Bool
    let apps: [PreviewSwitchableApp]
    let wallpaperURL: URL?
    let onTap: () -> Void

    @State private var isHovering = false

    /// Unlaid-out (1×) size of each layout's content, used to compute the
    /// fit-to-card scale. List variants are kept narrow so their panels hug
    /// the app rows instead of stretching wide.
    private var contentSize: CGSize {
        switch style {
        case "list": CGSize(width: 170, height: 162)
        case "circle": CGSize(width: 420, height: 420)
        case "scrollList": CGSize(width: 170, height: 220)
        case LayoutStyle.arc: CGSize(width: 470, height: 230)
        case LayoutStyle.swatches: CGSize(width: 205, height: 250)
        default: CGSize(width: 400, height: 130)
        }
    }

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 6) {
                GeometryReader { geo in
                    // Fit-to-card, then shrink further (and never upscale
                    // past the cap) so each layout reads as a mini switcher.
                    let fit = min(
                        geo.size.width / contentSize.width,
                        geo.size.height / contentSize.height
                    )
                    let scale = min(fit * 0.8, 0.65)
                    ZStack {
                        wallpaper
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(
                                        Color.primary.opacity(isSelected ? 0.9 : 0.2),
                                        lineWidth: isSelected ? 2 : 1
                                    )
                            )

                        panel
                            .frame(width: contentSize.width, height: contentSize.height)
                            .scaleEffect(scale)
                            .allowsHitTesting(false)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .frame(height: 165)

                Text(label)
                    .font(.caption)
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .opacity(isSelected ? 1 : 0.7)
            }
            .scaleEffect(isSelected ? 1.02 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: isSelected)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
        .help(label)
    }

    /// The panel material behind the layout, matching how the real switcher
    /// draws it (some layouts float free over the wallpaper).
    @ViewBuilder
    private var panel: some View {
        if LayoutStyle.floatsFree(style) {
            layoutContent
        } else {
            layoutContent
                .padding(4)
                .modernMacBackground(cornerRadius: 10)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
        }
    }

    @ViewBuilder
    private var layoutContent: some View {
        switch style {
        case "list":
            ListAppLayout(apps: apps, typed: "", onTap: { _ in }, selection: nil)
        case "circle":
            CircleAppLayout(apps: apps, typed: "", onTap: { _ in }, selection: nil)
        case "scrollList":
            ScrollableListAppLayout(apps: apps, typed: "", onTap: { _ in }, selection: nil)
        case LayoutStyle.arc:
            ArcAppLayout(apps: apps, typed: "", onTap: { _ in }, selection: nil)
        case LayoutStyle.swatches:
            SwatchesAppLayout(apps: apps, typed: "", onTap: { _ in }, selection: nil)
        default:
            GridAppLayout(apps: apps, typed: "", onTap: { _ in }, selection: nil)
        }
    }

    @ViewBuilder
    private var wallpaper: some View {
        if let url = wallpaperURL, let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
        } else {
            LinearGradient(
                colors: [
                    Color(nsColor: .controlAccentColor).opacity(0.5),
                    .indigo.opacity(0.5),
                    .black.opacity(0.8),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }
}
