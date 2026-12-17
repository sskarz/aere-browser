//
//  ManagedItems+Sidebar.swift
//  Aere Browser
//
//  (Managing things) What lives in the sidebar or in a window of its own. The gaps are part 2 of the audit, and part 3 where
//  the Library shows the same item.
//

nonisolated extension ManagedItems {
    static let sidebar: [ManagedItem] = [
        .init(
            name: "Today tab",
            found: "The Today list in the sidebar; the tab switcher (⌃Tab); the Command Bar.",
            made: "⌘T, a link opened in a new tab, the + menu.",
            opened: "Click its row.",
            renamed: nil,
            closed: "⌘W, the × on its row, or Close Tab on right-click. ⇧⌘T opens it again.",
            removed: "Closing it removes it. Archive Tab on right-click puts it with Tabs put away.",
            removal: .nothingLost(because: "⇧⌘T opens a closed tab again, and the page is in History."),
            sources: [.sidebarRow("tab"), .row("TabRowView"), .row("TabSwitcherRowView")],
            gaps: [
                .init(need: .rename, part: 2, auditRow: "Today / pinned tabs"),
                .init(need: .keys, part: 2, auditRow: "Sidebar rows"),
                .init(need: .undo, part: 2, auditRow: "Archive Tab")
            ]
        ),
        .init(
            name: "Pinned tab",
            found: "The pinned list at the top of the sidebar.",
            made: "Pin Tab on right-click, or drag a tab up.",
            opened: "Click its row.",
            renamed: nil,
            closed: "⌘W, or Unload Tab on right-click: the page unloads and the row stays.",
            removed: "Unpin Tab on right-click, then close it.",
            removal: .undo,
            sources: [],
            noSource: "The same row type and table as a Today tab, in another section.",
            gaps: [
                .init(need: .rename, part: 2, auditRow: "Today / pinned tabs"),
                .init(need: .remove, part: 2, auditRow: "Today / pinned tabs"),
                .init(need: .undo, part: 2, auditRow: "Today / pinned tabs"),
                .init(need: .keys, part: 2, auditRow: "Sidebar rows")
            ]
        ),
        .init(
            name: "Favorite",
            found: "The tiles above the pinned list.",
            made: "Add to Favorites on right-click, or drag a tab onto the tiles.",
            opened: "Click its tile.",
            renamed: nil,
            closed: "⌘W, or Unload Tab on right-click: the page unloads and the tile stays.",
            removed: "Remove from Favorites on right-click, then close it.",
            removal: .undo,
            sources: [],
            noSource: "The same table as a Today tab, in another section; drawn as a tile.",
            gaps: [
                .init(need: .rename, part: 2, auditRow: "Today / pinned tabs"),
                .init(need: .remove, part: 2, auditRow: "Today / pinned tabs"),
                .init(need: .undo, part: 2, auditRow: "Today / pinned tabs"),
                .init(need: .keys, part: 2, auditRow: "Sidebar rows")
            ]
        ),
        .init(
            name: "Folder",
            found: "The sidebar, pinned or in Today.",
            made: "The New Folder button, New Folder with Tab on right-click, or Tidy Tabs.",
            opened: "Click its row to unfold it.",
            renamed: "Rename Folder… on right-click.",
            closed: nil,
            removed: "Delete Folder on right-click takes everything inside too; Remove Folder, Keep Tabs takes only the folder.",
            removal: .undo,
            sources: [.sidebarRow("folder"), .row("FolderRowView")],
            gaps: [
                .init(need: .rename, part: 2, auditRow: "Folders"),
                .init(need: .keys, part: 2, auditRow: "Sidebar rows")
            ]
        ),
        .init(
            name: "Note",
            found: "The sidebar; the Library under Notes; search.",
            made: "New Note in the + menu, the Command Bar or the Library.",
            opened: "Click its row or its card.",
            renamed: "Its name is the first line of its text.",
            closed: "⌘W or the × on its row. Closing one in Today archives it.",
            removed: "Delete Note on right-click in the sidebar; × on its Library card, pressed twice.",
            removal: .undo,
            sources: [.sidebarRow("note"), .table("notes"), .library("notes"), .row("NoteRowView"), .row("LibraryNoteCardCell")],
            gaps: [
                .init(need: .undo, part: 2, auditRow: "Notes, Sketchbooks"),
                .init(need: .keys, part: 2, auditRow: "Sidebar rows"),
                .init(need: .menu, part: 3, auditRow: "Notes, Sketchbooks, Captures in Library"),
                .init(need: .undo, part: 3, auditRow: "Notes, Sketchbooks, Captures in Library"),
                .init(need: .keys, part: 3, auditRow: "Library rows")
            ]
        ),
        .init(
            name: "Sketchbook",
            found: "The sidebar; the Library under Sketchbooks.",
            made: "New Sketchbook in the + menu, the Command Bar or the Library; Add to Sketchbook on a page.",
            opened: "Click its row or its tile.",
            renamed: "Rename Sketchbook… on right-click in the sidebar.",
            closed: "⌘W or the × on its row. Closing one in Today archives it.",
            removed: "Delete Sketchbook on right-click in the sidebar; × on its Library tile, pressed twice.",
            removal: .undo,
            sources: [.sidebarRow("easel"), .table("easels"), .library("easels"), .row("EaselRowView"), .row("LibrarySketchTile")],
            gaps: [
                .init(need: .undo, part: 2, auditRow: "Notes, Sketchbooks"),
                .init(need: .keys, part: 2, auditRow: "Sidebar rows"),
                .init(need: .rename, part: 3, auditRow: "Notes, Sketchbooks, Captures in Library"),
                .init(need: .menu, part: 3, auditRow: "Notes, Sketchbooks, Captures in Library"),
                .init(need: .undo, part: 3, auditRow: "Notes, Sketchbooks, Captures in Library"),
                .init(need: .keys, part: 3, auditRow: "Library rows")
            ]
        ),
        .init(
            name: "Split View",
            found: "The page itself, side by side, and its joined row in the sidebar.",
            made: "Drag a tab onto a page, or the Split commands.",
            opened: "Click any of its tabs.",
            renamed: nil,
            closed: "⌘W closes the pane in front.",
            removed: "Unsplit in a pane’s right-click menu.",
            removal: .nothingLost(because: "Its tabs stay in the sidebar."),
            sources: [.table("split_groups")],
            noRow: "It is its tabs, which have rows of their own."
        ),
        .init(
            name: "Space",
            found: "The dots at the foot of the sidebar.",
            made: "New Space in the + menu.",
            opened: "Click its dot, or swipe the sidebar.",
            renamed: "Edit Space… on right-click.",
            closed: nil,
            removed: "Delete Space on right-click; the last Space stays.",
            removal: .confirm(because: "Its tabs, pinned tabs, folders, notes and Sketchbooks go for good."),
            sources: [.table("spaces")],
            gaps: [
                .init(need: .menu, part: 2, auditRow: "Spaces"),
                .init(need: .keys, part: 2, auditRow: "Spaces")
            ]
        ),
        .init(
            name: "Profile",
            found: "Manage Profiles…, on the Profiles card.",
            made: "Add Profile on the card.",
            opened: "Click one of its Spaces.",
            renamed: "Rename on the card.",
            closed: nil,
            removed: "Delete… on the card, which asks first; the last profile stays.",
            removal: .confirm(because: "Everything kept in it goes for good: its Spaces with their tabs, notes and Sketchbooks, history, "
                + "passwords, addresses, website data, Reading List, highlights, Touch-ups, captures, Dock web apps, "
                + "extensions with their data, and agent projects and artifacts."),
            sources: [.table("profiles"), .row("WorkspaceCards.Row")],
            gaps: [
                .init(need: .menu, part: 2, auditRow: "Profiles, Dock web apps"),
                .init(need: .keys, part: 4, auditRow: "Lists in Settings and its cards")
            ]
        ),
        .init(
            name: "Dock web app",
            found: "The Web Apps card (Settings ▸ Browsing ▸ Manage Web Apps…), and the Dock.",
            made: "Add to Dock.",
            opened: "Open on its card, or its Dock icon.",
            renamed: "Type in its name on the card.",
            closed: "⌘W in its window.",
            removed: "Remove… on its card, which asks first.",
            removal: .confirm(because: "Its launcher app is taken off the Mac."),
            sources: [.table("web_apps"), .row("WebAppCards.Row")],
            gaps: [
                .init(need: .menu, part: 2, auditRow: "Profiles, Dock web apps"),
                .init(need: .keys, part: 4, auditRow: "Lists in Settings and its cards")
            ]
        ),
        .init(
            name: "Touch-up",
            found: "The Touch Up card, while its site is in front.",
            made: "Touch Up This Site in the Command Bar, or Zap an Element.",
            opened: "Open the card on its site.",
            renamed: nil,
            closed: nil,
            removed: "Delete on the card.",
            removal: .undo,
            sources: [.table("boosts")],
            gaps: [
                .init(need: .find, part: 2, auditRow: "Boosts"),
                .init(need: .undo, part: 2, auditRow: "Boosts"),
                .init(need: .menu, part: 2, auditRow: "Boosts"),
                .init(need: .keys, part: 2, auditRow: "Boosts")
            ]
        ),
        .init(
            name: "Paper Plane",
            found: "Its own small window.",
            made: "New Paper Plane Window, or a link from another app.",
            opened: "It opens as it is made.",
            renamed: nil,
            closed: "The × in its window.",
            removed: "Closing it removes it. “Open in” a Space keeps it as a tab.",
            removal: .nothingLost(because: "It holds one page, opened a moment ago."),
            sources: [],
            noSource: "Never stored: it lives as long as its window.",
            noRow: "It is a window.",
            gaps: [
                .init(need: .close, part: 2, auditRow: "Paper Plane window ⌘W")
            ]
        ),
        .init(
            name: "Fold",
            found: "A card over the page it came from.",
            made: "A link out of a pinned tab, or ⇧-click.",
            opened: "It opens as it is made.",
            renamed: nil,
            closed: "Esc, or the × on the card.",
            removed: "Closing it removes it. Expand to Tab keeps it.",
            removal: .nothingLost(because: "It holds one page, opened a moment ago."),
            sources: [],
            noSource: "Never stored: it lives as long as its card.",
            noRow: "It is a card over the page."
        ),
    ]
}
