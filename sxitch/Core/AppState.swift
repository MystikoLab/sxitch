import Combine
import SwiftUI

class AppState: ObservableObject {
    @Published var typed: String = "" {
        didSet {
            if typed.isEmpty {
                typedKeys = TypedKeys()
            }
        }
    }

    /// The key presses behind `typed`; cleared along with it.
    private(set) var typedKeys = TypedKeys()
    @Published var depth: Int = 0
    @Published var mode: AppMode = .normal
    @Published var activeModeID: String? = nil
    @Published var drillDownApp: NSRunningApplication? = nil
    /// Keyboard- or mouse-driven selection: the lowercased name of the selected app
    /// entry, or the window title of the selected window while drilling down.
    /// Maps to nothing when both kinds of navigation are disabled.
    @Published var selectedName: String? = nil
    /// `selectedName` when hovering selected it. Set before `selectedName`,
    /// whose change publishes both.
    var hoveredName: String?
    /// Lowercased names of the entries queued while the multi-open modifier
    /// is held, in selection order. Runs (and empties) on release.
    @Published var multiOpenQueue: [String] = []
    /// The typed filter a closing panel keeps showing, so clearing `typed`
    /// doesn't bring the other apps back while it animates out.
    @Published var closingFilter: String?
    /// Same for the custom mode it was showing.
    @Published var closingModeID: String?
    var displayedModeID: String? {
        closingModeID ?? activeModeID
    }

    /// On-screen positions of the selectable items, reported by the current
    /// layout for arrow-key and mouse navigation. Not published: only read on input.
    var navigationLayout = NavigationLayout()

    func setTyped(_ keys: TypedKeys) {
        typedKeys = keys
        typed = keys.text
        depth = typed.count
    }
}
