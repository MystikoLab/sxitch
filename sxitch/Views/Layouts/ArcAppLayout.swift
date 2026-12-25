import SwiftUI

/// Apps on an arc over the top that widens with every app, continuing on
/// larger arcs around it. See `ArcGeometry` for how they are sized.
struct ArcAppLayout: View {
    let apps: [any SwitchableApp]
    let typed: String
    let onTap: (any SwitchableApp) -> Void
    var selection: String?

    @Environment(\.iconStyle) private var iconStyle
    @AppStorage("keyboardNavigationEnabled") private var keyboardNavigationEnabled = true
    @AppStorage(RevealSettings.orderKey) private var revealOrder: RevealOrder = .firstToLast

    /// Same slot as the Circle layout: a 60pt icon plus room for the badge,
    /// selection and name.
    private var slotSize: CGFloat {
        60 * iconStyle.scale + 50
    }

    private let edgeSoftness: CGFloat = 1.5 // glass rim feather, in points
    private let arcGap: CGFloat = 20 // clearance between the edges of two arcs
    private let margin: CGFloat = 12 // keeps the glass rim off the window's edge

    var body: some View {
        let geometry = ArcGeometry(count: apps.count, slotSize: slotSize, gap: arcGap, available: available)
        let arcs = geometry.arcs
        let slices = slices(of: arcs)
        let ranks = revealOrder.ranks(rings: arcs.map(\.count))
        let bounds = geometry.bounds.insetBy(dx: -margin, dy: -margin)
        let diameter = (geometry.outerRadius + margin) * 2

        ZStack {
            ForEach(arcs.indices, id: \.self) { index in
                arcView(arcs[index], apps: slices[index], ranks: ranks[index])
            }
        }
        // Drawn on the full circle's canvas, then cropped to the part in use.
        .frame(width: diameter, height: diameter)
        .offset(x: -bounds.midX, y: -bounds.midY)
        .frame(width: bounds.width, height: bounds.height)
        .navigationFlowAxis(nil)
    }

    private var available: CGSize {
        let size = NSScreen.underMouse?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let fraction = WindowPreviewSettings.maxRowWidthFraction
        return CGSize(width: size.width * fraction, height: size.height * fraction)
    }

    private func slices(of arcs: [ArcGeometry.Arc]) -> [[any SwitchableApp]] {
        var start = 0
        return arcs.map { arc in
            defer { start += arc.count }
            return Array(apps[start ..< start + arc.count])
        }
    }

    private func arcView(_ arc: ArcGeometry.Arc, apps: [any SwitchableApp], ranks: [Int]) -> some View {
        ZStack {
            RevealingArc(
                ranks: ranks,
                pivot: revealOrder.pivot(of: arc.count),
                innerRadius: arc.radius - slotSize / 2,
                outerRadius: arc.radius + slotSize / 2,
                startAngle: arc.startAngle,
                spacing: arc.spacing,
                edgeSoftness: edgeSoftness
            )

            ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                let center = arc.center(of: index)
                RunningAppCell(
                    app: app,
                    depth: typed.count,
                    onTap: onTap,
                    isSelected: isSelected(app),
                    reservesSelectionSpace: keyboardNavigationEnabled
                        || MouseSelectionSettings.isActive(inWindowPicker: false),
                    selectionStyle: .fill,
                    hasSelection: selection != nil
                )
                .revealed(rank: ranks[index])
                .navigationPoint(app.appName.lowercased())
                .offset(x: center.x, y: center.y)
            }
        }
    }

    private func isSelected(_ app: any SwitchableApp) -> Bool {
        guard let selection else { return false }
        return app.appName.lowercased() == selection
    }
}
