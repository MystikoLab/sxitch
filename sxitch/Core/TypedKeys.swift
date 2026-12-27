import Foundation

enum LayoutFallbackSettings {
    static let enabledKey = "latinLayoutFallbackEnabled"

    static var enabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }
}

/// What one key press types, nil where it isn't typeable (Q is ";" on a Greek
/// layout, for instance).
struct TypedKey: Equatable {
    /// In the active keyboard layout.
    var native: String?
    /// In the last used Latin layout; nil when the fallback is turned off.
    var fallback: String?
}

/// The keys typed so far, kept in both layouts so that when the active one
/// matches nothing, all of them can be reread in the Latin one.
struct TypedKeys: Equatable {
    private var keys: [TypedKey] = []
    private var usesFallback = false

    var text: String {
        text(usesFallback ? \.fallback : \.native) ?? ""
    }

    /// The readings to try once `key` is pressed, in order of preference.
    func candidates(appending key: TypedKey) -> [TypedKeys] {
        var native = self
        native.keys.append(key)
        native.usesFallback = false
        var fallback = native
        fallback.usesFallback = true

        let nativeText = native.text(\.native)
        let fallbackText = fallback.text(\.fallback)
        var candidates: [TypedKeys] = []
        if nativeText != nil {
            candidates.append(native)
        }
        if fallbackText != nil, fallbackText != nativeText {
            candidates.append(fallback)
        }
        return candidates
    }

    /// Stays in the current reading, so deleting never swaps the filter for
    /// one in another script.
    mutating func removeLast() {
        _ = keys.popLast()
    }

    /// nil if any of the keys isn't typeable in that layout.
    private func text(_ reading: KeyPath<TypedKey, String?>) -> String? {
        var text = ""
        for key in keys {
            guard let typed = key[keyPath: reading] else { return nil }
            text += typed
        }
        return text
    }
}
