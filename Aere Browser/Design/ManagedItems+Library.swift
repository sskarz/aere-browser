//
//  ManagedItems+Library.swift
//  Aere Browser
//
//  (Managing things) What the Library holds, and what Feed Folders and the AI history search keep.
//

nonisolated extension ManagedItems {
    static let library: [ManagedItem] = [
        .init(
            name: "Download",
            found: "The Library under Downloads, also after Aere was quit; Downloads in the Command Bar and the + menu.",
            made: "Any file a page gives.",
            opened: "Click its row, Return, or Open on right-click.",
            renamed: nil,
            closed: nil,
            removed: "× on its row, ⌫ or Move to Trash on right-click: the file goes to the Trash too, unless it was changed since. Remove from List Only on right-click and Clear leave the files where they are.",
            removal: .undo,
            sources: [.library("downloads")]
        ),
        .init(
            name: "Page in History",
            found: "The Library under History; the History card (⌘Y); the Command Bar.",
            made: "Visiting a page.",
            opened: "Click its row, or Open in New Tab on right-click.",
            renamed: nil,
            closed: nil,
            removed: "Delete from History on right-click, or ⌫; × on its row in the History card. Delete All from This Site takes every page of its site, Clear History… a whole stretch of time.",
            removal: .undo,
            sources: [.table("history"), .library("history"), .row("HistoryRowView")]
        ),
        .init(
            name: "Tab put away",
            found: "The Library under History, “Tabs you put away”; Archived Tabs in the Command Bar.",
            made: "Archive Tab, or a Today tab left unused.",
            opened: "Restore on its row or on right-click.",
            renamed: nil,
            closed: nil,
            removed: "Delete Tab on right-click, or ⌫. Clear takes all of them at once; each one goes by itself after 30 days.",
            removal: .undo,
            sources: [.table("archived_tabs")]
        ),
        .init(
            name: "Capture",
            found: "The Library under Captures.",
            made: "Capture, of an area or a whole page.",
            opened: "Click its picture; it shows larger below the list. Open Page on right-click goes to the page it was taken from.",
            renamed: "Rename Capture… on right-click.",
            closed: nil,
            removed: "Delete below the list or on right-click, or ⌫.",
            removal: .undo,
            sources: [.library("captures"), .row("LibraryCaptureCell")]
        ),
        .init(
            name: "Reading List page",
            found: "The Library under Reading List; Reading List in the Command Bar.",
            made: "Add to Reading List in the File menu, on right-click or in the Command Bar.",
            opened: "Click its row. Open Saved Copy on right-click shows the page as it was kept.",
            renamed: nil,
            closed: nil,
            removed: "Remove from Reading List on right-click, or ⌫. Its saved copy goes too.",
            removal: .undo,
            sources: [.table("reading_list"), .library("readingList")]
        ),
        .init(
            name: "Highlight",
            found: "The Library under Highlights lists those of every page; the Highlights card those of the page in front.",
            made: "Highlight on selected text.",
            opened: "Click its row; its page opens and scrolls to it.",
            renamed: "It has no name; Edit Highlight… changes its note and colour.",
            closed: nil,
            removed: "Remove Highlight on right-click on its row or on the page, or ⌫. In a Paper Plane it asks first.",
            removal: .undo,
            sources: [.table("highlights"), .library("highlights")]
        ),
        .init(
            name: "Feed Folder",
            found: "The sidebar, as a folder.",
            made: "New Feed Folder, or New Feed Folder from GitHub, in the Command Bar.",
            opened: "Click its row to unfold it.",
            renamed: "Double-click its name, or Rename Folder… on right-click. Edit Feed… changes its address.",
            closed: nil,
            removed: "Delete Folder on right-click, or ⌫. One item in it: Delete Tab; the feed doesn’t bring it back.",
            removal: .undo,
            sources: [.table("live_folders"), .table("live_folder_items")]
        ),
        .init(
            name: "GitHub token of a Feed Folder",
            found: "The card of a Feed Folder from GitHub (New Feed Folder, or Edit Feed… on right-click) says when one is saved.",
            made: "Typed while making a Feed Folder from GitHub.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Remove Token… on that card. Typing another replaces it. It goes when its profile is deleted.",
            removal: .confirm(because: "GitHub shows a token only once."),
            sources: [],
            noSource: "Kept in the Keychain, one for each profile.",
            noRow: "One for each profile, on the card it is typed in."
        ),
        .init(
            name: "AI history index",
            found: "“Search by meaning” in Settings ▸ On-Device AI, with how many pages it has.",
            made: "Aere makes it while that switch is on.",
            opened: nil,
            renamed: nil,
            closed: nil,
            removed: "Delete History Index… there. A page’s part goes with the page.",
            removal: .confirm(because: "It has to be made again from History."),
            sources: [.table("page_vectors")],
            noRow: "One for each profile, behind its switch in Settings."
        ),
    ]
}
