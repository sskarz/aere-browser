//
//  AereTips.swift
//  Aere Browser
//
//  (Tips from Cue, docs/features/tips.md) The tips' words, the setting, and the one book of all windows.
//

import AppKit

extension AereTip {
    /// The move it teaches: once that was used, the tip has nothing to say.
    var move: AereMove {
        switch self {
        case .split: .split
        case .group: .group
        case .capture: .capture
        case .fold: .fold
        case .pin: .pin
        case .reopen: .reopen
        case .reader: .reader
        }
    }

    init?(move: AereMove) {
        guard let tip = AereTip.allCases.first(where: { $0.move == move }) else { return nil }
        self = tip
    }

    /// `site`: what the pin tip calls the site.
    func card(site: String = "") -> CueCard {
        let words: (title: String, text: String, button: String) = switch self {
        case .split: ("Side by side", "Going back and forth between these two? Keep both on the page.", "Open Both")
        case .group: ("Sort the pile", "That’s a lot of loose tabs. Aere can put them into named folders, on this Mac.", "Sort My Tabs")
        case .capture: ("Pictures, the easy way",
                        "Aere takes its own. Point at any part of the page, click, and it’s cut to the edge for you.", "Try It")
        case .fold: ("Just having a look?", "Hold ⇧ and click the link. It opens over this page, and Esc puts it away.", "Show Me")
        case .pin: ("Keep it close", "You’ve opened \(site) on four different days. Pinned tabs stay put and never clear away.",
                    site.count <= 14 ? "Pin \(site)" : "Pin It")
        case .reopen: ("Closed it by accident?", "This brings it back just as it was: same place, same scroll, same everything.", "Bring It Back")
        case .reader: ("Hard to read?", "Reader keeps the words and drops the rest, at any size you like.", "Open Reader")
        }
        return CueCard(title: words.title, text: words.text, keys: move.keys, button: words.button, other: "Not Now")
    }

    /// The one thing worth remembering, on the card for a moment once it is done.
    var doneCard: CueCard? {
        switch self {
        case .split: CueCard(title: "Side by side", text: "Next time, drag a tab onto the side of the page and drop it.")
        case .group: CueCard(title: "Sorted", text: "It’s always this button, next to Today.")
        case .capture: CueCard(title: "Got it", text: "The whole page works too: File, then Capture Whole Page.")
        case .pin: CueCard(title: "There for good", text: "Drag any tab up here to pin it. Drag it back down to let it go.")
        case .fold, .reopen, .reader: nil
        }
    }
}

/// Settings ▸ General ▸ Tips from Cue.
nonisolated enum TipsMode: String, CaseIterable, Sendable {
    case on, keyTags, off

    var label: String {
        switch self {
        case .on: "On"
        case .keyTags: "Key tags only"
        case .off: "Off"
        }
    }
}

extension AereSettings {
    static let tipsModeKey = "aere.tips.mode"

    var tipsMode: TipsMode { defaults.string(forKey: Self.tipsModeKey).flatMap(TipsMode.init) ?? .on }

    func setTipsMode(_ mode: TipsMode) {
        guard mode != tipsMode else { return }
        defaults.set(mode.rawValue, forKey: Self.tipsModeKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}

@MainActor
enum AereTips {
    static let key = "aere.tips.book"
    /// Tests of other features never see a tip; those of the tips turn them on.
    static var isOnInTests = false
    /// (Tests) How long a pause is, and how long a card stays.
    static var pause: TimeInterval = 1
    static var stay: TimeInterval = 12

    static func mode(_ settings: AereSettings? = nil) -> TipsMode {
        AereLaunchOptions.current.isXCTestHost && !isOnInTests ? .off : (settings ?? .shared).tipsMode
    }

    static var book: TipBook {
        get { AereSettings.shared.defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(TipBook.self, from: $0) } ?? TipBook() }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            AereSettings.shared.defaults.set(data, forKey: key)
        }
    }

    static func allows(_ tip: AereTip, at now: Date = Date()) -> Bool {
        mode() == .on && book.allows(tip, isUsed: AereMoveLog.isUsed(tip.move), at: now)
    }

    static func showAllAgain() {
        book.reset(at: Date())
        NotificationCenter.default.post(name: AereSettings.didChangeNotification, object: AereSettings.shared)
    }

    /// The same three choices as in Settings, on right-clicking Cue.
    static func menu() -> NSMenu {
        let menu = NSMenu(), now = AereSettings.shared.tipsMode
        menu.autoenablesItems = false
        for mode in TipsMode.allCases {
            let title = switch mode {
            case .on: "Show Tips from Cue"
            case .keyTags: "Key Tags Only"
            case .off: "No Tips"
            }
            menu.addAction(title, "aere.menu.tips.\(mode.rawValue)") { AereSettings.shared.setTipsMode(mode) }.state = mode == now ? .on : .off
        }
        menu.addItem(.separator())
        menu.addAction("Learn Aere", "aere.menu.tips.learn") { AereAppController.shared.showLearn() }
        return menu
    }
}
