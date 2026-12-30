import SwiftUI

struct GridAppLayout: View {
    let apps: [any SwitchableApp]
    let typed: String
    let onTap: (any SwitchableApp) -> Void
    var selection: String?

    @Environment(\.modeTheme) var modeTheme
    @Environment(\.iconStyle) private var iconStyle
    @AppStorage(WindowPreviewSettings.enabledKey) private var previewsEnabled = false
    /// Read so the cells redraw when the size changes; the value itself
    /// goes through `WindowPreviewSettings.width`.
    @AppStorage(WindowPreviewSettings.sizeKey) private var previewSize = WindowPreviewSize.medium.rawValue

    @AppStorage(RevealSettings.orderKey) private var revealOrder: RevealOrder = .firstToLast

    private var activePreviewWidth: CGFloat? {
        previewsEnabled && WindowPreviewSettings.isActive
            ? WindowPreviewSettings.width : nil
    }

    private var chunkedApps: [[any SwitchableApp]] {
        apps.chunkedEvenly(maxPerRow: maxPerRow)
    }

    /// A row holds at most 10, or fewer if that many wouldn't fit across the
    /// screen the switcher opens on (wide thumbnails or large icon scales).
    private var maxPerRow: Int {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let available = (screen?.visibleFrame.width ?? 1440) * WindowPreviewSettings.maxRowWidthFraction
        // Mirrors RunningAppCell's frame: thumbnail + selection reserve (12
        // each side), or the scaled icon cell; then cell padding (12 each
        // side) + HStack spacing.
        let contentWidth = activePreviewWidth.map { $0 + 24 } ?? max(64, 80 * iconStyle.scale)
        let cellWidth = contentWidth + 24 + iconStyle.spacing
        return min(10, max(1, Int((available + iconStyle.spacing) / cellWidth)))
    }

    var body: some View {
        let ranks = revealOrder.ranks(lines: chunkedApps.map(\.count))
        VStack(spacing: iconStyle.spacing) {
            ForEach(chunkedApps.indices, id: \.self) { rowIndex in
                HStack(spacing: iconStyle.spacing) {
                    ForEach(Array(chunkedApps[rowIndex].enumerated()), id: \.element.id) { index, app in
                        RunningAppCell(
                            app: app,
                            depth: typed.count,
                            onTap: onTap,
                            isSelected: isSelected(app),
                            previewWidth: activePreviewWidth,
                            hasSelection: selection != nil
                        )
                        .revealed(rank: ranks[rowIndex][index])
                        .navigationPoint(app.appName.lowercased())
                    }
                }
            }
        }
        .frame(alignment: .center)
        .navigationFlowAxis(.horizontal)
    }

    private func isSelected(_ app: any SwitchableApp) -> Bool {
        guard let selection else { return false }
        return app.appName.lowercased() == selection
    }
}

extension Array {
    /// Splits the array into `rows` chunks, distributed as evenly as possible.
    /// Earlier rows get the extra items if it doesn't divide evenly.
    func chunkedIntoRows(_ rows: Int) -> [[Element]] {
        guard rows > 0, !isEmpty else { return isEmpty ? [] : [self] }

        let baseSize = count / rows
        let remainder = count % rows

        var result: [[Element]] = []
        var startIndex = 0

        for row in 0 ..< rows {
            let thisRowSize = baseSize + (row < remainder ? 1 : 0)
            guard thisRowSize > 0 else { break }
            let endIndex = startIndex + thisRowSize
            result.append(Array(self[startIndex ..< endIndex]))
            startIndex = endIndex
        }

        return result
    }

    /// Splits into rows of at most `maxPerRow`, balancing items evenly
    /// across the minimum number of rows needed.
    func chunkedEvenly(maxPerRow: Int) -> [[Element]] {
        guard !isEmpty, maxPerRow > 0 else { return [] }
        let rows = (count + maxPerRow - 1) / maxPerRow // ceil(count / maxPerRow)
        return chunkedIntoRows(rows)
    }
}
