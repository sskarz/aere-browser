//
//  RemotePhoneLimits.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-23) What a phone may not do on the Mac it looks at (docs/features/iphone-app.md). The Mac holds it to this,
//  whatever the app on the phone shows: what lasts, or lets someone else in, is decided at the Mac.
//

import Foundation

nonisolated public enum RemotePhoneLimits {
    public static let onlyOnTheMac = "That can only be allowed on the Mac itself. From here you can allow it once."

    /// Whether an option of what an agent asks may be pressed there. `kind`: ACP's. An allow it doesn't know may be one that lasts.
    public static func mayAnswer(kind: String) -> Bool { ["allow_once", "reject_once", "reject_always"].contains(kind) }

    /// Every choice an agent offers, but not a mode in which it never asks: then nobody would.
    public static func mayPick(_ value: String, for option: RemoteOption) -> Bool { option.choices.first { $0.value == value }?.onlyThere != true }

    /// The same for a button on one of Aere's cards: no rule for a whole project, no tools it didn't have.
    public static func mayPress(card action: String?) -> Bool { !["allowAlways", "use"].contains(action) }
}
