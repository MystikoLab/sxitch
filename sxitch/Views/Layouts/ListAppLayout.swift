import SwiftUI

struct ListAppLayout: View {
    let apps: [any SwitchableApp]
    let typed: String
    let onTap: (any SwitchableApp) -> Void
    var selection: String?

    @Environment(\.modeTheme) var modeTheme
    @AppStorage(RevealSettings.orderKey) private var revealOrder: RevealOrder = .firstToLast

    private var chunkedApps: [[any SwitchableApp]] {
        apps.chunkedEvenly(maxPerRow: 10) // reuse same helper — "maxPerRow" here means "max per column"
    }

    var body: some View {
        let ranks = revealOrder.ranks(lines: chunkedApps.map(\.count))
        HStack(alignment: .top, spacing: 0) {
            ForEach(chunkedApps.indices, id: \.self) { columnIndex in
                VStack(spacing: 0) {
                    ForEach(Array(chunkedApps[columnIndex].enumerated()), id: \.element.id) { index, app in
                        RunningAppListCell(
                            app: app,
                            depth: typed.count,
                            onTap: onTap,
                            isSelected: isSelected(app),
                            hasSelection: selection != nil
                        )
                        .revealed(rank: ranks[columnIndex][index])
                        .navigationPoint(app.appName.lowercased())
                    }
                }
                // Columns take their widest row's width instead of whatever
                // width the panel was last laid out at.
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(6)
        .navigationFlowAxis(.vertical)
    }

    private func isSelected(_ app: any SwitchableApp) -> Bool {
        guard let selection else { return false }
        return app.appName.lowercased() == selection
    }
}
