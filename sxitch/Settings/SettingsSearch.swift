import SwiftUI

struct SettingsSearchEntry {
    let tabID: String
    let title: String
    let keywords: [String]
}

enum SettingsSearchIndex {
    static let entries: [SettingsSearchEntry] = [
        // General › Management & Rules
        SettingsSearchEntry(tabID: "management", title: "Blacklist Apps", keywords: ["exclude", "hide apps", "filter"]),
        SettingsSearchEntry(tabID: "management", title: "Strip Prefixes", keywords: ["prefix", "microsoft", "adobe"]),
        SettingsSearchEntry(tabID: "management", title: "Deduplication", keywords: ["duplicate", "dedupe", "same name", "similar names", "letter prefix"]),
        SettingsSearchEntry(tabID: "management", title: "App name override", keywords: ["rename", "alias"]),
        SettingsSearchEntry(tabID: "management", title: "Window Picker", keywords: ["window picker", "multiple windows", "drill down"]),
        SettingsSearchEntry(tabID: "management", title: "Show windows from other Spaces", keywords: ["window picker", "desktop", "full screen", "mission control"]),

        // General › Keyboard
        SettingsSearchEntry(tabID: "keyboard", title: "Switcher Hotkey", keywords: ["modifier", "summon", "shortcut", "other key"]),
        SettingsSearchEntry(tabID: "keyboard", title: "Mode Hotkeys", keywords: ["hide mode", "quit mode", "normal mode"]),
        SettingsSearchEntry(tabID: "keyboard", title: "Keyboard Layouts", keywords: ["latin", "russian", "cyrillic", "greek", "hebrew", "language", "input source", "non-latin"]),
        SettingsSearchEntry(tabID: "keyboard", title: "App Launch Hotkeys", keywords: ["launch", "open app"]),
        SettingsSearchEntry(tabID: "keyboard", title: "Key Overrides", keywords: ["remap", "keys", "custom"]),

        // General › Mouse
        SettingsSearchEntry(tabID: "mouse", title: "Mouse Selection", keywords: ["cursor", "pointer", "trackpad", "click", "hover", "pie"]),
        SettingsSearchEntry(tabID: "mouse", title: "Sensitivity", keywords: ["speed", "distance", "cursor", "threshold"]),
        SettingsSearchEntry(tabID: "mouse", title: "Use Mouse Selection In", keywords: ["layout", "grid", "list", "circle", "arc", "swatches", "window picker"]),

        // General › App
        SettingsSearchEntry(tabID: "app", title: "Tab based navigation", keywords: ["keyboard navigation", "tab", "arrow keys", "enter", "return", "selection"]),
        SettingsSearchEntry(tabID: "app", title: "Directional arrow keys", keywords: ["smart arrows", "up", "down", "arrow keys", "radial", "grid", "rows"]),
        SettingsSearchEntry(tabID: "app", title: "Permissions", keywords: ["accessibility", "screen recording"]),
        SettingsSearchEntry(tabID: "app", title: "Launch at login", keywords: ["startup", "login items"]),
        SettingsSearchEntry(tabID: "app", title: "Revisit the setup guide", keywords: ["onboarding", "guide", "tour"]),

        // Theming › Appearance
        SettingsSearchEntry(tabID: "appearance", title: "Show picker UI", keywords: ["switcher ui", "overlay", "invisible"]),
        SettingsSearchEntry(tabID: "appearance", title: "Show menubar icon", keywords: ["menu bar", "status item"]),
        SettingsSearchEntry(tabID: "appearance", title: "Liquid Glass", keywords: ["material", "transparency"]),
        SettingsSearchEntry(tabID: "appearance", title: "Accent Colour", keywords: ["color", "theme", "tint"]),
        SettingsSearchEntry(tabID: "appearance", title: "Radial selection opacity", keywords: ["highlight", "circle", "keyboard selection", "background"]),

        // Theming › Layout
        SettingsSearchEntry(tabID: "layout", title: "Layout", keywords: ["grid", "list", "circle", "scrollable", "scroll list", "arc", "swatches"]),
        SettingsSearchEntry(tabID: "layout", title: "Swatches", keywords: ["show key", "letter", "swatch order", "fan", "group", "alphabetical"]),
        SettingsSearchEntry(tabID: "layout", title: "Window Position", keywords: ["screen", "placement", "corner"]),
        SettingsSearchEntry(tabID: "layout", title: "Preview Size", keywords: ["window previews", "thumbnail", "small", "medium", "large"]),

        // Theming › Icons
        SettingsSearchEntry(tabID: "icons", title: "Icon size", keywords: ["scale", "bigger", "smaller", "zoom"]),
        SettingsSearchEntry(tabID: "icons", title: "Show key badge", keywords: ["letter", "hint", "shortcut"]),
        SettingsSearchEntry(tabID: "icons", title: "Show app name", keywords: ["label", "title", "font size", "name size"]),
        SettingsSearchEntry(tabID: "icons", title: "Dim unselected icons", keywords: ["opacity", "fade", "highlight"]),
        SettingsSearchEntry(tabID: "icons", title: "Spacing", keywords: ["gap", "padding", "density"]),

        // Theming › Animation
        SettingsSearchEntry(tabID: "animation", title: "Enable animations", keywords: ["disable", "off"]),
        SettingsSearchEntry(tabID: "animation", title: "Open / Close Animation", keywords: ["fade", "slide", "drop", "scale", "one by one", "stagger", "preview"]),
        SettingsSearchEntry(tabID: "animation", title: "Speed", keywords: ["duration", "multiplier"]),
        SettingsSearchEntry(tabID: "animation", title: "One by One", keywords: ["delay between apps", "app effect", "order", "stagger", "sequence", "animate on close"]),

        // Theming › Haptics
        SettingsSearchEntry(tabID: "haptics", title: "Enable haptics", keywords: ["vibration", "disable", "off", "trackpad"]),
        SettingsSearchEntry(tabID: "haptics", title: "Switcher Feedback", keywords: ["show up", "switch app", "mode", "custom mode", "feedback", "mouse"]),
        SettingsSearchEntry(tabID: "haptics", title: "Onboarding", keywords: ["setup guide", "steps"]),
        SettingsSearchEntry(tabID: "haptics", title: "Pattern", keywords: ["generic", "alignment", "level change", "pattern match"]),

        // Modes
        SettingsSearchEntry(tabID: "modes", title: "All Modes", keywords: ["custom mode", "add mode", "mode hotkey", "editor"]),

        // General › Alert behaviour
        SettingsSearchEntry(tabID: "alerts", title: "Show action alerts", keywords: ["toast", "banner", "notification", "opening", "hiding", "quitting", "feedback"]),
        SettingsSearchEntry(tabID: "alerts", title: "Alert Style", keywords: ["liquid glass", "material", "transparency", "appearance"]),
        SettingsSearchEntry(tabID: "alerts", title: "Alert Position", keywords: ["bottom", "screen", "switcher", "placement"]),

        // Account
        SettingsSearchEntry(tabID: "account", title: "License Status", keywords: ["pro", "trial", "expired", "activated"]),
        SettingsSearchEntry(tabID: "account", title: "Recover License", keywords: ["lost key", "recover", "resend key"]),
        SettingsSearchEntry(tabID: "account", title: "License Key", keywords: ["view key", "copy key"]),
        SettingsSearchEntry(tabID: "account", title: "Activate Pro", keywords: ["license", "key", "code", "unlock"]),
        SettingsSearchEntry(tabID: "account", title: "Get Sxitch Pro", keywords: ["buy", "price", "purchase"]),
    ]

    /// Per-mode entries derived from the stored modes so searching a mode's
    /// name — or one of its apps — surfaces the Modes tab. All modes live on
    /// the single "All Modes" page now.
    static func modeEntries(for modes: [CustomMode]) -> [SettingsSearchEntry] {
        modes.map { mode in
            SettingsSearchEntry(
                tabID: "modes",
                title: mode.name,
                keywords: mode.apps.map(\.displayName)
            )
        }
    }

    static func entries(for modes: [CustomMode]) -> [SettingsSearchEntry] {
        entries + modeEntries(for: modes)
    }

    /// Tabs matching the query — a tab matches when its title, any of its
    /// entries' titles/keywords, or an entry alias matches. Returned map feeds
    /// the sidebar's secondary text (tab id → matched entry titles).
    static func matchedTabIDs(for query: String, modes: [CustomMode]) -> [String: [String]] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return [:] }

        var perTab: [String: [String]] = [:]
        let allEntries = entries(for: modes)

        for group in RegisteredTabs.groups {
            for tab in group.tabs where tab.title.lowercased().contains(needle) {
                // Title match: list every entry so the row previews the page.
                perTab[tab.id] = allEntries
                    .filter { $0.tabID == tab.id }
                    .map(\.title)
            }
        }

        for entry in allEntries {
            let matchedTitle = entry.title.lowercased().contains(needle)
            let matchedKeyword = entry.keywords.contains { $0.lowercased().contains(needle) }
            if matchedTitle || matchedKeyword {
                perTab[entry.tabID, default: []].append(entry.title)
            }
        }

        var uniquePerTab: [String: [String]] = [:]
        for (tabID, titles) in perTab {
            uniquePerTab[tabID] = Array(OrderedSet(titles))
        }
        return uniquePerTab
    }
}

private struct OrderedSet: Sequence {
    private var items: [String] = []
    private var seen: Set<String> = []

    init(_ values: [String]) {
        for value in values where !seen.contains(value) {
            seen.insert(value)
            items.append(value)
        }
    }

    var count: Int {
        items.count
    }

    func makeIterator() -> IndexingIterator<[String]> {
        items.makeIterator()
    }
}
