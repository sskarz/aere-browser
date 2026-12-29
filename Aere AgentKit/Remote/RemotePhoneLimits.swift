//
//  RemotePhoneLimits.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-23) What a phone may not do on the Mac it looks at (docs/features/iphone-app.md). The Mac holds it to this,
//  whatever the app on the phone shows: what lets someone else in is decided at the Mac.
//  (2026-12-29) What lasts may be allowed from a phone too, and an agent put in a mode in which it never asks, once the phone warned the
//  person. An app from before that has no such warning, so for it these stay at the Mac (`isSure`, `RemoteOption.Choice.onlyThere`).
//

import Foundation

nonisolated public enum RemotePhoneLimits {
    public static let onlyOnTheMac = "That can only be allowed on the Mac itself. From here you can allow it once."

    /// Whether an option of what an agent asks may be pressed there. `kind`: ACP's. One it doesn't know may be anything.
    public static func mayAnswer(kind: String) -> Bool { ["allow_once", "allow_always", "reject_once", "reject_always"].contains(kind) }

    /// Every model and amount of thinking an agent offers, and the modes in which it asks. The others only when the person was warned.
    public static func mayPick(_ value: String, for option: RemoteOption, isSure: Bool = false) -> Bool {
        option.choices.contains { $0.value == value && (isSure || $0.onlyThere != true) }
    }

    /// The same for a button on one of Aere's cards: no rule for a whole project, no tools it didn't have. (What the coordinator's card of a
    /// waiting thread only names is allowed for good in that thread, where all of it can be read.)
    public static func mayPress(card action: String?) -> Bool { !["allowAlways", "use"].contains(action) }
}
