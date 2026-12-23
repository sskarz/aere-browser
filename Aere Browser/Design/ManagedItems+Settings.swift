//
//  ManagedItems+Settings.swift
//  Aere Browser
//
//  (Managing things) What is made or kept in Settings and the cards about websites. Their rows are
//  `KeyedItemView`s (Design/KeyedItemList.swift).
//

nonisolated extension ManagedItems {
    static let settings: [ManagedItem] = [
        .init(
            name: "Password",
            found: "Settings ▸ Passwords & Addresses ▸ Saved passwords ▸ Open…, the Tools menu or the Command Bar.",
            made: "Aere offers to save it when you sign in; Add Password… or Import… on the card.",
            opened: "The pen on its row, or Edit… on right-click, after Touch ID.",
            renamed: "The pen on its row, or Edit… on right-click, after Touch ID: site, user name and password.",
            closed: nil,
            removed: "× on its row, or Delete Password on right-click, after Touch ID. It leaves the Keychain at once.",
            removal: .touchID,
            sources: [.row("PasswordRowView")]
        ),
        .init(
            name: "Site whose passwords are never saved",
            found: "Settings ▸ Passwords & Addresses ▸ Sites that never save ▸ Show…: the Passwords card, under the passwords.",
            made: "“Never” when Aere offers to save a password.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "× on its row, or Remove from Never Saved on right-click.",
            removal: .undo,
            sources: [.table("password_exceptions"), .row("PasswordExceptionRowView")]
        ),
        .init(
            name: "Address",
            found: "Settings ▸ Passwords & Addresses ▸ Saved addresses ▸ Open…, the Tools menu or the Command Bar.",
            made: "Add Address on the card.",
            opened: "The pen on its row, or Edit… on right-click.",
            renamed: "The pen on its row, or Edit… on right-click.",
            closed: nil,
            removed: "× on its row, or Delete on right-click.",
            removal: .undo,
            sources: [.table("addresses"), .row("AddressRowView")]
        ),
        .init(
            name: "Flight Path",
            found: "Settings ▸ Tabs & Spaces ▸ Flight Paths ▸ Edit…, the Tools menu or the Command Bar.",
            made: "Add Rule on the card.",
            opened: "The pen on its row, or Edit… on right-click.",
            renamed: "The pen on its row, or Edit… on right-click.",
            closed: nil,
            removed: "× on its row, or Delete on right-click.",
            removal: .undo,
            sources: [.table("atc_rules"), .row("ATCRuleRowView")]
        ),
        .init(
            name: "Search keyword",
            found: "Settings ▸ Search ▸ Search keywords.",
            made: "Add on that page.",
            opened: "Edit on its row.",
            renamed: "Edit on its row.",
            closed: nil,
            removed: "Delete on its row or on right-click. Restore Defaults takes all the added ones, with Undo too.",
            removal: .undo,
            sources: [.row("SiteSearchRowView")]
        ),
        .init(
            name: "Keyboard shortcut",
            found: "Settings ▸ Shortcuts.",
            made: "Click a shortcut and press new keys.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "⌫ leaves it without keys. Reset on its row or on right-click puts the first one back; Reset All does it for every one.",
            removal: .undo,
            sources: [.row("ShortcutRowView")]
        ),
        .init(
            name: "Filter list",
            found: "Settings ▸ Privacy & Security ▸ Filter lists ▸ Manage…, the Tools menu or the Command Bar.",
            made: "Type its address on the card and press Add List.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "× on its row, or Remove List on right-click. The lists Aere comes with can only be switched off.",
            removal: .undo,
            sources: [.row("FilterListRowView")]
        ),
        .init(
            name: "Extension",
            found: "Settings ▸ Websites & Extensions ▸ Extensions ▸ Manage…; its button in the sidebar.",
            made: "Add one from a file or a store.",
            opened: "Click its button.",
            renamed: nil,
            closed: nil,
            removed: "Remove… on the card or on right-click on its row, or Remove Extension… on its button.",
            removal: .confirm(because: "What it stored goes for good."),
            sources: [.table("extensions"), .row("ExtensionRowView")]
        ),
        .init(
            name: "Backup",
            found: "Settings ▸ General ▸ Your backups ▸ Show All… lists them all, with date, size and what is inside.",
            made: "Back Up Now, or Back up Aere every day.",
            opened: "Restore on the card, or Show in Finder.",
            renamed: nil,
            closed: nil,
            removed: "× on its row, or Move to Trash on right-click. Older ones go by themselves as new ones are made.",
            removal: .undo,
            sources: [.row("BackupRowView")]
        ),
        .init(
            name: "What a site may do",
            found: "Settings ▸ Websites & Extensions ▸ All websites lists every site; the site card shows the one in front.",
            made: "Answering a site that asks, changing its zoom, or a switch on the card.",
            opened: "Show on its row in Settings ▸ Websites & Extensions ▸ All websites.",
            renamed: "Pick another answer in the menu on its row.",
            closed: nil,
            removed: "× on its row, with Undo. Delete… for its data and Forget This Site… ask first.",
            removal: .confirm(because: "The site’s history, cookies and data go for good."),
            sources: [.table("site_settings"), .row("PageToolCards.Row"), .row("WebsiteRowView"), .row("WebsiteAnswerRowView")]
        ),
        .init(
            name: "Always-translated language",
            found: "Settings ▸ Websites & Extensions ▸ Always-translated languages ▸ Edit….",
            made: "“Always translate French” on the card.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "× on its row, or Remove from List on right-click.",
            removal: .undo,
            sources: [.row("AlwaysTranslateRowView")]
        ),
    ]
}
