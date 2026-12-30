//
//  PhoneModifiers.swift
//  AerePhoneKit
//
//  (Screen and terminal, 2026-12-29) ⇧, ⌃, ⌥ and ⌘ as they are drawn on the phone: held for what comes next after a tap, or for as long as a
//  finger is on them. Every finger is known by itself, so that one that lifts late, or never says so, leaves nothing held.
//

import AereAgentKit
import Foundation
import Observation

@MainActor @Observable
public final class PhoneModifiers {
    private struct Finger {
        let on: RemoteModifiers
        /// It was held by a tap before: this one ends that.
        let ends: Bool
        /// Something was done with it: lifted, it is over.
        var isUsed: Bool
    }

    /// By a tap, for one thing.
    private var next: RemoteModifiers = []
    private var fingers: [AnyHashable: Finger] = [:]

    public init() {}

    private var under: RemoteModifiers { fingers.values.reduce(into: []) { $0.formUnion($1.on) } }
    /// For whatever is done now.
    public var held: RemoteModifiers { next.union(under) }
    /// Under a finger, and used already: down until that finger lifts, as on a Mac.
    public var stays: RemoteModifiers { fingers.values.reduce(into: []) { if $1.isUsed { $0.formUnion($1.on) } } }

    /// Without a finger to follow: a button in a row, VoiceOver.
    public func tap(_ one: RemoteModifiers) { next.formSymmetricDifference(one) }

    public func down(_ one: RemoteModifiers, by finger: AnyHashable) {
        // (The other ⇧, while a finger is on the first.)
        let more = fingers.values.filter { $0.on == one }
        fingers[finger] = Finger(on: one, ends: next.contains(one) || more.contains(where: \.ends), isUsed: more.contains(where: \.isUsed))
        next.subtract(one)
    }

    /// `isCancelled`: iOS took the finger, or its key went away.
    public func up(_ finger: AnyHashable, isCancelled: Bool = false) {
        guard let there = fingers.removeValue(forKey: finger), !isCancelled, !there.isUsed, !there.ends else { return }
        if !fingers.values.contains(where: { $0.on == there.on }) { next.formUnion(there.on) }
    }

    /// A key or a click had them.
    public func wereUsed() {
        next = []
        for id in fingers.keys { fingers[id]?.isUsed = true }
    }

    public func reset() { (next, fingers) = ([], [:]) }
}
