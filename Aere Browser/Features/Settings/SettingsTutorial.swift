//
//  SettingsTutorial.swift
//  Aere Browser
//
//  (Settings redesign) The small moving pictures that explain a setting at a glance: their words. A row names its picture
//  (`SettingsRowView.tutorial`); the panel on top of the page shows it with its title, VoiceOver reads its caption, search
//  finds a setting by both, and Learn Aere shows the steps. The drawings are in SettingsPictures*.swift.
//

import Foundation

enum SettingsTutorial: String, CaseIterable {
    case sidebarSide, tabSleep, archive, floatingVideo, flightPaths, cookieBanners, cleanLinks, adBlocking, privateLock, searchKeywords
    case searchSuggestions, findTabs, searchByMeaning, groupTabs, tabTitles, linkPreviews, askPage, summary, nameDownloads, suggestSpace
    case voiceControl, agentTab, agentMonitor, developerBar, spotlight, handoff, reduceMotion, smoothScrolling
    case cueTips, yourMachines

    var title: String { words.title }
    /// One or two sentences: what it does.
    var caption: String { words.caption }
    /// How to use it (Learn Aere).
    var steps: [String] { words.steps }

    /// A command's keys as they are now (the ones it came with while it has none).
    private func key(_ shortcut: BrowserShortcut) -> String {
        let bindings = AereSettings.shared.shortcuts
        return (bindings.combos(for: shortcut).first ?? shortcut.defaultCombos.first)?.display ?? ""
    }

    private var words: (title: String, caption: String, steps: [String]) {
        switch self {
        case .sidebarSide:
            ("Sidebar on the left or right",
             "Your tabs move to the side you pick. The page takes the rest.",
             ["Pick Left or Right.",
              "Drag the sidebar’s inner edge to make it wider.",
              "Reset puts the width back."])
        case .tabSleep:
            ("Tabs that nap",
             "Tabs you haven’t used fade in the sidebar and free memory. Click one and it opens right where you left off.",
             ["Sooner, Normally or Later sets how long a tab waits.",
              "A faded tab is asleep.",
              "Tabs with sound, calls or notifications stay awake."])
        case .archive:
            ("Today clears itself",
             "Tabs you leave alone move out of Today into Archived tabs. Pinned tabs always stay.",
             ["Pick how long a tab waits: 12 hours to 1 month, or Never.",
              "Find old ones in Library, under Archived."])
        case .floatingVideo:
            ("Video that follows you",
             "Switch tabs while a video plays and it keeps going in a small floating window.",
             ["Start a video, then click another tab.",
              "Drag the small window anywhere.",
              "Back to Tab returns to the page."])
        case .flightPaths:
            ("Flight Paths",
             "Links you click in other apps land in the Space you choose for that site.",
             ["Add a site, like github.com, and pick a Space.",
              "Click a link in Mail or Messages.",
              "It opens in that Space, not on top of what you were doing."])
        case .cookieBanners:
            ("Cookie banners, answered",
             "Aere says no to cookie banners for you, so the page is just the page.",
             ["Nothing to do. It works on every site while it’s on."])
        case .cleanLinks:
            ("Links without the tail",
             "The part of a link that follows you around is cut off. The page is the same.",
             ["Nothing to do. Links are cleaned as they open."])
        case .adBlocking:
            ("A page without the ads",
             "Ads and trackers never load. Pages get shorter, calmer and faster.",
             ["On in every Space, including new ones.",
              "Extra lists block even more."])
        case .privateLock:
            ("Private windows lock themselves",
             "When your Mac locks or sleeps, private windows are covered until it’s really you.",
             ["Close the lid or lock your Mac.",
              "Come back and use Touch ID or your password."])
        case .searchKeywords:
            ("Search one site, fast",
             "Type a site’s keyword, press Tab, and your search goes straight to that site.",
             ["Press \(key(.newTab)) and type a keyword, like yt.",
              "Press Tab.",
              "Type what you want and press Return."])
        case .searchSuggestions:
            ("Suggestions as you type",
             "Your search engine finishes the sentence while you type.",
             ["Press \(key(.newTab)) and start typing.",
              "Arrow down to a suggestion and press Return.",
              "Addresses and numbers are never sent."])
        case .findTabs:
            ("Find a tab by what it was about",
             "Describe the page. Aere finds the open tab or History page, even if the words don’t match.",
             ["Press \(key(.newTab)) and describe it in your own words.",
              "Pick the match to jump there."])
        case .searchByMeaning:
            ("History that gets it",
             "Search History by topic. You don’t need the page’s exact title.",
             ["Open History with \(key(.showHistory)) and type a topic.",
              "Only titles are remembered, on this Mac."])
        case .groupTabs:
            ("Group Tabs",
             "One press sorts Today’s tabs into named folders. Undo puts them back.",
             ["Press the sort button beside Today, or \(key(.tidyTabs)).",
              "Check the folders. Undo is right there."])
        case .tabTitles:
            ("Tab titles you can read",
             "Long page titles are cut down to what the page is about.",
             ["Right-click a tab to shorten its title, or let Aere do it as pages load.",
              "Undo brings the full title back."])
        case .linkPreviews:
            ("Peek at a link first",
             "Hold Shift over a link to see what’s behind it, without opening it.",
             ["Rest the pointer on a link.",
              "Hold ⇧ Shift.",
              "Let go and the card is gone."])
        case .askPage:
            ("Ask the page",
             "Type a question in the find bar and get the answer from the page you’re on.",
             ["Press \(key(.find)).",
              "Type a question instead of a word.",
              "The answer shows the part of the page it came from."])
        case .summary:
            ("The short version",
             "Turns a long page into a few lines you can read in seconds.",
             ["Press \(key(.summarisePage)) on any page.",
              "Read the short version beside it."])
        case .nameDownloads:
            ("Downloads with real names",
             "A finished download gets a name you’ll recognise later. Undo keeps the original.",
             ["Download a file as usual.",
              "Aere reads what it is and renames it."])
        case .suggestSpace:
            ("A better home for a tab",
             "When a new tab fits another Space better, Aere offers to move it.",
             ["Open a page as usual.",
              "Press Move, or ignore it and it goes away."])
        case .voiceControl:
            ("Cue, your voice helper",
             "Hold two keys, say what you want, let go. Your speech stays on this Mac.",
             ["Hold ⌃ Control and ⌥ Option.",
              "Say “new tab”, “switch to Work” or “open github.com”.",
              "Let go. Esc stops it."])
        case .agentTab:
            ("An agent with its own tab",
             "Agents browse in their own marked tabs, and ask before visiting a new site.",
             ["Ask your agent for something in the Agent pane, \(key(.toggleAgentPane)).",
              "It asks the first time it needs a site.",
              "Press Allow. Take it back any time under Sites."])
        case .agentMonitor:
            ("Keep an eye on it",
             "A small floating card shows what your agent is doing. Pause, stop or take over from there.",
             ["It appears when an agent starts working.",
              "Pause, Stop or Take over at any time."])
        case .developerBar:
            ("A toolbar for your own sites",
             "Pages running on this Mac get a slim bar with the tools you reach for.",
             ["Open a local site, like localhost:3000.",
              "Use Inspector, Reload or Capture from the bar."])
        case .spotlight:
            ("Aere in Spotlight",
             "Find a pinned tab, Favorite or Note from anywhere on your Mac.",
             ["Press ⌘Space and type a few letters.",
              "Pick the one with Aere’s mark."])
        case .handoff:
            ("Pick it up on another device",
             "The page you’re reading here is ready to open on your iPhone or iPad.",
             ["Keep both devices near each other, signed in to the same Apple Account.",
              "Tap the browser icon in the iPhone’s app switcher."])
        case .cueTips:
            ("Tips from Cue",
             "When Aere has an easier way, Cue holds up a card. Two a day at most in your first week, then one.",
             ["Do it from the card, or press Not Now. A second Not Now is for good.",
              "Key tags show a shortcut beside something you click a lot.",
              "Only counts and dates are kept, on this Mac."])
        case .yourMachines:
            ("Your projects on every Mac",
             "The work stays on the Mac it belongs to. You open it from any of them.",
             ["Open this page on both.",
              "Press Connect on one, then Allow on both."])
        case .reduceMotion:
            ("Less movement",
             "Things fade in place instead of sliding, bouncing or flying.",
             ["macOS’s own Reduce Motion is always respected, even when this is off."])
        case .smoothScrolling:
            ("Smoother scrolling",
             "Pages scroll at your display’s full speed on 120 Hz screens, like a MacBook Pro’s.",
             ["Turn it on and scroll a long page. Displays at 60 Hz look the same either way."])
        }
    }
}
