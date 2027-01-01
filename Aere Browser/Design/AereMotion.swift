//
//  AereMotion.swift
//  Aere Browser
//
//  (State-blending transitions, #480-#489) The one place that decides whether a state change animates, for how
//  long, and runs it with Core Animation. Overlay cards, the Command Bar, Peek, the tab-switch crossfade,
//  sidebar row moves and the find bar all go through it, so they share the gates (Reduce Motion, window not on
//  screen, the XCTest host) and the test hooks.
//
//  The animations are plain CABasicAnimations on layers (the render server runs them at the display's rate, 120 Hz
//  included). The layer's model value is set to the END value first, so a run that is cut short, never ticks
//  (occluded window) or is cancelled leaves the final state, never a half state. A run is finished exactly once:
//  by Core Animation's completion block, by a safety timer, or by an interrupting caller.
//

import AppKit
import QuartzCore

@MainActor
enum AereMotion {
    // MARK: Tokens (faster motion, #510-#519)

    /// Every UI transition's length, in seconds, in one place. Nothing else in the app hard-codes a duration: the
    /// sidebar, Space slides, blends, Settings tabs, colour fades and the copied toast all read these. Real-app
    /// values; the test hooks (`durationOverride`, `sidebarAnimationOverride`, `SpaceSlideController.animationOverride`,
    /// `AereSettingsTabsView.transitionDuration`) replace them.
    enum Timing {
        // Sidebar
        /// Collapse / expand (⌘S, header button, fold-away).
        static let sidebarCollapse: TimeInterval = 0.19
        /// The collapsed sidebar sliding in from the window's edge / back out.
        static let floatingReveal: TimeInterval = 0.15
        static let floatingHide: TimeInterval = 0.15
        /// Sidebar rows moving to their new places.
        static let sidebarRows: TimeInterval = 0.15
        /// (Split staples) The card that holds a Split View's tabs growing around them / shrinking back to one row.
        static let splitStapleIn: TimeInterval = 0.19
        static let splitStapleOut: TimeInterval = 0.12
        /// The red focus cursor hopping to another pane's row inside the card.
        static let splitCursor: TimeInterval = 0.12
        /// The page tools fading over the address pill.
        static let pageTools: TimeInterval = 0.10
        // Spaces
        /// A click / Command Bar Space switch (the whole slide).
        static let spaceSlide: TimeInterval = 0.18
        /// After a swipe is released: `settleBase + settleRange × distance left` (0.12 ... 0.25 s), shortened by the
        /// release speed down to `spaceSettleFloor`.
        static let spaceSettleBase: TimeInterval = 0.12
        static let spaceSettleRange: TimeInterval = 0.13
        static let spaceSettleFloor: TimeInterval = 0.10
        /// The old Space look fading out after a colour change (preset, hex, eyedropper, Esc).
        static let spaceColorFade: TimeInterval = 0.20
        // Blends
        static let tabSwitch: TimeInterval = 0.10
        /// Longest an unpainted new page stays covered by the old one.
        static let tabPaintGrace: TimeInterval = 0.08
        static let overlayIn: TimeInterval = 0.14
        static let overlayOut: TimeInterval = 0.10
        static let commandBarIn: TimeInterval = 0.12
        static let commandBarOut: TimeInterval = 0.08
        static let peekIn: TimeInterval = 0.16
        static let peekOut: TimeInterval = 0.10
        static let findBarIn: TimeInterval = 0.12
        static let findBarOut: TimeInterval = 0.08
        /// (M14 Capture) The capture overlay's veil fading in / out over the page.
        static let captureIn: TimeInterval = 0.12
        static let captureOut: TimeInterval = 0.08
        /// (Capture snapping) The outline gliding from one part of the page to the next under the pointer.
        static let captureSnap: TimeInterval = 0.10
        /// The buttons on a picture rising into place as the pointer comes over it / going.
        static let dockIn: TimeInterval = 0.18
        static let dockOut: TimeInterval = 0.12
        /// "Copied" on the button that copied.
        static let doneStays: TimeInterval = 1.6
        // Windows and toasts
        /// Settings tab switch (crossfade + window resize).
        static let settingsTab: TimeInterval = 0.18
        /// An Easel's zoom step (⌘+ / ⌘− / ⌘0). A pinch follows the fingers and has no length.
        static let easelZoom: TimeInterval = 0.12
        // Back / forward swipe (Ink Nudge, docs/features/history-swipe.md)
        /// The red loop drawing round the arrow badge (and the badge filling with ink) as the swipe passes the commit point.
        static let historySwipeArm: TimeInterval = 0.08
        /// The outgoing page's snapshot fading off the page that came in.
        static let historySwipeCommitFade: TimeInterval = 0.09
        /// The arrow badge popping out (scale 1.25 and fade) when the swipe commits.
        static let historySwipeBadgeOut: TimeInterval = 0.10
        /// A swipe let go before the commit point: the nudge and the badge go back.
        static let historySwipeCancel: TimeInterval = 0.12
        /// The "copied" toast's fade (it stays 1.6 s; that is reading time, not a transition).
        /// (a19 Option A) Ink Relay Capsule live-state swap and ambient motion tokens.
        static let relaySwap: TimeInterval = 0.22
        static let relayPulseHalfCycle: TimeInterval = 1.0
        static let relaySlideHalfCycle: TimeInterval = 1.1
        static let toastFade: TimeInterval = 0.20
        // Safety nets (not visible lengths)
        /// How long after its length a run that never ticks (occluded window) is forced to land.
        static let safetyMargin: TimeInterval = 0.1
        /// Longest the outgoing page's snapshot waits for the page a swipe went to before fading anyway.
        static let historySwipeCommitWait: TimeInterval = 0.25
        /// Longest the old page covers a tab whose page has never painted (loaded in the background, waking from sleep).
        static let tabFirstPaintWait: TimeInterval = 0.5

        /// Every visible transition length (tests: all ≤ `cap`).
        static let all: [(name: String, seconds: TimeInterval)] = [
            ("sidebarCollapse", sidebarCollapse),
            ("floatingReveal", floatingReveal), ("floatingHide", floatingHide), ("sidebarRows", sidebarRows),
            ("splitStapleIn", splitStapleIn), ("splitStapleOut", splitStapleOut), ("splitCursor", splitCursor),
            ("pageTools", pageTools), ("spaceSlide", spaceSlide),
            ("spaceSettleMax", spaceSettleBase + spaceSettleRange), ("spaceColorFade", spaceColorFade),
            ("tabSwitch", tabSwitch), ("overlayIn", overlayIn), ("overlayOut", overlayOut),
            ("commandBarIn", commandBarIn), ("commandBarOut", commandBarOut), ("peekIn", peekIn),
            ("peekOut", peekOut), ("findBarIn", findBarIn), ("findBarOut", findBarOut),
            ("captureIn", captureIn), ("captureOut", captureOut), ("captureSnap", captureSnap),
            ("dockIn", dockIn), ("dockOut", dockOut),
            ("settingsTab", settingsTab), ("toastFade", toastFade), ("relaySwap", relaySwap), ("easelZoom", easelZoom),
            ("historySwipeArm", historySwipeArm), ("historySwipeCommitFade", historySwipeCommitFade),
            ("historySwipeBadgeOut", historySwipeBadgeOut), ("historySwipeCancel", historySwipeCancel),
        ]
        /// No transition is longer than this. (Showpieces outside `all` are the exceptions: the Library drawer, the toasts,
        /// Group Tabs' glide into its folders, `TidyThreads.rows`, Split View's `SplitSpring` and `InkSettle`; none makes anything
        /// wait.)
        static let cap: TimeInterval = 0.25

        /// (2026-12-27, LibraryPush.swift, docs/features/library-push.md) The Library pushes the sidebar and the page aside, as
        /// the owner asked for it: quick, and it can turn round halfway. Outside `all`/`cap` like Split View; nothing waits for
        /// it (the drawer takes clicks and keys at once). Reduce Motion: everything is in place at once, the drawer fades.
        nonisolated enum LibraryDrawer {
            // The push: a spring each way (damping ratio, natural frequency in rad/s); in, it goes about 3 points past its mark.
            static let openDamping = 0.84
            static let openOmega = 25.0
            static let closeDamping = 0.96
            static let closeOmega = 28.0
            /// It is still by then, and it is there once it is this close (a fraction of the drawer's width).
            static let length: TimeInterval = 0.45
            static let rest: CGFloat = 0.0007
            // The ink: the red loop round the chosen section and the title's wave.
            static let inkDelay: TimeInterval = 0.06
            static let ink: TimeInterval = 0.26
            // Another section: the old list goes, the new one comes up into its place, the wave draws again.
            static let listOut: TimeInterval = 0.06
            static let listRise: CGFloat = 8
            static let switchWave: TimeInterval = 0.22
            /// Reduce Motion's cross-fade (≤ `reducedMaximum`).
            static let reducedFade: TimeInterval = 0.1
        }

        /// (2026-12-27, RecentDownloadsCard.swift, docs/features/downloads-menu.md) The recent downloads menu: out of the shelf
        /// button like anything small (`InkSettle`), or out of the note, which grows into it a little past its mark.
        nonisolated enum DownloadsMenu {
            static let openScale: CGFloat = 0.55
            static let openFade: TimeInterval = 0.1
            static let growDamping = 0.82
            static let growOmega = 27.0
            /// Its edges are still by then.
            static let length: TimeInterval = 0.4
            static let close: TimeInterval = 0.12
            static let closeScale: CGFloat = 0.9
            /// A row that is taken off slides this far as it fades.
            static let rowAway: CGFloat = 16
        }

        /// (2026-12-18, Ink Threads, TidyThreads.swift) Group Tabs showing its work: threads between related tabs while it
        /// runs, a slower glide into the folders, the new folders' names typed in, a tick beside "Today". Like the toasts,
        /// a showpiece outside `all`/`cap`; nothing waits for it (the rows are final at once, every mark is decoration).
        enum TidyThreads {
            /// A thread drawing itself when tabs that belong together are found.
            static let draw: TimeInterval = 0.45
            /// A thread inking in (faint → ink) when its group is named, and the red bead running it once.
            static let ink: TimeInterval = 0.25
            static let bead: TimeInterval = 0.55
            static let beadRadius: CGFloat = 2.2
            /// Threads un-drawing when nothing moves (cancelled, refused, failed), or fading as the plan goes in.
            static let untangle: TimeInterval = 0.3
            static let letGo: TimeInterval = 0.22
            /// The rows' glide into their folders (an ordinary change takes `sidebarRows`).
            static let rows: TimeInterval = 0.34
            /// A new folder's name, typed letter by letter (between the bounds), from `typeDelay` after it appears.
            static let typePerLetter: TimeInterval = 0.045
            static let typeMinimum: TimeInterval = 0.25
            static let typeMaximum: TimeInterval = 0.6
            static let typeDelay: TimeInterval = 0.12
            static let caretWidth: CGFloat = 1.6
            /// The caret blinks twice after the last letter, then goes.
            static let caretBlink: TimeInterval = 0.5
            /// The tick beside "Today" writes itself, holds, fades.
            static let tick: TimeInterval = 0.2
            static let markHold: TimeInterval = 1.2
            static let markFade: TimeInterval = 0.3
            // Geometry: the threads' two lanes in the margin left of the tab icons (x in the Today section), the icon's
            // left edge inside a row's face, the gap a thread stops short of it, and the corner radius.
            static let lanes: [CGFloat] = [2, 4.8]
            static let iconInset: CGFloat = 9
            static let gap: CGFloat = 2
            static let corner: CGFloat = 2.5
            static let lineWidth: CGFloat = 1.5
            /// The threads' view: the margin up to the icons.
            static let marginWidth: CGFloat = 10
            /// A plan named in its last answer waits for the threads to ink in (at most this), then holds a beat.
            static let settleMaximum: TimeInterval = 1.1
            static let settleHold: TimeInterval = 0.15
        }

        /// (2026-12-27, AgentPickUpRow.swift) Another agent picks a chat up: the pen goes from its logo to the new one's, that one
        /// lands, the words follow. A showpiece outside `all`/`cap`; nothing waits for it (the line is there at once).
        enum PickUp {
            static let drawAt: TimeInterval = 0.10
            static let draw: TimeInterval = 0.45
            static let landAt: TimeInterval = 0.42
            static let land: TimeInterval = 0.36
            static let landFrom: CGFloat = 0.2
            static let landOver: CGFloat = 1.12
            static let fade: TimeInterval = 0.10
            static let wordsAt: TimeInterval = 0.50
            static let words: TimeInterval = 0.30
            static let wordsSlide: CGFloat = 6
        }

        /// (2026-12-17, Ink Pop, docs/features/toast-motion.md) Toasts and notices: they spring in from their page edge,
        /// their mark draws itself, each kind has one small flourish, and they sink away (played on a ghost). The spring
        /// settles in about 0.35 s, so like the Library drawer this is outside `all`/`cap`; nothing waits for it (the toast
        /// takes clicks at once and its model state never waits). Times are seconds from the toast's appearance.
        enum Toast {
            // Common entrance: a spring on the transform (damping ratio, natural frequency in rad/s).
            static let springDamping = 0.52
            static let springOmega = 26.0
            /// How long the entrance spring runs (it is still by then: under 0.5 pt from rest).
            static let settle: TimeInterval = 0.45
            static let entranceDistance: CGFloat = 18
            static let entranceScale: CGFloat = 0.88
            static let entranceFade: TimeInterval = 0.07
            // The mark drawing itself.
            static let markStart: TimeInterval = 0.10
            static let markDraw: TimeInterval = 0.22
            // Exit (on the ghost): sinks toward its edge, shrinks a little, fades.
            static let exit: TimeInterval = 0.18
            static let exitDistance: CGFloat = 8
            static let exitScale: CGFloat = 0.93
            // Shown again while visible.
            static let pulse: TimeInterval = 0.16
            static let pulseScale: CGFloat = 1.04
            // Reduce Motion: fades only, marks already drawn.
            static let reducedIn: TimeInterval = AereMotion.reducedMaximum
            static let reducedOut: TimeInterval = Timing.toastFade
            // Copied: a dashed copy of the card floats up.
            static let copyGhostStart: TimeInterval = 0.06
            static let copyGhost: TimeInterval = 0.42
            static let copyGhostRise: CGFloat = 22
            static let copyGhostGrow: CGFloat = 0.08
            // Saved / Ready: ink ticks burst out of the tick.
            static let burstStart: TimeInterval = 0.30
            static let burst: TimeInterval = 0.42
            // Problem: a head-shake, then the dot under the bar ("!").
            static let shakeStart: TimeInterval = 0.10
            static let shake: TimeInterval = 0.6
            static let problemDotAt: TimeInterval = 0.36
            // Info: the dot drops in, one ring ripples out.
            static let infoDropStart: TimeInterval = 0.08
            static let infoDrop: CGFloat = 14
            static let infoRippleStart: TimeInterval = 0.24
            static let infoRipple: TimeInterval = 0.45
            // Ready: dots gather, a tick grows out of them, a sparkle.
            static let readyGather: TimeInterval = 0.2
            static let readyTickStart: TimeInterval = 0.2
            static let readyTick: TimeInterval = 0.2
            static let sparkleAt: TimeInterval = 0.36
            static let sparkle: TimeInterval = 0.9
            static let readyBurstAt: TimeInterval = 0.38
            // Undo toasts.
            static let strikeStart: TimeInterval = 0.15
            static let strike: TimeInterval = 0.22
            static let countRoll: TimeInterval = 0.18
            static let unstrikeStart: TimeInterval = 0.04
            static let unstrike: TimeInterval = 0.22
            static let undoArrowStart: TimeInterval = 0.02
            static let undoArrow: TimeInterval = 0.3
            static let undoHopStart: TimeInterval = 0.08
            static let undoHop: TimeInterval = 0.26
            static let undoHopHeight: CGFloat = 6
            static let undoExitStart: TimeInterval = 0.38
            // Waiting (AI notice): three dots wave.
            static let waveStart: TimeInterval = 0.2
            static let waveHz = 1.3
            static let waveHeight: CGFloat = 4
            // Zoom.
            static let zoomFrom: CGFloat = 0.72
            static let zoomDamping = 0.45
            static let zoomOmega = 28.0
            static let zoomRoll: TimeInterval = 0.24
            static let zoomFlickStart: TimeInterval = 0.08
            static let zoomFlick: TimeInterval = 0.4
            // Pop-up blocked.
            static let glyphAt: TimeInterval = 0.25
            static let slashStart: TimeInterval = 0.38
            static let slash: TimeInterval = 0.14
            static let nopeAt: TimeInterval = 0.55
            static let nope: TimeInterval = 0.5
        }

        /// (2026-12-23, InkSettle.swift, docs/features/smooth-transitions.md) What opens, closes or switches on the page, in
        /// lists and in chats, as the owner picked it ("Ink spring"): a panel has Split View's spring, small things a calmer
        /// one. Outside `all`/`cap` like Split View; nothing waits for it (frames are final at once).
        nonisolated enum InkSettle {
            /// A panel's run (its spring is `SplitSpring`'s).
            static let panelLength: TimeInterval = 0.55
            /// A panel filling the page: the same spring, damped so that it stops at its mark.
            static let pageDamping = 0.98
            /// A card on a long way (the message box after the first message): about 1.5 % past its mark.
            static let farDamping = 0.80
            /// Rows, cards, buttons: about 0.5 % past their mark.
            static let quietDamping = 0.86
            static let quietOmega = 24.0
            static let quietLength: TimeInterval = 0.34
            static let fadeIn: TimeInterval = 0.14
            static let fadeOut: TimeInterval = 0.12
            /// The page card's whole content changing (a chat, a Sketchbook, a note, a page).
            static let pageFade: TimeInterval = 0.13
            /// A Space slide has landed on a page: so long until what came in with it fades off (the page is drawn first).
            static let landing: TimeInterval = 0.02
            /// The red line writing itself under a tab just picked.
            static let underline: TimeInterval = 0.22
            /// A run is over this long after its last frame (ghosts go).
            static let margin: TimeInterval = 0.05
            /// How far a part of a panel comes in from when it takes another's place, and a card or row when it appears.
            static let sideStep: CGFloat = 36
            static let rise: CGFloat = 8
            /// A card at the sidebar's bottom.
            static let cardRise: CGFloat = 16
        }

        /// (2026-12-21, Ink spring, SplitSpring.swift, docs/features/split-spring.md) Split View changes, as the owner picked
        /// them from the mockups: pages go about 5 % past their mark and settle in half a second, and the ink line between
        /// them bends as it lands. Outside `all`/`cap` like the toasts; nothing waits for it (frames are final at once).
        nonisolated enum SplitSpring {
            // Pages: every edge is this spring (damping ratio, natural frequency in rad/s).
            static let damping = 0.70
            static let omega = 20.0
            /// How long the pages' spring runs (within half a point of rest by then).
            static let settle: TimeInterval = 0.55
            static let sampleRate = 120.0
            /// A 1 → 2 pane change: the pane's header comes in over the page.
            static let header: TimeInterval = 0.16
            /// A tab that takes a pane's place, and every new pane under Reduce Motion, fades in.
            static let fade: TimeInterval = 0.1
            // The line between the panes: draws itself, then its grip pops; its middle lags behind its ends and rings.
            static let line: TimeInterval = 0.95
            static let ink: TimeInterval = 0.22
            /// The line waits for a new layout to take shape before it draws itself.
            static let inkWait: TimeInterval = 0.12
            static let gripDelay: TimeInterval = 0.12
            static let gripDamping = 0.42
            static let gripOmega = 30.0
            static let bowDamping = 0.2
            static let bowOmega = 34.0
            /// How much of a change of speed goes into the line, and the limits that keep it a line.
            static let bowKick = 0.13
            static let bowSpeedLimit = 2600.0
            static let bowKickLimit = 420.0
            static let bowMaximum = 11.0
            static let bowRate = 60.0
            // A divider dragged past its limit gives a little, and springs back when let go.
            static let rubberMaximum: CGFloat = 44
            static let rubberGive: CGFloat = 0.5
            /// Longer than anyone holds a divider (the hold ends with the drag).
            static let holdLength: TimeInterval = 3600
            // The drop zone under a dragged tab.
            static let zoneFrom: CGFloat = 0.94
            static let zoneDamping = 0.7
            static let zoneOmega = 30.0
            static let zoneSettle: TimeInterval = 0.32
            static let zoneIn: TimeInterval = 0.07
        }
    }

    /// A cubic Bézier easing (CSS style: control points (x1, y1), (x2, y2) between (0, 0) and (1, 1)). Core
    /// Animation layers use `timingFunction`; hand-driven animations (display links) use `value(at:)`, so both
    /// move the same way.
    struct Curve {
        let x1, y1, x2, y2: Double
        var timingFunction: CAMediaTimingFunction {
            CAMediaTimingFunction(controlPoints: Float(x1), Float(y1), Float(x2), Float(y2))
        }
        /// Slope at the start (progress per unit of time fraction): how hard the motion kicks off.
        var initialSlope: Double { x1 > 0 ? y1 / x1 : .infinity }

        /// Eased progress for a time fraction `t` in 0...1.
        func value(at t: Double) -> Double {
            if !(t > 0) { return 0 }
            if t >= 1 { return 1 }
            // Solve x(s) = t for the curve parameter s (bisection: monotone x for our control points), then y(s).
            var lo = 0.0, hi = 1.0, s = t
            for _ in 0..<32 {
                s = (lo + hi) / 2
                let x = Self.bezier(s, x1, x2)
                if x < t { lo = s } else { hi = s }
            }
            return Self.bezier(s, y1, y2)
        }

        private static func bezier(_ s: Double, _ p1: Double, _ p2: Double) -> Double {
            let u = 1 - s
            return 3 * u * u * s * p1 + 3 * u * s * s * p2 + s * s * s
        }

        /// Fast start, long soft landing: moves and appearances. No slow ease-in anywhere.
        static let fastStart = Curve(x1: 0.2, y1: 0.9, x2: 0.25, y2: 1)
        /// For fades drawn by hand at 30 fps (the Space colour fade, 6 frames): a gentler start, so a frame or two
        /// lands in the middle instead of the first tick already being most of the way.
        static let softStart = Curve(x1: 0.25, y1: 0.46, x2: 0.45, y2: 0.94)
        /// Leaving: a short fade / shrink that starts at once and speeds up a little.
        static let exit = Curve(x1: 0.3, y1: 0, x2: 0.9, y2: 0.6)
        /// Even pace (a cross-fade between two pictures of a page).
        static let linear = Curve(x1: 0, y1: 0, x2: 1, y2: 1)
    }

    /// Every kind of change that blends. Durations are the real-app values (seconds).
    enum Kind: String, CaseIterable {
        case tabSwitch, overlayIn, overlayOut, commandBarIn, commandBarOut, peekIn, peekOut, sidebarRows, findBarIn, findBarOut
        case captureIn, captureOut, captureSnap
        case splitStapleIn, splitStapleOut, splitCursor
        case historySwipeArm, historySwipeCommitFade, historySwipeBadgeOut, historySwipeCancel

        var duration: TimeInterval {
            switch self {
            case .tabSwitch: return Timing.tabSwitch
            case .overlayIn: return Timing.overlayIn
            case .overlayOut: return Timing.overlayOut
            case .commandBarIn: return Timing.commandBarIn
            case .commandBarOut: return Timing.commandBarOut
            case .peekIn: return Timing.peekIn
            case .peekOut: return Timing.peekOut
            case .sidebarRows: return Timing.sidebarRows
            case .findBarIn: return Timing.findBarIn
            case .findBarOut: return Timing.findBarOut
            case .captureIn: return Timing.captureIn
            case .captureOut: return Timing.captureOut
            case .captureSnap: return Timing.captureSnap
            case .splitStapleIn: return Timing.splitStapleIn
            case .splitStapleOut: return Timing.splitStapleOut
            case .splitCursor: return Timing.splitCursor
            case .historySwipeArm: return Timing.historySwipeArm
            case .historySwipeCommitFade: return Timing.historySwipeCommitFade
            case .historySwipeBadgeOut: return Timing.historySwipeBadgeOut
            case .historySwipeCancel: return Timing.historySwipeCancel
            }
        }

        /// Leaving kinds use the exit curve, everything else the fast start.
        var curve: Curve {
            switch self {
            case .overlayOut, .commandBarOut, .peekOut, .findBarOut, .captureOut, .splitStapleOut: return .exit
            // (Ink Nudge) A swipe let go early goes back on the gentle curve; the snapshot's fade is linear.
            case .historySwipeCancel: return .softStart
            case .historySwipeCommitFade: return .linear
            default: return .fastStart
            }
        }
    }

    /// What an animated change looks like: `reduced` (Reduce Motion) means a quick fade only: no scaling, no sliding.
    struct Plan {
        let duration: TimeInterval
        let reduced: Bool
    }

    /// Reduce Motion never takes longer than this.
    static let reducedMaximum: TimeInterval = 0.1

    /// Tests: every animated change takes this long (> 0 runs the animated path under the XCTest host, <= 0 forces
    /// instant). Nil = the real rules.
    static var durationOverride: TimeInterval?
    /// Tests: runs only move when `advanceAll(toFraction:)` is called (their layers are paused).
    static var holdsClock = false

    /// nil = change at once: window not on screen, minimised or occluded, or the XCTest host without an override.
    static func plan(_ kind: Kind, window: NSWindow?) -> Plan? {
        guard let window, window.isVisible, !window.isMiniaturized else { return nil }
        var duration = kind.duration
        if let override = durationOverride {
            guard override > 0 else { return nil }
            duration = override
        } else {
            if AereLaunchOptions.current.isXCTestHost { return nil }
            guard window.occlusionState.contains(.visible) else { return nil }
        }
        if AereTheme.reduceMotion { return Plan(duration: min(duration, reducedMaximum), reduced: true) }
        return Plan(duration: duration, reduced: false)
    }

    // MARK: Counters (tests)

    private(set) static var startedCount = 0
    private(set) static var finishedCount = 0
    private(set) static var startedByKind: [Kind: Int] = [:]
    /// Runs still going (tests: zero after every interruption / when idle).
    static var activeCount: Int { active.count + choreographies.count }
    private(set) static var active: [Run] = []
    /// (2026-12-14) Choreographies with timing of their own (the Library drawer's `LibraryDrawerRun`): counted as
    /// active and landed by `finishAll` / `advanceAll(toFraction: 1)` like any run.
    private(set) static var choreographies: [any Choreography] = []

    @MainActor protocol Choreography: AnyObject {
        func finish()
    }

    static func register(_ choreography: any Choreography) {
        choreographies.append(choreography)
    }

    static func unregister(_ choreography: any Choreography) {
        choreographies.removeAll { $0 === choreography }
    }

    /// Tests: moves every held run to `fraction` of its duration (1 finishes it).
    static func advanceAll(toFraction fraction: CGFloat) {
        for run in active { run.advance(toFraction: fraction) }
        if fraction >= 1 { for choreography in choreographies { choreography.finish() } }
    }

    /// Tests: ends every run at once.
    static func finishAll() {
        for run in active { run.finish() }
        for choreography in choreographies { choreography.finish() }
    }

    // MARK: Runs

    /// One animated property of one layer. `to` is also written to the layer's model.
    struct Step {
        let layer: CALayer
        let keyPath: String
        let from: Any
        let to: Any
    }

    @MainActor
    final class Run {
        let kind: Kind
        let duration: TimeInterval
        private let steps: [Step]
        private var onFinish: (() -> Void)?
        private(set) var isFinished = false
        private let held: Bool

        fileprivate init(kind: Kind, duration: TimeInterval, steps: [Step], held: Bool, onFinish: (() -> Void)?) {
            self.kind = kind
            self.duration = duration
            self.steps = steps
            self.held = held
            self.onFinish = onFinish
        }

        private static func key(_ step: Step) -> String { "aere.motion." + step.keyPath }

        fileprivate func begin(timing: Curve) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for step in steps {
                step.layer.setValue(step.to, forKeyPath: step.keyPath)
                if held {
                    step.layer.speed = 0
                    step.layer.timeOffset = 0
                }
            }
            CATransaction.commit()
            CATransaction.begin()
            if !held {
                CATransaction.setCompletionBlock { [weak self] in
                    MainActor.assumeIsolated { self?.finish() }
                }
            }
            for step in steps {
                let animation = CABasicAnimation(keyPath: step.keyPath)
                animation.fromValue = step.from
                animation.toValue = step.to
                animation.duration = duration
                animation.timingFunction = timing.timingFunction
                step.layer.add(animation, forKey: Self.key(step))
            }
            CATransaction.commit()
            // A held run is paused at 0 now: the animation's start is anchored at this commit, before any test
            // moves the clock.
            if held { CATransaction.flush() }
            if !held {
                // Safety: a window that never composites (occluded) still lands.
                DispatchQueue.main.asyncAfter(deadline: .now() + duration + Timing.safetyMargin) { [weak self] in
                    MainActor.assumeIsolated { self?.finish() }
                }
            }
        }

        /// Held runs only: shows the run `fraction` (0...1) of the way; 1 finishes it.
        func advance(toFraction fraction: CGFloat) {
            guard !isFinished, held else { return }
            let f = min(1, max(0, fraction))
            for step in steps { step.layer.timeOffset = f * duration }
            if f >= 1 { finish() }
        }

        /// Lands at the end state (the model values are already there). Safe to call any number of times.
        func finish() {
            guard !isFinished else { return }
            isFinished = true
            for step in steps {
                step.layer.removeAnimation(forKey: Self.key(step))
                if held {
                    step.layer.speed = 1
                    step.layer.timeOffset = 0
                }
            }
            AereMotion.active.removeAll { $0 === self }
            AereMotion.finishedCount += 1
            let done = onFinish
            onFinish = nil
            done?()
        }
    }

    /// Starts one run. `from` values are the layers' visual state now (or the state the change starts from).
    @discardableResult
    static func start(_ kind: Kind, plan: Plan, steps: [Step], onFinish: (() -> Void)? = nil) -> Run {
        let run = Run(kind: kind, duration: plan.duration, steps: steps, held: holdsClock, onFinish: onFinish)
        startedCount += 1
        startedByKind[kind, default: 0] += 1
        active.append(run)
        run.begin(timing: kind.curve)
        return run
    }

    // MARK: Helpers

    /// A scale about the middle of a layer whose anchor point is its origin (a view's own layer).
    static func scaleAboutCenter(_ scale: CGFloat, size: CGSize) -> NSValue {
        let cx = size.width / 2, cy = size.height / 2
        var t = CATransform3DMakeTranslation(cx, cy, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        return NSValue(caTransform3D: t)
    }

    static var identityTransform: NSValue { NSValue(caTransform3D: CATransform3DIdentity) }
}
