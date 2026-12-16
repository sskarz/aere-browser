//
//  ManagedItems+Settings.swift
//  Aere Browser
//
//  (Managing things) What is made or kept in Settings and the cards about websites. The gaps are part 4 of the audit.
//

nonisolated extension ManagedItems {
    static let settings: [ManagedItem] = [
        .init(
            name: "Password",
            found: "The Passwords card, from the Tools menu or the Command Bar.",
            made: "Aere offers to save it when you sign in, or Import….",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "× on its row, which asks first.",
            removal: .touchID,
            sources: [.row("PasswordRowView")],
            gaps: [
                .init(need: .find, part: 4, auditRow: "Settings discoverability"),
                .init(need: .rename, part: 4, auditRow: "Passwords"),
                .init(need: .remove, part: 4, auditRow: "Passwords"),
                .init(need: .undo, part: 4, auditRow: "Passwords"),
                .init(need: .menu, part: 4, auditRow: "Lists in Settings and its cards"),
                .init(need: .keys, part: 4, auditRow: "Lists in Settings and its cards")
            ]
        ),
        .init(
            name: "Site whose passwords are never saved",
            found: "The Passwords card, under the passwords.",
            made: "“Never” when Aere offers to save a password.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "× on its row.",
            removal: .undo,
            sources: [.table("password_exceptions"), .row("PasswordExceptionRowView")],
            gaps: [
                .init(need: .find, part: 4, auditRow: "Settings discoverability"),
                .init(need: .undo, part: 4, auditRow: "Filter-list URLs, \"Never saved\" sites"),
                .init(need: .menu, part: 4, auditRow: "Lists in Settings and its cards"),
                .init(need: .keys, part: 4, auditRow: "Lists in Settings and its cards")
            ]
        ),
        .init(
            name: "Address",
            found: "The Addresses card, from the Tools menu or the Command Bar.",
            made: "Add Address on the card.",
            opened: "The pen on its row, or Edit… on right-click.",
            renamed: "The pen on its row, or Edit… on right-click.",
            closed: nil,
            removed: "× on its row, or Delete on right-click.",
            removal: .undo,
            sources: [.table("addresses"), .row("AddressRowView")],
            gaps: [
                .init(need: .find, part: 4, auditRow: "Settings discoverability"),
                .init(need: .keys, part: 4, auditRow: "Lists in Settings and its cards")
            ]
        ),
        .init(
            name: "Flight Path",
            found: "The Flight Paths card, from the Tools menu or the Command Bar.",
            made: "Add Rule on the card.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "× on its row.",
            removal: .undo,
            sources: [.table("atc_rules"), .row("ATCRuleRowView")],
            gaps: [
                .init(need: .find, part: 4, auditRow: "Settings discoverability"),
                .init(need: .rename, part: 4, auditRow: "Flight Paths rules"),
                .init(need: .undo, part: 4, auditRow: "Flight Paths rules"),
                .init(need: .menu, part: 4, auditRow: "Lists in Settings and its cards"),
                .init(need: .keys, part: 4, auditRow: "Lists in Settings and its cards")
            ]
        ),
        .init(
            name: "Search keyword",
            found: "Settings ▸ Search Keywords.",
            made: "Add on that page.",
            opened: "Edit on its row.",
            renamed: "Edit on its row.",
            closed: nil,
            removed: "Delete on its row. Restore Defaults takes all the added ones.",
            removal: .undo,
            sources: [.row("SiteSearchRowView")],
            gaps: [
                .init(need: .undo, part: 4, auditRow: "Search keywords"),
                .init(need: .menu, part: 4, auditRow: "Lists in Settings and its cards"),
                .init(need: .keys, part: 4, auditRow: "Lists in Settings and its cards")
            ]
        ),
        .init(
            name: "Keyboard shortcut",
            found: "Settings ▸ Shortcuts.",
            made: "Click a shortcut and press new keys.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "⌫ while recording leaves it without keys. Reset on its row puts the first one back; Reset All does it for every one.",
            removal: .confirm(because: "Reset All forgets every shortcut that was changed."),
            sources: [.row("ShortcutRowView")],
            gaps: [
                .init(need: .undo, part: 4, auditRow: "Shortcuts"),
                .init(need: .menu, part: 4, auditRow: "Lists in Settings and its cards")
            ]
        ),
        .init(
            name: "Filter list",
            found: "The Content Blocking card, from the Tools menu or the Command Bar.",
            made: "Type its address on the card and press Add List.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "× on its row. The lists Aere comes with can only be switched off.",
            removal: .undo,
            sources: [.row("FilterListRowView")],
            gaps: [
                .init(need: .find, part: 4, auditRow: "Settings discoverability"),
                .init(need: .undo, part: 4, auditRow: "Filter-list URLs, \"Never saved\" sites"),
                .init(need: .menu, part: 4, auditRow: "Lists in Settings and its cards"),
                .init(need: .keys, part: 4, auditRow: "Lists in Settings and its cards")
            ]
        ),
        .init(
            name: "Extension",
            found: "The Extensions card; its button in the sidebar.",
            made: "Add one from a file or a store.",
            opened: "Click its button.",
            renamed: nil,
            closed: nil,
            removed: "Remove… on the card, or Remove Extension… on right-click on its button.",
            removal: .confirm(because: "What it stored goes for good."),
            sources: [.table("extensions"), .row("ExtensionRowView")],
            gaps: [
                .init(need: .menu, part: 4, auditRow: "Extensions"),
                .init(need: .keys, part: 4, auditRow: "Lists in Settings and its cards")
            ]
        ),
        .init(
            name: "Backup",
            found: "Restore from Backup… in Settings ▸ General lists the last eight.",
            made: "Back Up Now, or Back up Aere every day.",
            opened: "Restore on the card.",
            renamed: nil,
            closed: nil,
            removed: "Older ones go by themselves as new ones are made.",
            removal: .confirm(because: "Nothing else has what is in it."),
            sources: [],
            noSource: "Files in a folder; its rows on the card are plain buttons.",
            gaps: [
                .init(need: .find, part: 4, auditRow: "Backups"),
                .init(need: .remove, part: 4, auditRow: "Backups"),
                .init(need: .menu, part: 4, auditRow: "Backups"),
                .init(need: .keys, part: 4, auditRow: "Backups")
            ]
        ),
        .init(
            name: "What a site may do",
            found: "The site card, from the address, while that site is in front.",
            made: "Answering a site that asks, changing its zoom, or a switch on the card.",
            opened: "Open the card on its site.",
            renamed: nil,
            closed: nil,
            removed: "Reset on its row; Forget This Site… asks first, and takes the site’s history and data.",
            removal: .confirm(because: "The site’s history, cookies and data go for good."),
            sources: [.table("site_settings"), .row("PageToolCards.Row")],
            gaps: [
                .init(need: .find, part: 4, auditRow: "Site permissions, site data, blocking-off sites"),
                .init(need: .remove, part: 4, auditRow: "Forget This Site"),
                .init(need: .menu, part: 4, auditRow: "Lists in Settings and its cards"),
                .init(need: .keys, part: 4, auditRow: "Lists in Settings and its cards")
            ]
        ),
        .init(
            name: "Always-translated language",
            found: "The Translate card, on a page in that language.",
            made: "“Always translate French” on the card.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "The same switch, on a page in that language.",
            removal: .nothingLost(because: "It is a switch."),
            sources: [],
            noSource: "A list in the app’s settings file.",
            gaps: [
                .init(need: .find, part: 4, auditRow: "Always-translated languages"),
                .init(need: .menu, part: 4, auditRow: "Always-translated languages"),
                .init(need: .keys, part: 4, auditRow: "Always-translated languages")
            ]
        ),
    ]
}
