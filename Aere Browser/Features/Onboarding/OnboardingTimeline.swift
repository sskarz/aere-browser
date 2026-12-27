//
//  OnboardingTimeline.swift
//  Aere Browser
//
//  (M8) One timeline drives every frame of onboarding: which scene is showing, how long it has been showing,
//  the marker-wipe transition between scenes and the closing flourish. Time comes from an injected clock, so
//  the same code runs live (CACurrentMediaTime) or frame by frame (a manual clock: tests and the demo-video
//  renderer step it 1/30 s at a time and get identical frames every run).
//

import Foundation
import QuartzCore

/// Seconds, monotonic.
@MainActor
protocol OnboardingClock: AnyObject {
    var now: TimeInterval { get }
}

/// The live clock (Core Animation media time).
final class SystemOnboardingClock: OnboardingClock {
    var now: TimeInterval { CACurrentMediaTime() }
}

/// A clock that only moves when told to (tests, the demo recorder).
final class ManualOnboardingClock: OnboardingClock {
    var now: TimeInterval

    init(now: TimeInterval = 0) { self.now = now }

    func advance(by seconds: TimeInterval) { now += seconds }
}

/// The scenes, in order.
nonisolated enum OnboardingScene: Int, CaseIterable, Sendable {
    case welcome, spaces, split, peek, littleArc, importData, tabs, customize, agents, done

    /// Stable name used in identifiers and snapshots (`aere.onboarding.scene.<id>`).
    var id: String {
        switch self {
        case .welcome: "welcome"
        case .spaces: "spaces"
        case .split: "split"
        case .peek: "peek"
        case .littleArc: "littleArc"
        case .importData: "import"
        case .tabs: "tabs"
        case .customize: "customize"
        case .agents: "agents"
        case .done: "done"
        }
    }

    init?(id: String) {
        guard let scene = Self.allCases.first(where: { $0.id.lowercased() == id.lowercased() }) else { return nil }
        self = scene
    }

    /// How long the scene's own animation runs before it rests on its finished frame. Under Reduce Motion the
    /// scene is drawn at this time straight away.
    var introDuration: TimeInterval {
        switch self {
        case .welcome: 6.4
        case .spaces: 4.6
        case .split: 3.8
        case .peek: 3.9
        case .littleArc: 3.9
        case .importData: 2.2
        case .tabs: 1.9
        case .customize: 1.9
        case .agents: 1.9
        case .done: 2.8
        }
    }

}

@MainActor
final class OnboardingTimeline {
    struct Transition {
        let from: OnboardingScene
        /// The outgoing scene's local time when it was left (it stays frozen on that frame under the wipe).
        let fromTime: TimeInterval
        let start: TimeInterval
        let forward: Bool
    }

    /// The marker wipe between scenes (a plain crossfade under Reduce Motion).
    static let wipeDuration: TimeInterval = 0.72
    static let fadeDuration: TimeInterval = 0.3
    /// The closing flourish: the paper card zooms out into the browser window.
    static let exitDuration: TimeInterval = 1.25

    let clock: OnboardingClock
    var reduceMotion: Bool

    private(set) var scene: OnboardingScene
    private(set) var sceneStart: TimeInterval
    private(set) var transition: Transition?
    private(set) var exitStart: TimeInterval?
    /// Scenes shown at least once (progress pips).
    private(set) var visited: Set<OnboardingScene> = []

    init(clock: OnboardingClock, reduceMotion: Bool, start scene: OnboardingScene = .welcome) {
        self.clock = clock
        self.reduceMotion = reduceMotion
        self.scene = scene
        sceneStart = clock.now
        visited = [scene]
    }

    var now: TimeInterval { clock.now }

    /// Moves the current scene on to `localTime` (First Ink hands over with the welcome mark already drawn).
    func advanceScene(to localTime: TimeInterval) {
        sceneStart = now - localTime
    }

    /// Seconds into the current scene (its finished time under Reduce Motion).
    var localTime: TimeInterval {
        reduceMotion ? scene.introDuration : max(0, now - sceneStart)
    }

    var transitionDuration: TimeInterval { reduceMotion ? Self.fadeDuration : Self.wipeDuration }

    /// 0…1 while a scene transition runs, nil otherwise (finished transitions are cleared here).
    var transitionProgress: Double? {
        guard let transition else { return nil }
        let p = (now - transition.start) / transitionDuration
        if p >= 1 {
            self.transition = nil
            return nil
        }
        return max(0, p)
    }

    /// 0…1 while the closing flourish runs (stays 1 when done), nil before it starts.
    var exitProgress: Double? {
        guard let exitStart else { return nil }
        if reduceMotion { return min(1, (now - exitStart) / Self.fadeDuration) }
        return min(1, max(0, (now - exitStart) / Self.exitDuration))
    }

    /// True while anything moves (the view keeps its display link running).
    var isAnimating: Bool {
        if exitStart != nil { return (exitProgress ?? 1) < 1 }
        if transitionProgress != nil { return true }
        return !reduceMotion && localTime < scene.introDuration
    }

    func go(to next: OnboardingScene) {
        guard next != scene, exitStart == nil else { return }
        transition = Transition(from: scene, fromTime: localTime, start: now, forward: next.rawValue > scene.rawValue)
        scene = next
        sceneStart = now
        visited.insert(next)
    }

    @discardableResult
    func next() -> Bool {
        guard let following = OnboardingScene(rawValue: scene.rawValue + 1) else { return false }
        go(to: following)
        return true
    }

    @discardableResult
    func back() -> Bool {
        guard let previous = OnboardingScene(rawValue: scene.rawValue - 1) else { return false }
        go(to: previous)
        return true
    }

    func beginExit() {
        guard exitStart == nil else { return }
        transition = nil
        exitStart = now
    }

}
