import SwiftUI

/// Apps grouped by starting letter on a few glass strips, fanned out like a
/// paint deck (see `SwatchGrouping` and `SwatchDeck`). Typing a letter folds the other strips away under its strip,
/// which then splits by the letter that comes next; deleting plays it back.
struct SwatchesAppLayout: View {
    let apps: [any SwitchableApp]
    let typed: String
    let onTap: (any SwitchableApp) -> Void
    var selection: String?

    @Environment(\.modeTheme) private var modeTheme
    @Environment(\.iconStyle) private var iconStyle
    @AppStorage(SwatchSettings.showHeaderKey) private var showHeader = true
    @AppStorage(SwatchSettings.orderKey) private var order: SwatchOrder = .alphabetical
    @AppStorage(RevealSettings.orderKey) private var revealOrder: RevealOrder = .firstToLast

    /// What the strips on screen stand for. Trails `apps` and `typed` while a
    /// transition plays.
    @State private var held: Snapshot?
    @State private var stage: Stage = .open
    @State private var transition: Task<Void, Never>?
    /// The room the unfiltered deck took. Kept while typing: a panel that
    /// resizes halfway would make the strips jump.
    @State private var heldSize: CGSize = .zero

    private struct Snapshot {
        var apps: [any SwitchableApp]
        var typed: String
    }

    private enum Stage {
        /// Every strip in its own place.
        case open
        /// All strips tucked in under `keep`, out of sight. On that one only
        /// `apps` (by ID) are left.
        case hidden(under: SwatchPlacement, keep: String, apps: Set<String>)
        /// The strips lie on top of each other and pass for the one they are
        /// split from, with its apps (by ID) at their distance up that strip.
        case joined(at: SwatchPlacement, distances: [String: CGFloat])
    }

    private enum Layer {
        case glass, content
    }

    /// A strip with its resting place.
    private struct Item: Identifiable {
        let strip: Swatch<any SwitchableApp>
        let placement: SwatchPlacement
        /// How far up the strip each app's center is, by ID.
        let distances: [String: CGFloat]
        /// Same for the key of each group, by prefix.
        let keyDistances: [String: CGFloat]

        var id: String {
            strip.id
        }
    }

    private struct Plan {
        var items: [Item] = []
        var size: CGSize = .zero
    }

    /// How a strip is drawn at the current stage.
    private struct Pose {
        var placement: SwatchPlacement
        var distances: [String: CGFloat]
        var glassOpacity: Double = 1
        var keyOpacity: Double = 1
        var hidesApps = false
        /// The apps that stay visible; nil for all.
        var visibleApps: Set<String>?
        var zIndex: Double
    }

    private let sidePadding: CGFloat = 6
    private let endPadding: CGFloat = 12
    private let keyHeight: CGFloat = 20
    private let groupGap: CGFloat = 12 // between letters when keys are hidden
    private let margin: CGFloat = 12 // keeps the glass rim off the window's edge

    private static let foldDuration = 0.18
    private static let splitDuration = 0.32

    private static var lateFade: Animation {
        let duration = foldDuration * SwitcherAnimation.speed
        return .easeIn(duration: duration * 0.3).delay(duration * 0.7)
    }

    private static var earlyFade: Animation {
        .easeOut(duration: foldDuration * SwitcherAnimation.speed * 0.5)
    }

    private var metrics: SwatchCellMetrics {
        SwatchCellMetrics(iconStyle)
    }

    private var stripWidth: CGFloat {
        metrics.width + 2 * sidePadding
    }

    private var current: Snapshot {
        Snapshot(apps: apps, typed: typed)
    }

    /// The live apps, unless the strips haven't caught up with `typed` yet.
    private var shown: Snapshot {
        guard let held else { return current }
        if case .open = stage, held.typed == typed {
            return current
        }
        return held
    }

    var body: some View {
        let shown = shown
        let needed = plan(for: shown).size
        let canvas = canvas(for: shown, needed: needed)
        let plan = plan(for: shown, in: canvas)
        let ranks = revealOrder.ranks(lines: [plan.items.count])[0]
        let scale = scale(fitting: canvas)

        ZStack(alignment: .topLeading) {
            // All glass goes below all apps, so strips that lie on each other
            // halfway through a transition don't dim one another's apps.
            ForEach([Layer.glass, .content], id: \.self) { layer in
                ForEach(Array(plan.items.enumerated()), id: \.element.id) { index, item in
                    let pose = pose(of: item, at: index, isLast: index == plan.items.count - 1)
                    let frame = item.placement.frame(width: stripWidth)
                    Group {
                        switch layer {
                        case .glass: glassView(pose: pose)
                        case .content: contentView(item, pose: pose, typedCount: shown.typed.count)
                        }
                    }
                    .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
                    // The whole swatch takes one turn, growing in place.
                    .revealed(rank: ranks[index], anchor: UnitPoint(
                        x: frame.midX / max(canvas.width, 1), y: frame.midY / max(canvas.height, 1)
                    ))
                    .zIndex(pose.zIndex + (layer == .content ? Double(plan.items.count) + 2 : 0))
                }
            }
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: canvas.width * scale, height: canvas.height * scale, alignment: .topLeading)
        .navigationFlowAxis(nil)
        .onAppear { held = current }
        .onDisappear { transition?.cancel() }
        .onChange(of: apps.map(\.id)) { _, _ in
            if held?.typed == typed {
                held = current
            }
        }
        .onChange(of: typed) { _, _ in change(to: current) }
    }

    // MARK: Layout

    private func canvas(for snapshot: Snapshot, needed: CGSize) -> CGSize {
        if snapshot.typed.isEmpty, case .open = stage {
            return needed
        }
        return CGSize(width: max(heldSize.width, needed.width), height: max(heldSize.height, needed.height))
    }

    /// Lays the strips out in the middle of `canvas`, or of just the room they
    /// need.
    private func plan(for snapshot: Snapshot, in canvas: CGSize? = nil) -> Plan {
        let metrics = metrics
        let spacing = iconStyle.spacing / 2
        let strips = SwatchGrouping.swatches(snapshot.apps, typed: snapshot.typed, order: order) { $0.appName }
        let clearance = (stripWidth + metrics.width) / 2
        let minBase = endPadding + (showHeader ? keyHeight : 0)

        // Bottom to top from where the apps start: each group's key is below
        // its apps, which sets it off from the group underneath.
        let contents = strips.map { strip in
            var apps: [String: CGFloat] = [:]
            var keys: [String: CGFloat] = [:]
            var top: CGFloat = 0
            for (index, group) in strip.groups.reversed().enumerated() {
                if index > 0 {
                    let height = showHeader ? keyHeight : groupGap
                    keys[group.prefix] = top + height / 2
                    top += height
                }
                for (row, app) in group.items.reversed().enumerated() {
                    if row > 0 {
                        top += spacing
                    }
                    apps[app.id] = top + metrics.height / 2
                    top += metrics.height
                }
            }
            return (apps: apps, keys: keys, length: top + endPadding)
        }
        let deck = SwatchDeck(
            contentLengths: contents.map(\.length), width: stripWidth, clearance: clearance, minBase: minBase
        )

        var plan = Plan()
        plan.size = CGSize(width: deck.bounds.width + 2 * margin, height: deck.bounds.height + 2 * margin)
        let canvas = canvas ?? plan.size
        let pin = CGPoint(
            x: (canvas.width - deck.bounds.width) / 2 - deck.bounds.minX,
            y: (canvas.height - deck.bounds.height) / 2 - deck.bounds.minY
        )
        for (index, strip) in strips.enumerated() {
            var placement = deck.placements[index]
            placement.pin = pin
            var keys = contents[index].keys.mapValues { $0 + deck.base }
            if let last = strip.groups.last {
                keys[last.prefix] = endPadding + keyHeight / 2 - 4
            }
            plan.items.append(Item(
                strip: strip,
                placement: placement,
                distances: contents[index].apps.mapValues { $0 + deck.base },
                keyDistances: keys
            ))
        }
        return plan
    }

    /// Many strips swing out far; shrink the whole thing on screens that don't
    /// have the room.
    private func scale(fitting size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0,
              let screen = NSScreen.underMouse?.visibleFrame.size
        else { return 1 }
        return min(1, 0.95 * screen.width / size.width, 0.95 * screen.height / size.height)
    }

    private func pose(of item: Item, at index: Int, isLast: Bool) -> Pose {
        // Each strip lies on the next one.
        var pose = Pose(placement: item.placement, distances: item.distances, zIndex: -Double(index))
        switch stage {
        case .open:
            break
        case let .hidden(target, keep, apps):
            if item.id == keep {
                pose.visibleApps = apps
                pose.zIndex = 1
            } else {
                pose.placement = target
                pose.placement.length = min(item.placement.length, target.length)
                pose.glassOpacity = 0
                pose.keyOpacity = 0
                pose.hidesApps = true
            }
        case let .joined(target, distances):
            pose.placement = target
            // One sheet of glass, like the single strip has, and the lowest
            // one, so it doesn't cover the other strips' apps.
            pose.glassOpacity = isLast ? 1 : 0
            pose.keyOpacity = 0
            pose.distances = distances
        }
        return pose
    }

    // MARK: Transition

    private func change(to new: Snapshot) {
        transition?.cancel()
        guard let old = held else {
            held = new
            return
        }
        // Interrupted: carry on from where that transition was heading.
        stage = .open
        if old.typed.isEmpty {
            heldSize = plan(for: old).size
        }
        guard let window = Self.switcherWindow, window.isVisible, window.alphaValue > 0,
              SwitcherAnimation.enabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let steps = steps(from: old, to: new)
        else {
            held = new
            Self.switcherWindow?.invalidateShadow()
            return
        }

        let speed = SwitcherAnimation.speed
        transition = Task { @MainActor in
            withAnimation(.easeInOut(duration: Self.foldDuration * speed)) { stage = steps.end }
            guard await followShadow(of: window, for: Self.foldDuration * speed) else { return }

            // Looks the same on screen, but made of the new strips.
            held = new
            stage = steps.start
            guard await followShadow(of: window, for: 0.02) else { return }

            withAnimation(.spring(duration: Self.splitDuration * speed, bounce: 0.15)) { stage = .open }
            _ = await followShadow(of: window, for: Self.splitDuration * speed * 1.5)
        }
    }

    /// The stage the old strips end in and the new ones start from; nil if
    /// neither filter narrows down the other.
    private func steps(from old: Snapshot, to new: Snapshot) -> (end: Stage, start: Stage)? {
        let narrows = new.typed.hasPrefix(old.typed)
        guard narrows || old.typed.hasPrefix(new.typed) else { return nil }
        let wide = narrows ? old : new
        let narrow = narrows ? new : old
        // Both plans share the unfiltered deck's canvas, so the strip that is
        // split is in the same place in either.
        let canvas = canvas(for: wide, needed: plan(for: wide).size)
        guard let parent = plan(for: wide, in: canvas).items.first(where: { item in
            item.strip.items.contains { $0.appName.matchesTyped(narrow.typed) }
        }) else { return nil }

        let staying = parent.strip.items.filter { $0.appName.matchesTyped(narrow.typed) }.map(\.id)
        let hidden = Stage.hidden(under: parent.placement, keep: parent.id, apps: Set(staying))
        let joined = Stage.joined(at: parent.placement, distances: parent.distances)
        return narrows ? (hidden, joined) : (joined, hidden)
    }

    /// Waits while keeping the window's shadow on the moving strips; false if
    /// the transition was cancelled.
    private func followShadow(of window: NSWindow, for duration: Double) async -> Bool {
        let end = ContinuousClock.now + .seconds(duration)
        while ContinuousClock.now < end {
            window.invalidateShadow()
            try? await Task.sleep(for: .milliseconds(16))
            if Task.isCancelled {
                return false
            }
        }
        window.invalidateShadow()
        return true
    }

    private static var switcherWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == "sxitch.switcher" }
    }

    // MARK: Strips

    private func glassView(pose: Pose) -> some View {
        SwatchGlass(placement: pose.placement, width: stripWidth)
            // Strips fade once they are nearly under the one that stays.
            .animation(pose.glassOpacity == 0 ? Self.lateFade : Self.earlyFade) {
                $0.opacity(pose.glassOpacity)
            }
            .allowsHitTesting(false)
    }

    /// Centered on the pin, so turning it swings everything around it.
    private func contentView(_ item: Item, pose: Pose, typedCount: Int) -> some View {
        ZStack {
            if showHeader {
                ForEach(item.strip.groups, id: \.prefix) { group in
                    keyView(group.label, isSeparator: group.prefix != item.strip.groups.last?.prefix)
                        .opacity(isVisible(group, in: pose) ? pose.keyOpacity : 0)
                        .offset(y: -pose.placement.bottom - (item.keyDistances[group.prefix] ?? 0))
                }
            }
            ForEach(item.strip.items, id: \.id) { app in
                let distance = pose.distances[app.id]
                SwatchAppCell(
                    app: app,
                    depth: typedCount,
                    onTap: onTap,
                    metrics: metrics,
                    isSelected: isSelected(app),
                    hasSelection: selection != nil
                )
                .navigationPoint(app.appName.lowercased())
                .offset(y: -pose.placement.bottom - (distance ?? item.distances[app.id] ?? 0))
                .opacity(distance == nil || pose.visibleApps?.contains(app.id) == false ? 0 : 1)
            }
        }
        .frame(width: stripWidth, height: stripWidth)
        .rotationEffect(.degrees(pose.placement.angle))
        .offset(x: pose.placement.pin.x - stripWidth / 2, y: pose.placement.pin.y - stripWidth / 2)
        // Only visible while clear of the strip that stays: gone before they
        // reach it, and back once they have left it.
        .animation(pose.hidesApps
            ? Self.earlyFade
            : Self.earlyFade.delay(Self.foldDuration * SwitcherAnimation.speed * 0.5))
        { $0.opacity(pose.hidesApps ? 0 : 1) }
    }

    /// A letter; between two groups it doubles as the line separating them.
    private func keyView(_ label: String, isSeparator: Bool) -> some View {
        HStack(spacing: 6) {
            if isSeparator {
                Capsule().frame(height: 1).opacity(0.4)
            }
            Text(label)
                .font(.headline)
                .lineLimit(1)
                .fixedSize()
            if isSeparator {
                Capsule().frame(height: 1).opacity(0.4)
            }
        }
        .foregroundStyle(modeTheme.foregroundStyle)
        .opacity(0.7)
        .frame(width: metrics.width, height: keyHeight)
    }

    private func isVisible(_ group: SwatchGroup<any SwitchableApp>, in pose: Pose) -> Bool {
        guard let visible = pose.visibleApps else { return true }
        return group.items.contains { visible.contains($0.id) }
    }

    private func isSelected(_ app: any SwitchableApp) -> Bool {
        guard let selection else { return false }
        return app.appName.lowercased() == selection
    }
}

/// The glass of one strip. Animates its placement rather than its frame, so it
/// swings around the pin along with the apps on it.
private struct SwatchGlass: View, Animatable {
    var placement: SwatchPlacement
    let width: CGFloat

    var animatableData: AnimatablePair<
        AnimatablePair<CGFloat, CGFloat>, AnimatablePair<Double, AnimatablePair<CGFloat, CGFloat>>
    > {
        get {
            AnimatablePair(
                AnimatablePair(placement.pin.x, placement.pin.y),
                AnimatablePair(placement.angle, AnimatablePair(placement.bottom, placement.length))
            )
        }
        set {
            placement.pin = CGPoint(x: newValue.first.first, y: newValue.first.second)
            placement.angle = newValue.second.first
            placement.bottom = newValue.second.second.first
            placement.length = newValue.second.second.second
        }
    }

    var body: some View {
        let frame = placement.frame(width: width)
        Color.clear
            .modernMacBackground(in: SwatchStripShape(
                strip: placement.strip(width: width),
                transform: placement.transform
                    .concatenating(CGAffineTransform(translationX: -frame.minX, y: -frame.minY))
            ))
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            // Already interpolated above; a second pass would lag behind.
            .transaction { $0.animation = nil }
    }
}

/// The outline of a tilted strip. Glass takes the tilted outline rather than
/// being rotated itself, like the arcs do.
private struct SwatchStripShape: Shape {
    let strip: CGRect
    let transform: CGAffineTransform

    func path(in _: CGRect) -> Path {
        RoundedRectangle(cornerRadius: 16).path(in: strip).applying(transform)
    }
}
