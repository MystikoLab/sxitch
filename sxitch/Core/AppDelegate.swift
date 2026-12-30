import Carbon.HIToolbox
import Cocoa
import Combine
import KeyboardShortcuts
import SwiftUI

/// NSHostingView only reports "this click can move the window" where the
/// SwiftUI hit-test finds no content, and the full-bleed panel content
/// (material background + clip) defeats that — leaving
/// `isMovableByWindowBackground` dead. Forcing YES restores background
/// dragging; a plain click (no movement) still reaches the app cells.
final class SwitcherHostingView: NSHostingView<ContentView> {
    override var mouseDownCanMoveWindow: Bool {
        true
    }

    /// Called whenever SwiftUI has committed a layout whose fitting size no
    /// longer matches the window's content size — the switcher panel then
    /// resizes in the same update cycle so the frame never lags behind the
    /// visible content.
    var resizeHandler: (() -> Void)?

    /// Re-entrancy guard: resizing the window triggers another layout pass.
    private var isResizing = false

    override func layout() {
        super.layout()
        guard !isResizing else { return }
        let newSize = fittingSize
        guard newSize.width > 0, newSize.height > 0,
              let window, window.contentView != nil,
              !window.frame.size.fits(newSize)
        else { return }
        // Defer one tick: fires after layout settles, coalesces several
        // passes in a single frame, and keeps setFrame out of the live
        // layout pass.
        DispatchQueue.main.async { [weak self] in
            guard let self, !isResizing, let handler = resizeHandler else { return }
            isResizing = true
            handler()
            isResizing = false
        }
    }
}

private extension NSSize {
    /// Whether a panel of this size already fits `content`. AppKit rounds
    /// fractional content down where `fittingSize` rounds it up, so chasing
    /// that last point would resize the panel back and forth forever.
    func fits(_ content: NSSize) -> Bool {
        abs(width - content.width) <= 1 && abs(height - content.height) <= 1
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var appState = AppState()
    var window: NSWindow!
    var eventTap: CFMachPort?
    private var suppressActiveAppCheck = false
    private var permissionCheckTimer: Timer?
    var allModifiersHeldPreviously: Bool = false
    var heldModifierKeyCodes: Set<Int64> = []
    /// Last seen state of the multi-open modifier; its release runs the queue.
    private var multiOpenWasHeld = false
    private var cancellables = Set<AnyCancellable>()
    private var registeredModeHotkeyIDs: Set<String> = []

    // Snapshots read by the event-tap callback. The tap runs on its own thread under a
    // hard timeout: enumerating NSWorkspace (which builds an icon per running app) or
    // walking the AX API of another process can easily overrun it, and macOS responds by
    // disabling the tap. These are refreshed on the main thread whenever the switcher is
    // shown or its contents change, so the callback only ever reads memory.
    private let cacheLock = NSLock()
    private var cachedAppNames: [String] = []
    private var cachedDrillWindows: [WindowInfo] = []

    var proState = userState.shared
    /// True from a locked summon until its re-check and prompt are done, so
    /// repeated hotkey presses don't stack alerts.
    private var isHandlingLockedUse = false

    let flagForKeyCode: [Int64: CGEventFlags] = [
        58: .maskAlternate,
        61: .maskAlternate,
        55: .maskCommand,
        54: .maskCommand,
        56: .maskShift,
        60: .maskShift,
        59: .maskControl,
        62: .maskControl,
        57: .maskAlphaShift,
    ]

    let familyLeftCodes: [Int] = [58, 55, 56, 59, 57]
    let familyRightCodes: [Int] = [61, 54, 60, 62, 57]

    private func windowConfig() {
        window.level = NSWindow.Level(NSWindow.Level.floating.rawValue + 100)

        // `.fullScreenAuxiliary` lets the panel appear over a full-screen app's
        // Space; without it the summon orders the panel "visible" but nothing is
        // drawn, and the tap then swallows keystrokes meant for that app.
        window.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
        ]
    }

    /// macOS periodically re-parents windows back to their original space — after
    /// sleep/wake, screen-lock/unlock, display hot-plugs and Mission Control —
    /// dropping the window's `canJoinAllSpaces` behavior in the process. Re-applying
    /// the config on every summon and on those system events is the known fix:
    /// setting the same values is cheap and keeps the switcher following spaces.
    @objc func reapplyWindowBehavior() {
        guard window != nil else { return }
        windowConfig()
    }

    private func observeSpaceRelinquishingSystemEvents() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        // Screen lock/unlock and login-window transitions.
        workspaceCenter.addObserver(
            self,
            selector: #selector(reapplyWindowBehavior),
            name: NSWorkspace.sessionDidResignActiveNotification,
            object: nil
        )
        workspaceCenter.addObserver(
            self,
            selector: #selector(reapplyWindowBehavior),
            name: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil
        )
        // Sleep/wake.
        workspaceCenter.addObserver(
            self,
            selector: #selector(reapplyWindowBehavior),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        // Switching spaces re-homes windows; re-asserting here repairs the
        // behavior before the next summon instead of after a restart.
        workspaceCenter.addObserver(
            self,
            selector: #selector(reapplyWindowBehavior),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        // Display hot-plug / resolution change.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reapplyWindowBehavior),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    private func parseModifierConfig() -> [(family: Int, side: String)] {
        let str = UserDefaults.standard.string(forKey: "hotkey_modifier_config") ?? ""
        if str.isEmpty {
            let oldStr = UserDefaults.standard.string(forKey: "hotkey_modifiers") ?? ""
            if oldStr.isEmpty {
                let code = UserDefaults.standard.integer(forKey: "hotkey_modifier")
                if code > 0 {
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
                    let left = familyLeftCodes[family]
                    let right = familyRightCodes[family]
                    let side = code == right ? "right" : "left"
                    let sided = UserDefaults.standard.bool(forKey: "hotkey_sided")
                    return [(family, sided ? side : "either")]
                }
                return [(1, "right")]
            }
            return oldStr.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.map { code in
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
                let left = familyLeftCodes[family]
                let right = familyRightCodes[family]
                let side = code == right ? "right" : "left"
                return (family, side)
            }
        }
        return str.split(separator: ",").compactMap { entry in
            let parts = entry.split(separator: ":")
            guard parts.count == 2, let family = Int(parts[0]) else { return nil }
            return (family, String(parts[1]))
        }
    }

    private func modifiersSatisfied(config: [(family: Int, side: String)]) -> Bool {
        config.allSatisfy { family, side in
            if family == 4 {
                return NSEvent.modifierFlags.contains(.capsLock)
            }
            let left = Int64(familyLeftCodes[family])
            let right = Int64(familyRightCodes[family])
            switch side {
            case "left": return heldModifierKeyCodes.contains(left)
            case "right": return heldModifierKeyCodes.contains(right)
            case "either": return heldModifierKeyCodes.contains(left) || heldModifierKeyCodes.contains(right)
            default: return false
            }
        }
    }

    /// Seeds the defaults the event tap reads directly.
    ///
    /// `@AppStorage("hotkey_keycode")` in the settings view only supplies a fallback to
    /// SwiftUI — it writes nothing until the user changes the picker. Without this,
    /// `UserDefaults.standard.integer(forKey:)` in `handleEvent` returns 0 on a fresh
    /// install, which is the keycode for "A", so the configured hotkey never matches.
    ///
    /// 256 is the sentinel for "no key, modifier only", i.e. the documented default of
    /// tapping Right ⌘ on its own.
    ///
    /// `hotkey_modifier_config` is deliberately *not* registered: both `parseModifierConfig()`
    /// and the settings view treat its absence as the trigger to migrate the pre-1.x
    /// `hotkey_modifiers` / `hotkey_modifier` keys, and both already fall back to right ⌘.
    private func registerDefaultSettings() {
        UserDefaults.standard.register(defaults: [
            "hotkey_keycode": 256,
            "keyboardNavigationEnabled": true,
            KeyboardNavigationSettings.smartArrowsKey: true,
            LayoutFallbackSettings.enabledKey: true,
            KeyboardNavigationSettings.radialSelectionOpacityKey: 0.25,
            "windowPickerEnabled": true,
            OffSpaceWindows.enabledKey: true,
            "switcherAnimationStyle": SwitcherAnimation.fade.rawValue,
            "animationSpeedMultiplier": 1.0,
            "openCloseAnimationsEnabled": true,
            "hapticsEnabled": true,
            "hapticShowUp": true,
            "hapticSwitchApp": true,
            "hapticModeSwitch": true,
            "hapticCustomModeSwitch": true,
            "hapticMouseSelection": true,
            "hapticOnboarding": true,
            "hapticPattern": HapticPattern.generic.rawValue,
            "switchAlertsEnabled": true,
            "switchAlertPosition": "screenBottom",
            "switchAlertPadding": 12.0,
            WindowPreviewSettings.enabledKey: false,
            WindowPreviewSettings.sizeKey: WindowPreviewSize.medium.rawValue,
            MultiOpenSettings.enabledKey: true,
            MultiOpenSettings.modifierKey: MultiOpenModifier.shift.rawValue,
            MultiOpenSettings.orderKey: MultiOpenOrder.lastOnTop.rawValue,
        ])
        UserDefaults.standard.register(defaults: MouseSelectionSettings.defaults)
        UserDefaults.standard.register(defaults: RevealSettings.defaults)
        UserDefaults.standard.register(defaults: SwatchSettings.defaults)
        if #available(macOS 26.0, *) {
            UserDefaults.standard.register(defaults: [
                "liquidGlass": true,
                "switchAlertStyle": "liquid",
            ])
        }
    }

    private var isClosingAnimated = false
    /// Set by the event tap when typing narrows to a single match, cleared once
    /// the (async) pick has run. Keys typed in between belong to the app being
    /// switched to, not to the picker.
    var tapPickPending = false
    /// Tells an animation's completion whether a newer one has taken over the
    /// panel since.
    private var animationGeneration = 0
    /// On screen and not on its way out, so keys still belong to it.
    private var isAcceptingKeys: Bool {
        window.isVisible && !isClosingAnimated
    }

    private var isOpenAnimating = false
    /// Final placement snapshotted by `prepareOpenAnimation` for animated
    /// styles that temporarily offset the window (slide).
    private var pendingOpenFrame: NSRect?
    /// Where the entrance in flight is headed and when it started, so closing
    /// can turn it around.
    private var openTargetFrame: NSRect = .zero
    private var openStartTime: TimeInterval = 0
    /// The panel's frame as of its last placement, so a resize can be
    /// re-anchored around where it was rather than where AppKit left it.
    private var lastAnchoredFrame: NSRect?
    /// Debounces the burst of `didMove` notifications while a drag is in
    /// flight; only the settled frame is saved as the custom position.
    private var customPositionSaveWork: DispatchWorkItem?
    /// True between mouse-down and mouse-up on the panel so `didMove` can
    /// tell a user drag from a window-server relayout. Cleared on mouse-up;
    /// pending saves are gated on `dragWasActive` instead so they survive it.
    private var isUserDraggingWindow = false
    /// True once a drag produced at least one move; lets the debounced save
    /// run after mouse-up without its own suppression gate tripping it.
    private var dragWasActive = false
    /// The panel mouse-down held back until movement proves it's a drag, at
    /// which point it starts the native window-server drag loop for us.
    private var pendingDragMouseDown: NSEvent?

    private let mouseMonitor = MouseSelectionMonitor()
    private var mouseTakeover = MouseTakeover()
    /// The current panel click picks the selection, so the cells never see it.
    private var isMouseSelectionClick = false
    /// Clicking while moving the mouse is normal with mouse selection, so a
    /// panel click only turns into a drag past this many points.
    private static let clickSlop: CGFloat = 4
    /// Frame and screen captured on the last drag `didMove` — committed as
    /// the Custom position, immune to any repositioning in between (e.g. a
    /// summon that lands inside the save debounce window).
    private var lastDraggedFrame: NSRect?
    private var lastDraggedScreen: NSScreen?

    /// The summon waiting for SwiftUI to commit; cancelled if the panel is
    /// closed before it gets to reveal anything.
    private var pendingPresentation: DispatchWorkItem?

    /// How long a transparent panel waits for SwiftUI to commit new content.
    private static let layoutCommitDelay = 2.0 / 60.0

    /// Every summon path ends here. The entries are reloaded while the panel
    /// is transparent, and it is sized, placed and revealed only after SwiftUI
    /// has committed them — the first visible frame is always the final one,
    /// instead of the previous summon's size re-centering on screen.
    /// It is also where the license/trial lock is enforced.
    func presentSwitcher(makeKey: Bool = false) {
        guard proState.isPro else {
            handleLockedUse { [weak self] in self?.presentSwitcher(makeKey: makeKey) }
            return
        }
        proState.recheckTrialIfStale()
        pendingPresentation?.cancel()
        tapPickPending = false
        // A mode resize still waiting to run would race the summon's sizing.
        pendingModeResize?.cancel()
        pendingModeResize = nil
        isModeResizeAnimating = false
        isOpenAnimating = false
        pendingOpenFrame = nil
        animationGeneration += 1
        isClosingAnimated = false
        window.alphaValue = 0
        appState.closingFilter = nil
        appState.closingModeID = nil
        // Hidden now so it is committed along with the new entries.
        if SwitcherAnimation.current == .oneByOne, animationsAllowed {
            SwitcherReveal.shared.hide()
        } else {
            SwitcherReveal.shared.reset()
        }
        NotificationCenter.default.post(name: .switcherWillShow, object: nil)
        if makeKey {
            window.makeKeyAndOrderFront(nil)
        }
        window.orderFrontRegardless()

        let reveal = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pendingPresentation = nil
            resizeWindowToFit(force: true)
            positionWindow()
            lastAnchoredFrame = window.frame
            prepareOpenAnimation()
            playOpenAnimation()
        }
        pendingPresentation = reveal
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.layoutCommitDelay, execute: reveal)
    }

    /// Runs when Sxitch is used without a license or active trial. The state
    /// may be stale (launch check still running, network just came back), so
    /// check once more, then either carry on or show the prompt.
    private func handleLockedUse(retry: @escaping () -> Void) {
        guard !isHandlingLockedUse else { return }
        isHandlingLockedUse = true
        Task {
            await proState.refreshAccess()
            if proState.isPro {
                isHandlingLockedUse = false
                retry()
                return
            }
            // A summon into a custom mode or the onboarding demo sets these
            // up front; don't leak them into the next one.
            appState.activeModeID = nil
            proState.demoSwitcherVisible = false
            // Not from the task itself: a modal run inside a main-queue job
            // blocks every other main-queue job until it is dismissed.
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    self.showLockedPrompt()
                    self.isHandlingLockedUse = false
                }
            }
        }
    }

    private func showLockedPrompt() {
        let alert = NSAlert()
        if proState.trialStatus == .expired {
            alert.messageText = "Your \(TRIAL_DAYS)-day Sxitch trial has ended"
            alert.informativeText = "Buy Sxitch or enter a license key to keep switching."
        } else {
            alert.messageText = "Sxitch couldn't verify your trial"
            alert.informativeText = "Connect to the internet and try again, or enter a license key."
        }
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Buy Sxitch")
        alert.addButton(withTitle: "Enter License Key")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if let url = URL(string: PRICING_URL) {
                NSWorkspace.shared.open(url)
            }
        case .alertSecondButtonReturn:
            UserDefaults.standard.set(AccountSettingsView.tabID, forKey: "selectedSettingsTab")
            NotificationCenter.default.post(name: .openSettingsRequested, object: nil)
        default:
            break
        }
    }

    private var animationsAllowed: Bool {
        SwitcherAnimation.enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// How many turns the reveal takes: one per app, or per swatch.
    private var revealTurnCount: Int {
        let names = keyboardSelectableNames()
        guard appState.drillDownApp == nil, LayoutStyle.current == LayoutStyle.swatches else { return names.count }
        return SwatchGrouping.swatches(names, typed: appState.typed) { $0 }.count
    }

    /// Plays the apps in (or out, when `reversed`) one at a time.
    private func playReveal(reversed: Bool = false, completion: @escaping () -> Void) {
        let speed = SwitcherAnimation.speed
        let reveal = SwitcherReveal.shared
        // The panel's outline grows with its apps, and the shadow follows it.
        reveal.onStep = { [weak self] in self?.window.invalidateShadow() }
        reveal.play(
            timing: RevealTiming(
                count: revealTurnCount,
                delay: RevealSettings.delay,
                speed: speed
            ),
            reversed: reversed,
            maxDuration: reversed ? Self.maxRevealCloseDuration * speed : .infinity,
            completion: completion
        )
    }

    /// Dismissing should never hold up the next action, even when the apps
    /// are set to enter slowly.
    private static let maxRevealCloseDuration = 0.25

    /// Shows the apps that haven't entered yet: once the user starts choosing,
    /// the animation must not hide the options. Call it for input that keeps
    /// the switcher open; closing turns the animation around instead.
    func completeOpenReveal() {
        guard isOpenAnimating, SwitcherReveal.shared.isPlaying else { return }
        SwitcherReveal.shared.finish()
    }

    /// Called once the panel has its final frame, just before it is revealed.
    /// Both styles are driven at the NSWindow level: the SwiftUI id-swap
    /// approach races with compositing and produced a full-opacity first
    /// frame instead of motion.
    private func prepareOpenAnimation() {
        isOpenAnimating = false
        pendingOpenFrame = nil
        guard SwitcherAnimation.enabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        let style = SwitcherAnimation.current
        let frame = window.frame

        switch style {
        case .fade, .oneByOne:
            window.alphaValue = 0
        case .slide:
            pendingOpenFrame = frame
            window.alphaValue = 0
            // Start 24pt below the final position: `playOpenAnimation` then
            // animates the frame up while fading in, like a doc slide.
            window.setFrame(
                NSRect(origin: NSPoint(x: frame.origin.x, y: frame.origin.y - SwitcherAnimation.slideOffset), size: frame.size),
                display: false
            )
        case .drop:
            pendingOpenFrame = frame
            window.alphaValue = 0.85
            // Start above the final position; playOpenAnimation falls onto it
            // with a small settle bounce.
            window.setFrame(
                NSRect(origin: NSPoint(x: frame.origin.x, y: frame.origin.y + SwitcherAnimation.dropOffset), size: frame.size),
                display: false
            )
        case .scale:
            pendingOpenFrame = frame
            window.alphaValue = 0
            // Start at ~90% size, centered on the final frame.
            let factor = SwitcherAnimation.scaleStartFactor
            let startSize = NSSize(width: frame.width * factor, height: frame.height * factor)
            let startOrigin = NSPoint(
                x: frame.origin.x + (frame.width - startSize.width) / 2,
                y: frame.origin.y + (frame.height - startSize.height) / 2
            )
            window.setFrame(NSRect(origin: startOrigin, size: startSize), display: false)
        }
        isOpenAnimating = true
    }

    /// Plays the AppKit-side entrance immediately after the window has been
    /// ordered front. Fade replicates the macOS default window appearance;
    /// slide rises 24pt with a fade. Call on every summon path, right after
    /// `orderFrontRegardless`. Also guarantees the snap-to-final state when
    /// animations are disabled or reduced-motion is on.
    private func playOpenAnimation() {
        let targetFrame = pendingOpenFrame ?? window.frame
        pendingOpenFrame = nil
        openTargetFrame = targetFrame
        openStartTime = ProcessInfo.processInfo.systemUptime
        let generation = animationGeneration

        func finish() {
            isOpenAnimating = false
            window.alphaValue = 1
            window.setFrame(targetFrame, display: false)
            resizeWindowToFit(force: true)
        }

        guard SwitcherAnimation.enabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finish()
            return
        }

        let style = SwitcherAnimation.current
        let duration = style.openDuration * SwitcherAnimation.speed

        if style == .oneByOne {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                window.animator().alphaValue = 1
            }
            playReveal { [weak self] in
                self?.isOpenAnimating = false
                self?.resizeWindowToFit()
            }
            return
        }

        if style == .drop {
            // Two stages: fall onto (slightly past) the target, then settle
            // back up. Reads as a drop with a bounce instead of a plain move.
            let overshootFrame = NSRect(
                origin: NSPoint(
                    x: targetFrame.origin.x,
                    y: targetFrame.origin.y - SwitcherAnimation.dropOvershoot
                ),
                size: targetFrame.size
            )
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration * 0.7
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                window.animator().alphaValue = 0.95
                window.animator().setFrame(overshootFrame, display: false)
            } completionHandler: {
                guard generation == self.animationGeneration else { return }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = duration * 0.3
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    self.window.animator().alphaValue = 1
                    self.window.animator().setFrame(targetFrame, display: false)
                } completionHandler: {
                    guard generation == self.animationGeneration else { return }
                    self.isOpenAnimating = false
                    self.resizeWindowToFit()
                }
            }
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
            if style == .slide || style == .scale {
                window.animator().setFrame(targetFrame, display: false)
            }
        } completionHandler: {
            guard generation == self.animationGeneration else { return }
            self.isOpenAnimating = false
            self.resizeWindowToFit()
        }
    }

    /// Closes the switcher, playing the configured close animation for the
    /// current style (fade matches the macOS-native appearance; slide mirrors
    /// its open motion). The state reset must happen before the AppKit fade
    /// so SwiftUI doesn't try to animate the content collapse while the
    /// window is fading out.
    func closeWindowAnimated() {
        guard window.isVisible else { return }
        let style = SwitcherAnimation.current
        // Closed while still opening: turn the entrance around.
        let isReversing = isOpenAnimating
        // Resetting the mode or the window picker swaps the panel's content,
        // which leaves nothing to take apart app by app; fade those instead.
        let keepsContent = appState.drillDownApp == nil && appState.mode == .normal
            && pendingPresentation == nil && !isClosingAnimated && animationsAllowed
        let staggersClose = style == .oneByOne && keepsContent
            && (isReversing || RevealSettings.animatesClose)
        if keepsContent {
            appState.closingFilter = appState.typed
            appState.closingModeID = appState.activeModeID
        }
        if staggersClose {
            playReveal(reversed: true) {}
        }
        appState.typed = ""
        appState.depth = 0
        appState.mode = .normal
        appState.activeModeID = nil
        appState.drillDownApp = nil
        appState.multiOpenQueue = []
        userState.shared.demoSwitcherVisible = false

        // Closed before the reveal: nothing has been visible yet.
        if let pendingPresentation {
            pendingPresentation.cancel()
            self.pendingPresentation = nil
            window.orderOut(nil)
            window.alphaValue = 1
            SwitcherReveal.shared.reset()
            return
        }

        isOpenAnimating = false
        guard animationsAllowed, !isClosingAnimated else {
            window.orderOut(nil)
            return
        }
        isClosingAnimated = true

        // Also retires the completion of an entrance being turned around.
        animationGeneration += 1
        let generation = animationGeneration
        var duration = staggersClose
            ? SwitcherReveal.shared.duration
            : style.closeDuration * SwitcherAnimation.speed
        if isReversing, !staggersClose {
            // The way back takes no longer than the way in did so far.
            duration = min(duration, ProcessInfo.processInfo.systemUptime - openStartTime)
        }
        let originalFrame = isReversing ? openTargetFrame : window.frame

        // Exit frame for styles the reverse their entrance: slide falls, drop
        // rises, scale shrinks centered.
        var exitFrame = originalFrame
        switch style {
        case .fade, .oneByOne:
            break
        case .slide:
            exitFrame.origin.y -= SwitcherAnimation.slideOffset
        case .drop:
            exitFrame.origin.y += SwitcherAnimation.dropOffset
        case .scale:
            let factor = SwitcherAnimation.scaleStartFactor
            let size = NSSize(width: originalFrame.width * factor, height: originalFrame.height * factor)
            exitFrame = NSRect(
                origin: NSPoint(
                    x: originalFrame.origin.x + (originalFrame.width - size.width) / 2,
                    y: originalFrame.origin.y + (originalFrame.height - size.height) / 2
                ),
                size: size
            )
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            // Turning around should show at once, not ease into it.
            context.timingFunction = CAMediaTimingFunction(name: isReversing ? .linear : .easeIn)
            context.allowsImplicitAnimation = true
            window.animator().alphaValue = 0
            if exitFrame != originalFrame {
                window.animator().setFrame(exitFrame, display: false)
            }
        } completionHandler: {
            guard generation == self.animationGeneration else { return }
            self.window.orderOut(nil)
            self.window.alphaValue = 1
            self.window.setFrame(originalFrame, display: false)
            self.isClosingAnimated = false
            self.appState.closingFilter = nil
            self.appState.closingModeID = nil
            SwitcherReveal.shared.reset()
        }
    }

    func applicationWillFinishLaunching(_: Notification) {
        migrateLayoutStyle()
        registerDefaultSettings()
        NSApp.setActivationPolicy(.accessory)
    }

    /// The "Search" layout was replaced by "Scrollable List"; carry existing
    /// users over so their saved choice doesn't fall back to Grid. Must run
    /// before any view reads the "layoutStyle" AppStorage key.
    private func migrateLayoutStyle() {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "layoutStyle") == "search" {
            defaults.set("scrollList", forKey: "layoutStyle")
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        return false
    }

    /// Relaunching while already running (Finder, Spotlight, `open`) lands
    /// here instead of `applicationDidFinishLaunching`.
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        openLaunchWindow()
        return false
    }

    /// Settings once onboarding is done, otherwise the onboarding guide.
    /// Both go through ContentView, which owns the SwiftUI `openWindow`.
    private func openLaunchWindow() {
        let name: Notification.Name = UserDefaults.standard.bool(forKey: "hasCompletedOnboarding")
            ? .openSettingsRequested
            : .openOnboardingRequested
        NotificationCenter.default.post(name: name, object: nil)
    }

    /// True when the system started the app via Launch at Login.
    private var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func closeWindow() {
        closeWindowAnimated()
    }

    /// True only while the onboarding window is actually on screen. Closing
    /// the onboarding window mid-run (e.g. with Cmd+W) must restore normal
    /// summon-hotkey behavior even though "hasCompletedOnboarding" is still
    /// false at that point.
    private var onboardingWindowOpen: Bool {
        NSApp.windows.contains { window in
            window.identifier?.rawValue == "onboarding" && window.isVisible
        }
    }

    /// Shows/toggles the real switcher for the onboarding layout demo.
    func showSwitcherWindow() {
        if window.isVisible {
            closeWindow()
        } else {
            windowConfig()
            observeSpaceRelinquishingSystemEvents()
            userState.shared.demoSwitcherVisible = true
            presentSwitcher(makeKey: true)
        }
    }

    private func toggleMode(_ mode: AppMode) {
        guard window.isVisible else { return }
        guard proState.isPro else {
            closeWindow()
            handleLockedUse { [weak self] in self?.presentSwitcher() }
            return
        }
        DispatchQueue.main.async {
            self.completeOpenReveal()
            withAnimation(.spring(response: 0.25, dampingFraction: 0.65)) {
                self.appState.mode = self.appState.mode == mode ? .normal : mode
            }
            Haptics.perform(.modeSwitch)
        }
    }

    /// Arms the handlers for every saved app-launch hotkey.
    ///
    /// This used to live inside the event-tap callback, which re-registered every handler on
    /// every single key event — expensive enough to trip the tap's timeout, and done from the
    /// tap's thread rather than the main actor. Doing it once at launch also fixes saved
    /// hotkeys staying dead until some unrelated key happened to be pressed.
    func registerAppLaunchHotkeys() {
        for bundleURL in UserDefaults.standard.appHotkeys.keys {
            registerAppLaunchHotkey(bundleURL: bundleURL)
        }
    }

    func registerAppLaunchHotkey(bundleURL: String) {
        KeyboardShortcuts.onKeyDown(for: .appLaunch(bundleURL)) { [weak self] in
            self?.launchFromHotkey(bundleURL: bundleURL)
        }
    }

    /// The handler is registered regardless of access so the shortcut stays claimed and
    /// survives the async license check, but it only acts with a license or active trial.
    private func launchFromHotkey(bundleURL: String) {
        guard proState.isPro else {
            handleLockedUse { [weak self] in self?.launchFromHotkey(bundleURL: bundleURL) }
            return
        }
        proState.recheckTrialIfStale()
        guard let url = URL(string: bundleURL) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    func registerModeHotkeys() {
        let modes = CustomModeStore.load()
        let modeIDs = Set(modes.map { $0.id.uuidString })
        for stale in registeredModeHotkeyIDs.subtracting(modeIDs) {
            KeyboardShortcuts.removeHandler(for: .customMode(stale))
        }
        for mode in modes {
            let id = mode.id.uuidString
            KeyboardShortcuts.removeHandler(for: .customMode(id))
            KeyboardShortcuts.onKeyDown(for: .customMode(id)) { [weak self] in
                self?.toggleCustomMode(id)
            }
        }
        registeredModeHotkeyIDs = modeIDs
    }

    private func toggleCustomMode(_ id: String) {
        guard CustomModeStore.load().contains(where: { $0.id.uuidString == id }) else { return }
        DispatchQueue.main.async {
            Haptics.perform(.customModeSwitch)
            if self.window.isVisible {
                if self.appState.activeModeID == id {
                    // Same mode again: toggle the window closed.
                    self.closeWindow()
                } else {
                    // Different mode (or default switcher): swap content in place.
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.65)) {
                        self.appState.activeModeID = id
                        self.appState.typed = ""
                        self.appState.depth = 0
                    }
                    self.animateResizeForModeChange()
                }
            } else {
                // Hidden: swap content before the summon so its first visible frame is
                // already the custom-mode content.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    self.appState.activeModeID = id
                    self.appState.typed = ""
                    self.appState.depth = 0
                }
                self.reapplyWindowBehavior()
                self.presentSwitcher()
            }
        }
    }

    func currentEntries() -> [any SwitchableApp] {
        currentEntries(modeID: appState.activeModeID)
    }

    func currentEntries(modeID: String?) -> [any SwitchableApp] {
        if let id = modeID,
           let mode = CustomModeStore.load().first(where: { $0.id.uuidString == id })
        {
            return mode.apps.map { PinnedApp(modeApp: $0) }
        }
        var entries: [any SwitchableApp] = RunningApp.fetchRunningApps()
        let pinnedURLs = UserDefaults.standard.pinnedAppURLs
        let runningURLs = Set(
            entries.compactMap {
                ($0.runningApplication?.bundleURL?.absoluteString)
                    ?? (($0 as? PinnedApp)?.modeApp.bundleURL)
            }
        )
        for url in pinnedURLs where !runningURLs.contains(url) {
            let path = URL(string: url)?.path ?? url
            let name = RunningApp.typeableName(
                localizedName: FileManager.default.displayName(atPath: path),
                bundleURL: URL(fileURLWithPath: path),
                bundleID: Bundle(path: path)?.bundleIdentifier
            )
            entries.append(
                PinnedApp(
                    modeApp: ModeApp(
                        bundleURL: url,
                        displayName: name
                    )
                )
            )
        }
        return entries
    }

    func currentAppNames() -> [String] {
        currentEntries().map { $0.appName.lowercased() }
    }

    /// Recomputes the snapshots the event tap matches against. Main thread only.
    func refreshTapCaches() {
        let names = currentAppNames()
        let windows = appState.drillDownApp.map { fetchWindowsForApp($0) } ?? []
        cacheLock.lock()
        cachedAppNames = names
        cachedDrillWindows = windows
        cacheLock.unlock()
    }

    private func tapAppNames() -> [String] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedAppNames
    }

    private func tapDrillWindows() -> [WindowInfo] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedDrillWindows
    }

    // MARK: Keyboard navigation (Tab / arrow keys / Return)

    /// Names the selection can move through, respecting the current typed
    /// filter — lowercased app names while picking apps, raw window titles
    /// while drilling down. Read from the tap caches so a keypress never
    /// enumerates apps or windows.
    private func keyboardSelectableNames() -> [String] {
        let typed = appState.typed
        if appState.drillDownApp != nil {
            return tapDrillWindows()
                .filter { $0.title.matchesTyped(typed) }
                .map(\.title)
        }
        let names = tapAppNames().filter { $0.matchesTyped(typed) }
        guard LayoutStyle.current == LayoutStyle.swatches else { return names }
        // Tab follows the swatches as they are drawn.
        return SwatchGrouping.arranged(names, typed: typed) { $0 }
    }

    func moveKeyboardSelection(_ delta: Int) {
        DispatchQueue.main.async {
            self.completeOpenReveal()
            self.handSelectionToKeyboard()
            let names = self.keyboardSelectableNames()
            guard !names.isEmpty else {
                self.appState.selectedName = nil
                return
            }
            var index = names.firstIndex(of: self.appState.selectedName ?? "") ?? (delta > 0 ? -1 : 0)
            // Wrap around: step past the ends loops back to the other side.
            index = (index + delta + names.count) % names.count
            self.appState.selectedName = names[index]
        }
    }

    /// Arrow keys: move to the item that's visually in that direction when
    /// smart arrows are on, otherwise step through the list like Tab.
    func moveKeyboardSelection(_ direction: NavigationDirection) {
        DispatchQueue.main.async {
            self.completeOpenReveal()
            self.handSelectionToKeyboard()
            let names = self.keyboardSelectableNames()
            if KeyboardNavigationSettings.smartArrowsEnabled,
               let current = self.appState.selectedName,
               let target = self.appState.navigationLayout.target(
                   from: current, direction: direction, in: names
               )
            {
                self.appState.selectedName = target
                return
            }
            self.moveKeyboardSelection(direction.linearDelta)
        }
    }

    func activateKeyboardSelection(multiOpenHeld: Bool = false) {
        DispatchQueue.main.async {
            guard let selected = self.appState.selectedName else { return }
            if self.appState.drillDownApp != nil {
                let typed = self.appState.typed
                let visible = self.tapDrillWindows().filter {
                    $0.title.matchesTyped(typed)
                }
                guard let matching = visible.first(where: { $0.title == selected }) else { return }
                let theme = ModeTheme.theme(for: self.appState.mode)
                theme.windowAction(matching)
                Haptics.perform(.switchApp)
                self.appState.depth = 0
                self.appState.typed = ""
                if self.appState.mode == .normal {
                    self.closeWindow()
                }
            } else {
                self.pickApp(named: selected, multiOpenHeld: multiOpenHeld)
            }
        }
    }

    // MARK: Mouse selection (Pro)

    private var mouseSelectionActive: Bool {
        window.isVisible && !isClosingAnimated
            && MouseSelectionSettings.isActive(inWindowPicker: appState.drillDownApp != nil)
    }

    /// Without a visible selection a click keeps its usual meaning.
    private var canClickMouseSelection: Bool {
        guard mouseSelectionActive, let selected = appState.selectedName else { return false }
        return keyboardSelectableNames().contains(selected)
    }

    private func setupMouseSelection() {
        mouseMonitor.onMove = { [weak self] location, distance in
            self?.moveMouseSelection(to: location, distance: distance)
        }
        mouseMonitor.onOutsideClick = { [weak self] flags in
            guard let self, canClickMouseSelection else { return false }
            clickMouseSelection(flags: flags)
            return true
        }
    }

    /// The mouse has to travel the takeover distance again after this.
    private func handSelectionToKeyboard() {
        mouseTakeover = MouseTakeover()
        appState.hoveredName = nil
    }

    /// A screen location in the coordinates `NavigationLayout` uses.
    private func panelPoint(_ location: CGPoint) -> CGPoint {
        CGPoint(x: location.x - window.frame.minX, y: window.frame.maxY - location.y)
    }

    /// The app under the cursor, or nil when it isn't over one.
    private func hoveredItem(at location: CGPoint, in names: [String]) -> String? {
        guard window.frame.contains(location) else { return nil }
        return appState.navigationLayout.item(at: panelPoint(location), in: names)
    }

    /// Selects what the cursor is over, or else the pie slice it is in.
    private func moveMouseSelection(to location: CGPoint, distance: CGFloat) {
        guard mouseSelectionActive, mouseTakeover.add(
            distance,
            at: ProcessInfo.processInfo.systemUptime,
            threshold: MouseSelectionSettings.takeoverDistance
        ) else { return }

        let names = keyboardSelectableNames()
        let hovered = hoveredItem(at: location, in: names)
        let target = hovered ?? appState.navigationLayout.pieItem(
            at: panelPoint(location),
            center: CGPoint(x: window.frame.width / 2, y: window.frame.height / 2),
            in: names
        )
        guard let target, target != appState.selectedName else { return }
        completeOpenReveal()
        appState.hoveredName = hovered
        appState.selectedName = target
        Haptics.perform(.mouseSelection)
    }

    private func clickMouseSelection(flags: CGEventFlags) {
        // A click right on an app means that app, even if the mouse hasn't
        // moved far enough to take over yet.
        if let hovered = hoveredItem(at: NSEvent.mouseLocation, in: keyboardSelectableNames()) {
            appState.hoveredName = hovered
            appState.selectedName = hovered
        }
        activateKeyboardSelection(multiOpenHeld: onlyMultiOpenModifierHeld(flags))
    }

    func selectCurrentApp(named: String) {
        let entries = currentEntries()
        guard let entry = entries.first(where: { $0.appName.lowercased() == named }) else { return }
        let theme = ModeTheme.theme(for: appState.mode)
        let windowPickerEnabled = UserDefaults.standard.bool(forKey: "windowPickerEnabled")
        var didSwitch = false

        if let running = entry.runningApplication {
            switch selectionTarget(for: running, pickerAvailable: proState.isPro && windowPickerEnabled) {
            case let .window(window):
                theme.windowAction(window)
                didSwitch = true
                if appState.mode == .normal {
                    closeWindow()
                }
            case .picker:
                completeOpenReveal()
                appState.drillDownApp = running
            case .app:
                theme.appAction(entry)
                didSwitch = true
                if appState.mode == .normal {
                    closeWindow()
                }
            }
        } else {
            theme.appAction(entry)
            didSwitch = true
            if appState.mode == .normal {
                closeWindow()
            }
        }

        if didSwitch {
            Haptics.perform(.switchApp)
        }
        appState.depth = 0
        appState.typed = ""
    }

    // MARK: Multi-open (Pro)

    /// Multi-open claims its modifier when enabled and not part of the summon
    /// hotkey. While claimed, holding it never blocks picking: without Pro the
    /// pick is simply a regular single select.
    private var multiOpenOwnsModifier: Bool {
        MultiOpenSettings.enabled
            && !MultiOpenSettings.clashes(
                MultiOpenSettings.modifier,
                summonFamilies: parseModifierConfig().map(\.family)
            )
    }

    private var multiOpenActive: Bool {
        multiOpenOwnsModifier && proState.isPro
    }

    /// True when the multi-open modifier is the only ⌘⌥⌃⇧ modifier held.
    private func onlyMultiOpenModifierHeld(_ flags: CGEventFlags) -> Bool {
        multiOpenOwnsModifier
            && flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
            == MultiOpenSettings.modifier.cgFlag
    }

    /// Single-selects the entry, or queues it while multi-open is held.
    func pickApp(named name: String, multiOpenHeld: Bool) {
        if multiOpenHeld, multiOpenActive, appState.drillDownApp == nil {
            toggleMultiOpen(named: name)
        } else {
            selectCurrentApp(named: name)
        }
    }

    /// Queues the entry, or drops it if it's already queued.
    func toggleMultiOpen(named name: String) {
        completeOpenReveal()
        if let index = appState.multiOpenQueue.firstIndex(of: name) {
            appState.multiOpenQueue.remove(at: index)
        } else {
            appState.multiOpenQueue.append(name)
        }
        appState.depth = 0
        appState.typed = ""
    }

    /// Cells offer clicks here first; true means the click was queued.
    func queueClickedEntry(_ app: any SwitchableApp) -> Bool {
        guard multiOpenActive, appState.drillDownApp == nil,
              NSEvent.modifierFlags.contains(MultiOpenSettings.modifier.nsFlag)
        else { return false }
        toggleMultiOpen(named: app.appName.lowercased())
        return true
    }

    /// Runs the queue once the modifier is released. A single queued entry is
    /// a regular select (window picker included); a batch skips the picker,
    /// runs the current mode's action on each entry in turn and closes.
    func commitMultiOpen() {
        let names = appState.multiOpenQueue
        guard !names.isEmpty else { return }
        appState.multiOpenQueue = []
        guard window.isVisible else { return }
        if names.count == 1 {
            selectCurrentApp(named: names[0])
            return
        }
        let entries = currentEntries()
        var batch = names.compactMap { name in
            entries.first { $0.appName.lowercased() == name }
        }
        // Captured before closing, which resets the mode to normal.
        let theme = ModeTheme.theme(for: appState.mode)
        // Announced once, in selection order; the actions below stay silent so
        // per-app alerts don't replace it one by one.
        SwitchAlertController.shared.show(theme.alertVerb, appNames: batch.map(\.appName))
        // Each action brings its app forward, so the last one ends on top.
        if MultiOpenSettings.order == .firstOnTop {
            batch.reverse()
        }
        closeWindow()
        Haptics.perform(.switchApp)
        for (index, entry) in batch.enumerated() {
            DispatchQueue.main.asyncAfter(
                deadline: .now() + MultiOpenSettings.actionDelay * Double(index)
            ) {
                theme.performAppAction(entry)
            }
        }
    }

    var windowPosition: Position {
        get {
            let raw = UserDefaults.standard.string(forKey: "windowPosition") ?? Position.default.rawValue
            return Position(rawValue: raw) ?? .default
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "windowPosition") }
    }

    /// Custom ("drag to place") placement, stored as percentages of the
    /// screen the window was dropped on, anchored to the window's center so
    /// the spot survives the panel growing or shrinking with its content.
    var customPositionXPercent: Double {
        get { UserDefaults.standard.double(forKey: "customPositionXPercent") }
        set { UserDefaults.standard.set(newValue, forKey: "customPositionXPercent") }
    }

    var customPositionYPercent: Double {
        get { UserDefaults.standard.double(forKey: "customPositionYPercent") }
        set { UserDefaults.standard.set(newValue, forKey: "customPositionYPercent") }
    }

    private var hasCustomPositionCoordinates: Bool {
        UserDefaults.standard.object(forKey: "customPositionXPercent") != nil
    }

    /// Clearing the coordinates keeps "Custom" from outliving the position it
    /// stood for: leaving Custom in settings discards them, so a later
    /// re-entry is only possible by dragging again. Static so the settings
    /// view can reach it without a reference to this delegate instance.
    static func discardCustomPositionCoordinatesStatic() {
        UserDefaults.standard.removeObject(forKey: "customPositionXPercent")
        UserDefaults.standard.removeObject(forKey: "customPositionYPercent")
    }

    /// True while the app itself is moving the window (summon placement,
    /// resize re-anchoring, animation offsets) so those moves are never
    /// mistaken for the user dragging it into a custom spot.
    private var suppressMoveSaving = false

    /// Every programmatic origin change goes through here; `didMove` fires
    /// for these too and relies on the guard.
    private func setWindowOrigin(_ origin: NSPoint) {
        suppressMoveSaving = true
        window.setFrameOrigin(origin)
        suppressMoveSaving = false
    }

    func screenWithMouse() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main!
    }

    func centerWindowHorizontally() {
        let screen = window.screen ?? NSScreen.main
        let screenWidth = screen?.frame.width ?? 0
        let currentFrame = window.frame
        let newX = (screenWidth - currentFrame.width) / 2
        window.setFrameOrigin(NSPoint(x: newX, y: currentFrame.minY))
    }

    func positionWindow() {
        // A drag that settled just before this summon (release → quick summon,
        // inside the commit debounce) is flushed first so placement uses the
        // position the panel was actually dropped at, not the stale one.
        if dragWasActive {
            commitDraggedPosition()
        }
        if windowPosition == .default {
            window.center()
        } else if windowPosition == .mousePos {
            let mouseLocation = NSEvent.mouseLocation
            let screen = screenWithMouse()
            let size = window.frame.size

            var origin = NSPoint(
                x: mouseLocation.x - size.width / 2,
                y: mouseLocation.y - size.height / 2
            )

            // Clamp to the screen's visible frame so it doesn't hang off an edge
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)

            setWindowOrigin(origin)
        } else if windowPosition == .custom {
            setWindowOrigin(customOrigin(for: window.frame.size))
        } else {
            let screen = screenWithMouse()
            let size = window.frame.size
            let origin = windowPosition.point(for: size, on: screen)
            setWindowOrigin(origin)
        }
    }

    /// Screen-frame placement for the dragged position. Percentages anchor the
    /// window's center; missing coordinates (should only happen if storage was
    /// cleared under a still-selected Custom) fall back to centered so the
    /// panel never gets stuck off-screen or at (0, 0).
    private func customOrigin(for size: NSSize) -> NSPoint {
        guard hasCustomPositionCoordinates else {
            let screen = screenWithMouse()
            return NSPoint(
                x: screen.frame.origin.x + (screen.frame.width - size.width) / 2,
                y: screen.frame.origin.y + (screen.frame.height - size.height) / 2
            )
        }
        let screen = screenWithMouse()
        let frame = screen.frame
        let clampedX = min(max(customPositionXPercent, 0), 100)
        let clampedY = min(max(customPositionYPercent, 0), 100)
        return NSPoint(
            x: frame.origin.x + frame.width * clampedX / 100 - size.width / 2,
            y: frame.origin.y + frame.height * clampedY / 100 - size.height / 2
        )
    }

    /// Off-screen stand-in that asks AppKit where `center()` would put a panel
    /// of a given size, without moving the real one mid-animation.
    private lazy var centerProbe = NSWindow(
        contentRect: .zero,
        styleMask: [.borderless],
        backing: .buffered,
        defer: true
    )

    /// Where the panel belongs at `size` under the current Window Position,
    /// re-anchored from where it sits now.
    private func anchoredOrigin(for size: NSSize, from current: NSRect? = nil) -> NSPoint {
        let current = current ?? window.frame
        switch windowPosition {
        case .default:
            centerProbe.setFrame(NSRect(origin: current.origin, size: size), display: false)
            centerProbe.center()
            return centerProbe.frame.origin
        case .mousePos:
            // Keep the centre it was summoned around rather than the
            // bottom-left corner, clamped so growth can't push it off-screen.
            let visible = (window.screen ?? screenWithMouse()).visibleFrame
            return NSPoint(
                x: min(max(current.midX - size.width / 2, visible.minX), visible.maxX - size.width),
                y: min(max(current.midY - size.height / 2, visible.minY), visible.maxY - size.height)
            )
        case .custom:
            // Center-anchored percentages: the dragged spot survives the
            // panel growing or shrinking with its content.
            return customOrigin(for: size)
        default:
            return windowPosition.point(for: size, on: window.screen ?? screenWithMouse())
        }
    }

    /// True while a mode switch animates the panel to its new frame; the
    /// layout-driven resize path stands down so it can't snap it mid-flight.
    private var isModeResizeAnimating = false
    /// The mode-switch resize waiting for SwiftUI to commit the new content.
    private var pendingModeResize: DispatchWorkItem?

    private static let modeResizeDuration = 0.25

    /// Resizes the open panel after its content swapped to or from a custom
    /// mode, animating it to the frame its Window Position dictates for the
    /// new size. Measuring right after the state change would still read the
    /// old content, so this waits for SwiftUI to commit first.
    func animateResizeForModeChange() {
        guard window.isVisible else { return }
        completeOpenReveal()
        pendingModeResize?.cancel()
        // Raised now so the layout hook can't snap to the new size before
        // the animation starts.
        isModeResizeAnimating = true

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pendingModeResize = nil
            guard window.isVisible, !isOpenAnimating, !isClosingAnimated,
                  let hostingView = window.contentView
            else {
                isModeResizeAnimating = false
                return
            }
            hostingView.layoutSubtreeIfNeeded()
            let newSize = hostingView.fittingSize
            guard newSize.width > 0, newSize.height > 0 else {
                isModeResizeAnimating = false
                return
            }
            let target = NSRect(origin: anchoredOrigin(for: newSize), size: newSize)
            guard target != window.frame,
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            else {
                window.setFrame(target, display: false)
                isModeResizeAnimating = false
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.modeResizeDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.window.animator().setFrame(target, display: true)
            } completionHandler: {
                self.isModeResizeAnimating = false
                // The content may have changed again while in flight.
                self.resizeWindowToFit()
            }
        }
        pendingModeResize = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.layoutCommitDelay, execute: work)
    }

    func resizeWindowToFit(force: Bool = false) {
        guard force || window.isVisible else { return }
        // Repositioning mid-entrance would snap the animated frame.
        guard !isOpenAnimating, !isModeResizeAnimating else { return }
        // Resizes that landed mid-animation were skipped by the resize
        // observer; catch up now that the panel has settled.
        handleWindowDidResize()
        guard let hostingView = window.contentView else { return }
        hostingView.layoutSubtreeIfNeeded()
        let newSize = hostingView.fittingSize
        let currentFrame = window.frame
        guard newSize.width > 0, newSize.height > 0,
              !currentFrame.size.fits(newSize)
        else { return }
        // Resolve the re-anchored origin for the new size first so resize and
        // repositioning land in the same frame instead of snapping, then jumping.
        if windowPosition == .default {
            window.setFrame(
                NSRect(origin: window.frame.origin, size: newSize),
                display: false
            )
            // Same runloop tick, so the centered move shares the frame with
            // the resize; center()'s placement math is left to AppKit.
            window.center()
        } else {
            window.setFrame(
                NSRect(origin: anchoredOrigin(for: newSize), size: newSize),
                display: false
            )
        }
    }

    func applicationDidFinishLaunching(_: Notification) {
        window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 0, height: 0),
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        (window as! NSPanel).isFloatingPanel = true
        window.identifier = NSUserInterfaceItemIdentifier("sxitch.switcher")
        window.isOpaque = false
        // The system's own open/close animation must be off: the switcher's
        // entrance is entirely SwiftUI/AppKit-controlled, and macOS's default
        // window-appear fade otherwise stacks on top of it.
        window.animationBehavior = .none
        resizeWindowToFit()
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true

        windowConfig()

        let contentView = SwitcherHostingView(
            rootView: ContentView(appState: appState, appDelegate: self)
        )
        // resizeWindowToFit() sizes the panel, so the default minimum and
        // maximum size constraints are left out. The intrinsic size has to
        // stay: without it fittingSize is always zero, and the panel keeps
        // its old height when scrolling content (the window picker) swaps in.
        contentView.sizingOptions = [.intrinsicContentSize]
        contentView.resizeHandler = { [weak self] in
            self?.resizeWindowToFit()
        }
        window.contentView = contentView

        window.hasShadow = true
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.cornerRadius = 10
        window.contentView?.layer?.masksToBounds = true

        window.setContentSize(contentView.fittingSize)
        window.center()

        // Onboarding opens itself via OnboardingLauncher. Deferred a runloop
        // turn so ContentView's notification subscriptions are live.
        if UserDefaults.standard.bool(forKey: "hasCompletedOnboarding"), !launchedAsLoginItem {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .openSettingsRequested, object: nil)
            }
        }

        NotificationCenter.default.addObserver(
            forName: .onboardingCompleted, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            NSApp.windows
                .filter { $0.identifier?.rawValue == "onboarding" }
                .forEach { $0.close() }
            self.reapplyWindowBehavior()
            self.presentSwitcher(makeKey: true)
        }

        NotificationCenter.default.addObserver(
            forName: .onboardingShowSwitcher, object: nil, queue: .main
        ) { [weak self] _ in
            self?.showSwitcherWindow()
        }

        NotificationCenter.default.addObserver(
            forName: .onboardingHideSwitcher, object: nil, queue: .main
        ) { [weak self] _ in
            self?.closeWindow()
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(activeAppChanged),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(forName: .appHotkeyAdded, object: nil, queue: .main) {
            [weak self] note in
            guard let self, let bundleURL = note.object as? String else { return }
            self.registerAppLaunchHotkey(bundleURL: bundleURL)
        }

        registerAppLaunchHotkeys()

        KeyboardShortcuts.onKeyDown(for: .hideMode) { [weak self] in
            self?.toggleMode(.hide)
        }
        KeyboardShortcuts.onKeyDown(for: .quitMode) { [weak self] in
            self?.toggleMode(.quit)
        }
        KeyboardShortcuts.onKeyDown(for: .normalMode) { [weak self] in
            self?.toggleMode(.normal)
        }

        registerModeHotkeys()

        NotificationCenter.default.addObserver(
            forName: .customModesChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.registerModeHotkeys()
        }

        window.publisher(for: \.isVisible)
            .removeDuplicates()
            .sink { [weak self] isVisible in
                if isVisible {
                    KeyboardShortcuts.enable([.hideMode, .quitMode, .normalMode])
                    if MouseSelectionSettings.enabled {
                        self?.mouseTakeover = MouseTakeover()
                        self?.appState.hoveredName = nil
                        self?.mouseMonitor.start()
                    }
                } else {
                    KeyboardShortcuts.disable([.hideMode, .quitMode, .normalMode])
                    self?.mouseMonitor.stop()
                    // A drag may still be mid-flight (the native drag loop
                    // outlives the panel being ordered out); drop it so the
                    // ghost drag can't leak into a later summon or save.
                    self?.cancelDragTracking()
                }
            }
            .store(in: &cancellables)

        setupMouseSelection()
        setupTapCacheRefresh()
        WindowPreviewStore.shared.startBackgroundCaching()
        setupEventTap()
        setupAutoSelect()
        setupWindowMoveTracking()
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            guard let self = self else { return }
            if self.window.isVisible {
                self.closeWindow()
            }
        }
    }

    /// Watches the panel for the user dragging it anywhere it wasn't put.
    ///
    /// `.nonactivatingPanel` doesn't honor `isMovableByWindowBackground`, so a
    /// settled drag is started explicitly with `performDrag(with:)` — the
    /// native window-server drag, identical to dragging a title bar; the app
    /// never positions the window itself here. A settled drag becomes the
    /// saved Custom position.
    func setupWindowMoveTracking() {
        NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.handleWindowDidMove()
        }

        NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.handleWindowDidResize()
        }

        NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            switch event.type {
            case .leftMouseDown:
                self.isUserDraggingWindow = true
                self.dragWasActive = false
                self.pendingDragMouseDown = event
                // Control-click stays a right click for the context menu,
                // unless Control is what multi-open is held with.
                self.isMouseSelectionClick = self.canClickMouseSelection
                    && (!event.modifierFlags.contains(.control)
                        || self.onlyMultiOpenModifierHeld(event.cgEvent?.flags ?? []))
                if self.isMouseSelectionClick {
                    return nil
                }
            case .leftMouseDragged:
                // First movement after the mouse-down: hand the original event
                // to the window server. Plain taps never reach this path, so
                // cell clicks stay cell clicks.
                if let downEvent = self.pendingDragMouseDown, self.window.isVisible {
                    if self.isMouseSelectionClick, hypot(
                        event.locationInWindow.x - downEvent.locationInWindow.x,
                        event.locationInWindow.y - downEvent.locationInWindow.y
                    ) < Self.clickSlop {
                        return nil
                    }
                    self.pendingDragMouseDown = nil
                    self.dragWasActive = true
                    self.completeOpenReveal()
                    DispatchQueue.main.async { [weak self] in
                        self?.window.performDrag(with: downEvent)
                    }
                }
            case .leftMouseUp:
                let wasDragged = self.pendingDragMouseDown == nil
                self.isUserDraggingWindow = false
                self.pendingDragMouseDown = nil
                if self.isMouseSelectionClick {
                    self.isMouseSelectionClick = false
                    if !wasDragged, self.canClickMouseSelection {
                        self.clickMouseSelection(flags: event.cgEvent?.flags ?? [])
                    }
                    return nil
                }
            default:
                break
            }
            return event
        }
    }

    private func handleWindowMoveTrackingGates() -> Bool {
        guard !suppressMoveSaving, window.isVisible, !isOpenAnimating, !isClosingAnimated, !isModeResizeAnimating else { return false }
        return true
    }

    private func handleWindowDidMove() {
        // A pure move (drag, placement) becomes the new anchor; a move that
        // came with a resize is left for handleWindowDidResize to re-anchor.
        if window.frame.size == lastAnchoredFrame?.size {
            lastAnchoredFrame = window.frame
        }
        guard handleWindowMoveTrackingGates() else { return }

        // didMove also fires for non-drag relayouts; a save is only scheduled
        // once a real drag has moved the panel.
        guard dragWasActive, window.isVisible else { return }

        lastDraggedFrame = window.frame
        lastDraggedScreen = window.screen

        let drag = DispatchWorkItem { [weak self] in
            self?.commitDraggedPosition()
        }
        customPositionSaveWork?.cancel()
        customPositionSaveWork = drag
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: drag)
    }

    /// Persists the last captured dragged frame as the Custom position,
    /// anchored to the window's center. Idempotent: commits at most once per
    /// drag session, whether from the debounce timer or a summon race-flush.
    /// Never reads the live frame — the capture at `didMove` time is the
    /// frame the user actually dropped it at.
    private func commitDraggedPosition() {
        guard let frame = lastDraggedFrame else { return }
        customPositionSaveWork?.cancel()
        customPositionSaveWork = nil
        lastDraggedFrame = nil
        dragWasActive = false

        guard proState.isPro else {
            // The trial ran out while the panel was open: don't save the drag.
            lastDraggedScreen = nil
            if window.isVisible {
                positionWindow()
            }
            return
        }

        guard let screen = lastDraggedScreen ?? NSScreen.screens.first,
              screen.frame.width > 0, screen.frame.height > 0
        else { return }
        lastDraggedScreen = nil
        let screenFrame = screen.frame

        var xPercent = (frame.midX - screenFrame.minX) / screenFrame.width * 100
        var yPercent = (frame.midY - screenFrame.minY) / screenFrame.height * 100

        // Clamp so the summoned panel is guaranteed to land fully on-screen.
        let halfW = frame.width / 2 / screenFrame.width * 100
        let halfH = frame.height / 2 / screenFrame.height * 100
        xPercent = min(max(xPercent, halfW), 100 - halfW)
        yPercent = min(max(yPercent, halfH), 100 - halfH)

        customPositionXPercent = xPercent
        customPositionYPercent = yPercent
        windowPosition = .custom
    }

    /// Abandons any in-flight drag tracking (scheduled commits included) —
    /// used when the window hides: a drag that was still running must not
    /// leak into a later summon.
    private func cancelDragTracking() {
        customPositionSaveWork?.cancel()
        customPositionSaveWork = nil
        lastDraggedFrame = nil
        lastDraggedScreen = nil
        dragWasActive = false
        isUserDraggingWindow = false
        pendingDragMouseDown = nil
    }

    /// The hosting view resizes the panel as its content changes (typing
    /// narrows the list), and AppKit keeps the bottom-left origin when it
    /// does. Re-anchor every settled resize so the panel stays where its
    /// Window Position puts it instead of drifting off-center.
    private func handleWindowDidResize() {
        guard window.isVisible, !isOpenAnimating, !isClosingAnimated,
              !isModeResizeAnimating, !isUserDraggingWindow
        else { return }
        let size = window.frame.size
        let target = anchoredOrigin(for: size, from: lastAnchoredFrame)
        if abs(target.x - window.frame.minX) > 0.5 || abs(target.y - window.frame.minY) > 0.5 {
            setWindowOrigin(target)
        }
        lastAnchoredFrame = window.frame
    }
}

/** MARK: section comment removed (methods now live in the extension) */
extension AppDelegate {
    /// Keeps the event tap's snapshots current, on the main thread, so the callback itself
    /// never has to enumerate apps or windows.
    func setupTapCacheRefresh() {
        refreshTapCaches()

        NotificationCenter.default.addObserver(
            forName: .switcherWillShow, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshTapCaches()
        }

        // Contents change without a fresh show when a mode is toggled or the user drills
        // into an app's windows.
        //
        // `receive(on:)` is load-bearing, not tidiness: @Published fires from willSet, so a
        // synchronous sink would recompute the caches from the *previous* value. Hopping to
        // the next runloop pass means refreshTapCaches() sees the new one.
        appState.$activeModeID
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshTapCaches() }
            .store(in: &cancellables)

        appState.$drillDownApp
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshTapCaches() }
            .store(in: &cancellables)

        // Apps launching or quitting while the overlay is open. Only worth recomputing while
        // it is on screen — the tap consults the caches only then, and .switcherWillShow
        // refreshes them on the way in.
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let didTerminate = workspaceCenter.publisher(
            for: NSWorkspace.didTerminateApplicationNotification
        )
        workspaceCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .merge(with: didTerminate)
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.window.isVisible else { return }
                self.refreshTapCaches()
            }
            .store(in: &cancellables)
    }

    func setupAutoSelect() {
        appState.$typed
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { [weak self] typed in
                guard let self = self, !typed.isEmpty, self.window.isVisible else { return }

                if let drillApp = self.appState.drillDownApp {
                    let allWindows = fetchWindowsForApp(drillApp)
                    let matched = allWindows.filter {
                        $0.title.matchesTyped(typed)
                    }
                    if matched.count == 1 {
                        let theme = ModeTheme.theme(for: self.appState.mode)
                        theme.windowAction(matched[0])
                        self.appState.depth = 0
                        self.appState.typed = ""
                        if self.appState.mode == .normal {
                            self.closeWindow()
                        }
                    }
                } else {
                    let filteredApps = self.currentEntries().filter {
                        $0.appName.matchesTyped(typed)
                    }
                    if filteredApps.count == 1 {
                        self.pickApp(
                            named: filteredApps[0].appName.lowercased(),
                            multiOpenHeld: NSEvent.modifierFlags.contains(MultiOpenSettings.modifier.nsFlag)
                        )
                    }
                }
            }
            .store(in: &cancellables)
    }

    func setupEventTap() {
        if let existing = eventTap, CGEvent.tapIsEnabled(tap: existing) {
            return
        }

        guard AXIsProcessTrusted() else {
            if permissionCheckTimer == nil {
                print("Accessibility permission not granted; hotkeys are inactive, polling for it")
                permissionCheckTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) {
                    [weak self] _ in
                    if AXIsProcessTrusted() {
                        self?.permissionCheckTimer?.invalidate()
                        self?.permissionCheckTimer = nil
                        self?.setupEventTap()
                    }
                }
            }
            return
        }

        permissionCheckTimer?.invalidate()
        permissionCheckTimer = nil

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)

        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: { proxy, type, event, userInfo in
                    let delegate = Unmanaged<AppDelegate>.fromOpaque(userInfo!)
                        .takeUnretainedValue()
                    // The system disables the tap if a callback overruns its timeout, or
                    // when a secure input session takes over. Nothing re-arms it for us,
                    // so without this every hotkey stops working until the app restarts.
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        delegate.reenableEventTap(reason: type)
                        return nil
                    }
                    return delegate.handleEvent(proxy: proxy, type: type, event: event)
                },
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            )
        else {
            print("Failed to create event tap")
            return
        }

        eventTap = tap
        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        print("Event tap created successfully")
    }

    /// Re-arms the tap after macOS disabled it.
    ///
    /// While the tap was off we missed key events, so any modifier we believe is still
    /// held may in fact have been released — clear the tracked state rather than let a
    /// phantom modifier suppress or spuriously fire the hotkey.
    func reenableEventTap(reason: CGEventType) {
        guard let tap = eventTap else { return }
        let cause = reason == .tapDisabledByTimeout ? "timeout" : "user input"
        print("Event tap disabled by \(cause), re-enabling")
        heldModifierKeyCodes.removeAll()
        allModifiersHeldPreviously = false
        // The release that would have run the queue may be among the missed
        // events; drop it rather than fire a batch at some later key-up.
        multiOpenWasHeld = false
        DispatchQueue.main.async { self.appState.multiOpenQueue = [] }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func typedCharacter(from event: CGEvent) -> String? {
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        event.keyboardGetUnicodeString(
            maxStringLength: chars.count,
            actualStringLength: &length,
            unicodeString: &chars
        )
        return pickerCharacter(chars, length: length)
    }

    /// What the key types in the active layout, and in the Latin one to fall
    /// back to. nil if it's typeable in neither.
    private func typedKey(from event: CGEvent, keyCode: Int64, ignoringModifiers: Bool) -> TypedKey? {
        let native = ignoringModifiers
            ? unmodifiedCharacter(
                keyCode: keyCode, in: TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
            )
            : typedCharacter(from: event)
        // The user's last used Latin layout, so AZERTY or Dvorak is respected.
        // It is the active layout itself when that one is already Latin.
        let fallback = LayoutFallbackSettings.enabled
            ? unmodifiedCharacter(
                keyCode: keyCode,
                in: TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
            )
            : nil
        guard native != nil || fallback != nil else { return nil }
        let overrides = proState.isPro ? UserDefaults.standard.keyOverrides : [:]
        return TypedKey(
            native: native.map { overrides[$0] ?? $0 },
            fallback: fallback.map { overrides[$0] ?? $0 }
        )
    }

    /// The first reading of the typed keys that matches anything, with its matches.
    private func firstMatch<Item>(
        _ candidates: [TypedKeys], in items: [Item], name: (Item) -> String
    ) -> (keys: TypedKeys, items: [Item])? {
        for keys in candidates {
            let typed = keys.text
            let matching = items.filter { name($0).matchesTyped(typed) }
            if !matching.isEmpty {
                return (keys, matching)
            }
        }
        return nil
    }

    /// The character `keyCode` types with no modifiers, in the layout `source`.
    private func unmodifiedCharacter(keyCode: Int64, in source: TISInputSource?) -> String? {
        guard let source,
              let layoutPointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(layoutPointer).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = layoutData.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return OSStatus(paramErr)
            }
            return UCKeyTranslate(
                layout,
                UInt16(keyCode),
                UInt16(kUCKeyActionDown),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                chars.count,
                &length,
                &chars
            )
        }
        guard status == noErr else { return nil }
        return pickerCharacter(chars, length: length)
    }

    /// A single letter, digit or space, lowercased; anything else isn't typeable.
    private func pickerCharacter(_ chars: [UniChar], length: Int) -> String? {
        guard length > 0 else { return nil }
        let s = String(utf16CodeUnits: chars, count: length)
        guard s.count == 1, let c = s.first, c.isLetter || c.isNumber || c == " " else { return nil }
        return String(c).lowercased()
    }

    func handleEvent(proxy _: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<
        CGEvent
    >? {
        let flags = event.flags
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let savedKeycode = UserDefaults.standard.integer(forKey: "hotkey_keycode")

        if type == .flagsChanged {
            if let flag = flagForKeyCode[keyCode] {
                if !flags.contains(flag) {
                    // Last key of this family went up.
                    heldModifierKeyCodes.remove(keyCode)
                } else if heldModifierKeyCodes.contains(keyCode) {
                    // The family flag is still set because the *other* side is down, but
                    // this key was already tracked, so this event is its release. Without
                    // this, holding both shifts and releasing one left it stuck as held.
                    heldModifierKeyCodes.remove(keyCode)
                } else {
                    heldModifierKeyCodes.insert(keyCode)
                }
            }
            // Self-heal: drop anything whose family flag is no longer set at all. Key-ups
            // missed while the tap was disabled, or swallowed by a system shortcut, would
            // otherwise leave a modifier stuck as held for the rest of the session.
            heldModifierKeyCodes = heldModifierKeyCodes.filter { code in
                guard let flag = flagForKeyCode[code] else { return false }
                return flags.contains(flag)
            }

            let multiOpenHeld = flags.contains(MultiOpenSettings.modifier.cgFlag)
            if multiOpenWasHeld, !multiOpenHeld {
                DispatchQueue.main.async { self.commitMultiOpen() }
            }
            multiOpenWasHeld = multiOpenHeld
        }

        if keyCode == 53, isAcceptingKeys {
            DispatchQueue.main.async {
                if !self.appState.multiOpenQueue.isEmpty {
                    // Cancel the batch but keep the switcher up; releasing
                    // the modifier then does nothing.
                    self.appState.multiOpenQueue = []
                } else if self.appState.drillDownApp != nil {
                    if self.appState.typed.isEmpty {
                        self.appState.drillDownApp = nil
                    } else {
                        self.appState.typed = ""
                    }
                } else if !self.appState.typed.isEmpty {
                    self.appState.typed = ""
                } else if self.appState.activeModeID != nil {
                    // Step back to the normal switcher before closing.
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.65)) {
                        self.appState.activeModeID = nil
                    }
                    self.animateResizeForModeChange()
                } else {
                    self.closeWindow()
                }
            }
            return nil
        }
        // Both branches touch AppKit, which must not happen on the tap's thread.
        if isAcceptingKeys, flags.contains(.maskCommand), keyCode == 43 {
            DispatchQueue.main.async {
                self.closeWindow()
                NotificationCenter.default.post(name: .openSettingsRequested, object: nil)
            }
            return nil
        } else if isAcceptingKeys, flags.contains(.maskCommand), keyCode == 12 {
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
            return nil
        }

        // Keyboard navigation while the switcher is open: Tab / arrows move the
        // selection, Return activates it. Only when no (other) modifiers are
        // held so the summon hotkey and system shortcuts keep working, and the
        // keys are swallowed so they never reach the app behind the panel.
        if type == .keyDown, isAcceptingKeys,
           UserDefaults.standard.bool(forKey: "keyboardNavigationEnabled")
        {
            let relevant = flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
            // Holding the multi-open modifier keeps navigation working, and
            // Return then queues the selection instead of activating it.
            let multiOpenHeld = onlyMultiOpenModifierHeld(flags)
            let unmodified = relevant.isEmpty || multiOpenHeld
            // The summon hotkey (a specific key + modifiers) wins over nav keys.
            let summonHeld =
                savedKeycode != 256
                    && keyCode == Int64(savedKeycode)
                    && modifiersSatisfied(config: parseModifierConfig())
            if !summonHeld {
                // Shift+Tab stays "back" even when Shift is the multi-open modifier.
                if keyCode == 48, relevant == .maskShift {
                    DispatchQueue.main.async { self.moveKeyboardSelection(-1) }
                    return nil
                }
                if keyCode == 48, unmodified {
                    DispatchQueue.main.async { self.moveKeyboardSelection(+1) }
                    return nil
                }
                let arrows: [Int64: NavigationDirection] = [
                    123: .left, 124: .right, 125: .down, 126: .up,
                ]
                if let direction = arrows[keyCode], unmodified {
                    DispatchQueue.main.async { self.moveKeyboardSelection(direction) }
                    return nil
                }
                if keyCode == 36 || keyCode == 76, unmodified {
                    DispatchQueue.main.async {
                        self.activateKeyboardSelection(multiOpenHeld: multiOpenHeld)
                    }
                    return nil
                }
            }
        }
        if savedKeycode == 256, type == .flagsChanged {
            let config = parseModifierConfig()
            let allHeld = modifiersSatisfied(config: config)
            if allHeld, !allModifiersHeldPreviously {
                // Only while the onboarding window is actually open does the
                // summon hotkey drive the interactive demos: on the layout
                // page it toggles the real
                // switcher, anywhere else it advances the summon-step demo.
                if onboardingWindowOpen, !UserDefaults.standard.bool(forKey: "hasCompletedOnboarding") {
                    allModifiersHeldPreviously = false
                    let canToggleDemoSwitcher = userState.shared.layoutDemoActive
                    DispatchQueue.main.async {
                        if canToggleDemoSwitcher {
                            self.showSwitcherWindow()
                        } else {
                            NotificationCenter.default.post(name: .onboardingSummonPressed, object: nil)
                        }
                    }
                    return nil
                }
                allModifiersHeldPreviously = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    if self.window.isVisible {
                        self.closeWindow()
                    } else {
                        self.reapplyWindowBehavior()
                        self.presentSwitcher()
                        Haptics.perform(.showUp)
                    }
                }
                return nil
            } else if !allHeld {
                allModifiersHeldPreviously = false
            }
        }

        // Typing with the multi-open modifier held picks apps too — only on the
        // app list, the window picker has nothing to queue into.
        let multiOpenTyping =
            type == .keyDown && appState.drillDownApp == nil && onlyMultiOpenModifierHeld(flags)
        // Once a pick is underway or the close animation has started, the panel is
        // still `isVisible` but no longer the typing target: swallowing keys here
        // ate the first characters typed into the app just switched to.
        let acceptsTyping = isAcceptingKeys && !tapPickPending
        if acceptsTyping, flags == CGEventFlags(rawValue: 256) || multiOpenTyping {
            // The tap's run loop source lives on the main run loop, so `appState` is
            // updated synchronously here. Deferring it with `DispatchQueue.main.async`
            // let the next keystroke arrive before the update ran and get matched
            // against the stale `typed` (e.g. "a" instead of "sa"), which then failed
            // to match and was swallowed — fast typing lost letters whenever the main
            // thread was busy.
            assert(Thread.isMainThread)
            // Backspace: undo the last typed key so a typo doesn't force
            // Escape + full retype.
            if keyCode == 51, !appState.typed.isEmpty {
                var keys = appState.typedKeys
                keys.removeLast()
                appState.setTyped(keys)
                return nil
            }
            // The modifier changes what the key produces (⇧1 is "!", ⌥a is
            // "å"), so read the key as if it were pressed on its own.
            if let key = typedKey(from: event, keyCode: keyCode, ignoringModifiers: multiOpenTyping) {
                // Separators are skipped when matching, so typing one would
                // only desync the badge position; swallow it.
                if (key.native ?? key.fallback ?? "").allSatisfy(\.isTypedMatchSeparator) {
                    return nil
                }
                let candidates = appState.typedKeys.candidates(appending: key)

                if appState.drillDownApp != nil {
                    // Window-picking mode: match against window titles for this app
                    guard let (keys, matchingWindows) = firstMatch(
                        candidates, in: tapDrillWindows(), name: { $0.title }
                    ) else {
                        return nil
                    }
                    if matchingWindows.count == 1 {
                        let theme = ModeTheme.theme(for: appState.mode)
                        tapPickPending = true
                        DispatchQueue.main.async {
                            self.tapPickPending = false
                            theme.windowAction(matchingWindows[0])
                            Haptics.perform(.switchApp)
                            self.appState.depth = 0
                            self.appState.typed = ""
                            if self.appState.mode == .normal {
                                self.closeWindow()
                            }
                        }
                        return nil
                    }
                    appState.setTyped(keys)
                    return nil
                }

                // App-picking mode: match against app names (unchanged)
                guard let (keys, matchingNames) = firstMatch(
                    candidates, in: tapAppNames(), name: { $0 }
                ) else {
                    return nil
                }
                if matchingNames.count == 1 {
                    let name = matchingNames[0]
                    tapPickPending = true
                    DispatchQueue.main.async {
                        self.tapPickPending = false
                        self.pickApp(named: name, multiOpenHeld: multiOpenTyping)
                    }
                    return nil
                }
                completeOpenReveal()
                appState.setTyped(keys)
                return nil
            }
        }

        if type == .keyDown, savedKeycode != 256, keyCode == Int64(savedKeycode) {
            let config = parseModifierConfig()
            if modifiersSatisfied(config: config) {
                // Same onboarding hookup as the modifier-only summon above.
                if onboardingWindowOpen && !UserDefaults.standard.bool(forKey: "hasCompletedOnboarding") {
                    let canToggleDemoSwitcher = userState.shared.layoutDemoActive
                    DispatchQueue.main.async {
                        if canToggleDemoSwitcher {
                            self.showSwitcherWindow()
                        } else {
                            NotificationCenter.default.post(name: .onboardingSummonPressed, object: nil)
                        }
                    }
                    return nil
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    if self.window.isVisible {
                        self.closeWindow()
                    } else {
                        self.reapplyWindowBehavior()
                        self.presentSwitcher()
                        Haptics.perform(.showUp)
                    }
                }
                return nil
            }
        }

        return Unmanaged.passUnretained(event)
    }

    @objc func activeAppChanged() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            // Picking an app activates it; that must not cut short the close
            // animation the pick already started.
            guard !self.suppressActiveAppCheck, !self.isClosingAnimated else { return }
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                != Bundle.main.bundleIdentifier
            {
                self.closeWindow()
            }
        }
    }
}
