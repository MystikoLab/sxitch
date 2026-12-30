import AppKit
import SwiftUI

enum MouseSelectionSettings {
    static let enabledKey = "mouseSelectionEnabled"
    static let sensitivityKey = "mouseSelectionSensitivity"
    static let windowPickerKey = "mouseSelectionWindowPicker"
    static let sensitivityRange: ClosedRange<Double> = 0.5 ... 3

    /// Points the mouse travels before it takes over, at 1× sensitivity.
    private static let baseTakeoverDistance: CGFloat = 40

    /// `layoutStyle` values with their Settings labels.
    static let layouts: [(style: String, label: String)] = [
        ("grid", "Grid"),
        ("list", "List"),
        ("circle", "Circle"),
        ("scrollList", "Scrollable List"),
        (LayoutStyle.arc, "Arc"),
        (LayoutStyle.swatches, "Swatches"),
    ]

    static func layoutKey(_ style: String) -> String {
        "mouseSelectionLayout.\(style)"
    }

    static var defaults: [String: Any] {
        var values: [String: Any] = [
            enabledKey: false,
            sensitivityKey: 1.0,
            windowPickerKey: true,
        ]
        for layout in layouts {
            values[layoutKey(layout.style)] = true
        }
        return values
    }

    static var enabled: Bool {
        userState.shared.isPro && UserDefaults.standard.bool(forKey: enabledKey)
    }

    /// Whether the mouse drives the selection in what's on screen now. Never
    /// with the picker UI hidden: clicks would run a selection nobody can see.
    static func isActive(inWindowPicker: Bool) -> Bool {
        let defaults = UserDefaults.standard
        guard enabled, defaults.object(forKey: "showPickerUi") as? Bool ?? true else { return false }
        if inWindowPicker, !defaults.bool(forKey: windowPickerKey) {
            return false
        }
        return defaults.bool(forKey: layoutKey(defaults.string(forKey: "layoutStyle") ?? "grid"))
    }

    static var takeoverDistance: CGFloat {
        let sensitivity = UserDefaults.standard.double(forKey: sensitivityKey)
        let range = sensitivityRange
        return baseTakeoverDistance / min(max(sensitivity, range.lowerBound), range.upperBound)
    }
}

/// Decides when the mouse takes the selection over from the keyboard, so a
/// nudged mouse doesn't undo it.
struct MouseTakeover {
    /// Movement that stalls this long starts over, so slow drift never adds up.
    private static let idleReset: TimeInterval = 0.25

    private var travel: CGFloat = 0
    private var lastMove: TimeInterval = 0
    private var hasTakenOver = false

    /// Adds a movement; true once the mouse is in charge.
    mutating func add(_ distance: CGFloat, at time: TimeInterval, threshold: CGFloat) -> Bool {
        guard !hasTakenOver else { return true }
        if time - lastMove > Self.idleReset {
            travel = 0
        }
        lastMove = time
        travel += distance
        hasTakenOver = travel >= threshold
        return hasTakenOver
    }
}

/// Points and angles use SwiftUI's axes: y grows downwards, so angles grow
/// clockwise from the right.
extension NavigationLayout {
    /// The item under `point`, if any.
    func item(at point: CGPoint, in names: [String]) -> String? {
        func distance(_ name: String) -> CGFloat {
            guard let p = points[name] else { return .infinity }
            return hypot(p.x - point.x, p.y - point.y)
        }
        return names
            .filter { frames[$0]?.contains(point) == true }
            .min { distance($0) < distance($1) }
    }

    /// The item whose slice `point` falls in, when everything around the
    /// panel's `center` is cut into one equal slice per item. nil at the very
    /// center, where the direction means nothing.
    func pieItem(at point: CGPoint, center: CGPoint, in names: [String]) -> String? {
        let d = CGPoint(x: point.x - center.x, y: point.y - center.y)
        guard !names.isEmpty, hypot(d.x, d.y) > Self.lineTolerance else { return nil }
        let (order, firstAngle) = pie(names, center: center)
        let slice = 2 * CGFloat.pi / CGFloat(order.count)
        let index = Int(((atan2(d.y, d.x) - firstAngle) / slice).rounded())
        return order[((index % order.count) + order.count) % order.count]
    }

    /// The items in clockwise order, and the angle of the first one's slice.
    private func pie(_ names: [String], center: CGPoint) -> (order: [String], firstAngle: CGFloat) {
        let slice = 2 * CGFloat.pi / CGFloat(names.count)
        let placed = names.compactMap { name in points[name].map { (name: name, point: $0) } }
        // Lazy grids don't lay out everything: go clockwise from the top.
        guard placed.count == names.count else { return (names, -.pi / 2) }

        let xs = placed.map(\.point.x), ys = placed.map(\.point.y)
        let minX = xs.min() ?? 0, maxX = xs.max() ?? 0
        let minY = ys.min() ?? 0, maxY = ys.max() ?? 0

        // On a single row or column every item is in one of two directions.
        // Fan a row out over the top and a column down the right instead.
        let halfSpan = CGFloat(names.count - 1) / 2 * slice
        if maxY - minY <= Self.lineTolerance {
            return (placed.sorted { $0.point.x < $1.point.x }.map(\.name), -.pi / 2 - halfSpan)
        }
        if maxX - minX <= Self.lineTolerance {
            return (placed.sorted { $0.point.y < $1.point.y }.map(\.name), -halfSpan)
        }

        // Rows and columns may scroll, so measure from the middle of the
        // items: it moves with them and the slices stay put.
        let origin = flowAxis == nil ? center : CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        let sorted = placed.enumerated()
            .map { index, item in
                // Rounded so items in the same direction tie, and keep list order.
                let angle = atan2(item.point.y - origin.y, item.point.x - origin.x)
                return (index: index, name: item.name, angle: (angle * 100).rounded() / 100)
            }
            .sorted { ($0.angle, $0.index) < ($1.angle, $1.index) }

        // Turn the whole pie so slices point at their items as well as they can.
        var sum = CGPoint.zero
        for (index, item) in sorted.enumerated() {
            let offset = item.angle - CGFloat(index) * slice
            sum.x += cos(offset)
            sum.y += sin(offset)
        }
        return (sorted.map(\.name), atan2(sum.y, sum.x))
    }
}

/// Watches the mouse system-wide while the switcher is open. The event tap
/// only exists for that long, so mouse events cost nothing the rest of the
/// time. It runs on the main run loop, so every callback is on the main thread.
final class MouseSelectionMonitor {
    /// The cursor's new screen location and how far it moved, in points.
    var onMove: ((_ location: CGPoint, _ distance: CGFloat) -> Void)?
    /// A left click outside the panel; return true to swallow it.
    var onOutsideClick: ((CGEventFlags) -> Bool)?

    /// True while one of Sxitch's menus is open; the mouse belongs to it.
    private(set) var isMenuOpen = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// The mouse-down was swallowed, so its drags and mouse-up must be too.
    private var isSwallowingClick = false
    private var stopsAfterClick = false

    init() {
        let center = NotificationCenter.default
        center.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.isMenuOpen = true }
        center.addObserver(
            forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.isMenuOpen = false }
    }

    func start() {
        stopsAfterClick = false
        guard tap == nil else { return }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: types.reduce(0) { $0 | (1 << $1.rawValue) },
            callback: { _, type, event, userInfo in
                let monitor = Unmanaged<MouseSelectionMonitor>.fromOpaque(userInfo!)
                    .takeUnretainedValue()
                return monitor.handle(type, event) ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            print("Failed to create mouse event tap")
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
    }

    /// Waits for the mouse-up of a swallowed click, so the app behind never
    /// sees half a click.
    func stop() {
        guard !isSwallowingClick else {
            stopsAfterClick = true
            return
        }
        stopsAfterClick = false
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
    }

    /// Returns true when the event should be swallowed.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // The mouse-up may be among the missed events.
            isSwallowingClick = false
            if stopsAfterClick {
                stop()
            } else if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return false
        case .mouseMoved:
            if !isMenuOpen {
                onMove?(event.unflippedLocation, hypot(
                    event.getDoubleValueField(.mouseEventDeltaX),
                    event.getDoubleValueField(.mouseEventDeltaY)
                ))
            }
            return false
        case .leftMouseDown:
            guard !isMenuOpen, !handlesOwnClicks(event) else { return false }
            isSwallowingClick = onOutsideClick?(event.flags) ?? false
            return isSwallowingClick
        case .leftMouseDragged:
            return isSwallowingClick
        case .leftMouseUp:
            guard isSwallowingClick else { return false }
            isSwallowingClick = false
            if stopsAfterClick {
                // Not from inside the tap's own callback.
                DispatchQueue.main.async { [weak self] in
                    guard let self, stopsAfterClick else { return }
                    stop()
                }
            }
            return true
        default:
            return false
        }
    }

    /// The panel handles its own clicks (they may turn into drags), and the
    /// setup guide has to stay usable while it demos the switcher.
    private func handlesOwnClicks(_ event: CGEvent) -> Bool {
        let number = NSWindow.windowNumber(at: event.unflippedLocation, belowWindowWithWindowNumber: 0)
        let id = NSApp.window(withWindowNumber: number)?.identifier?.rawValue
        return id == "sxitch.switcher" || id == "onboarding"
    }
}
