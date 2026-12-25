import SwiftUI

protocol AppLayout: View {
    associatedtype Content: View
    var apps: [any SwitchableApp] { get }
    var typed: String { get }
    var selection: String? { get }
    var onTap: (any SwitchableApp) -> Void { get }
    init(
        apps: [any SwitchableApp],
        typed: String,
        onTap: @escaping (any SwitchableApp) -> Void,
        selection: String?
    )
}

/// `layoutStyle` values that need handling outside their own layout.
enum LayoutStyle {
    static let circle = "circle"
    static let arc = "arc"
    static let swatches = "swatches"

    static var current: String {
        UserDefaults.standard.string(forKey: "layoutStyle") ?? "grid"
    }

    /// Whether the layout draws its own glass instead of sitting on a panel.
    static func floatsFree(_ style: String) -> Bool {
        [circle, arc, swatches].contains(style)
    }

    /// Whether the window picker is drawn as rings.
    static func usesRadialWindowPicker(_ style: String) -> Bool {
        [circle, arc].contains(style)
    }
}

extension NSScreen {
    /// The screen the switcher opens on.
    static var underMouse: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? main
    }
}

struct AnyAppLayout: View {
    let apps: [any SwitchableApp]
    let typed: String
    let onTap: (any SwitchableApp) -> Void
    var selection: String?
    let layoutStyle: String

    var body: some View {
        switch layoutStyle {
        case "list":
            ListAppLayout(apps: apps, typed: typed, onTap: onTap, selection: selection)
        case "circle":
            CircleAppLayout(apps: apps, typed: typed, onTap: onTap, selection: selection)
        case "scrollList":
            ScrollableListAppLayout(apps: apps, typed: typed, onTap: onTap, selection: selection)
        case LayoutStyle.arc:
            ArcAppLayout(apps: apps, typed: typed, onTap: onTap, selection: selection)
        case LayoutStyle.swatches:
            SwatchesAppLayout(apps: apps, typed: typed, onTap: onTap, selection: selection)
        default:
            GridAppLayout(apps: apps, typed: typed, onTap: onTap, selection: selection)
        }
    }
}
