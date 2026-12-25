import AppKit
import ApplicationServices

struct WindowInfo: Identifiable {
    let id: Int
    let title: String
    let axElement: AXUIElement
    let ownerApp: NSRunningApplication
    /// CoreGraphics ID used to capture a preview; nil if AX can't map it.
    let windowID: CGWindowID?

    var isMinimized: Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axElement, kAXMinimizedAttribute as CFString, &value) == .success
        else { return false }
        return value as? Bool ?? false
    }

    /// Brings the window forward, restoring it first if it's minimized:
    /// raising alone leaves it in the Dock. Activating the app afterwards
    /// also switches to the window's Space.
    func focus() {
        if isMinimized {
            AXUIElementSetAttributeValue(
                axElement, kAXMinimizedAttribute as CFString, false as CFTypeRef
            )
        }
        AXUIElementPerformAction(axElement, kAXRaiseAction as CFString)
        ownerApp.activate(options: [])
    }

    func performAction(_ action: AppMode) {
        switch action {
        case .normal:
            focus()

        case .hide:
            AXUIElementSetAttributeValue(
                axElement, kAXMinimizedAttribute as CFString, true as CFTypeRef
            )

        case .quit:
            var pid: pid_t = 0
            AXUIElementGetPid(axElement, &pid)
            if pid != 0 {
                NSRunningApplication(processIdentifier: pid)?.terminate()
            }
        }
    }
}

/// What selecting an app acts on.
enum AppSelectionTarget {
    case picker
    case window(WindowInfo)
    case app
}

func selectionTarget(for nsApp: NSRunningApplication, pickerAvailable: Bool) -> AppSelectionTarget {
    let windows = fetchWindowsForApp(nsApp)
    guard windows.count == 1 else {
        return windows.count > 1 && pickerAvailable ? .picker : .app
    }
    // With other Spaces left out, don't restore a minimized window while the
    // app has an open one elsewhere; activating the app goes to that one.
    if !OffSpaceWindows.isEnabled, windows[0].isMinimized,
       !OffSpaceWindows.windowIDs(
           for: nsApp.processIdentifier, excluding: Set(windows.compactMap(\.windowID))
       ).isEmpty
    {
        return .app
    }
    return .window(windows[0])
}

func fetchWindowsForApp(_ nsApp: NSRunningApplication) -> [WindowInfo] {
    let axApp = AXUIElementCreateApplication(nsApp.processIdentifier)
    var windowsRef: CFTypeRef?
    guard
        AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
        == .success,
        var axWindows = windowsRef as? [AXUIElement]
    else { return [] }

    if OffSpaceWindows.isEnabled {
        let ids = OffSpaceWindows.windowIDs(
            for: nsApp.processIdentifier, excluding: Set(axWindows.compactMap(cgWindowID))
        )
        axWindows += OffSpaceWindows.elements(for: ids, pid: nsApp.processIdentifier)
    }

    let rawWindows: [WindowInfo] = axWindows.enumerated().compactMap { index, axWindow in
        var titleRef: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(axWindow, kAXTitleAttribute as CFString, &titleRef)
            == .success,
            let title = titleRef as? String,
            !title.isEmpty
        else { return nil }
        return WindowInfo(
            id: index, title: title, axElement: axWindow, ownerApp: nsApp,
            windowID: cgWindowID(for: axWindow)
        )
    }

    var nameCounts: [String: Int] = [:]
    for window in rawWindows {
        nameCounts[window.title.lowercased(), default: 0] += 1
    }

    var nameCounters: [String: Int] = [:]
    return rawWindows.map { window -> WindowInfo in
        let key = window.title.lowercased()
        var title = window.title
        if nameCounts[key]! > 1 {
            let index = nameCounters[key, default: 0]
            nameCounters[key] = index + 1
            title = "\(letterForIndex(index)) - \(window.title)"
        }
        return WindowInfo(
            id: window.id, title: title, axElement: window.axElement, ownerApp: window.ownerApp,
            windowID: window.windowID
        )
    }
}

func letterForIndex(_ index: Int) -> String {
    var result = ""
    var n = index
    repeat {
        let letter = Character(UnicodeScalar(65 + (n % 26))!)
        result = String(letter) + result
        n = n / 26 - 1
    } while n >= 0
    return result
}
