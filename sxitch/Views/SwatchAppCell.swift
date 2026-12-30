import SwiftUI

/// One app on a swatch strip: a small icon with its name underneath.
struct SwatchAppCell: View {
    let app: any SwitchableApp
    let depth: Int
    let onTap: (any SwitchableApp) -> Void
    let metrics: SwatchCellMetrics
    var isSelected: Bool = false
    var hasSelection: Bool = false

    @Environment(\.modeTheme) private var modeTheme
    @Environment(\.iconStyle) private var iconStyle
    @Environment(\.multiOpenQueue) private var multiOpenQueue
    @Environment(\.multiOpenClick) private var multiOpenClick

    private var isQueued: Bool {
        multiOpenQueue.contains(app.appName.lowercased())
    }

    private var accentColor: Color {
        resolvedAccentColor(from: UserDefaults.standard.string(forKey: "accentColorHex") ?? "system")
            ?? .accentColor
    }

    var body: some View {
        VStack(spacing: 0) {
            icon
            if iconStyle.showName {
                Text(app.appName)
                    .font(.system(size: metrics.fontSize))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .opacity(isSelected || isQueued ? 1 : 0.7)
                    .fontWeight(isSelected || isQueued ? .semibold : .regular)
                    .foregroundStyle(modeTheme.foregroundStyle)
                    .frame(width: metrics.width, height: metrics.nameHeight)
            }
        }
        .frame(width: metrics.width, height: metrics.height)
        .opacity(iconStyle.opacity(isSelected: isSelected || isQueued, hasSelection: hasSelection))
        .animation(.easeOut(duration: 0.12), value: isSelected)
        .animation(.easeOut(duration: 0.12), value: isQueued)
        .contentShape(Rectangle())
        .appContextMenu(for: app)
        .onTapGesture {
            if multiOpenClick?(app) == true {
                return
            }
            if let override = app.overrideTap {
                override(app)
            } else {
                modeTheme.appAction(app)
            }
        }
    }

    private var icon: some View {
        Group {
            if let symbol = app.symbolName {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(modeTheme.foregroundStyle)
            } else {
                Image(nsImage: app.icon)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: metrics.iconSize, height: metrics.iconSize)
        .padding(SwatchCellMetrics.outlinePadding)
        .background(
            RoundedRectangle(cornerRadius: metrics.tile * 0.27)
                .fill(accentColor.opacity(isQueued ? 0.3 : 0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: metrics.tile * 0.27)
                .strokeBorder(isSelected ? accentColor : .clear, lineWidth: 2)
        )
        .overlay(alignment: .topTrailing) {
            if iconStyle.showBadge,
               let nextChar = app.appName.nextTypedCharacter(afterTyped: depth)
            {
                Text(String(nextChar).uppercased())
                    .foregroundStyle(modeTheme.foregroundStyle)
                    .font(.caption2)
                    .frame(width: 16, height: 16)
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.8))
                    .clipShape(Circle())
            }
        }
    }
}

/// Fixed sizes of a `SwatchAppCell`; the deck is laid out from them.
struct SwatchCellMetrics {
    /// Room for the selection outline around the icon.
    static let outlinePadding: CGFloat = 3

    let iconSize: CGFloat
    let fontSize: CGFloat
    let nameHeight: CGFloat
    let width: CGFloat

    init(_ style: IconStyle) {
        iconSize = 40 * style.scale
        fontSize = switch style.nameFont {
        case .small: 10
        case .regular: 11
        case .large: 13
        }
        nameHeight = style.showName ? fontSize + 3 : 0
        let tile = iconSize + 2 * Self.outlinePadding
        width = style.showName ? max(tile, fontSize * 6) : tile
    }

    var tile: CGFloat {
        iconSize + 2 * Self.outlinePadding
    }

    var height: CGFloat {
        tile + nameHeight
    }
}
