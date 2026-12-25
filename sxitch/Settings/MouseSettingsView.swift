import SwiftUI

struct MouseSettingsView: View, SettingsTab {
    static let tabID = "mouse"
    static let tabTitle = "Mouse"
    static let tabIcon = "computermouse"

    private var usState = userState.shared

    @AppStorage(MouseSelectionSettings.enabledKey) private var enabled = false
    @AppStorage(MouseSelectionSettings.sensitivityKey) private var sensitivity: Double = 1
    @AppStorage(MouseSelectionSettings.windowPickerKey) private var windowPicker = true

    var body: some View {
        Form {
            Section {
                Toggle("Enable mouse selection", isOn: $enabled)
                    .disabled(!usState.isPro)
                HStack {
                    Text("Sensitivity")
                    SettingInfoTip(text: "How far the mouse has to move before it takes over the selection, after the switcher opens or you navigate with the keyboard. Higher values need less movement.")
                    Slider(value: $sensitivity, in: MouseSelectionSettings.sensitivityRange)
                    Text(String(format: "%.1f×", sensitivity))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
                .disabled(!usState.isPro || !enabled)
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
                    title: "Mouse Selection",
                    tip: "While the switcher is open, hover an app to select it. Anywhere else, the screen is split into equal slices around the switcher, one per app, and the slice the cursor is in is selected. Click anywhere to pick the selection, or hold the multi-open modifier and click to queue it. Right-click outside the switcher or press Escape to close it."
                )
            }

            Section {
                ForEach(MouseSelectionSettings.layouts, id: \.style) { layout in
                    MouseLayoutToggle(style: layout.style, label: layout.label)
                }
                HStack {
                    Toggle("Window picker", isOn: $windowPicker)
                    SettingInfoTip(text: "Also use the mouse to pick between an app's windows, in the layouts enabled above.")
                }
            } header: {
                InfoTipHeader(
                    title: "Use Mouse Selection In",
                    tip: "Where it's off, the mouse works as usual: click an app to pick it, click outside to close."
                )
            }
            .disabled(!usState.isPro || !enabled)
        }
        .formStyle(.grouped)
    }
}

private struct MouseLayoutToggle: View {
    let label: String
    @AppStorage private var isOn: Bool

    init(style: String, label: String) {
        self.label = label
        _isOn = AppStorage(wrappedValue: true, MouseSelectionSettings.layoutKey(style))
    }

    var body: some View {
        Toggle(label, isOn: $isOn)
    }
}
