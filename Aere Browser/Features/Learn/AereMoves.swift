//
//  AereMoves.swift
//  Aere Browser
//
//  (Learn Aere, docs/features/learn-aere.md) The moves Aere teaches: what each is called, what it does, how to do it and its
//  keys. One list for everything that teaches: the five quick moves, the Learn Aere page and Cue's cards. The moving pictures
//  and words of the settings (`SettingsTutorial`) are used again here, so a feature is explained the same way everywhere.
//

import Foundation

/// The groups of the Learn Aere page, in its order.
enum AereMoveGroup: String, CaseIterable {
    case start, tabs, reading, finding, keeping, quiet, apps, agents

    var title: String {
        switch self {
        case .start: "Start here"
        case .tabs: "Tabs and Spaces"
        case .reading: "Reading"
        case .finding: "Finding things"
        case .keeping: "Keeping things"
        case .quiet: "Private and quiet"
        case .apps: "With other apps"
        case .agents: "Agents and voice"
        }
    }

    var moves: [AereMove] { AereMove.allCases.filter { $0.group == self } }
}

/// A move, in the order of the page. The raw value is what is stored when it was used: never change one.
enum AereMove: String, CaseIterable {
    case goAnywhere, split, group, capture, hide
    case pin, reopen, recent, spaces, paint, sleep, archive, side, betterSpace
    case fold, reader, ask, summary, preview, translate, video
    case keyword, findTab, meaning, spotlight
    case sketchbook, note, library, downloads
    case ads, cookies, links, privateLock
    case paperPlane, flightPaths, handoff, extensions
    case agent, project, monitor, voice, developer

    /// The five of the first minute.
    static let quickMoves: [AereMove] = [.goAnywhere, .split, .group, .capture, .hide]

    var group: AereMoveGroup {
        switch self {
        case .goAnywhere, .split, .group, .capture, .hide: .start
        case .pin, .reopen, .recent, .spaces, .paint, .sleep, .archive, .side, .betterSpace: .tabs
        case .fold, .reader, .ask, .summary, .preview, .translate, .video: .reading
        case .keyword, .findTab, .meaning, .spotlight: .finding
        case .sketchbook, .note, .library, .downloads: .keeping
        case .ads, .cookies, .links, .privateLock: .quiet
        case .paperPlane, .flightPaths, .handoff, .extensions: .apps
        case .agent, .project, .monitor, .voice, .developer: .agents
        }
    }

    /// Its name on the page and on Cue's card.
    var title: String {
        switch self {
        case .goAnywhere: "Go anywhere"
        case .split: "Side by side"
        case .group: "Sort the pile"
        case .capture: "Take a picture"
        case .hide: "Just the page"
        case .pin: "Keep a tab for good"
        case .reopen: "Get a tab back"
        case .recent: "Recent tabs"
        case .spaces: "Change Space"
        case .paint: "Paint a Space"
        case .sleep: "Tabs that nap"
        case .archive: "Today clears itself"
        case .side: "Sidebar on either side"
        case .betterSpace: "A better home for a tab"
        case .fold: "A quick look"
        case .reader: "Just the words"
        case .ask: "Ask the page"
        case .summary: "The short version"
        case .preview: "Peek at a link"
        case .translate: "Read it in your language"
        case .video: "Video that follows you"
        case .keyword: "Search one site"
        case .findTab: "Find a tab by topic"
        case .meaning: "History by topic"
        case .spotlight: "Aere in Spotlight"
        case .sketchbook: "Sketchbooks"
        case .note: "Notes"
        case .library: "Library"
        case .downloads: "Downloads with real names"
        case .ads: "No ads"
        case .cookies: "No cookie banners"
        case .links: "Links without the tail"
        case .privateLock: "Private windows that lock"
        case .paperPlane: "Paper Plane"
        case .flightPaths: "Flight Paths"
        case .handoff: "Pick it up on iPhone"
        case .extensions: "Extensions"
        case .agent: "Your agent’s own tab"
        case .project: "Projects"
        case .monitor: "Keep an eye on it"
        case .voice: "Talk to Cue"
        case .developer: "Your own sites"
        }
    }

    /// The setting that already explains it, whose picture and words are used.
    var tutorial: SettingsTutorial? {
        switch self {
        case .group: .groupTabs
        case .sleep: .tabSleep
        case .archive: .archive
        case .side: .sidebarSide
        case .betterSpace: .suggestSpace
        case .ask: .askPage
        case .summary: .summary
        case .preview: .linkPreviews
        case .video: .floatingVideo
        case .keyword: .searchKeywords
        case .findTab: .findTabs
        case .meaning: .searchByMeaning
        case .spotlight: .spotlight
        case .downloads: .nameDownloads
        case .ads: .adBlocking
        case .cookies: .cookieBanners
        case .links: .cleanLinks
        case .privateLock: .privateLock
        case .flightPaths: .flightPaths
        case .handoff: .handoff
        case .agent: .agentTab
        case .monitor: .agentMonitor
        case .voice: .voiceControl
        case .developer: .developerBar
        default: nil
        }
    }

    /// One or two sentences: what it does.
    var caption: String { tutorial?.caption ?? words.caption }
    /// How to do it.
    var steps: [String] { tutorial?.steps ?? words.steps }

    private var words: (caption: String, steps: [String]) {
        switch self {
        case .goAnywhere:
            ("One bar searches, opens sites and finds the tabs you have open.",
             ["Press \(keys).", "Type a site, a search or an open tab.", "Press Return."])
        case .split:
            ("Drag a tab to the side of the page and both stay open.",
             ["Drag a tab from the sidebar to one side of the page.", "Drop it where you want it.", "Up to four pages fit at once."])
        case .capture:
            ("Point at something on the page and click. It snaps to the edges.",
             ["Press \(keys).", "Point at a part of the page and click.", "Save it, or put it in a Sketchbook."])
        case .hide:
            ("\(keys) tucks the sidebar away. Touch the edge and it slides back.",
             ["Press \(keys).", "Touch the edge to peek at your tabs.", "Press \(keys) again to keep it open."])
        case .pin:
            ("Drag a tab up to Pinned and it stays there.",
             ["Drag a tab up to Pinned.", "Drag it back down to let it go."])
        case .reopen:
            ("\(keys) brings back what you closed, where it was.",
             ["Press \(keys).", "Keep pressing to go further back."])
        case .recent:
            ("Hold Control and press Tab. Your last few tabs line up, newest first.",
             ["Hold ⌃ and press ⇥.", "Keep pressing to move along. Let go to open."])
        case .spaces:
            ("One Space for work, one for home. Swipe two fingers on the sidebar to change.",
             ["Swipe with two fingers on the sidebar.", "Or press ⌃1, ⌃2, ⌃3."])
        case .paint:
            ("Give each Space its own colour, and you’ll know where you are at a glance.",
             ["Right-click a Space’s dot at the foot of the sidebar.", "Pick Edit Theme Colour…", "Drag the dot around the pad."])
        case .fold:
            ("Hold ⇧ and click a link. It opens over the page.",
             ["Hold ⇧ and click a link.", "Press Esc to put it away, or unfold it into a tab."])
        case .reader:
            ("Reader drops everything but the words, at any size you like.",
             ["Press \(keys) on a long page.", "Press Esc to go back."])
        case .translate:
            ("A page in another language, in place, with the same layout.",
             ["Pick View, then Translate Page.", "Show Original puts it back."])
        case .sketchbook:
            ("A canvas for a project. Clip a live page onto it, draw round it, leave a note.",
             ["Press \(Self.keys(of: .newTab)) and pick New Sketchbook.", "Right-click any page and pick Add Page to Sketchbook.",
              "Draw, write and move things about."])
        case .note:
            ("Notes live in the sidebar with your tabs, in the same Space.",
             ["Press \(keys).", "Write. It saves itself."])
        case .library:
            ("Downloads, notes, Sketchbooks, captures and archived tabs, all in one place.",
             ["Press \(keys).", "Click a kind, or search them all."])
        case .paperPlane:
            ("A small window for a quick look at a link from another app. Keep it, or let it go.",
             ["Click a link in Mail or Messages, or press \(keys).", "Pick Open in Space to keep it."])
        case .extensions:
            ("Add-ons from the Chrome Web Store and Firefox Add-ons work here too.",
             ["Open a store page for the one you want.", "Press Add to Aere."])
        case .project:
            ("Pick a folder and it gets its own Space, with your tabs on one side and your agents on the other.",
             ["Pick File, then New Project…", "Press \(keys) to flip between tabs and agents."])
        default: ("", [])
        }
    }

    // MARK: Keys

    /// The command that has its keys (they can be changed in Settings, so they are read each time).
    var shortcut: BrowserShortcut? {
        switch self {
        case .goAnywhere, .findTab: .newTab
        case .split: .addSplitPane
        case .group: .tidyTabs
        case .capture: .captureRegion
        case .hide: .toggleSidebar
        case .reopen: .reopenClosedTab
        case .recent: .recentTabs
        case .spaces: .selectSpace(1)
        case .reader: .reader
        case .ask: .find
        case .summary: .summarisePage
        case .meaning: .showHistory
        case .note: .newNote
        case .library: .showLibrary
        case .privateLock: .newIncognitoWindow
        case .paperPlane: .newLittleArc
        case .agent: .toggleAgentPane
        case .project: .flipProjectSide
        default: nil
        }
    }

    static func keys(of shortcut: BrowserShortcut) -> String {
        (AereSettings.shared.shortcuts.combos(for: shortcut).first ?? shortcut.defaultCombos.first)?.display ?? ""
    }

    /// Its keys as the caps show them ("⇧⌘2"; "⇧ click"); empty when it has none.
    var keys: String {
        switch self {
        case .fold: "⇧ click"
        case .preview: "⇧ hold"
        case .voice: "⌃⌥ hold"
        default: shortcut.map { Self.keys(of: $0) } ?? ""
        }
    }

    // MARK: What it needs

    /// Aere does it by itself: there is nothing to press.
    var isAutomatic: Bool { [.sleep, .archive, .ads, .cookies, .links].contains(self) }
    /// It needs "On-Device AI" (Settings).
    var needsAI: Bool { [.group, .betterSpace, .ask, .summary, .preview, .findTab, .meaning, .downloads].contains(self) }

    // MARK: Search

    /// More words people use for it.
    private var otherWords: String {
        switch self {
        case .goAnywhere: "new tab search address url open website command bar"
        case .split: "split screen view two pages tabs compare multitask window tile"
        case .group: "group tabs folders organise organize tidy sort clean up"
        case .capture: "screenshot screen shot snip image copy picture"
        case .hide: "sidebar hide full screen focus space bigger"
        case .pin: "pinned favourite favorite bookmark save"
        case .reopen: "undo close closed tab reopen restore"
        case .recent: "switch tabs last tab cycle control tab"
        case .spaces: "workspace switch swipe work home"
        case .paint: "colour color theme background"
        case .sleep: "memory battery slow ram hibernate"
        case .archive: "old tabs close automatically clean"
        case .side: "move sidebar right left"
        case .betterSpace: "move tab suggest workspace"
        case .fold: "peek preview link glance popup"
        case .reader: "reader mode reading view article text size font"
        case .ask: "question answer chat find ai"
        case .summary: "summarise summarize tldr shorten ai"
        case .preview: "hover link preview ai"
        case .translate: "translation language foreign"
        case .video: "picture in picture pip youtube float player"
        case .keyword: "site search youtube wikipedia keyword engine"
        case .findTab: "search tabs lost tab"
        case .meaning: "search history page i visited"
        case .spotlight: "mac search"
        case .sketchbook: "whiteboard canvas draw clip easel moodboard"
        case .note: "write notepad text jot"
        case .library: "downloads captures archive files"
        case .downloads: "rename file name"
        case .ads: "ad blocker block tracker"
        case .cookies: "consent banner popup"
        case .links: "tracking privacy url utm"
        case .privateLock: "incognito private touch id password lock"
        case .paperPlane: "small window mail messages link other app"
        case .flightPaths: "rules open links in space route"
        case .handoff: "iphone ipad continue phone"
        case .extensions: "add-ons addons plugins chrome firefox"
        case .agent: "ai assistant claude codex browse for me"
        case .project: "folder code agents work"
        case .monitor: "agent watch stop pause"
        case .voice: "voice speak dictate talk microphone"
        case .developer: "localhost inspector developer tools"
        }
    }

    /// Whether every word of what the person typed is in its name or its words (or starts one of them).
    func matches(_ query: String) -> Bool {
        let words = Self.searchWords(query)
        guard !words.isEmpty else { return true }
        let text = " " + Self.searchWords(([title, caption, otherWords, group.title] + steps).joined(separator: " ")).joined(separator: " ")
        return words.allSatisfy { text.contains(" " + $0) }
    }

    /// The moves that answer `question`, best first: only a real question ("how do I…", "how to…", "where is…"), and only when
    /// most of what it asks about is in a move's name or words.
    static func answers(to question: String) -> [AereMove] {
        let plain = question.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let all = plain.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let openings = [["how", "do", "i"], ["how", "to"], ["how", "can", "i"], ["how", "do", "you"], ["can", "i"], ["can", "aere"], ["does", "aere"], ["where", "is"], ["where", "are"]]
        guard let opening = openings.first(where: { all.starts(with: $0) }) else { return [] }
        let idle: Set = ["a", "an", "the", "my", "in", "on", "of", "is", "it", "to", "and", "or", "with", "for", "at", "from", "aere", "browser",
                         "make", "get", "rid", "stop", "use", "turn", "see", "put", "one", "some", "this", "that", "i", "me", "do"]
        let words = all.dropFirst(opening.count).filter { !idle.contains($0) && $0.count > 1 }
        guard !words.isEmpty else { return [] }
        let found: [(move: AereMove, score: Double, order: Int)] = allCases.enumerated().compactMap { order, move in
            let named = searchWords(move.title + " " + move.otherWords), told = searchWords(move.caption + " " + move.steps.joined(separator: " "))
            // ("folders" is folder; "sidebar" isn't side.)
            func has(_ list: [String], _ word: String) -> Bool {
                list.contains { $0.hasPrefix(word) || ($0.count >= 4 && word.hasPrefix($0) && ["s", "es", "d", "ed", "er", "ing"].contains(String(word.dropFirst($0.count)))) }
            }
            let strong = words.count { has(named, $0) }, weak = words.count { !has(named, $0) && has(told, $0) }
            guard strong > 0, Double(strong + weak) >= Double(words.count) * 0.6 else { return nil }
            return (move, Double(strong) + Double(weak) * 0.3, order)
        }
        guard let best = found.map(\.score).max() else { return [] }
        // One clear answer stands alone; near ones come with it.
        return found.filter { $0.score >= best * 0.75 }.sorted { ($1.score, $0.order) < ($0.score, $1.order) }.prefix(3).map(\.move)
    }

    /// Lower-case words without marks, and without the ones that only make it a question ("how do I…").
    static func searchWords(_ string: String) -> [String] {
        let plain = string.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let words = plain.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let useful = words.filter { !["how", "do", "does", "i", "to", "a", "an", "the", "my", "can", "you", "it", "in", "on", "of", "is"].contains($0) }
        return useful.isEmpty ? words : useful
    }
}

// MARK: - What was used

/// Which moves this person has used on this Mac: only which one and when it was first used, never what for. A move is noted
/// where it really happens (a tab dropped beside another, a picture taken), so the stamp says the same however it was done.
@MainActor
enum AereMoveLog {
    /// `object`: the window it happened in (nil: none in particular). `userInfo["move"]`: the move.
    static let didUseNotification = Notification.Name("AereMoveLogDidUse")
    /// The stored first uses changed.
    static let didChangeNotification = Notification.Name("AereMoveLogDidChange")
    static let key = "aere.learn.firstUsed"

    private static var defaults: UserDefaults { AereSettings.shared.defaults }

    static var firstUses: [String: Double] { defaults.dictionary(forKey: key) as? [String: Double] ?? [:] }

    static func isUsed(_ move: AereMove) -> Bool { firstUses[move.rawValue] != nil }

    static var usedCount: Int {
        let used = firstUses
        return AereMove.allCases.count { used[$0.rawValue] != nil }
    }

    /// The move was used. Private windows are never noted (`BrowserWindowController.noteMove`).
    static func note(_ move: AereMove, in window: BrowserWindowController? = nil) {
        var used = firstUses
        if used[move.rawValue] == nil {
            used[move.rawValue] = Date().timeIntervalSince1970
            defaults.set(used, forKey: key)
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
        NotificationCenter.default.post(name: didUseNotification, object: window, userInfo: ["move": move])
    }
}
