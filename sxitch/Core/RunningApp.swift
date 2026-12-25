import AppKit
import SwiftUI

struct RunningApp: SwitchableApp, Equatable {
    static func == (lhs: RunningApp, rhs: RunningApp) -> Bool {
        lhs.id == rhs.id && lhs.depth == rhs.depth
    }

    var id: String {
        "\(app.processIdentifier)"
    }

    var appName: String
    var realName: String
    var app: NSRunningApplication
    var icon: NSImage
    var bundleUrl: URL?
    var bundleID: String
    var depth: Int = 0
    var symbolName: String? = nil
    var overrideTap: ((any SwitchableApp) -> Void)? = nil

    var runningApplication: NSRunningApplication? {
        app
    }

    /// The picker matches names against typed characters, so a name has to be
    /// alphanumeric. A localized name that isn't (备忘录, Заметки) falls back to
    /// the bundle's filename, which macOS keeps in English (Notes), then to the
    /// last part of the bundle ID for apps whose filename is localized as well.
    static func typeableName(localizedName: String?, bundleURL: URL?, bundleID: String?) -> String {
        let allowed = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz1234567890 "
        if let localizedName, !localizedName.isEmpty, localizedName.allSatisfy(allowed.contains) {
            return localizedName
        }
        let candidates = [
            bundleURL?.deletingPathExtension().lastPathComponent,
            bundleID?.split(separator: ".").last.map(String.init),
            localizedName,
        ]
        for candidate in candidates {
            let name = (candidate ?? "").filter(allowed.contains).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                return name
            }
        }
        return "Unknown"
    }

    static func fetchRunningApps() -> [RunningApp] {
        let usState = userState.shared
        @AppStorage("appBlacklists") var blacklist: [String] = []
        @AppStorage("prefixStrips") var prefixStrips: [String] = ["microsoft", "adobe"]
        @AppStorage("dedupePrefixLength") var dedupePrefixLength: Int = dedupeExactValue
        let appRenames = UserDefaults.standard.appRenames
        // Filter to regular apps *before* loading icons: runningApplications
        // includes every background agent and XPC helper (often hundreds), and
        // `app.icon` plus the custom-icon disk lookup for each of them stalled
        // the main thread — which the event tap shares — on every summon.
        let processed = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .map { app in
                let customIcon = CustomIconStore.shared.load(for: app.bundleIdentifier ?? "")
                let appName = typeableName(
                    localizedName: app.localizedName,
                    bundleURL: app.bundleURL,
                    bundleID: app.bundleIdentifier
                )
                let finalisedName = appRenames[appName.lowercased()] ?? appName
                return RunningApp(
                    appName: finalisedName,
                    realName: appName,
                    app: app,
                    icon: customIcon ?? app.icon ?? NSImage(),
                    bundleUrl: app.bundleURL,
                    bundleID: app.bundleIdentifier ?? ""
                )
            }
            .map { app -> RunningApp in
                var app = app
                for prefix in prefixStrips {
                    if app.appName.lowercased().hasPrefix(prefix.lowercased()) {
                        app.appName = String(app.appName.dropFirst(prefix.count))
                            .trimmingCharacters(in: .whitespaces)
                        break
                    }
                }
                return app
            }

        let filtered = processed.filter { app in
            !blacklist.contains(app.appName.lowercased()) || !usState.isPro
        }

        return dedupe(filtered, prefixLength: dedupePrefixLength).sorted { $0.appName < $1.appName }
    }

    // MARK: - Deduplication

    /// Slider range for `dedupePrefixLength`. The top value disables prefix
    /// matching, so only apps with exactly the same name are deduplicated.
    static let dedupePrefixRange = 3 ... 10
    static var dedupeExactValue: Int {
        dedupePrefixRange.upperBound
    }

    /// The group an app name falls into. Below `dedupeExactValue` this is
    /// the first `prefixLength` characters of the typed-match key (so case,
    /// spaces and dashes don't matter); names shorter than that use the
    /// whole key.
    static func dedupeKey(for name: String, prefixLength: Int) -> String {
        let exactKey = name.lowercased()
        guard prefixLength < dedupeExactValue else { return exactKey }
        let key = name.typedMatchKey
        return key.isEmpty ? exactKey : String(key.prefix(prefixLength))
    }

    /// Prefixes "A - ", "B - ", … onto apps that share a dedupe key. Letters
    /// are assigned in alphabetical order of name within each group; apps
    /// with identical names keep their original relative order.
    static func dedupe(_ apps: [RunningApp], prefixLength: Int) -> [RunningApp] {
        var groups: [String: [Int]] = [:]
        for (index, app) in apps.enumerated() {
            groups[dedupeKey(for: app.appName, prefixLength: prefixLength), default: []].append(index)
        }

        var result = apps
        for indices in groups.values where indices.count > 1 {
            let ordered = indices.sorted { lhs, rhs in
                switch apps[lhs].appName.localizedCaseInsensitiveCompare(apps[rhs].appName) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: lhs < rhs
                }
            }
            for (letterIndex, appIndex) in ordered.enumerated() {
                result[appIndex].appName = "\(letterForIndex(letterIndex)) - \(apps[appIndex].appName)"
            }
        }
        return result
    }

    func performAction(action: AppMode) {
        switch action {
        case .normal: activate()
        case .hide: hideApp()
        case .quit: quitApp()
        }
    }

    func hideApp() {
        app.hide()
    }

    func quitApp() {
        print("Terminating: \(appName)")
        app.terminate()
    }

    func activate() {
        if let bundleUrl = bundleUrl {
            NSWorkspace.shared.open(bundleUrl)
        }
    }
}
