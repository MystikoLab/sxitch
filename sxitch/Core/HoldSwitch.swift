import Foundation

/// Settings for hold to switch: hold the modifier-only switcher hotkey and
/// press a letter to switch to the matching running app right away.
enum HoldSwitchSettings {
    static let enabledKey = "holdSwitchEnabled"
    static let showPanelKey = "holdSwitchShowPanel"
    static let cycleKey = "holdSwitchCycle"

    static var enabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    /// Whether the switcher panel is shown while the hotkey is held.
    static var showPanel: Bool {
        UserDefaults.standard.bool(forKey: showPanelKey)
    }

    /// Whether pressing the same letter again moves to the next match.
    static var cycleOnRepeat: Bool {
        UserDefaults.standard.bool(forKey: cycleKey)
    }

    /// Hold to switch needs a hotkey made of modifiers only (keycode 256 is
    /// the "no key" sentinel) that can actually be held, so not Caps Lock
    /// (family 4), which toggles.
    static func available(summonKeycode: Int, summonFamilies: [Int]) -> Bool {
        summonKeycode == 256 && !summonFamilies.contains(4)
    }
}

/// A running app hold to switch can land on, snapshotted for the event tap.
struct HoldSwitchCandidate: Equatable {
    /// The lowercased panel name, the key `selectedName` and entry lookups use.
    let entryName: String
    /// `entryName` without its dedupe prefix; what the letter is matched on.
    let matchName: String
    let pid: Int32
}

/// Where the current hold landed: the letter pressed and the candidate index.
struct HoldSwitchCycle: Equatable {
    let letter: Character
    let index: Int
}

enum HoldSwitch {
    /// Drops the "A - " prefix `RunningApp.dedupe` adds to similar names.
    /// Cycling already reaches every match, so the letter isn't needed.
    static func matchName(forEntry name: String) -> String {
        guard let range = name.range(of: "^[a-zA-Z]+ - ", options: .regularExpression) else {
            return name
        }
        return String(name[range.upperBound...])
    }

    /// CGEventFlags raw masks per modifier family (0 option, 1 command,
    /// 2 shift, 3 control, 4 caps lock), the families `hotkey_modifier_config` uses.
    private static let familyFlagMasks: [Int: UInt64] = [
        0: 0x80000, 1: 0x100000, 2: 0x20000, 3: 0x40000, 4: 0x10000,
    ]

    /// Whether every chord family is still down according to the event's own
    /// flags. Guards against a release the tap missed (e.g. while macOS had
    /// it disabled), which would otherwise turn plain typing into switching.
    static func chordHeld(flagsRaw: UInt64, families: [Int]) -> Bool {
        families.allSatisfy { family in
            guard let mask = familyFlagMasks[family] else { return false }
            return flagsRaw & mask != 0
        }
    }

    /// The candidate to switch to for `letter`, or nil when nothing matches.
    ///
    /// The same letter as `previous` moves to the next match (wrapping) when
    /// `cycleOnRepeat`, or stays put otherwise. A new letter, or a previous
    /// index that no longer matches (an app quit), starts fresh at the first
    /// match, skipping it when it is already the frontmost app.
    static func next(
        letter: Character,
        matchNames: [String],
        frontmostIndex: Int?,
        previous: HoldSwitchCycle?,
        cycleOnRepeat: Bool
    ) -> HoldSwitchCycle? {
        let key = Character(String(letter).lowercased())
        let matches = matchNames.indices.filter { matchNames[$0].typedMatchKey.first == key }
        guard let first = matches.first else { return nil }

        let chosen: Int
        if let previous, previous.letter == key, matches.contains(previous.index) {
            chosen = cycleOnRepeat
                ? matches.first { $0 > previous.index } ?? first
                : previous.index
        } else if matches.count > 1, first == frontmostIndex {
            chosen = matches[1]
        } else {
            chosen = first
        }
        return HoldSwitchCycle(letter: key, index: chosen)
    }
}
