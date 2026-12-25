import AppKit
import Combine
import SwiftUI

/// How a single app enters in the One by One animation.
enum RevealEffect: String, CaseIterable {
    case fade, scale, slide

    var displayName: String {
        switch self {
        case .fade: "Fade"
        case .scale: "Scale Up"
        case .slide: "Slide In"
        }
    }

    /// Start size fraction for `scale`.
    static let startScale: CGFloat = 0.5
    /// Distance an app rises for `slide`.
    static let slideOffset: CGFloat = 18
}

/// The sequence apps enter in. Ranks are zero-based turns: rank 0 goes first.
enum RevealOrder: String, CaseIterable {
    case firstToLast, lastToFirst, centerOut

    var displayName: String {
        switch self {
        case .firstToLast: "First to Last"
        case .lastToFirst: "Last to First"
        case .centerOut: "From the Center"
        }
    }

    /// Ranks for concentric rings, inner to outer. Rings are one continuous
    /// sequence: a ring only starts once the previous one is done.
    func ranks(rings counts: [Int]) -> [[Int]] {
        let total = counts.reduce(0, +)
        var start = 0
        return counts.map { count in
            defer { start += count }
            return (0 ..< count).map { index in
                switch self {
                case .firstToLast: start + index
                case .lastToFirst: total - 1 - start - index
                case .centerOut: start + Self.centerRank(index, of: count)
                }
            }
        }
    }

    /// Ranks for centered lines of apps: rows of a grid or columns of a list.
    func ranks(lines counts: [Int]) -> [[Int]] {
        guard self == .centerOut else { return ranks(rings: counts) }
        let middleLine = Double(counts.count - 1) / 2
        let byDistance = counts.enumerated().flatMap { line, count in
            (0 ..< count).map { index in
                (
                    line: line,
                    index: index,
                    distance: hypot(Double(line) - middleLine, Double(index) - Double(count - 1) / 2)
                )
            }
        }
        .sorted { ($0.distance, $0.line, $0.index) < ($1.distance, $1.line, $1.index) }

        var ranks = counts.map { Array(repeating: 0, count: $0) }
        for (rank, slot) in byDistance.enumerated() {
            ranks[slot.line][slot.index] = rank
        }
        return ranks
    }

    /// The index in a ring its arc grows from.
    func pivot(of count: Int) -> Int {
        switch self {
        case .firstToLast: 0
        case .lastToFirst: max(count - 1, 0)
        case .centerOut: max(count - 1, 0) / 2
        }
    }

    /// Alternates outwards from the pivot: 0, +1, -1, +2, -2…
    private static func centerRank(_ index: Int, of count: Int) -> Int {
        let distance = index - (count - 1) / 2
        return distance > 0 ? 2 * distance - 1 : -2 * distance
    }
}

/// Options of the One by One animation, read live.
enum RevealSettings {
    static let delayKey = "oneByOneDelay"
    static let effectKey = "oneByOneEffect"
    static let orderKey = "oneByOneOrder"
    static let animateCloseKey = "oneByOneAnimateClose"

    static let defaultDelay = 0.03
    static let delayRange = 0.01 ... 0.1

    static let defaults: [String: Any] = [
        delayKey: defaultDelay,
        effectKey: RevealEffect.scale.rawValue,
        orderKey: RevealOrder.firstToLast.rawValue,
        animateCloseKey: true,
    ]

    static var delay: Double {
        let value = UserDefaults.standard.double(forKey: delayKey)
        return value == 0 ? defaultDelay : min(max(value, delayRange.lowerBound), delayRange.upperBound)
    }

    static var animatesClose: Bool {
        UserDefaults.standard.bool(forKey: animateCloseKey)
    }
}

/// When each app enters, in seconds from the start of the reveal.
struct RevealTiming {
    /// How long one app takes to enter.
    let effectDuration: Double
    let gap: Double
    let total: Double

    /// Past this many gaps the gap shrinks instead of the reveal growing:
    /// about 0.4s in all at the default delay, however many apps are open.
    private static let maxGaps = 8.5
    private static let baseEffectDuration = 0.14

    init(count: Int, delay: Double, speed: Double) {
        let gaps = Double(max(count - 1, 0))
        effectDuration = Self.baseEffectDuration * speed
        gap = gaps > Self.maxGaps ? delay * speed * Self.maxGaps / gaps : delay * speed
        total = gap * gaps + effectDuration
    }

    /// Eased 0...1 progress of the app at `rank`.
    func progress(rank: Int, at time: Double) -> Double {
        let linear = min(max((time - gap * Double(rank)) / effectDuration, 0), 1)
        return 1 - pow(1 - linear, 3)
    }
}

/// Drives the One by One animation. A display link moves one clock that every
/// cell and arc reads, so the two stay in step and the reveal can be snapped
/// to its end at any moment, which an in-flight SwiftUI animation can't.
final class SwitcherReveal: NSObject, ObservableObject {
    /// The real switcher's reveal; the settings preview has its own.
    static let shared = SwitcherReveal()

    /// Position in the reveal; nil shows everything.
    @Published private var time: Double?

    /// Called after every step, for anything drawn outside SwiftUI.
    var onStep: (() -> Void)?

    private var timing = RevealTiming(count: 0, delay: RevealSettings.defaultDelay, speed: 1)
    private var isReversed = false
    private var rate = 1.0
    /// How much of the timeline the current run covers.
    private var length = 0.0
    private var startTimestamp: CFTimeInterval?
    private var displayLink: CADisplayLink?
    private var fallback: DispatchWorkItem?
    private var completion: (() -> Void)?

    /// Everything is on screen; no app is hidden or on its way.
    var isComplete: Bool {
        time == nil
    }

    var isPlaying: Bool {
        displayLink != nil
    }

    /// Length of the current run in seconds.
    var duration: Double {
        length / rate
    }

    func progress(rank: Int) -> Double {
        guard let time else { return 1 }
        return timing.progress(rank: rank, at: time)
    }

    /// Hides every app, ready for `play`.
    func hide() {
        stop()
        time = 0
    }

    /// Shows every app at once, dropping any reveal in flight along with its
    /// completion.
    func reset() {
        stop()
        if time != nil {
            time = nil
        }
    }

    /// Reveals the apps, or removes them in the opposite order when
    /// `reversed`. A reversed run leaves them hidden until `reset`.
    /// Reversing a reveal in flight turns it around from where it is.
    /// `maxDuration` speeds the run up if it would take longer than that.
    func play(
        timing: RevealTiming,
        reversed: Bool = false,
        maxDuration: Double = .infinity,
        completion: @escaping () -> Void
    ) {
        let turningPoint = reversed && isPlaying && !isReversed ? time : nil
        stop()
        if turningPoint == nil {
            self.timing = timing
        }
        length = turningPoint ?? timing.total
        self.completion = completion
        isReversed = reversed
        rate = max(1, length / maxDuration)
        time = reversed ? length : 0

        guard let link = (NSScreen.main ?? NSScreen.screens.first)?
            .displayLink(target: self, selector: #selector(step))
        else {
            finish()
            return
        }
        link.add(to: .main, forMode: .common)
        displayLink = link

        // The link doesn't fire while its display is asleep or gone; never
        // leave the apps hidden because of it.
        let fallback = DispatchWorkItem { [weak self] in self?.finish() }
        self.fallback = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.5, execute: fallback)
    }

    /// Jumps to the end of the run and completes it.
    func finish() {
        let completion = completion
        stop()
        time = isReversed ? 0 : nil
        onStep?()
        completion?()
    }

    @objc private func step(_ link: CADisplayLink) {
        // Counted from the first frame, so a slow start delays the reveal
        // instead of skipping its beginning.
        let start = startTimestamp ?? link.timestamp
        startTimestamp = start
        let elapsed = (link.timestamp - start) * rate
        guard elapsed < length else {
            finish()
            return
        }
        time = isReversed ? length - elapsed : elapsed
        onStep?()
    }

    private func stop() {
        displayLink?.invalidate()
        displayLink = nil
        fallback?.cancel()
        fallback = nil
        startTimestamp = nil
        completion = nil
    }
}

/// Draws one app at its point in the reveal. Apply before `navigationPoint`,
/// so the frame it reports is the app's resting place.
private struct RevealModifier: ViewModifier {
    @ObservedObject var reveal: SwitcherReveal
    let rank: Int
    let anchor: UnitPoint

    @AppStorage(RevealSettings.effectKey) private var effect: RevealEffect = .scale

    func body(content: Content) -> some View {
        let progress = reveal.progress(rank: rank)
        // Scoped so a filter or mode spring never picks up a snap to the end.
        content.animation(nil) { view in
            view
                .opacity(progress)
                .scaleEffect(effect == .scale ? RevealEffect.startScale + (1 - RevealEffect.startScale) * progress : 1, anchor: anchor)
                .offset(y: effect == .slide ? RevealEffect.slideOffset * (1 - progress) : 0)
        }
        // Outside the effects, so it measures the app's resting place.
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: RevealSlotsKey.self,
                    value: [rank: geo.frame(in: .named(RevealPanelShape.coordinateSpace))]
                )
            }
        )
    }
}

extension View {
    /// Takes part in the One by One animation as the app at `rank`.
    /// `anchor` is the point it scales up from.
    func revealed(rank: Int, by reveal: SwitcherReveal = .shared, anchor: UnitPoint = .center) -> some View {
        modifier(RevealModifier(reveal: reveal, rank: rank, anchor: anchor))
    }
}

/// Resting frames of the apps in a panel, keyed by rank.
private struct RevealSlotsKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The outline of a grid or list panel. During a reveal it only reaches
/// around the apps that have entered: across the first line, then on to each
/// new one.
struct RevealPanelShape: Shape {
    static let coordinateSpace = "revealPanel"

    let cornerRadius: CGFloat
    /// Frames and progress of the apps in the order they enter; empty for the
    /// whole panel.
    var slots: [(frame: CGRect, progress: Double)] = []

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: cornerRadius).path(in: revealedRect(in: rect))
    }

    func revealedRect(in rect: CGRect) -> CGRect {
        // Rows scrolled out of the panel have no say in its size.
        let visible = slots.compactMap { slot -> (frame: CGRect, progress: Double)? in
            let frame = slot.frame.intersection(rect)
            return frame.isEmpty ? nil : (frame, slot.progress)
        }
        guard let first = visible.first else { return rect }

        // Starts as the first app's slot (the panel's fade brings that in)
        // and stretches towards each next one as it enters.
        var revealed = first.frame
        var all = first.frame
        for slot in visible.dropFirst() {
            all = all.union(slot.frame)
            let target = revealed.union(slot.frame)
            let progress = CGFloat(slot.progress)
            let minX = revealed.minX + (target.minX - revealed.minX) * progress
            let minY = revealed.minY + (target.minY - revealed.minY) * progress
            let maxX = revealed.maxX + (target.maxX - revealed.maxX) * progress
            let maxY = revealed.maxY + (target.maxY - revealed.maxY) * progress
            revealed = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }

        // Keep the panel's own padding, so the last app lands on its full size.
        return CGRect(
            x: revealed.minX - (all.minX - rect.minX),
            y: revealed.minY - (all.minY - rect.minY),
            width: revealed.width + rect.width - all.width,
            height: revealed.height + rect.height - all.height
        )
    }
}

private struct RevealPanelModifier<Surface: ViewModifier>: ViewModifier {
    @ObservedObject var reveal: SwitcherReveal
    let cornerRadius: CGFloat
    let surface: (RevealPanelShape) -> Surface

    @State private var slots: [Int: CGRect] = [:]

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: RevealPanelShape.coordinateSpace)
            .onPreferenceChange(RevealSlotsKey.self) { slots = $0 }
            .modifier(surface(shape))
    }

    private var shape: RevealPanelShape {
        guard !reveal.isComplete else { return RevealPanelShape(cornerRadius: cornerRadius) }
        return RevealPanelShape(
            cornerRadius: cornerRadius,
            slots: slots.sorted { $0.key < $1.key }.map { ($0.value, reveal.progress(rank: $0.key)) }
        )
    }
}

extension View {
    /// Draws a grid or list panel whose outline grows with its apps.
    func revealingPanel(
        cornerRadius: CGFloat,
        by reveal: SwitcherReveal = .shared,
        surface: @escaping (RevealPanelShape) -> some ViewModifier
    ) -> some View {
        modifier(RevealPanelModifier(reveal: reveal, cornerRadius: cornerRadius, surface: surface))
    }
}

/// The glass behind one ring of the radial layout. During a reveal it only
/// covers the apps that have entered, growing from the first one's slot.
struct RevealingArc: View {
    @ObservedObject var reveal = SwitcherReveal.shared
    let ranks: [Int]
    /// The index the arc grows from.
    let pivot: Int
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    /// Center of the first slot, and the angle between slots.
    let startAngle: Double
    let spacing: Double
    let edgeSoftness: CGFloat

    var body: some View {
        // How much of each slot is still missing. The pivot's own slot opens
        // from its near edge on a one-way sweep, and both ways otherwise.
        let missing = ranks.map { 1 - reveal.progress(rank: $0) }
        let before = missing.prefix(pivot).reduce(0, +)
        let after = missing.dropFirst(pivot + 1).reduce(0, +)
        let own = missing.indices.contains(pivot) ? missing[pivot] : 0
        let ownBefore = pivot == 0 ? 0 : (pivot == ranks.count - 1 ? own : own / 2)
        let end = startAngle + spacing * (Double(ranks.count) - 0.5)

        Color.clear.glassSurface(in: ArcSegment(
            innerRadius: innerRadius,
            outerRadius: outerRadius,
            startAngle: Angle(radians: startAngle - spacing / 2 + spacing * (before + ownBefore)),
            endAngle: Angle(radians: end - spacing * (after + own - ownBefore))
        ), edgeSoftness: edgeSoftness)
            .opacity(missing.allSatisfy { $0 == 1 } ? 0 : 1)
    }
}
