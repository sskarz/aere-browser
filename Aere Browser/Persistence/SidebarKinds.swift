//
//  SidebarKinds.swift
//  Aere Browser
//
//  What a row of the sidebar can be, and a page from History.
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

nonisolated enum SidebarSection: String, Sendable, CaseIterable {
    /// Profile-wide grid at the top of the sidebar (shared by every Space of the profile).
    case favorite
    /// Per-Space pinned tabs and folders; never auto-archived.
    case pinned
    /// Per-Space everyday tabs; auto-archived after the archive threshold.
    case today
}

nonisolated enum SidebarItemKind: String, Sendable {
    case tab
    case folder
    /// (M6) An Easel: a canvas of notes, ink and web clips (its content lives in `easels`).
    case easel
    /// (M14) A Note: rich text shown in the page card (its content lives in `notes`).
    case note
}

nonisolated struct HistoryHit: Sendable, Equatable {
    var url: URL
    var title: String
    var visitCount: Int
    var lastVisitAt: Date
    /// Time-invariant frecency key: log2(decayed visit count) + lastVisit / half-life. Higher ranks first.
    var frecency: Double
}
