import Combine
import CoreGraphics
import KeyboardShortcuts
import SwiftUI

struct KeyboardSettingsView: View, SettingsTab {
    static let tabID = "keyboard"
    static let tabTitle = "Keyboard"
    static let tabIcon = "keyboard"

    private var usState = userState.shared

    @State private var overrides: [String: String] = UserDefaults.standard.keyOverrides
    @State private var newOverrideOriginal: String = ""
    @State private var newOverrideTo: String = ""

    var body: some View {
        Form {
            SwitcherHotkeyPicker(tint: resolvedAccentColor(from: UserDefaults.standard.string(forKey: "accentColorHex") ?? "system") ?? .accentColor)
            Section {
                HStack {
                    Text("Hide mode")
                    Spacer()
                    KeyboardShortcuts.Recorder(for: .hideMode)
                        .disabled(!usState.isPro)
                }
                HStack {
                    Text("Quit mode")
                    Spacer()
                    KeyboardShortcuts.Recorder(for: .quitMode)
                        .disabled(!usState.isPro)
                }
                HStack {
                    Text("Normal mode")
                    Spacer()
                    KeyboardShortcuts.Recorder(for: .normalMode)
                        .disabled(!usState.isPro)
                }
                if !usState.isPro {
                    HStack {
                        Label("Pro", systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            } header: {
                InfoTipHeader(
                    title: "Mode Hotkeys",
                    tip: "While the switcher is open, the shortcut toggles the corresponding action mode."
                )
            }
            MultiOpenSettingsSection()
            HoldSwitchSettingsSection()
            AppHotkeySettingsView()
            Section {
                HStack {
                    InfoTipHeader(
                        title: "Key Overrides",
                        tip: "Override the key that selects an app. Pressing the original key will select apps starting with the override letter instead."
                    )
                    Spacer()
                    if !usState.isPro {
                        Label("Pro", systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    TextField("Original", text: $newOverrideOriginal)
                        .textFieldStyle(.roundedBorder)
                        .disabled(!usState.isPro)
                    TextField("Override", text: $newOverrideTo)
                        .textFieldStyle(.roundedBorder)
                        .disabled(!usState.isPro)
                    Button("Add", systemImage: "plus") { addOverride() }
                        .disabled(!usState.isPro || newOverrideOriginal.trimmingCharacters(in: .whitespaces).count != 1 || newOverrideTo.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                if overrides.isEmpty {
                    Text("No overrides configured yet.")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                        .italic()
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .center)
                } else {
                    ForEach(Array(overrides.keys.sorted()), id: \.self) { original in
                        HStack {
                            Text(original.uppercased())
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 24, height: 24)
                                .background(Color(nsColor: .controlBackgroundColor))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .stroke(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 0.5)
                                )

                            Image(systemName: "arrow.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Text(overrides[original]!.uppercased())
                                .font(.system(size: 13, weight: .semibold))

                            Spacer()

                            Button(role: .destructive) {
                                overrides.removeValue(forKey: original)
                                saveOverrides()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .disabled(!usState.isPro)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func addOverride() {
        let original = newOverrideOriginal.trimmingCharacters(in: .whitespaces).lowercased()
        let override = newOverrideTo.trimmingCharacters(in: .whitespaces).lowercased()
        guard original.count == 1, !override.isEmpty, original != override else { return }
        overrides[original] = override
        saveOverrides()
        newOverrideOriginal = ""
        newOverrideTo = ""
    }

    private func saveOverrides() {
        UserDefaults.standard.keyOverrides = overrides
    }
}

// MARK: - Multi-open

struct MultiOpenSettingsSection: View {
    private var usState = userState.shared

    @AppStorage(MultiOpenSettings.enabledKey) private var enabled = true
    @AppStorage(MultiOpenSettings.modifierKey) private var modifier = MultiOpenModifier.shift.rawValue
    @AppStorage(MultiOpenSettings.orderKey) private var order = MultiOpenOrder.lastOnTop.rawValue
    @AppStorage("hotkey_modifier_config") private var summonConfig: String = "1:right"

    private var clashes: Bool {
        MultiOpenSettings.clashes(
            MultiOpenModifier(rawValue: modifier) ?? .shift,
            summonFamilies: MultiOpenSettings.summonFamilies(from: summonConfig)
        )
    }

    var body: some View {
        Section {
            Toggle("Enable multi-open", isOn: $enabled)
                .disabled(!usState.isPro)
            Picker("Hold to select", selection: $modifier) {
                ForEach(MultiOpenModifier.allCases, id: \.rawValue) { option in
                    Text(option.displayName).tag(option.rawValue)
                }
            }
            .disabled(!usState.isPro || !enabled)
            Picker("Order", selection: $order) {
                ForEach(MultiOpenOrder.allCases, id: \.rawValue) { option in
                    Text(option.displayName).tag(option.rawValue)
                }
            }
            .disabled(!usState.isPro || !enabled)
            if enabled, clashes {
                Label(
                    "The switcher hotkey uses this modifier, so multi-open is off. Pick a different one.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }
            if !usState.isPro {
                HStack {
                    Label("Pro", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        } header: {
            InfoTipHeader(
                title: "Multi-open",
                tip: "Hold the modifier while the switcher is open and pick apps by typing, Return or clicking. Release it to run the current mode's action on all of them in the order picked. Picking an app again removes it; Escape clears the selection."
            )
        }
    }
}

struct HoldSwitchSettingsSection: View {
    @AppStorage(HoldSwitchSettings.enabledKey) private var enabled = false
    @AppStorage(HoldSwitchSettings.showPanelKey) private var showPanel = true
    @AppStorage(HoldSwitchSettings.cycleKey) private var cycleOnRepeat = true
    @AppStorage("hotkey_keycode") private var summonKeycode = 256
    @AppStorage("hotkey_modifier_config") private var summonConfig: String = "1:right"

    private var available: Bool {
        HoldSwitchSettings.available(
            summonKeycode: summonKeycode,
            summonFamilies: MultiOpenSettings.summonFamilies(from: summonConfig)
        )
    }

    var body: some View {
        Section {
            Toggle("Enable hold to switch", isOn: $enabled)
                .disabled(!available)
            Toggle("Show switcher while held", isOn: $showPanel)
                .disabled(!available || !enabled)
            Toggle("Cycle on repeat", isOn: $cycleOnRepeat)
                .disabled(!available || !enabled)
            if !available {
                Label(
                    "Hold to switch needs a modifier-only switcher hotkey without Caps Lock.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }
        } header: {
            InfoTipHeader(
                title: "Hold to switch",
                tip: "Hold the switcher hotkey and press a letter to switch to the first running app starting with it. Press the letter again to cycle through the others. Releasing the hotkey closes the switcher. While on, the hotkey plus a letter no longer reaches other apps."
            )
        }
    }
}

// MARK: - Reusable switcher hotkey picker (settings + onboarding)

struct SwitcherHotkeyPicker: View {
    /// Accent for active keys; onboarding passes whitish to avoid the system accent.
    var tint: Color

    @AppStorage("hotkey_modifier_config") private var modifierConfig: String = "1:right"
    /// 256 == "None" (modifier-only). Must match the value registered in
    /// AppDelegate.registerDefaultSettings(), otherwise the picker shows a
    /// different hotkey than the event tap actually listens for.
    @AppStorage("hotkey_keycode") private var keycode: Int = 256

    private func stateFor(family: Int, side: String) -> Int {
        for entry in modifierConfig.split(separator: ",") {
            let parts = entry.split(separator: ":")
            guard parts.count == 2, let f = Int(parts[0]), f == family else { continue }
            let s = String(parts[1])
            if s == side {
                return 1
            }
            if s == "either" {
                return 2
            }
        }
        return 0
    }

    private func cycleKey(family: Int, side: String) {
        let current = stateFor(family: family, side: side)
        var entries = modifierConfig.split(separator: ",").compactMap { entry -> (Int, String)? in
            let parts = entry.split(separator: ":")
            guard parts.count == 2, let f = Int(parts[0]) else { return nil }
            return (f, String(parts[1]))
        }
        entries.removeAll { $0.0 == family }
        if current == 0 {
            entries.append((family, side))
        } else if current == 1 {
            entries.append((family, "either"))
        }
        modifierConfig = entries.map { "\($0.0):\($0.1)" }.joined(separator: ",")
    }

    private let keyNames: [Int: String] = [0: "Option", 1: "Command", 2: "Shift", 3: "Control"]
    private let keySymbols: [Int: String] = [0: "⌥", 1: "⌘", 2: "⇧", 3: "⌃"]

    @ViewBuilder
    private func keyboardKeyView(family: Int, side: String, width: CGFloat? = nil) -> some View {
        let accent = tint
        let stateVal = stateFor(family: family, side: side)
        let symbol = keySymbols[family] ?? ""
        let name = keyNames[family] ?? ""
        let modeText: String = {
            switch stateVal {
            case 0: return "off"
            case 1: return side == "left" ? "◀" : "▶"
            case 2: return "⇔"
            default: return ""
            }
        }()
        Button {
            cycleKey(family: family, side: side)
        } label: {
            VStack(spacing: 0) {
                Text(symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(name)
                    .font(.system(size: 8, weight: .medium))
                    .lineLimit(1)
                Text(modeText)
                    .font(.system(size: 7, weight: .bold))
                    .lineLimit(1)
                    .opacity(stateVal == 0 ? 0.35 : 1)
                    .padding(.top, 1)
            }
            .frame(minHeight: 44)
            .frame(maxWidth: width == nil ? .infinity : width)
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(stateVal == 0 ? Color(nsColor: .controlBackgroundColor) :
                        stateVal == 1 ? accent :
                        accent.opacity(0.12))
            )
            .foregroundColor(stateVal == 0 ? .primary :
                stateVal == 1 ? (tint == .white ? Color.black : Color.white) :
                accent)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(stateVal == 0 ? Color(nsColor: .separatorColor).opacity(0.6) :
                        stateVal == 1 ? accent :
                        accent.opacity(0.6),
                        lineWidth: stateVal == 0 ? 0.5 : 2)
            )
        }
        .buttonStyle(.plain)
        .help(stateVal == 0 ? "\(name): off" :
            stateVal == 1 ? "\(name): \(side) only" :
            "\(name): either")
    }

    var body: some View {
        Section("Switcher Hotkey") {
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    keyboardKeyView(family: 2, side: "left", width: 110)
                    Spacer()
                    keyboardKeyView(family: 2, side: "right", width: 110)
                }
                HStack(spacing: 5) {
                    keyboardKeyView(family: 3, side: "left", width: 60)
                    keyboardKeyView(family: 0, side: "left", width: 60)
                    keyboardKeyView(family: 1, side: "left", width: 90)
                    Text("space")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 0.5)
                        )
                    keyboardKeyView(family: 1, side: "right", width: 90)
                    keyboardKeyView(family: 0, side: "right", width: 60)
                }
            }

            SlidingSegmentedPicker(
                selection: $keycode,
                tint: tint,
                options: [
                    ("None", 256),
                    ("Space", 49),
                    ("Tab", 48),
                    ("Return", 36),
                ]
            )
            .onAppear {
                migrateLegacyModifierConfigIfNeeded()
            }
        }
    }

    private func migrateLegacyModifierConfigIfNeeded() {
        if UserDefaults.standard.object(forKey: "hotkey_modifier_config") == nil {
            let oldStr = UserDefaults.standard.string(forKey: "hotkey_modifiers") ?? ""
            if oldStr.isEmpty {
                let oldValue = UserDefaults.standard.integer(forKey: "hotkey_modifier")
                if oldValue > 0 {
                    let family: Int = {
                        switch oldValue {
                        case 58, 61: return 0
                        case 55, 54: return 1
                        case 56, 60: return 2
                        case 59, 62: return 3
                        case 57: return 4
                        default: return 0
                        }
                    }()
                    let rightCodes = [61, 54, 60, 62, 57]
                    let side = oldValue == rightCodes[family] ? "right" : "left"
                    let sided = UserDefaults.standard.bool(forKey: "hotkey_sided")
                    modifierConfig = "\(family):\(sided ? side : "either")"
                }
            } else {
                let entries = oldStr.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.map { code -> String in
                    let family: Int = {
                        switch code {
                        case 58, 61: return 0
                        case 55, 54: return 1
                        case 56, 60: return 2
                        case 59, 62: return 3
                        case 57: return 4
                        default: return 0
                        }
                    }()
                    let rightCodes = [61, 54, 60, 62, 57]
                    let side = code == rightCodes[family] ? "right" : "left"
                    return "\(family):\(side)"
                }
                modifierConfig = entries.joined(separator: ",")
            }
        }
    }
}

struct SlidingSegmentedPicker: View {
    @Binding var selection: Int
    var tint: Color = .accentColor
    let options: [(label: String, value: Int)]
    @State private var segmentFrames: [Int: CGRect] = [:]

    private struct FramePreferenceKey: PreferenceKey {
        static var defaultValue: [Int: CGRect] = [:]
        static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
            value.merge(nextValue()) { $1 }
        }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            // Sliding highlight
            if let frame = segmentFrames[selection] {
                RoundedRectangle(cornerRadius: 6)
                    .fill(tint)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: 0)
                    .animation(.spring(response: 0.3, dampingFraction: 0.8), value: selection)
            }

            HStack(spacing: 0) {
                ForEach(options, id: \.value) { option in
                    let isActive = selection == option.value
                    Text(option.label)
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .foregroundColor(isActive ? (tint == .white ? Color.black : Color.white) : .primary)
                        .contentShape(Rectangle())
                        .background(
                            GeometryReader { geo in
                                Color.clear
                                    .preference(key: FramePreferenceKey.self,
                                                value: [option.value: geo.frame(in: .named("picker"))])
                            }
                        )
                        .onTapGesture {
                            selection = option.value
                        }
                }
            }
        }
        .coordinateSpace(name: "picker")
        .onPreferenceChange(FramePreferenceKey.self) { frames in
            segmentFrames = frames
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.5)
        )
    }
}
