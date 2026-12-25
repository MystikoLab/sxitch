import AppKit
import ApplicationServices

/// Private AX call building an element from its raw (pid, element ID) token.
/// The only way to reach windows `kAXWindowsAttribute` leaves out.
@_silgen_name("_AXUIElementCreateWithRemoteToken")
private func _AXUIElementCreateWithRemoteToken(_ token: CFData) -> Unmanaged<AXUIElement>?

@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32

@_silgen_name("CGSCopySpacesForWindows")
private func CGSCopySpacesForWindows(_ connection: Int32, _ mask: Int32, _ windowIDs: CFArray) -> Unmanaged<CFArray>?

/// Finds an app's windows on other Spaces. `kAXWindowsAttribute` only returns
/// windows on the current Space plus minimized ones. Main thread only.
enum OffSpaceWindows {
    static let enabledKey = "windowPickerOtherSpaces"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    /// Resolved elements, so only the first lookup of a window has to scan.
    private static var elements: [CGWindowID: AXUIElement] = [:]
    /// Windows a scan couldn't resolve, so they don't trigger one each fetch.
    private static var unresolved: [CGWindowID: Date] = [:]

    private static let retryDelay: TimeInterval = 5
    /// Fetches run on the main thread, so a scan must stay short.
    private static let scanBudget: TimeInterval = 0.1
    private static let maxElementID: UInt64 = 1000
    private static let allSpacesMask: Int32 = 7

    /// IDs of the app's off-screen windows that belong to a Space, oldest
    /// first. Helper windows and background tabs have no Space.
    static func windowIDs(for pid: pid_t, excluding known: Set<CGWindowID>) -> [CGWindowID] {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]
        else { return [] }

        return list.compactMap { info -> CGWindowID? in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  info[kCGWindowLayer as String] as? Int == 0,
                  info[kCGWindowIsOnscreen as String] as? Bool != true,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  !known.contains(id),
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  (bounds["Width"] ?? 0) > 50, (bounds["Height"] ?? 0) > 50,
                  belongsToSpace(id)
            else { return nil }
            return id
        }
        .sorted()
    }

    /// AX elements for the given windows, in the same order. Windows that
    /// can't be resolved are left out.
    static func elements(for ids: [CGWindowID], pid: pid_t) -> [AXUIElement] {
        elements = elements.filter { cgWindowID(for: $0.value) == $0.key }
        unresolved = unresolved.filter { -$0.value.timeIntervalSinceNow < retryDelay }

        let missing = Set(ids.filter { elements[$0] == nil && unresolved[$0] == nil })
        if !missing.isEmpty {
            scan(for: missing, pid: pid)
        }
        return ids.compactMap { elements[$0] }
    }

    private static func belongsToSpace(_ id: CGWindowID) -> Bool {
        let spaces = CGSCopySpacesForWindows(
            CGSMainConnectionID(), allSpacesMask, [id] as CFArray
        )?.takeRetainedValue() as? [Any]
        return spaces?.isEmpty == false
    }

    /// Element IDs are small per-app counters, so windows are found by trying
    /// them in order.
    private static func scan(for ids: Set<CGWindowID>, pid: pid_t) {
        var remaining = ids
        let deadline = Date().addingTimeInterval(scanBudget)

        for elementID in 0 ..< maxElementID {
            guard !remaining.isEmpty, Date() < deadline else { break }
            guard let element = element(pid: pid, elementID: elementID),
                  isPickable(element),
                  let id = cgWindowID(for: element),
                  remaining.remove(id) != nil
            else { continue }
            elements[id] = element
        }

        for id in remaining {
            unresolved[id] = Date()
        }
    }

    private static func isPickable(_ element: AXUIElement) -> Bool {
        var subrole: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success
        else { return false }
        return [kAXStandardWindowSubrole, kAXDialogSubrole].contains(subrole as? String)
    }

    /// Token layout: pid, zero, the "coco" magic, then the element ID.
    private static func element(pid: pid_t, elementID: UInt64) -> AXUIElement? {
        var token = Data(capacity: 20)
        withUnsafeBytes(of: pid) { token.append(contentsOf: $0) }
        withUnsafeBytes(of: Int32(0)) { token.append(contentsOf: $0) }
        withUnsafeBytes(of: Int32(0x636F_636F)) { token.append(contentsOf: $0) }
        withUnsafeBytes(of: elementID) { token.append(contentsOf: $0) }
        return _AXUIElementCreateWithRemoteToken(token as CFData)?.takeRetainedValue()
    }
}
