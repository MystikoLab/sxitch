import CoreGraphics
import Foundation

/// Where one swatch strip sits: a spoke around `pin`, reaching from `bottom`
/// outwards for `length`. The angle is in degrees clockwise from upright.
struct SwatchPlacement: Equatable {
    var pin: CGPoint
    var angle: Double
    var bottom: CGFloat
    var length: CGFloat

    /// The strip standing upright, relative to the pin.
    func strip(width: CGFloat) -> CGRect {
        CGRect(x: -width / 2, y: -bottom - length, width: width, height: length)
    }

    /// Turns the upright strip into place.
    var transform: CGAffineTransform {
        CGAffineTransform(translationX: pin.x, y: pin.y).rotated(by: CGFloat(angle * .pi / 180))
    }

    func frame(width: CGFloat) -> CGRect {
        strip(width: width).applying(transform)
    }
}

/// Fans swatch strips out like an open paint deck: the first stands upright
/// and each next one leans a step further to the right, overlapping its
/// neighbour only at the bottom.
struct SwatchDeck {
    private static let step = 10.0
    /// Distance between two strips' bottom ends, as a share of their width.
    private static let bottomSpacing: CGFloat = 0.8

    /// The strips around a pin at zero.
    let placements: [SwatchPlacement]
    /// How far up a strip its apps start: past the key, and past where the
    /// neighbouring strip covers it.
    let base: CGFloat
    /// The deck's extent around the pin.
    let bounds: CGRect

    /// `clearance` is how far apart two strips' center lines have to be for
    /// the upper one not to cover the lower one's apps. A strip is as long as
    /// its base and its entry in `contentLengths` together.
    init(contentLengths: [CGFloat], width: CGFloat, clearance: CGFloat, minBase: CGFloat) {
        let count = contentLengths.count
        let spread = CGFloat(sin(Self.step * .pi / 180))
        let bottom = width * Self.bottomSpacing / spread
        let base = count > 1 ? max(minBase, clearance / spread - bottom) : minBase
        self.base = base
        placements = contentLengths.enumerated().map { index, length in
            SwatchPlacement(pin: .zero, angle: Double(index) * Self.step, bottom: bottom, length: base + length)
        }
        let extent = placements.reduce(CGRect.null) { $0.union($1.frame(width: width)) }
        bounds = extent.isNull ? .zero : extent
    }
}
