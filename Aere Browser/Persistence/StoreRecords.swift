//
//  StoreRecords.swift
//  Aere Browser
//
//  Plain Sendable rows that cross between the store's queue and the main actor. The live, mutable model
//  (Workspace / Profile / Space / SidebarItem) is built from these on the main actor.
//

import CoreGraphics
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

nonisolated struct ProfileRecord: Sendable, Equatable {
    var id: UUID
    var name: String
    /// `WKWebsiteDataStore(forIdentifier:)` id. Never all-zero. Nil only for incognito (never stored).
    var dataStoreID: UUID?
    var sortOrder: Int
    var createdAt: Date
}

nonisolated struct SpaceRecord: Sendable, Equatable {
    var id: UUID
    var name: String
    var profileID: UUID
    var theme: String
    var sortOrder: Int
    var selectedItemID: UUID?
    var createdAt: Date
    /// (v10) The custom colour as `SpaceColor` JSON; nil = the preset `theme`.
    var color: String? = nil
}

nonisolated struct SidebarItemRecord: Sendable, Equatable {
    var id: UUID
    var profileID: UUID
    /// Nil for favorites (profile-wide).
    var spaceID: UUID?
    var section: SidebarSection
    var kind: SidebarItemKind
    var parentID: UUID?
    var sortOrder: Int
    var url: String?
    var title: String
    var interactionState: Data?
    var isExpanded: Bool
    var lastActiveAt: Date
    var createdAt: Date
}

nonisolated struct HistoryHit: Sendable, Equatable {
    var url: URL
    var title: String
    var visitCount: Int
    var lastVisitAt: Date
    /// Time-invariant frecency key: log2(decayed visit count) + lastVisit / half-life. Higher ranks first.
    var frecency: Double
}

nonisolated struct ArchivedTabRecord: Sendable, Equatable {
    var id: UUID
    var profileID: UUID
    var spaceID: UUID?
    var url: String?
    var title: String
    var interactionState: Data?
    var archivedAt: Date
    var lastActiveAt: Date
    /// (v16) "tab" or "easel" (an Easel's document stays in `easels` while it is archived). (v17) Or "note" (the same
    /// for a Note's text in `notes`).
    var kind: String = "tab"
}

/// A Split View group (M5): 2–4 tab items of one Space shown side by side, in pane order.
nonisolated struct SplitGroupRecord: Sendable, Equatable {
    var id: UUID
    var spaceID: UUID
    var itemIDs: [UUID]
    /// Pane widths as fractions of the split's width (same count as `itemIDs`, summing to 1).
    var fractions: [Double]
    var createdAt: Date
    /// (M15a, v14) `SplitLayout` raw value: "horizontal" (side by side), "vertical" (stacked) or "grid" (2 × 2).
    var layout: String = "horizontal"
    /// (M15a, v14) The grid's left column width and top row height, as fractions (empty = halves).
    var gridFractions: [Double] = []
}

/// Everything the sidebar needs at launch (history and the archive are queried on demand).
nonisolated struct WorkspaceSnapshot: Sendable {
    var profiles: [ProfileRecord]
    var spaces: [SpaceRecord]
    var items: [SidebarItemRecord]
    var lastSpaceID: UUID?
    var splitGroups: [SplitGroupRecord] = []
    var siteSettings: [SiteSettingsRecord] = []
    /// (M6) Air Traffic Control rules in order.
    var atcRules: [ATCRuleRecord] = []
    /// (M6) App settings kept in the `meta` table (ATC fallback, content-blocking switches, ...).
    var meta: [String: String] = [:]
    /// (M6) Boosts of every profile.
    var boosts: [BoostRecord] = []
    /// (M6) Installed web extensions of every profile.
    var extensions: [ExtensionRecord] = []
    /// (M6) Easel documents (one per easel sidebar item, same id).
    var easels: [EaselRecord] = []
    /// (M14) Note bodies (one per note sidebar item, same id), without their plain text (only the search index has it).
    var notes: [NoteRecord] = []
    /// (M9) Browser windows to restore, front to back.
    var windows: [WindowRecord] = []
    /// (M12c) "Never save passwords" sites of every profile.
    var passwordExceptions: [PasswordExceptionRecord] = []
    /// (M12f) Saved addresses of every profile.
    var addresses: [SavedAddress] = []
    /// (M14) Live Folders (feed-bound pinned folders) and the feed items that became rows in them.
    var liveFolders: [LiveFolderRecord] = []
    var liveFolderItems: [LiveFolderItemRecord] = []
}

/// (M14) A pinned folder bound to an RSS / Atom feed, with the conditional-GET validators and the last status.
nonisolated struct LiveFolderRecord: Sendable, Equatable {
    var folderID: UUID
    var feedURL: String
    var etag: String?
    var lastModified: String?
    var lastRefreshAt: Date?
    var lastError: String?
}

/// (M14) A sidebar tab row that came from a feed: its guid, publication date, read state and whether the user took it
/// out of the folder (a detached row is an ordinary pinned tab that only remembers its guid).
nonisolated struct LiveFolderItemRecord: Sendable, Equatable {
    var itemID: UUID
    var folderID: UUID
    var guid: String
    var publishedAt: Date?
    var isRead: Bool
    var detached: Bool
}

/// (M12c) A site the user said never to save passwords for (one profile, one exact origin).
nonisolated struct PasswordExceptionRecord: Sendable, Equatable {
    var profileID: UUID
    /// `scheme://host[:port]` (`PasswordPolicy.origin`).
    var origin: String
    var createdAt: Date

    var host: String { PasswordPolicy.displayHost(ofOrigin: origin) }
}

/// (M9) One browser window as it was at quit (or when the last window closed). Frames are untrusted input on
/// restore: `WindowRestore.clamped` sanitizes them against the current screens.
nonisolated struct WindowRecord: Sendable, Equatable {
    var id: UUID
    var spaceID: UUID
    /// Screen coordinates (AppKit, bottom-left origin).
    var frame: CGRect
    var selectedItemID: UUID?
    var isSidebarCollapsed: Bool
    var isFullScreen: Bool
}

/// (M14) A Note as stored: `body` is `NoteDocument` JSON (never HTML or RTF); `plainText` is what the search index
/// holds (empty when read back into the Workspace: it only needs the body).
nonisolated struct NoteRecord: Sendable, Equatable {
    var id: UUID
    var profileID: UUID
    var title: String
    var body: Data
    var plainText: String = ""
    var createdAt: Date
    var updatedAt: Date
}

/// (M14 Library) A note as the Library lists it: title, the start of its text, dates, and whether it is in the sidebar
/// (false = archived).
nonisolated struct NoteSummary: Sendable, Equatable {
    var id: UUID
    var title: String
    var text: String
    var updatedAt: Date
    var createdAt: Date
    var isShown: Bool
}

/// (M14) A Command Bar match in a Note: its title and a snippet around the matched words.
nonisolated struct NoteHit: Sendable, Equatable {
    var id: UUID
    var title: String
    var snippet: String
}

/// An Easel's content (M6, F4.5), stored as JSON in `easels.document`. Positions are in canvas points
/// (top-left origin). Element order is drawing order; the index in each list is what tests address
/// (`aere.easelTextCard.<i>`, `aere.easelClipCard.<i>`). (M15b) Fields added later are optional, so older
/// documents decode unchanged: card sizes (nil = the default size), per-point pen pressure, and clip pictures as
/// files (`imageFile`) instead of inline PNG data.
nonisolated struct EaselDocument: Codable, Sendable, Equatable {
    nonisolated struct Text: Codable, Sendable, Equatable {
        var id = UUID()
        var x: Double
        var y: Double
        var text: String
        /// (M15b) Resized card size; nil = `EaselTextCardView.size`.
        var width: Double?
        var height: Double?
    }

    nonisolated struct Stroke: Codable, Sendable, Equatable {
        var id = UUID()
        /// x0, y0, x1, y1, ...
        var points: [Double]
        /// (M15b) Pen pressure (0–1) at each point; nil when it was the same throughout (a mouse), drawn at the
        /// standard width.
        var pressures: [Double]?
    }

    nonisolated struct Clip: Codable, Sendable, Equatable {
        var id = UUID()
        var x: Double
        var y: Double
        var url: String
        var title: String
        /// Before M15b: a small PNG of the page, inline. Moved to a file when the store opens; new clips never set it.
        var image: Data?
        /// (M15b) The PNG's file name in the Easel's picture folder (`EaselImageStore`).
        var imageFile: String?
        /// (M15b) Resized card size; nil = `EaselClipCardView.size`.
        var width: Double?
        var height: Double?
    }

    /// (Easel canvas round) The canvas's extent and where it was scrolled to, so the Easel opens where it was left.
    /// Absent (nil) while the Easel fits its first screen and sits at the top-left, and in every document written
    /// before this round (they open exactly as before). Coordinates are the same canvas points as the elements';
    /// content may sit at negative coordinates (an Easel grows to the left and up), so the extent's origin may be
    /// negative. An older build reading a newer document ignores this key.
    nonisolated struct ViewState: Codable, Sendable, Equatable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        /// The canvas point at the top-left of the visible area.
        var scrollX: Double
        var scrollY: Double
        /// Magnification (1 = 100 %); nil in documents saved before zoom existed.
        var zoom: Double?

        var extent: CGRect { CGRect(x: x, y: y, width: width, height: height) }
        var scroll: CGPoint { CGPoint(x: scrollX, y: scrollY) }
    }

    var texts: [Text] = []
    var strokes: [Stroke] = []
    var clips: [Clip] = []
    var view: ViewState?

    var isEmpty: Bool { texts.isEmpty && strokes.isEmpty && clips.isEmpty }

    /// Equal ignoring the saved view state (extent, scroll): what a change of content means.
    func sameContent(as other: EaselDocument) -> Bool {
        var a = self, b = other
        a.view = nil
        b.view = nil
        return a == b
    }

    /// The box around flattened x, y, x, y… points (nil for none).
    static func bounds(ofPoints points: [Double]) -> CGRect? {
        guard points.count >= 2 else { return nil }
        var minX = points[0], maxX = points[0], minY = points[1], maxY = points[1]
        var i = 2
        while i + 1 < points.count {
            let x = points[i], y = points[i + 1]
            if x < minX { minX = x } else if x > maxX { maxX = x }
            if y < minY { minY = y } else if y > maxY { maxY = y }
            i += 2
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

nonisolated struct EaselRecord: Sendable, Equatable {
    var id: UUID
    /// Nil for an archived Easel whose Space was deleted.
    var spaceID: UUID?
    var title: String
    var document: EaselDocument
    var createdAt: Date
    var updatedAt: Date
    /// (M15b) Earlier versions of the document, oldest first (bounded; `easels.undo`).
    var undo: [EaselDocument] = []
    /// (M15 follow-up, #362) The stored `easels.document` bytes when they couldn't be decoded (`document` is then
    /// empty). Never written back: the Workspace keeps a copy in a file before the first save replaces them.
    var damagedDocument: Data?
}

/// A camera / microphone / location decision remembered for an origin (M5), and (M12e) whether the site may send
/// notifications.
nonisolated enum SitePermission: String, Sendable, CaseIterable {
    case camera, microphone, location
    /// (M12e) Website notifications (column `notifications`, schema v12).
    case notifications

    var label: String {
        switch self {
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .location: "Location"
        case .notifications: "Notifications"
        }
    }
}

/// Per-profile, per-origin settings (M5): page zoom and remembered permission decisions. `origin` is
/// `scheme://host[:port]`; nil fields mean "default" / "ask".
nonisolated struct SiteSettingsRecord: Sendable, Equatable {
    var profileID: UUID
    var origin: String
    var zoom: Double?
    var permissions: [SitePermission: Bool] = [:]
    /// (M6) The user switched content blocking off for this site (column `content_blocking` = 0, v5).
    var contentBlockingDisabled = false
    /// (M12e) When the notifications answer was given (column `notifications_at`, v12): "Clear Browsing Data" for a
    /// time range clears the answers given in that range. Nil when there is no answer.
    var notificationsDecidedAt: Date?

    var isEmpty: Bool { (zoom == nil || zoom == 1) && permissions.isEmpty && !contentBlockingDisabled }
}

// MARK: - M6

/// How an Air Traffic Control rule matches a link (F4.1).
nonisolated enum ATCMatchKind: String, Sendable, CaseIterable {
    /// The link's host is the pattern or a subdomain of it (`example.com` matches `docs.example.com`).
    case host
    /// `host[:port]/path` starts with the pattern (`example.com/docs`). A scheme in the pattern is ignored.
    case prefix
    /// An ICU regular expression searched in the whole URL string.
    case regex

    var label: String {
        switch self {
        case .host: "Host"
        case .prefix: "Starts with"
        case .regex: "Regex"
        }
    }
}

/// An Air Traffic Control rule as stored (`atc_rules`, columns from v1 + v4). A nil `targetSpaceID` means
/// "Little Arc".
nonisolated struct ATCRuleRecord: Sendable, Equatable {
    var id: UUID
    var sortOrder: Int
    var kind: ATCMatchKind
    var pattern: String
    var targetSpaceID: UUID?
    var isEnabled: Bool
    var createdAt: Date
}

/// A web extension installed in a profile (M6, F4.4). Stored in `extensions` (schema v6).
nonisolated struct ExtensionRecord: Sendable, Equatable {
    var id: UUID
    var profileID: UUID
    /// The unpacked extension's folder name under `<storage root>/Extensions/`.
    var directory: String
    var name: String
    var version: String
    var isEnabled: Bool
    /// What the user answered on the permission card: API permissions ("tabs", "storage", ...) and host
    /// match patterns ("http://127.0.0.1/*", "<all_urls>", ...). Nothing granted or denied yet = ask.
    var grantedPermissions: [String] = []
    var deniedPermissions: [String] = []
    var grantedMatchPatterns: [String] = []
    var deniedMatchPatterns: [String] = []
    /// (M9) "Allow in Private Windows": the extension also runs in incognito windows (off by default).
    var allowsPrivate = false
    /// Store / update / sidebar metadata (schema v20).
    var crxID: String? = nil
    var sourceStore: String? = nil
    var updateURL: String? = nil
    var sidePanelPath: String? = nil
    var createdAt: Date

}

/// A Boost (F4.3): CSS and JS for one origin in one profile. Stored in the v1 `boosts` table, whose `host`
/// column holds the origin (`scheme://host[:port]`).
nonisolated struct BoostRecord: Sendable, Equatable {
    var id: UUID
    var profileID: UUID
    var origin: String
    var css: String
    var js: String
    var isEnabled: Bool
    var createdAt: Date
}
