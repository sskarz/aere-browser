//
//  CueIntent.swift
//  Aere Browser
//
//  (Cue, 2026-12-18) What a spoken sentence asks Aere to do, read without any model: Aere's own commands (the same
//  `BrowserShortcut`s the keyboard and menus run), "switch to <Space>", "open <site>", "search for <words>", "tab 3".
//  Pure (no window, no model), so the unit tier tests it (docs/features/cue-voice.md). Main-actor like
//  `BrowserShortcut`, whose titles it reads.
//
//  Rules:
//    • Words are lower-cased, punctuation dropped, polite openers and closers removed ("hey cue", "please",
//      "can you", "for me", "thanks"), so "Could you open a new tab for me, please?" reads as "open a new tab".
//    • Aere's commands are matched as whole sentences against `phrases` (after the filler words "the", "a", "this",
//      "my" are dropped). A command never matches inside a longer sentence: "close the tab with my bank" is not
//      "close tab".
//    • "switch to X" / "go to X" / "open X" pick a Space whose name is X first, then a site.
//    • A site: "github dot com" → github.com; a typed-looking address as is; a well-known site's spoken name
//      (`knownSites`: gmail, youtube, github…); anything else is searched, never guessed ("go to sleep" searches).
//    • "scroll down / up", "go to the top / bottom" scroll the page; "click / press / tap / select X" and "open the X
//      link" press the item named X on the page (CuePage.swift finds it; nothing is guessed here).
//    • "ask my agent to X" (or "tell my agent …", "agent, …") puts X, as spoken, in the agent pane's message box; the
//      person sends it. Cue never sends to an agent by itself.
//    • Anything else is `.unknown`, which the controller says plainly ("I didn't catch a command") and never guesses.
//

import Foundation

enum CueIntent: Equatable {
    /// One of Aere's own commands, run like its key.
    case command(BrowserShortcut)
    /// Switch to the Space with this id (matched by name).
    case switchSpace(UUID, name: String)
    /// Open this address in a new tab.
    case open(URL)
    /// Search the web for these words in a new tab.
    case search(String)
    /// Scroll the page.
    case scroll(CueScroll)
    /// Press the button or link with this name on the page (the spoken name, cleaned).
    case press(String)
    /// "ask my agent to …": the rest goes into the agent pane's message box, for the person to send.
    case handOff(String)
    /// Nothing Cue knows how to do (the words, cleaned).
    case unknown(String)

    /// A short line for Cue's bubble once it acted (and for tests).
    var doneLine: String {
        switch self {
        case .command(let shortcut): shortcut.title
        case .switchSpace(_, let name): "Switched to \(name)"
        case .open(let url): "Opening \(url.host() ?? url.absoluteString)"
        case .search(let words): "Searching for \(words)"
        case .scroll(let scroll): scroll.doneLine
        case .press(let name): "Pressed “\(name)”"
        case .handOff: "In your agent's message box: press Return to send"
        case .unknown: "I didn't catch a command"
        }
    }

    /// A stable word for accessibility values, logs and tests (never the user's words).
    var code: String {
        switch self {
        case .command(let shortcut): "command.\(shortcut.id)"
        case .switchSpace: "space"
        case .open: "open"
        case .search: "search"
        case .scroll(let scroll): "scroll.\(scroll.rawValue)"
        case .press: "press"
        case .handOff: "handOff"
        case .unknown: "unknown"
        }
    }
}

enum CueIntentParser {
    /// Spoken sentences for Aere's commands, after `normalize` and dropping the filler words. Several per command.
    static let phrases: [(words: [String], shortcut: BrowserShortcut)] = [
        (["new tab", "open new tab", "open tab", "make new tab"], .newTab),
        (["new window", "open new window"], .newWindow),
        (["new private window", "open private window", "private window", "new incognito window"], .newIncognitoWindow),
        (["new note", "make note", "take note"], .newNote),
        (["close tab", "close it"], .closeTab),
        (["close window"], .closeWindow),
        (["reopen tab", "reopen closed tab", "undo close tab", "bring back tab", "reopen last tab"], .reopenClosedTab),
        (["next tab", "go to next tab"], .nextTab),
        (["previous tab", "go to previous tab"], .previousTab),
        (["last tab", "go to last tab"], .selectTab(9)),
        (["duplicate tab"], .duplicateTab),
        (["go back", "back", "back page", "previous page"], .back),
        (["go forward", "forward", "next page"], .forward),
        (["reload", "refresh", "reload page", "refresh page"], .reload),
        (["stop", "stop loading"], .stop),
        (["copy link", "copy url", "copy address", "copy page link"], .copyURL),
        (["find", "find on page", "search page"], .find),
        (["zoom in", "make it bigger", "bigger"], .zoomIn),
        (["zoom out", "make it smaller", "smaller"], .zoomOut),
        (["actual size", "reset zoom", "normal size"], .zoomReset),
        (["reader", "reader mode", "reader view", "open reader"], .reader),
        (["print", "print page"], .print),
        (["save page", "save page as"], .savePageAs),
        (["summarise page", "summarize page", "summarise", "summarize", "sum up page"], .summarisePage),
        (["show history", "open history", "history"], .showHistory),
        (["show library", "open library", "library", "show downloads", "open downloads", "downloads"], .showLibrary),
        (["toggle sidebar", "hide sidebar", "show sidebar"], .toggleSidebar),
        (["split view", "add split view", "split screen", "split"], .addSplitPane),
        (["close split view", "remove split view", "unsplit"], .removeSplitPane),
        (["group tabs", "tidy tabs", "group today tabs", "organise tabs", "organize tabs"], .tidyTabs),
        (["capture", "take screenshot", "screenshot", "capture region"], .captureRegion),
        (["agent", "open agent", "agent pane", "show agent", "open agent pane"], .toggleAgentPane),
        (["recent tabs", "show recent tabs"], .recentTabs),
    ]

    /// Spoken sentences for scrolling, after `normalize` and dropping the filler words.
    static let scrollPhrases: [(words: [String], scroll: CueScroll)] = [
        (["scroll down", "scroll", "page down", "down", "go down", "scroll down page", "keep scrolling", "more"], .down),
        (["scroll up", "page up", "up", "go up", "scroll back up"], .up),
        (["scroll to top", "go to top", "top", "back to top", "top of page", "go to top of page", "scroll to top of page"], .top),
        (["scroll to bottom", "go to bottom", "bottom", "bottom of page", "go to bottom of page", "scroll to bottom of page",
          "scroll all way down", "all way down"], .bottom),
    ]

    /// Openers of "press X": "click on the sign in button", "tap next", "follow the pricing link".
    static let pressLeads: [[String]] = [["click", "on"], ["click"], ["press", "on"], ["press"], ["tap", "on"], ["tap"],
                                         ["hit"], ["select"], ["choose"], ["pick"], ["follow"]]

    private static let fillers: Set<String> = ["the", "a", "an", "this", "that", "my", "current", "page's"]
    private static let openers = ["hey cue", "cue", "okay", "ok", "please", "could you", "can you", "would you",
                                  "will you", "i want to", "i'd like to", "id like to", "let's", "lets", "go ahead and"]
    private static let closers = ["please", "for me", "thanks", "thank you", "now"]
    private static let numberWords = ["one": 1, "first": 1, "two": 2, "second": 2, "three": 3, "third": 3, "four": 4,
                                      "fourth": 4, "five": 5, "fifth": 5, "six": 6, "sixth": 6, "seven": 7,
                                      "seventh": 7, "eight": 8, "eighth": 8, "nine": 9, "ninth": 9]

    /// Lower-case words with punctuation gone and the polite openers / closers removed. `keepingNow` keeps a closing
    /// "now" (for a press: "press buy now" names the "Buy now" button; `CuePageMatcher.decide` drops a "now" that no
    /// name on the page has).
    static func normalize(_ text: String, keepingNow: Bool = false) -> String {
        let lowered = text.lowercased().replacingOccurrences(of: "’", with: "'")
        let kept = lowered.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == "." || scalar == "-" ? Character(scalar) : " "
        }
        var words = String(kept).split(separator: " ").map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty }
        // "press buy please now": the closing "now" waits while the closers before it go.
        let heldNow = keepingNow && words.count > 1 && words.last == "now"
        if heldNow { words.removeLast() }
        var changed = true
        while changed, !words.isEmpty {
            changed = false
            for opener in openers {
                let parts = opener.split(separator: " ").map(String.init)
                if words.count > parts.count, Array(words.prefix(parts.count)) == parts {
                    words.removeFirst(parts.count)
                    changed = true
                }
            }
            for closer in closers where !(keepingNow && closer == "now") {
                let parts = closer.split(separator: " ").map(String.init)
                if words.count > parts.count, Array(words.suffix(parts.count)) == parts {
                    words.removeLast(parts.count)
                    changed = true
                }
            }
        }
        if heldNow, !words.isEmpty { words.append("now") }
        return words.joined(separator: " ")
    }

    /// The sentence without filler words, for matching whole commands.
    static func core(_ normalized: String) -> String {
        normalized.split(separator: " ").map(String.init).filter { !fillers.contains($0) }.joined(separator: " ")
    }

    /// What `text` asks for. `spaces` are this window's Spaces (id, name), searched by name.
    static func parse(_ text: String, spaces: [(id: UUID, name: String)] = []) -> CueIntent {
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return .unknown("") }
        let sentence = Self.core(normalized)
        for entry in phrases where entry.words.contains(sentence) {
            return .command(entry.shortcut)
        }
        if let n = tabNumber(sentence) { return .command(.selectTab(n)) }
        for entry in scrollPhrases where entry.words.contains(sentence) {
            return .scroll(entry.scroll)
        }
        let words = normalized.split(separator: " ").map(String.init)
        // "ask my agent to find a flight to Tokyo": the person's own words (as spoken, capitals kept) for their agent.
        if let ask = handOffRequest(text, words: words) { return .handOff(ask) }
        // "click sign in", "press the next button", "tap on pricing" (a closing "now" kept: "press buy now")
        let pressWords = normalize(text, keepingNow: true).split(separator: " ").map(String.init)
        for lead in pressLeads where pressWords.count > lead.count && Array(pressWords.prefix(lead.count)) == lead {
            // "click the back button now": the name is "back"; "now" goes back on for the page ("buy now").
            var rest = Array(pressWords.dropFirst(lead.count))
            let saidNow = rest.count > 1 && rest.last == "now"
            if saidNow { rest.removeLast() }
            guard rest != ["now"], let name = pressTarget(rest) else { break }
            // "hit refresh", "click back": Aere's own command when the name is one.
            if let entry = phrases.first(where: { $0.words.contains(Self.core(name)) }) { return .command(entry.shortcut) }
            return .press(saidNow ? name + " now" : name)
        }
        // "open the pricing link" is a press, not a site.
        if words.first == "open", words.last == "link", words.count > 2,
           let name = pressTarget(Array(words.dropFirst().dropLast())) {
            return .press(name)
        }
        // "search for X", "search X", "google X", "look up X"
        for lead in [["search", "for"], ["search", "the", "web", "for"], ["search"], ["google"], ["look", "up"]]
        where words.count > lead.count && Array(words.prefix(lead.count)) == lead {
            let query = words.dropFirst(lead.count).joined(separator: " ")
            return .search(query)
        }
        // "switch to X", "go to X", "open X", "take me to X", "show X"
        for lead in [["switch", "to"], ["go", "to"], ["take", "me", "to"], ["open", "up"], ["open"], ["show", "me"],
                     ["visit"]]
        where words.count > lead.count && Array(words.prefix(lead.count)) == lead {
            var target = Array(words.dropFirst(lead.count))
            if target.first == "the" || target.first == "my" { target.removeFirst() }
            if target.last == "space", target.count > 1 { target.removeLast() }
            guard !target.isEmpty else { break }
            let name = target.joined(separator: " ")
            if let space = spaces.first(where: { normalize($0.name) == name }) {
                return .switchSpace(space.id, name: space.name)
            }
            if let url = siteURL(target) { return .open(url) }
            return .search(name)
        }
        return .unknown(normalized)
    }

    /// Openers that hand the rest of the sentence to the person's agent.
    static let handOffLeads: [[String]] = [["ask", "my", "agent", "to"], ["ask", "the", "agent", "to"], ["ask", "agent", "to"],
                                           ["ask", "my", "agent"], ["ask", "the", "agent"], ["ask", "agent"],
                                           ["tell", "my", "agent", "to"], ["tell", "the", "agent", "to"],
                                           ["tell", "my", "agent"], ["tell", "the", "agent"], ["agent"]]

    /// What "ask my agent to X" asks, with the person's own capitals ("Tokyo"), or nil.
    static func handOffRequest(_ text: String, words: [String]) -> String? {
        guard let lead = handOffLeads.first(where: { words.count > $0.count && Array(words.prefix($0.count)) == $0 })
        else { return nil }
        let rest = words.dropFirst(lead.count).joined(separator: " ")
        // The same words in the original sentence, after the lead: "agent", an optional "to", then the request.
        let pattern = "(?i)\\bagent\\b[,:]?\\s+(to\\s+)?"
        if let range = text.range(of: pattern, options: .regularExpression) {
            var original = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            while let last = original.last, ".!".contains(last) { original.removeLast() }
            if normalize(original) == normalize(rest), !original.isEmpty {
                return original.prefix(1).uppercased() + original.dropFirst()
            }
        }
        return rest.prefix(1).uppercased() + rest.dropFirst()
    }

    /// Yes / no to "Press “Buy now”?": nil when the words are neither (a new command).
    static func answer(_ text: String) -> Bool? {
        let sentence = core(normalize(text))
        if ["yes", "yeah", "yep", "yes please", "do it", "go ahead", "press it", "confirm", "sure", "ok", "okay"].contains(sentence) {
            return true
        }
        if ["no", "nope", "don't", "dont", "no thanks", "leave it", "cancel", "stop", "never mind", "nevermind"].contains(sentence) {
            return false
        }
        return nil
    }

    /// The name in "the sign in button": without "the" / "a" in front and "button" / "link" at the end.
    static func pressTarget(_ words: [String]) -> String? {
        var target = words
        while let first = target.first, ["the", "a", "an", "on", "that", "this"].contains(first) { target.removeFirst() }
        while let last = target.last, ["button", "link", "option", "box", "checkbox"].contains(last), target.count > 1 {
            target.removeLast()
        }
        let name = target.joined(separator: " ")
        return name.isEmpty ? nil : name
    }

    /// "tab 3", "go to tab three", "third tab" ("last tab" is a phrase above; tab 9 is the last tab, like ⌘9).
    static func tabNumber(_ core: String) -> Int? {
        var words = core.split(separator: " ").map(String.init)
        if words.first == "go", words.dropFirst().first == "to" { words.removeFirst(2) }
        if words.first == "switch", words.dropFirst().first == "to" { words.removeFirst(2) }
        if words.first == "select" { words.removeFirst() }
        func number(_ word: String) -> Int? { Int(word) ?? numberWords[word] }
        if words.count == 2, words[0] == "tab", let n = number(words[1]), (1...9).contains(n) { return n }
        if words.count == 2, words[1] == "tab", let n = number(words[0]), (1...9).contains(n) { return n }
        return nil
    }

    /// The address spoken words name, or nil when they should be searched.
    static func siteURL(_ words: [String]) -> URL? {
        // "github dot com", "news dot ycombinator dot com"
        let joined = words.joined(separator: " ").replacingOccurrences(of: " dot ", with: ".")
        if !joined.contains(" "), joined.contains("."), let url = AddressResolver.url(from: joined) { return url }
        // A well-known site by its spoken name.
        if let address = knownSites[words.joined(separator: " ")] { return URL(string: address) }
        return nil
    }

    /// Sites people name out loud, by the words they say. Deliberately short: anything else is searched.
    static let knownSites: [String: String] = [
        "gmail": "https://mail.google.com", "google mail": "https://mail.google.com", "email": "https://mail.google.com",
        "google": "https://www.google.com", "google calendar": "https://calendar.google.com",
        "calendar": "https://calendar.google.com", "google maps": "https://maps.google.com", "maps": "https://maps.google.com",
        "google docs": "https://docs.google.com", "google drive": "https://drive.google.com", "drive": "https://drive.google.com",
        "youtube": "https://www.youtube.com", "github": "https://github.com", "reddit": "https://www.reddit.com",
        "wikipedia": "https://www.wikipedia.org", "amazon": "https://www.amazon.com", "netflix": "https://www.netflix.com",
        "spotify": "https://open.spotify.com", "twitter": "https://x.com", "x": "https://x.com",
        "facebook": "https://www.facebook.com", "instagram": "https://www.instagram.com",
        "linkedin": "https://www.linkedin.com", "hacker news": "https://news.ycombinator.com",
        "outlook": "https://outlook.live.com", "notion": "https://www.notion.so", "figma": "https://www.figma.com",
        "claude": "https://claude.ai", "chatgpt": "https://chatgpt.com", "apple": "https://www.apple.com",
    ]
}
