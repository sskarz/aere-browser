//
//  ManagedItems+Library.swift
//  Aere Browser
//
//  (Managing things) What the Library holds, or should hold. The gaps are part 3 of the audit.
//

nonisolated extension ManagedItems {
    static let library: [ManagedItem] = [
        .init(
            name: "Download",
            found: "The Library under Downloads, until Aere quits.",
            made: "Any file a page gives.",
            opened: "Click its row, or Open on right-click.",
            renamed: nil,
            closed: nil,
            removed: "Remove from List, on its row or on right-click; Clear empties the list. The file stays where it is.",
            removal: .undo,
            sources: [.library("downloads")],
            gaps: [
                .init(need: .find, part: 3, auditRow: "Downloads"),
                .init(need: .remove, part: 3, auditRow: "Downloads"),
                .init(need: .undo, part: 3, auditRow: "Downloads"),
                .init(need: .menu, part: 3, auditRow: "Downloads"),
                .init(need: .keys, part: 3, auditRow: "Library rows")
            ]
        ),
        .init(
            name: "Page in History",
            found: "The Library under History; the History card (⌘Y); the Command Bar.",
            made: "Visiting a page.",
            opened: "Click its row.",
            renamed: nil,
            closed: nil,
            removed: "× on its row in the History card. Clear History… takes a whole stretch of time.",
            removal: .undo,
            sources: [.table("history"), .library("history"), .row("HistoryRowView")],
            gaps: [
                .init(need: .remove, part: 3, auditRow: "History visits (drawer)"),
                .init(need: .menu, part: 3, auditRow: "History visits (drawer)"),
                .init(need: .undo, part: 3, auditRow: "History ⌘Y card"),
                .init(need: .keys, part: 3, auditRow: "Library rows")
            ]
        ),
        .init(
            name: "Tab put away",
            found: "The Library under History, “Tabs you put away”; Archived Tabs in the Command Bar.",
            made: "Archive Tab, or a Today tab left unused.",
            opened: "Restore on its row.",
            renamed: nil,
            closed: nil,
            removed: "Clear takes all of them at once; each one goes by itself after 30 days.",
            removal: .undo,
            sources: [.table("archived_tabs")],
            gaps: [
                .init(need: .remove, part: 3, auditRow: "Tabs put away"),
                .init(need: .undo, part: 3, auditRow: "Tabs put away"),
                .init(need: .menu, part: 3, auditRow: "Tabs put away"),
                .init(need: .keys, part: 3, auditRow: "Library rows")
            ]
        ),
        .init(
            name: "Capture",
            found: "The Library under Captures.",
            made: "Capture, of an area or a whole page.",
            opened: "Click its picture; it shows larger beside the list.",
            renamed: nil,
            closed: nil,
            removed: "Delete beside the picture, pressed twice.",
            removal: .undo,
            sources: [.library("captures"), .row("LibraryCaptureCell")],
            gaps: [
                .init(need: .rename, part: 3, auditRow: "Notes, Sketchbooks, Captures in Library"),
                .init(need: .menu, part: 3, auditRow: "Notes, Sketchbooks, Captures in Library"),
                .init(need: .undo, part: 3, auditRow: "Notes, Sketchbooks, Captures in Library"),
                .init(need: .keys, part: 3, auditRow: "Library rows")
            ]
        ),
        .init(
            name: "Reading List page",
            found: "Nowhere: it is kept, but no screen lists it.",
            made: "Add to Reading List in the File menu, on right-click or in the Command Bar.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Nothing a person can press removes one.",
            removal: .undo,
            sources: [.table("reading_list")],
            gaps: [
                .init(need: .find, part: 3, auditRow: "Reading List"),
                .init(need: .open, part: 3, auditRow: "Reading List"),
                .init(need: .remove, part: 3, auditRow: "Reading List"),
                .init(need: .undo, part: 3, auditRow: "Reading List"),
                .init(need: .menu, part: 3, auditRow: "Reading List"),
                .init(need: .keys, part: 3, auditRow: "Reading List")
            ]
        ),
        .init(
            name: "Highlight",
            found: "Its page; the Highlights card lists those of the page in front.",
            made: "Highlight on selected text.",
            opened: "Click its row on the card; the page scrolls to it.",
            renamed: "Edit on the card changes its note and colour.",
            closed: nil,
            removed: "Remove on the card, or Remove Highlight on right-click on the page. In a Paper Plane it asks first.",
            removal: .undo,
            sources: [.table("highlights")],
            gaps: [
                .init(need: .find, part: 3, auditRow: "Highlights"),
                .init(need: .menu, part: 3, auditRow: "Highlights"),
                .init(need: .keys, part: 3, auditRow: "Highlights"),
                .init(need: .rename, part: 2, auditRow: "Highlights in a Paper Plane")
            ]
        ),
        .init(
            name: "Feed Folder",
            found: "The sidebar, as a folder.",
            made: "New Feed Folder, or New Feed Folder from GitHub, in the Command Bar.",
            opened: "Click its row to unfold it.",
            renamed: "Rename Folder… on right-click.",
            closed: nil,
            removed: "Delete Folder on right-click.",
            removal: .undo,
            sources: [.table("live_folders"), .table("live_folder_items")],
            gaps: [
                .init(need: .rename, part: 3, auditRow: "Live Folders"),
                .init(need: .remove, part: 3, auditRow: "Live Folders"),
                .init(need: .undo, part: 3, auditRow: "Live Folders"),
                .init(need: .keys, part: 2, auditRow: "Sidebar rows")
            ]
        ),
        .init(
            name: "GitHub token of a Feed Folder",
            found: "Nowhere: nothing says one is saved.",
            made: "Typed while making a Feed Folder from GitHub.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Typing another replaces it. It goes when its profile is deleted.",
            removal: .confirm(because: "GitHub shows a token only once."),
            sources: [],
            noSource: "Kept in the Keychain, one for each profile.",
            noRow: "One for each profile, on the card it is typed in.",
            gaps: [
                .init(need: .find, part: 3, auditRow: "GitHub token of a Feed Folder"),
                .init(need: .remove, part: 3, auditRow: "GitHub token of a Feed Folder")
            ]
        ),
        .init(
            name: "AI history index",
            found: "“Search by meaning” in Settings ▸ On-Device AI.",
            made: "Aere makes it while that switch is on.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "It goes with the history it was made from.",
            removal: .confirm(because: "It has to be made again from History."),
            sources: [.table("page_vectors")],
            noRow: "One for each profile, behind its switch in Settings.",
            gaps: [
                .init(need: .remove, part: 3, auditRow: "AI history index")
            ]
        ),
    ]
}
