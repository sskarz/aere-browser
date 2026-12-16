import Foundation

/// A small seeded generator (SplitMix64): the same seed gives the same actions on every Mac and every run.
nonisolated struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// One thing a person, a page or the app's own timers can do to the tabs and Spaces. `a`, `b` and `c` pick what it acts
/// on ("the a-th of what is there now"), so a list of actions still means something after some are taken out.
nonisolated struct WorkspaceAction: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        // Tabs
        case openTab, openLink, duplicate, navigate, goBack, popup, pageCloses, select, close, reopen
        // The sidebar
        case pin, unpin, favorite, drop, moveToSpace
        // Folders
        case newPinnedFolder, newTodayFolder, renameFolder, toggleFolder, deleteFolder, undoDeleteFolder, ungroup
        // Split View
        case split, replacePane, closePane, leaveSplit, unsplit, swapPanes, resizePanes
        // Spaces and profiles
        case newSpace, switchSpace, editSpace, deleteSpace, newProfile, renameProfile, deleteProfile
        // Notes and Sketchbooks
        case newNote, editNote, deleteNote, newSketchbook, editSketchbook, deleteSketchbook
        // The archive
        case archive, restore, archiveSweep, clearPutAwayTabs, clearArchive
        // Tidy Tabs
        case tidy, undoTidy
        // Sleep
        case sleep, sleepSweep
        // Windows
        case newWindow, closeWindow, switchWindow, dragFromWindow
        // Saving
        case quitAndReopen, forceQuitAndReopen
        // Managing things
        case deletePinnedTab, undoTimeIsOver

        /// How often it comes up next to the others: things that build up tabs more, things that empty a Space less.
        var weight: Int {
            switch self {
            case .openTab: 12
            case .drop: 10
            case .select, .close, .moveToSpace, .pin, .split, .newPinnedFolder, .newTodayFolder: 5
            case .reopen: 6
            case .openLink, .navigate, .unpin, .favorite, .newNote, .archive, .restore, .switchSpace: 4
            case .deleteFolder, .undoDeleteFolder, .newSpace, .tidy, .replacePane: 3
            case .deleteSpace, .deleteProfile, .clearArchive, .archiveSweep, .quitAndReopen, .forceQuitAndReopen: 1
            default: 2
            }
        }
    }

    var kind: Kind
    var a: Int
    var b: Int
    var c: Int

    private static let wheel = Kind.allCases.flatMap { Array(repeating: $0, count: $0.weight) }

    /// The `count` actions of `seed`, with a quit and a force quit in turn after every ten: what is saved and loaded again
    /// must be the same. A longer run of the same seed starts with the same actions.
    static func sequence(seed: UInt64, count: Int) -> [WorkspaceAction] {
        var generator = SeededGenerator(seed: seed)
        var actions: [WorkspaceAction] = []
        for index in 0..<count {
            actions.append(WorkspaceAction(kind: wheel[Int.random(in: 0..<wheel.count, using: &generator)],
                                           a: Int.random(in: 0..<1000, using: &generator), b: Int.random(in: 0..<1000, using: &generator),
                                           c: Int.random(in: 0..<1000, using: &generator)))
            if (index + 1) % 10 == 0 {
                actions.append(WorkspaceAction(kind: (index / 10) % 2 == 0 ? .quitAndReopen : .forceQuitAndReopen, a: 0, b: 0, c: 0))
            }
        }
        return actions
    }
}
