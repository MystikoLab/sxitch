import CoreGraphics
import Foundation

/// Places apps on concentric arcs opening from the top. Angles use SwiftUI's
/// axes: they grow clockwise from the right, and the arcs' center is zero.
struct ArcGeometry {
    struct Arc: Equatable {
        let count: Int
        let radius: CGFloat
        /// Angle between neighbouring apps.
        let spacing: Double

        /// Center of the first app; the arc is centered on the top.
        var startAngle: Double {
            -.pi / 2 - spacing * Double(count - 1) / 2
        }

        /// The angle the arc covers, including the outer halves of its end slots.
        var sweep: Double {
            spacing * Double(count)
        }

        func center(of index: Int) -> CGPoint {
            let angle = startAngle + spacing * Double(index)
            return CGPoint(x: radius * CGFloat(cos(angle)), y: radius * CGFloat(sin(angle)))
        }
    }

    /// Apps on the innermost arc once it spans a half circle.
    private static let innerCapacity = 5
    private static let preferredSweep = Double.pi
    private static let maxSweep = 1.5 * Double.pi
    private static let sweepStep = Double.pi / 12

    let arcs: [Arc]
    let slotSize: CGFloat

    /// Keeps to half circles, and only wraps further around when the arcs
    /// would otherwise outgrow `available`. If nothing fits, the sweep that
    /// sticks out the least wins.
    init(count: Int, slotSize: CGFloat, gap: CGFloat, available: CGSize) {
        self.slotSize = slotSize
        var best: [Arc] = []
        var leastOverflow = CGFloat.infinity
        for sweep in stride(from: Self.preferredSweep, through: Self.maxSweep + 0.0001, by: Self.sweepStep) {
            let arcs = Self.arcs(count: count, slotSize: slotSize, gap: gap, limit: min(sweep, Self.maxSweep))
            let size = Self.bounds(of: arcs, slotSize: slotSize).size
            let overflow = max(size.width / available.width, size.height / available.height, 1)
            if overflow < leastOverflow {
                best = arcs
                leastOverflow = overflow
            }
            if overflow == 1 {
                break
            }
        }
        arcs = best
    }

    /// The arcs' extent around their shared center.
    var bounds: CGRect {
        Self.bounds(of: arcs, slotSize: slotSize)
    }

    var outerRadius: CGFloat {
        (arcs.last?.radius ?? 0) + slotSize / 2
    }

    /// Fills each arc up to `limit` before starting the next one outside it.
    private static func arcs(count: Int, slotSize: CGFloat, gap: CGFloat, limit: Double) -> [Arc] {
        var arcs: [Arc] = []
        var remaining = count
        var radius = slotSize * CGFloat(innerCapacity) / .pi
        while remaining > 0 {
            let spacing = Double(slotSize / radius)
            // The tolerance keeps rounding from costing an exact fit its last app.
            let capacity = max(1, Int(limit / spacing + 0.0001))
            let taken = min(remaining, capacity)
            arcs.append(Arc(count: taken, radius: radius, spacing: spacing))
            remaining -= taken
            radius += slotSize + gap
        }
        return arcs
    }

    private static func bounds(of arcs: [Arc], slotSize: CGFloat) -> CGRect {
        var bounds = CGRect.null
        func include(radius: CGFloat, angle: Double) {
            let point = CGPoint(x: radius * CGFloat(cos(angle)), y: radius * CGFloat(sin(angle)))
            bounds = bounds.union(CGRect(origin: point, size: .zero))
        }

        for arc in arcs {
            let inner = arc.radius - slotSize / 2
            let outer = arc.radius + slotSize / 2
            let start = -Double.pi / 2 - arc.sweep / 2
            let end = -Double.pi / 2 + arc.sweep / 2
            for angle in [start, end] {
                include(radius: inner, angle: angle)
                include(radius: outer, angle: angle)
            }
            // The arc bulges past its corners at the top and, from a half
            // circle on, at the sides.
            include(radius: outer, angle: -.pi / 2)
            if arc.sweep >= .pi {
                include(radius: outer, angle: 0)
                include(radius: outer, angle: .pi)
            }
            // Apps stay upright, so the end ones can poke out of the glass.
            for index in [0, arc.count - 1] {
                let center = arc.center(of: index)
                bounds = bounds.union(CGRect(
                    x: center.x - slotSize / 2, y: center.y - slotSize / 2,
                    width: slotSize, height: slotSize
                ))
            }
        }
        return bounds.isNull ? .zero : bounds
    }
}
