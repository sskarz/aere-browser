//
//  CommandBarController.swift
//  Aere Browser
//
//  Command Bar (⌘T / ⌘L): a floating Scribble card in a non-activating NSPanel, attached to the browser
//  window as a child window (it moves with it and never floats over other apps). Typing produces
//  suggestions — open the address, search the web, switch to an open tab, a pinned item, a favorite or a
//  Space, or reopen a page from history (FTS5, ranked by frecency); ↑/↓ move the red cursor, Return opens,
//  Esc or clicking away dismisses without navigating.
//
//  v2: the synchronous rows (address, search, tabs, pinned, Spaces) appear on every keystroke; history is
//  queried off the main thread and merged in when it arrives. Each query carries a generation number, so a
//  slow answer for an older string is dropped instead of overwriting newer results.
//

import AppKit
import QuartzCore
import SwiftUI

struct CommandBarSuggestion: Equatable {
    enum Kind: String { case address, search, tab, pinned, favorite, space, history, command, note, askAI
        /// (AI extras) Answers about the user's own tabs and History ("which tab had the flight booking"); the raw value is
        /// the row's accessibility help.
        case tabAnswer = "answer.tab", historyAnswer = "answer.history"
        /// (Apps 2026-12-10) A search engine's suggestion for the typed text (Features/SearchSuggestions/).
        case searchSuggestion
        /// (Project Spaces, step 2) "@codex fix the tests": start an agent thread with that task.
        case agentThread = "agent.thread"
        /// (Agents redesign PR 3) A project of the window's profile: opens its page on the Agents side.
        case project
        /// (Agent experience PR C) An artifact by its title or id ("a4").
        case artifact
        /// (Sync) A page open on another of the person's devices.
        case elsewhere
    }
    enum Action: Equatable {
        case open(URL)
        /// Select a sidebar item (Today tab, pinned tab or favorite) — waking it if it is unloaded.
        case switchTab(UUID)
        case switchSpace(UUID)
        /// (M6) Open one of the app's editors.
        case command(AppCommand)
        /// (M13b) Turn the bar into "Search <site>" (the "Press Tab" row for a typed site-search keyword).
        case siteSearch(UUID)
        /// (M16d) "Ask <provider>": open the provider's page in a new tab with the question (never the first row).
        case askAI(AskAIDestination)
        /// (Agent experience PR C) An artifact's tab; `beside` (⌥Return): beside the chat.
        case openArtifact(UUID, beside: Bool)
        /// (Project Spaces, step 2) Start a thread with this agent; `task` is its first message (empty: just open it).
        case startThread(AgentPaneAgentKind, task: String)
        /// (Tips from Cue) "how do I split the screen": Cue's card points at the real thing.
        case showMove(AereMove)
        /// (Front door) Pick a folder, make it a project, and start this agent there as its first thread.
        case startThreadInNewProject(AgentPaneAgentKind, task: String)
        /// (Agents redesign PR 3) Open a project's page.
        case openProject(UUID)
        /// (Agent experience PR B) "Delete project" then a project: its delete sheet.
        case deleteProject(UUID)
    }

    let kind: Kind
    let title: String
    let subtitle: String
    let action: Action
    /// (M9) The page the row stands for (its site icon is shown when known).
    var pageURL: URL? = nil
    /// (M16d) A history row found by meaning (the history index), not by the FTS text match.
    var isMeaningMatch = false
    /// (PR 3) A project row's stamp or picture.
    var projectIcon: ProjectIcon? = nil

    /// A sidebar item the bar can switch to.
    struct Entry {
        enum Kind { case tab, pinned, favorite }
        let id: UUID
        let kind: Kind
        let title: String
        let url: URL?
        /// The Space a tab or pinned item lives in when it isn't the window's current one (choosing it switches
        /// Space first). Nil for the current Space and for favorites.
        var spaceName: String? = nil
    }

    static let maxRows = 9
    /// How many pages found by meaning the bar asks for: more than the 3 it shows, as most are dropped (`sharesSubject`).
    static let meaningFetchLimit = 30
    /// (Project Spaces, step 2) A project's page is in front ("New thread" instead of "New chat"). Set by the bar
    /// before it asks for rows.
    static var agentThreadsInProject = false
    /// (PR 3) The window profile's projects: a name match offers "Open project", and "project" lists them.
    static var projects: [(id: UUID, name: String, icon: ProjectIcon)] = []

    /// Suggestions for `text`, in this order: app commands the text names (M6), open the address (or the visited site the
    /// text starts), search the web, Ask AI, commands the text only mentions, a question's answers from the user's own tabs
    /// and History, open tabs, pinned items and favorites, Spaces, the search engine's suggestions, then notes and history
    /// ranked by frecency (cleaned by `HistorySuggestions`; history the bar already offers as a tab or pinned item is
    /// dropped). (Owner, 2026-12-21) What was typed as a search is searched first: only a command's name, an address or the
    /// start of a visited site sits above the search. Empty input lists the open tabs.
    static func suggestions(for text: String, entries: [Entry], spaces: [(id: UUID, name: String)],
                            history: [HistoryHit], searchTemplate: String,
                            commands: [AppCommand] = [], siteSearches: [SiteSearchEngine] = [],
                            notes: [NoteHit] = [], askDestination: AskAIDestination? = nil,
                            meaning: [HistoryHit] = [], answers: TabsHistoryAnswers? = nil,
                            webSuggestions: [String] = [], agentsAvailable: Bool = true,
                            openedName: URL? = nil, moves: [AereMove] = [],
                            elsewhere: [(device: String, tab: SyncTab)] = []) -> [CommandBarSuggestion] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // (Project Spaces, step 2) "@agent …" starts an agent thread: only those rows. (Play-test 2026-12-12) Not while
        // agents are off or in a private window, where those rows can only say so: "@github" + Return searches, and the
        // agent rows wait under the search row.
        let agentRows = AgentThreadCommand.rows(for: query, inProject: agentThreadsInProject)
        if let agentRows, agentsAvailable { return agentRows }
        // (Play-test, beta 25) "@cluade fix it": the agent it was most likely meant for shows right under the search.
        let near = agentRows ?? AgentThreadCommand.nearRows(for: query, inProject: agentThreadsInProject)
        if query.isEmpty {
            return entries.filter { $0.kind == .tab && $0.spaceName == nil }.prefix(6).map {
                CommandBarSuggestion(kind: .tab, title: $0.title, subtitle: "Switch to Tab", action: .switchTab($0.id),
                                     pageURL: $0.url)
            }
        }
        var results: [CommandBarSuggestion] = []
        // App commands come first when the text starts one of their names or keywords ("air", "atc", "boo…"). A keyword
        // followed by more words ("history of rome") is a search: those commands sit under it. (M12d) Only whole words
        // count there: "printables.com" or "languagetool.org" is an address, not Print or Translate Page (#139).
        let lowered = query.lowercased()
        func startsWith(_ keyword: String) -> Bool {
            guard lowered.hasPrefix(keyword) else { return false }
            // (M12d QA, #150) A plain plural is still the word: "boosts", "translations", "easels" found their
            // commands before #139 and must keep doing so.
            var rest = lowered.dropFirst(keyword.count)
            if rest.first == "s" { rest = rest.dropFirst() }
            return rest.isEmpty || rest.first?.isWhitespace == true
        }
        // (Play-test 2026-12-12) Ranked, not in `allCases` order: "Import Passwords" ran Import from Another Browser and
        // "Capture Whole Page" ran Capture Region, because an earlier command's keyword ("import", "capture") followed by
        // more words matched first. A command whose title is the text comes first, then one with that exact keyword, then its
        // plural, then titles the text starts, then keywords it starts, then a keyword + more words; `allCases` order
        // breaks ties.
        let folded = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let mentionRank = 5
        func rank(_ command: AppCommand) -> Int? {
            let title = command.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            if title == folded { return 0 }
            if command.keywords.contains(lowered) { return 1 }
            // "captures" is Library's own keyword before it is Capture Region's "capture" + s.
            if command.keywords.contains(where: { $0 + "s" == lowered }) { return 2 }
            // (2026-12-13) The page tools' names start with everyday words ("zoom", "find", "web", "actual"): typed alone,
            // or followed by other words, those are searches. They match while typed only once the text goes past the first
            // word ("zoom i", "find o"), and never as "alias + more words".
            if AppCommand.everydayWordCommands.contains(command) {
                guard lowered.contains(where: \.isWhitespace) else { return nil }
                if title.hasPrefix(folded) { return 3 }
                if command.keywords.contains(where: { $0.hasPrefix(lowered) }) { return 4 }
                return nil
            }
            if title.hasPrefix(folded) { return 3 }
            let begun = command.keywords.filter { $0.hasPrefix(lowered) }
            // (2026-12-21) One everyday word that only opens a longer alias is a search: "the" is not Edit Space Colour
            // ("theme colour"), "some" not Report a Bug ("something went wrong"). "hist" and "clear hist" still are names.
            if begun.contains(where: { !$0.contains(" ") }) || (!begun.isEmpty && lowered.contains(" ")) { return 4 }
            if !begun.isEmpty || command.keywords.contains(where: startsWith) { return mentionRank }
            return nil
        }
        let ranked = commands.enumerated().compactMap { index, command in rank(command).map { (command, $0, index) } }
            .sorted { ($0.1, $0.2) < ($1.1, $1.2) }
        func commandRow(_ command: AppCommand) -> CommandBarSuggestion {
            CommandBarSuggestion(kind: .command, title: command.title, subtitle: "Open", action: .command(command))
        }
        // (2026-12-12) History is cleaned first (one row per page and per site + title; no "Redirecting…" pages or
        // link wrappers), and text that starts a visited site ("mess", "messenger.com") opens that site, with the
        // address the user visits it at, above the search (Firefox's origin autofill; HistorySuggestions.swift).
        let pages = HistorySuggestions.clean(history)
        var offered = Set<String>()
        // (2026-12-13) A word searched first (`deploy.sh`) opens first only when History has that exact site, never one
        // it merely starts (deploy.shop).
        let searchFirst = AddressResolver.searchFirstAddress(from: query, remember: false)
        let top = HistorySuggestions.topSite(for: query, in: pages).flatMap { top -> HistorySuggestions.TopSite? in
            guard let searchFirst else { return top }
            return HistorySuggestions.site(of: top.url) == HistorySuggestions.site(of: searchFirst) ? top : nil
        }
        // (2026-12-21) Only what the text names, or starts to name, may sit above the search: a command, or a visited site.
        // A command the text merely mentions ("canvas login") goes under it.
        let exact = ranked.filter { $0.1 <= 1 }.map { commandRow($0.0) }
        let started = ranked.filter { $0.1 > 1 && $0.1 < mentionRank }.map { commandRow($0.0) }
        // (2026-12-13) "yt cats": a site-search keyword, a space and words searches that site straight away (no Tab).
        // It goes above the commands the text matches loosely ("w" + words is not Write a Note), but below a command whose
        // exact title or exact alias is the whole text, which still runs.
        if let row = siteSearchRow(for: query, in: siteSearches) {
            results += exact + [row] + started
        } else if let top {
            var address = top.url.absoluteString
            if address.hasSuffix("/") { address.removeLast() }
            let row = CommandBarSuggestion(kind: .address, title: address, subtitle: "Open", action: .open(top.url),
                                           pageURL: top.url)
            offered.insert(HistorySuggestions.pageKey(top.url))
            // (2026-12-21) "git" opens a visited github.com, not New Feed Folder from GitHub (whose alias it starts), and so
            // does "github", an alias too: the site has that very name. Any other whole name still runs its command.
            let named = HistorySuggestions.site(of: top.url).hasPrefix(lowered + ".") && ranked.first?.1 != 0
            results += named ? [row] + exact + started : exact + [row] + started
        } else {
            results += exact + started
        }
        if top == nil, let url = AddressResolver.url(from: query) ?? openedName {
            // (Decisions 2026-12-13) `openedName`: a name searched first that this profile opened before opens first.
            results.append(CommandBarSuggestion(kind: .address, title: url.absoluteString, subtitle: "Open",
                                                action: .open(url)))
        }
        if let searchURL = AddressResolver.searchURL(for: query, template: searchTemplate) {
            let engine = searchURL.host()?.replacingOccurrences(of: "www.", with: "") ?? "the web"
            results.append(CommandBarSuggestion(kind: .search, title: query, subtitle: "Search \(engine)",
                                                action: .open(searchURL)))
        }
        // (Tips from Cue) "how do I take a screenshot": the moves that answer it, under the search as every answer is.
        results += moves.map { CommandBarSuggestion(kind: .command, title: $0.title, subtitle: "Show me", action: .showMove($0)) }
        // (2026-12-13) A word like `readme.md` or `node.js` is searched first; the address it could also be is one row
        // down. A visited site of that exact name is the top site instead (above), so it opens.
        if top == nil, openedName == nil, let address = searchFirst {
            results.append(CommandBarSuggestion(kind: .address, title: address.absoluteString, subtitle: "Open",
                                                action: .open(address)))
        }
        // (M13b) The text is exactly a site-search keyword: a row that says Tab searches that site (below the web
        // search, so Return still does what it did; Tab or choosing the row enters the mode).
        if let site = siteSearches.first(where: { $0.keyword == lowered }) {
            results.append(CommandBarSuggestion(kind: .search, title: "Search \(site.name)", subtitle: "Press Tab",
                                                action: .siteSearch(site.id)))
        }
        // (M16d) "Ask <provider>: <question>" for text that isn't an address, after the rows above it, so Return keeps doing
        // the first row's normal action. Only the typed question is ever used.
        if let ask = askDestination, !results.isEmpty, AddressResolver.url(from: query) == nil {
            results.append(CommandBarSuggestion(kind: .askAI, title: ask.question, subtitle: "Ask \(ask.providerName)",
                                                action: .askAI(ask)))
        }
        results += ranked.filter { $0.1 >= mentionRank }.map { commandRow($0.0) }
        // (2026-12-21) Leading answers go here, under everything made from the typed text itself.
        let answersStart = results.count
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        func matches(_ title: String, _ url: URL?) -> Bool {
            let haystack = (title + " " + (url?.absoluteString ?? "")).lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }

        let matching = entries.filter { matches($0.title, $0.url) }
        for entry in matching.filter({ $0.kind == .tab }).prefix(3) {
            results.append(CommandBarSuggestion(kind: .tab, title: entry.title,
                                                subtitle: entry.spaceName.map { "Switch to Tab in \($0)" } ?? "Switch to Tab",
                                                action: .switchTab(entry.id), pageURL: entry.url))
            if let url = entry.url { offered.insert(HistorySuggestions.pageKey(url)) }
        }
        for entry in matching.filter({ $0.kind != .tab }).prefix(3) {
            let favorite = entry.kind == .favorite
            let label = favorite ? "Favorite" : entry.spaceName.map { "Pinned in \($0)" } ?? "Pinned"
            results.append(CommandBarSuggestion(kind: favorite ? .favorite : .pinned, title: entry.title,
                                                subtitle: label, action: .switchTab(entry.id), pageURL: entry.url))
            if let url = entry.url { offered.insert(HistorySuggestions.pageKey(url)) }
        }
        // (Sync) What isn't open or pinned here, but on another device.
        let here = elsewhere.isEmpty ? [] : Set(entries.compactMap(\.url).map(HistorySuggestions.pageKey))
        var far: [CommandBarSuggestion] = []
        for (device, tab) in elsewhere where far.count < 2 && matches(tab.title, tab.url) {
            let page = HistorySuggestions.pageKey(tab.url)
            guard !here.contains(page), offered.insert(page).inserted else { continue }
            far.append(CommandBarSuggestion(kind: .elsewhere, title: tab.shownTitle, subtitle: "On \(device)", action: .open(tab.url), pageURL: tab.url))
        }
        results += far
        // (PR 3) Projects whose name matches, and "project" / "projects" lists them (a name match still comes first).
        let asksForProjects = ["project", "projects"].contains { $0.hasPrefix(lowered) && lowered.count >= 4 }
        var projectRows = projects.filter { matches($0.name, nil) }.prefix(2).map { $0 }
        if asksForProjects {
            for project in projects where !projectRows.contains(where: { $0.id == project.id }) {
                guard projectRows.count < 4 else { break }
                projectRows.append(project)
            }
        }
        // (Agent experience PR B) "delete project" (or "delete" and a project's name): a row per project for its sheet.
        let deleteWords = ["delete project", "delete projects"]
        if lowered.hasPrefix("delete "), lowered.count >= 8 {
            let rest = String(lowered.dropFirst("delete ".count)).trimmingCharacters(in: .whitespaces)
            let asksForAll = deleteWords.contains { $0.hasPrefix(lowered) || lowered.hasPrefix($0) }
            let named = rest.hasPrefix("project") ? String(rest.dropFirst("project".count)).trimmingCharacters(in: .whitespaces) : rest
            let hits = projects.filter { project in
                asksForAll && named.isEmpty || (!named.isEmpty && project.name.lowercased().contains(named))
            }
            for project in hits.prefix(4) {
                results.append(CommandBarSuggestion(kind: .project, title: project.name, subtitle: "Delete project…",
                                                    action: .deleteProject(project.id), projectIcon: project.icon))
            }
        }
        for project in projectRows {
            results.append(CommandBarSuggestion(kind: .project, title: project.name, subtitle: "Open project",
                                                action: .openProject(project.id), projectIcon: project.icon))
        }
        for space in spaces.filter({ matches($0.name, nil) }).prefix(2) {
            results.append(CommandBarSuggestion(kind: .space, title: space.name, subtitle: "Switch to Space",
                                                action: .switchSpace(space.id)))
        }
        // (M14) Notes whose title or text matches (full-text, best match first): choosing one opens it.
        for hit in notes.prefix(3) {
            results.append(CommandBarSuggestion(kind: .note, title: hit.title.isEmpty ? NoteDocument.untitled : hit.title,
                                                subtitle: hit.snippet.isEmpty ? "Note" : "Note · \(hit.snippet)",
                                                action: .switchTab(hit.id)))
        }
        for hit in pages where !offered.contains(HistorySuggestions.pageKey(hit.url)) {
            guard results.count < maxRows + maxWebSuggestionRows else { break }
            offered.insert(HistorySuggestions.pageKey(hit.url))
            let title = hit.title.isEmpty ? (hit.url.host() ?? hit.url.absoluteString) : hit.title
            results.append(CommandBarSuggestion(kind: .history, title: title,
                                                subtitle: hit.url.host() ?? "History", action: .open(hit.url),
                                                pageURL: hit.url))
        }
        // (M16d) Up to 3 pages found by meaning, under the text matches (only when text matching found fewer than 3).
        // (2026-12-21) Only pages that also share a word of the subject: by the score alone, "do i need to pay for …" listed
        // old searches about something else.
        if pages.count < 3 {
            let related = meaning.filter {
                !offered.contains(HistorySuggestions.pageKey($0.url)) && !HistorySuggestions.isPassThrough($0)
                    && MeaningMatch.sharesSubject(query, title: $0.title, url: $0.url)
            }
            for hit in related.prefix(3) {
                guard results.count < maxRows + maxWebSuggestionRows else { break }
                offered.insert(HistorySuggestions.pageKey(hit.url))
                let title = hit.title.isEmpty ? (hit.url.host() ?? hit.url.absoluteString) : hit.title
                var row = CommandBarSuggestion(kind: .history, title: title,
                                               subtitle: (hit.url.host() ?? "History") + " · by meaning",
                                               action: .open(hit.url), pageURL: hit.url)
                row.isMeaningMatch = true
                results.append(row)
            }
        }
        // (AI extras) Answers about the user's own tabs / History: right under the search and Ask rows for a clear question
        // with a confident answer, else just above the history rows. (Owner, 2026-12-21) Never above the search: "do i need
        // to pay for …" has a question's shape too, and one shared word with an open tab made Return open that tab. A row
        // the bar already shows (same tab, same page) is not shown twice.
        if let answers, !answers.rows.isEmpty, siteSearches.allSatisfy({ $0.keyword != lowered }),
           siteSearchRow(for: query, in: siteSearches) == nil {
            let ids = Set(answers.rows.compactMap { row -> UUID? in
                if case .switchTab(let id) = row.action { return id }
                return nil
            })
            let urls = Set(answers.rows.compactMap { $0.pageURL.map(Self.key) })
            func same(_ row: CommandBarSuggestion) -> Bool {
                if case .switchTab(let id) = row.action, ids.contains(id) { return true }
                return row.pageURL.map { urls.contains(Self.key($0)) } ?? false
            }
            let shown: Set<String> = Set(results.compactMap { $0.pageURL.map(Self.key) })
            if answers.leads {
                results.removeAll { [.tab, .pinned, .favorite, .history].contains($0.kind) && same($0) }
                results.insert(contentsOf: answers.rows, at: answersStart)
            } else {
                let shownIDs = Set(results.compactMap { row -> UUID? in
                    if case .switchTab(let id) = row.action { return id }
                    return nil
                })
                // A page already offered as a tab / pinned item / favorite is not offered again; a page that is only a plain
                // history row is replaced by the answer (which knows the visit time the question asked for).
                let historyKeys = Set(results.filter { $0.kind == .history }.compactMap { $0.pageURL.map(Self.key) })
                let fresh = answers.rows.filter { row in
                    if case .switchTab(let id) = row.action, shownIDs.contains(id) { return false }
                    guard let url = row.pageURL.map(Self.key) else { return true }
                    return !shown.contains(url) || historyKeys.contains(url)
                }
                let replaced = Set(fresh.compactMap { $0.pageURL.map(Self.key) })
                results.removeAll { $0.kind == .history && ($0.pageURL.map { replaced.contains(Self.key($0)) } ?? false) }
                let at = results.firstIndex { $0.kind == .history } ?? results.count
                results.insert(contentsOf: fresh, at: at)
            }
        }
        // (2026-12-12) The search engine's suggestions go right after the rows for what is open (tabs, pinned items,
        // Spaces) and before notes and History, as in Firefox's address bar ("search suggestions first"). They share
        // what is left of the card 2:1 with History (Firefox's flex), and take it all when there is no History.
        let web = webSuggestionRows(webSuggestions, query: query, template: searchTemplate, shown: results)
        let leadingAnswers = answers?.leads ?? false
        let tailStart = results.firstIndex { row in
            [.note, .history].contains(row.kind) || (!leadingAnswers && [.tabAnswer, .historyAnswer].contains(row.kind))
        } ?? results.count
        // (Play-test 2026-12-12) Commands never push the address, the web search or a matching open tab off the card
        // (text matching nine commands used to show only commands): the lowest-ranked command rows give way first.
        // (Review) Counted by position: whatever sits between (Ask AI, leading answers) also needs its slot.
        var lead = Array(results[..<tailStart])
        while lead.count > maxRows,
              let lastKept = lead.lastIndex(where: { [.address, .search, .tab].contains($0.kind) }), lastKept >= maxRows,
              let cut = lead[..<lastKept].lastIndex(where: { $0.kind == .command }) {
            lead.remove(at: cut)
        }
        let head = Array(lead.prefix(maxRows))
        let tail = Array(results[tailStart...])
        let room = maxRows - head.count
        // The near row goes second: Return still does what it did (the search), the row shows what was meant.
        func withNear(_ rows: [CommandBarSuggestion]) -> [CommandBarSuggestion] {
            guard !near.isEmpty else { return rows }
            return Array((Array(rows.prefix(1)) + near + Array(rows.dropFirst())).prefix(maxRows))
        }
        guard !web.isEmpty, room > 0 else { return withNear(Array((head + tail).prefix(maxRows))) }
        let tailShare = min(tail.count, max(1, room / 3))  // (Review) History keeps a row even when little room is left
        // (Review) Never leave the card short: suggestions fill whatever History can't.
        let webCount = min(web.count, max(room - tail.count,
                                          tail.isEmpty ? room : min(maxWebSuggestionRows, room - tailShare)))
        return withNear(head + web.prefix(webCount) + tail.prefix(room - webCount))
    }

    /// (2026-12-13) "keyword words" for a site-search keyword: "Search <site> for <words>", which opens that site's search.
    /// Nil unless the first word is exactly a keyword and something follows it.
    static func siteSearchRow(for query: String, in siteSearches: [SiteSearchEngine]) -> CommandBarSuggestion? {
        guard let space = query.firstIndex(where: \.isWhitespace) else { return nil }
        let keyword = query[..<space].lowercased()
        let words = query[space...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, let site = siteSearches.first(where: { $0.keyword == keyword }),
              let url = site.url(for: words) else { return nil }
        return CommandBarSuggestion(kind: .search, title: "Search \(site.name) for \(words)", subtitle: site.name,
                                    action: .open(url), pageURL: url)
    }

    /// Most rows the search engine's suggestions take while History has enough rows to fill the rest of the card.
    static let maxWebSuggestionRows = 4

    /// (Apps 2026-12-10) One "search for this" row per suggestion not already on the card.
    private static func webSuggestionRows(_ suggestions: [String], query: String, template: String,
                                          shown: [CommandBarSuggestion]) -> [CommandBarSuggestion] {
        guard !suggestions.isEmpty else { return [] }
        var seen = Set(shown.map { $0.title.lowercased() })
        seen.insert(query.lowercased())
        var rows: [CommandBarSuggestion] = []
        for text in suggestions where !seen.contains(text.lowercased()) {
            guard let url = AddressResolver.searchURL(for: text, template: template) else { continue }
            seen.insert(text.lowercased())
            let engine = url.host()?.replacingOccurrences(of: "www.", with: "") ?? "the web"
            rows.append(CommandBarSuggestion(kind: .searchSuggestion, title: text, subtitle: "Search \(engine)",
                                             action: .open(url)))
        }
        return rows
    }

    /// URLs compared without fragment / trailing slash (also the tabs & history answers' dedupe key).
    nonisolated static func key(_ url: URL) -> String { HistorySuggestions.key(url) }
}

/// (M6) Editors the Command Bar can open by name.
enum AppCommand: String, CaseIterable, Equatable {
    case airTraffic
    case contentBlocking
    case boosts
    case touchUps
    case extensions
    case newEasel
    /// (M14) A new Note in this Space (not offered in incognito windows).
    case newNote
    /// (M16b) Groups the Today tabs into folders with the on-device model.
    case tidyTabs
    /// (AI extras) Shortens the titles of this Space's tabs with rules and the on-device model.
    case tidyTabTitles
    case clipToEasel
    case importBrowserData
    case replayOnboarding
    case spaceColor
    /// (M12a)
    case showHistory
    case clearBrowsingData
    /// (M12b)
    case printPage
    case exportPDF
    case savePageAs
    /// (M12c)
    case passwords
    /// (M12d) Translates the page, or shows the original when it is translated.
    case translatePage
    /// (M12f) Saved addresses (add, edit, delete).
    case addresses
    /// (M13a) The selected pinned tab goes back to its pinned URL.
    case backToPinnedURL
    /// (M13a) Mutes or unmutes the selected tab.
    case muteTab
    /// Puts the sidebar back to its default width.
    case resetSidebarWidth
    /// (M13a) Moves the sidebar to the other side of the window.
    case sidebarSide
    /// (M13b) Copies the page's URL (⇧⌘C).
    case copyURL
    /// (M14 Capture) A picture of a region of the page (⇧⌘2), of the whole page, and a region sent straight to the
    /// clipboard / an Easel.
    case captureRegion
    case captureWholePage
    case captureToClipboard
    case captureToEasel
    /// (M15a) The Split View's layout: side by side, stacked, grid.
    case splitSideBySide
    case splitStacked
    case splitGrid
    /// (M16c) A short summary of the page, on this Mac (⌥⌘S; needs Settings ▸ AI).
    case summarisePage
    /// Release updates (Sparkle); disabled while the updater is inert.
    case checkForUpdates
    /// (Report Bug 2026-12-19) The person's own bug report (Help ▸ Report a Bug…).
    case reportBug
    /// (Learn Aere) Every move in one place, and the five of the first minute (Help has both).
    case learnAere
    case fiveMoves
    /// (2026-12-10) Dev builds only: plays the update card with a pretend update.
    case previewUpdateCard
    /// (M14) Live Folders: a pinned folder filled from an RSS / Atom feed.
    case newLiveFolder
    /// (2026-12-10) A Live Folder of a GitHub repository's pull requests.
    case newGitHubLiveFolder
    /// (M14) A Live Folder from the feed the selected page advertises (offered only when it advertises one).
    case makeLiveFolder
    case refreshLiveFolders
    case markLiveFoldersRead
    /// (M14 Library) Downloads, Easels, Notes, Captures and Spaces in one card (⇧⌘L).
    case showLibrary
    /// (Separate profiles) A new profile with its own first Space (not offered in incognito windows).
    case newProfile
    /// (Managing things) The Space in front, as on its dot's right-click menu.
    case newSpace
    case editSpace
    case deleteSpace
    case goToSidebar
    /// (2026-12-13 footer redesign) The footer lost its Archived Tabs button and profile pill, and Downloads shows only
    /// while something downloads: each is a command too (and in the + menu).
    case showDownloads
    case showArchivedTabs
    /// (Managing things) Places in the Library, as Downloads is.
    case showReadingList
    case showAllHighlights
    case switchProfile
    /// (2026-12-10) A copy of the selected tab with its back / forward history, right after it.
    case duplicateTab
    /// (2026-12-10) Share the current Space as a web page, Markdown or a list of links (not offered in incognito windows).
    case shareSpace
    /// (2026-12-10) Add a Space from a file shared by Aere (not offered in incognito windows).
    case openSharedSpace
    /// (2026-12-10) Developer mode on or off for the page's site (the pill's quick actions and full address).
    case developerMode
    /// (2026-12-10 privacy) The selected page's site shown dark on or off (View menu has the same item).
    case darkAppearance
    // (Apps 2026-12-10) web apps: the page as an app in its own window with a Dock launcher; the profile's apps.
    case addToDock
    case manageWebApps
    // (Apps 2026-12-10) Private window lock: covers every incognito window until Touch ID or the password unlocks it.
    case lockPrivateWindows
    /// (Decisions 2026-12-13) File ▸ New Private Window (⇧⌘N); "incognito" still finds it.
    case newPrivateWindow
    // (Round 2 2026-12-10) security: the 30-day tracker report; passwords from a CSV file; breach / reuse / weak check.
    case privacyReport
    // (M18 Phase 5) Show / hide the Agent pane (⇧⌘A).
    case agentPane
    /// (Project Spaces, Front door) A new project Space from a folder; the current Space made a project.
    case newProject
    case importPasswords
    case checkPasswords
    // (Round 2 2026-12-10) reading: read the page aloud; save it for later; highlights on the page in front.
    case listenToPage
    case addToReadingList
    case showHighlights
    case highlightSelection
    // (2026-12-13) The page tools that had only a shortcut: they run what the key runs (BrowserShortcut).
    case reader
    case findOnPage
    case zoomIn
    case zoomOut
    case actualSize
    case webInspector

    /// (2026-12-13) Page tools with a shortcut and no menu item: offered only while a web page is in front (Reader only
    /// when the page has an article), never in the Tools menu.
    static let pageToolCommands: [AppCommand] = [.reader, .findOnPage, .zoomIn, .zoomOut, .actualSize, .webInspector]
    /// Commands whose names start with everyday words ("find", "learn", "help"): with other words after them those are
    /// searches ("learn spanish", "help desk jobs").
    static let everydayWordCommands: [AppCommand] = pageToolCommands + [.learnAere, .fiveMoves]

    /// The key the command runs the same way as.
    var pageToolShortcut: BrowserShortcut? {
        switch self {
        case .reader: .reader
        case .findOnPage: .find
        case .zoomIn: .zoomIn
        case .zoomOut: .zoomOut
        case .actualSize: .zoomReset
        case .webInspector: .toggleInspector
        default: nil
        }
    }

    /// (M12b) Commands about the page itself (File and View menus; also offered in incognito windows). (M12d)
    /// Translate Page translates on this Mac and records nothing, so incognito windows offer it too.
    static let pageCommands: [AppCommand] = [.printPage, .exportPDF, .savePageAs, .translatePage, .copyURL, .summarisePage, .captureRegion,
                                             .captureWholePage, .captureToClipboard, .listenToPage, .showHighlights,
                                             .highlightSelection]

    /// (M13a) Commands about the window and its tabs (View menu; also offered in incognito windows, as they record
    /// no browsing).
    static let windowCommands: [AppCommand] = [.backToPinnedURL, .muteTab, .sidebarSide, .resetSidebarWidth, .splitSideBySide,
                                               .splitStacked, .splitGrid, .duplicateTab, .developerMode, .darkAppearance]

    /// (Easel canvas round) Commands that act on the page of the selected tab: with an Easel or a note (M14) selected
    /// they are not offered, and running one does nothing. (2026-12-14) Capturing a region isn't one: it works
    /// everywhere in the window, so `.captureRegion` is left out.
    static let selectedPageCommands: [AppCommand] = [.clipToEasel, .boosts, .printPage, .exportPDF, .savePageAs, .translatePage, .copyURL, .summarisePage,
                                                    .captureWholePage,
                                                    .backToPinnedURL, .muteTab, .splitSideBySide, .splitStacked, .splitGrid, .duplicateTab, .developerMode, .darkAppearance,
                                                    .addToDock, .listenToPage, .addToReadingList, .showHighlights, .highlightSelection]

    /// The commands the Tools menu lists (History and the page commands have their own menus).
    static var toolsMenuCommands: [AppCommand] {
        allCases.filter {
            ![.showHistory, .clearBrowsingData, .checkForUpdates, .reportBug, .learnAere, .fiveMoves, .previewUpdateCard, .showLibrary, .tidyTabs, .addToDock, .lockPrivateWindows,
              .addToReadingList, .newProject, .newPrivateWindow, .goToSidebar].contains($0) && !pageCommands.contains($0) && !windowCommands.contains($0)
                && !captureMenuCommands.contains($0) && !pageToolCommands.contains($0)
        }
    }

    /// (M14 Capture) The File menu's capture group.
    static let captureMenuCommands: [AppCommand] = [.captureRegion, .captureWholePage, .captureToClipboard, .captureToEasel]

    /// The Tools menu title. (M12c) Passwords is "Saved Passwords…": macOS adds its own Edit ▸ AutoFill ▸
    /// Passwords… (which opens the system Passwords app), and two "Passwords…" items would be ambiguous.
    var menuTitle: String {
        if Self.captureMenuCommands.contains(self) { return title }  // (M14) not dialogs: no ellipsis
        switch self {
        case .passwords: return "Saved Passwords…"
        case .showLibrary: return "Library"
        case .showDownloads, .showArchivedTabs, .showReadingList, .showAllHighlights: return title  // (2026-12-13) open a card, like Library
        case .tidyTabs: return title
        case .tidyTabTitles: return title
        case .duplicateTab, .developerMode, .darkAppearance: return title
        case .lockPrivateWindows: return title  // (Apps 2026-12-10) acts at once: no ellipsis
        case .checkPasswords: return title  // (Round 2) opens Passwords and starts the check at once
        case .makeLiveFolder, .refreshLiveFolders, .markLiveFoldersRead: return title
        default: return "\(title)…"
        }
    }

    var title: String {
        switch self {
        case .airTraffic: "Flight Paths"
        case .contentBlocking: "Content Blocking"
        case .boosts: "Touch Up This Site"
        case .touchUps: "Manage Touch-ups"
        case .extensions: "Extensions"
        case .newEasel: "New Sketchbook"
        case .newNote: "New Note"
        case .tidyTabs: "Group Today Tabs"
        case .tidyTabTitles: "Shorten Tab Titles"
        case .clipToEasel: "Clip to Sketchbook"
        case .importBrowserData: "Import from Another Browser"
        case .replayOnboarding: "Replay Onboarding"
        case .spaceColor: "Edit Space Colour"
        case .showHistory: "Show History"
        case .clearBrowsingData: "Clear Browsing Data"
        case .printPage: "Print"
        case .exportPDF: "Export as PDF"
        case .savePageAs: "Save Page As"
        case .passwords: "Passwords"
        case .translatePage: "Translate Page"
        case .addresses: "Addresses"
        case .backToPinnedURL: "Back to Pinned URL"
        case .muteTab: "Mute or Unmute Tab"
        case .resetSidebarWidth: "Reset Sidebar Width"
        case .sidebarSide: "Move Sidebar to the Other Side"
        case .copyURL: "Copy URL"
        case .summarisePage: "Summarise Page"
        case .captureRegion: "Capture Region"
        case .captureWholePage: "Capture Whole Page"
        case .captureToClipboard: "Capture Region to Clipboard"
        case .captureToEasel: "Capture Region to Sketchbook"
        case .splitSideBySide: "Split Side by Side"
        case .splitStacked: "Split Stacked"
        case .splitGrid: "Split Grid"
        case .checkForUpdates: "Check for Updates"
        case .reportBug: "Report a Bug"
        case .learnAere: "Learn Aere"
        case .fiveMoves: "Five Quick Moves"
        case .previewUpdateCard: "Preview Update Card"
        case .newLiveFolder: "New Feed Folder"
        case .newGitHubLiveFolder: "New Feed Folder from GitHub"
        case .makeLiveFolder: "Make Feed Folder from This Page"
        case .refreshLiveFolders: "Refresh Feed Folders"
        case .markLiveFoldersRead: "Mark All Feed Folder Items Read"
        case .showLibrary: "Library"
        case .newProfile: "New Profile"
        case .newSpace: "New Space"
        case .editSpace: "Edit Space"
        case .deleteSpace: "Delete Space"
        case .goToSidebar: "Go to Sidebar"
        case .showDownloads: "Downloads"
        case .showArchivedTabs: "Archived Tabs"
        case .showReadingList: "Reading List"
        case .showAllHighlights: "All Highlights"
        case .switchProfile: "Switch Profile"
        case .duplicateTab: "Duplicate Tab"
        case .shareSpace: "Share Space"
        case .openSharedSpace: "Open Shared Space"
        case .developerMode: "Developer Mode for This Site"
        case .darkAppearance: "Dark Appearance for This Site"
        // (Apps 2026-12-10) web apps
        case .addToDock: "Add to Dock"
        case .manageWebApps: "Manage Web Apps"
        case .lockPrivateWindows: "Lock Private Windows"  // (Apps 2026-12-10)
        case .newPrivateWindow: "New Private Window"
        case .privacyReport: "Privacy Report"
        case .agentPane: "Agent Pane"
        case .newProject: "New Project"
        case .importPasswords: "Import Passwords"
        case .checkPasswords: "Check Passwords"
        case .listenToPage: "Listen to Page"
        case .addToReadingList: "Add to Reading List"
        case .showHighlights: "Show Highlights"
        case .highlightSelection: "Highlight Selection"
        case .reader: "Reader"
        case .findOnPage: "Find on Page"
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        case .actualSize: "Actual Size"
        case .webInspector: "Web Inspector"
        }
    }

    /// Lower-case words a query may start (a query that starts with one also matches: "air traffic"). The title, lower-cased,
    /// comes first, so every title is found by what it says; a renamed feature keeps its old name as an alias.
    var keywords: [String] {
        switch self {
        case .airTraffic: ["flight paths", "flight path", "air traffic control", "atc", "traffic", "routing rules", "links from other apps"]
        case .contentBlocking: ["content blocking", "blocker", "block ads", "ad blocker", "trackers"]
        case .boosts: ["touch up this site", "touch up", "touch-up", "boost", "boost this site", "zap", "custom css"]
        case .touchUps: ["manage touch-ups", "manage touch ups", "touch-ups", "touch ups", "touchups", "all touch-ups"]
        case .extensions: ["extensions", "add-ons", "addons", "plugins", "load extension"]
        case .newEasel: ["new sketchbook", "sketchbook", "new easel", "easel", "canvas", "whiteboard"]
        case .newNote: ["new note", "note", "notes", "write", "notepad", "jot"]
        case .tidyTabs: ["group today tabs", "group tabs", "tidy today tabs", "tidy tabs", "tidy", "sort tabs", "organize tabs", "organise tabs", "clean up tabs", "declutter"]
        case .tidyTabTitles: ["shorten tab titles", "shorten titles", "tidy tab titles", "tidy titles", "clean tab titles", "clean titles"]
        case .clipToEasel: ["clip to sketchbook", "clip to easel", "clip", "sketchbook clip", "easel clip"]
        case .importBrowserData: ["import from another browser", "import bookmarks", "import history", "import"]
        case .replayOnboarding: ["replay onboarding", "onboarding", "getting started"]
        case .spaceColor: ["edit space colour", "edit space color", "space colour", "space color", "theme colour",
                           "theme color", "colour wheel", "color wheel", "edit theme"]
        case .showHistory: ["show history", "history", "browsing history", "recently visited", "show all history"]
        case .clearBrowsingData: ["clear browsing data", "clear history", "clear data", "clear cookies", "clear cache",
                                  "delete history", "erase history", "forget history"]
        case .printPage: ["print", "print page", "print this page", "printer"]
        case .exportPDF: ["export as pdf", "save as pdf", "pdf", "export pdf", "export page", "make pdf"]
        case .savePageAs: ["save page as", "save page", "save as", "web archive", "webarchive", "download page",
                           "save this page"]
        case .passwords: ["passwords", "logins", "saved passwords", "keychain", "password manager", "show passwords"]
        case .translatePage: ["translate page", "translate", "translation", "translate this page", "language",
                              "show original"]
        case .addresses: ["addresses", "saved addresses", "address book", "shipping address", "billing address",
                          "autofill", "edit addresses"]
        case .backToPinnedURL: ["back to pinned url", "pinned url", "reset pinned tab", "pinned home", "go to pinned url"]
        case .muteTab: ["mute or unmute tab", "mute tab", "unmute tab", "mute", "unmute", "silence tab", "mute this tab"]
        case .resetSidebarWidth: ["reset sidebar width", "sidebar width", "default sidebar width", "reset sidebar size",
                                  "sidebar size", "resize sidebar"]
        case .sidebarSide: ["move sidebar to the other side", "sidebar on the right", "sidebar on the left", "right sidebar", "left sidebar",
                            "move sidebar", "switch sidebar side"]
        case .copyURL: ["copy url", "copy link", "copy address", "copy page url", "copy page link"]
        case .summarisePage: ["summarise page", "summarize page", "summarise", "summarize", "summary", "tl;dr", "tldr",
                              "summarise this page", "summarize this page", "sum up"]
        case .captureRegion: ["capture region", "capture", "screenshot", "screen shot", "snip", "capture area", "capture selection"]
        case .captureWholePage: ["capture whole page", "capture page", "full page screenshot", "whole page screenshot",
                                 "capture full page", "screenshot page"]
        case .captureToClipboard: ["capture region to clipboard", "capture to clipboard", "screenshot to clipboard",
                                   "copy screenshot"]
        case .captureToEasel: ["capture region to sketchbook", "capture to sketchbook", "screenshot to sketchbook",
                                "capture region to easel", "capture to easel", "screenshot to easel"]
        case .splitSideBySide: ["split side by side", "side by side", "split horizontally", "horizontal split",
                                "split layout", "split columns"]
        case .splitStacked: ["split stacked", "stacked split", "split vertically", "vertical split", "stack panes",
                             "split layout", "split rows"]
        case .checkForUpdates: ["check for updates", "updates", "update", "software update", "new version", "update aere"]
        case .reportBug: ["report a bug", "report bug", "bug report", "file a bug", "report a problem", "send feedback",
                          "aere crashed", "something went wrong"]
        case .learnAere: ["learn aere", "help", "tutorial", "tips", "what can aere do", "keyboard shortcuts", "learn"]
        case .fiveMoves: ["five quick moves", "quick moves", "walkthrough"]
        case .previewUpdateCard: ["preview update card", "update card", "preview update"]
        case .newLiveFolder: ["new feed folder", "feed folder", "new live folder", "live folder", "rss", "atom", "feed", "subscribe", "rss feed"]
        case .newGitHubLiveFolder: ["new feed folder from github", "feed folder github", "github feed folder", "new live folder from github", "github", "pull requests", "prs", "live folder github", "github live folder"]
        case .makeLiveFolder: ["make feed folder from this page", "feed folder from page", "make live folder from this page", "live folder from page", "subscribe to this page", "follow this site",
                               "rss", "feed"]
        case .refreshLiveFolders: ["refresh feed folders", "refresh live folders", "refresh feeds", "update feeds", "refresh rss", "reload feeds"]
        case .markLiveFoldersRead: ["mark all feed folder items read", "mark all live folder items read", "mark feeds read", "mark all read", "read all feeds"]
        case .showLibrary: ["library", "show library", "open library", "downloads", "captures", "screenshots", "my sketchbooks", "my easels", "my notes"]
        // (2026-12-13) A bare "profile" now switches (the footer's pill is gone); making one says "new".
        case .newSpace: ["new space", "add space", "create space", "make a space"]
        case .editSpace: ["edit space", "rename space", "space name", "space icon", "change space"]
        case .deleteSpace: ["delete space", "remove space"]
        case .goToSidebar: ["go to sidebar", "sidebar", "focus sidebar"]
        case .newProfile: ["new profile", "add profile", "create profile", "separate profile"]
        case .showDownloads: ["downloads", "show downloads", "downloaded files", "download list", "my downloads"]
        case .showArchivedTabs: ["archived tabs", "archive", "show archive", "closed tabs", "old tabs", "tab archive"]
        // (No alias that starts with "page": that word is a search, or the name of an open tab.)
        case .showReadingList: ["reading list", "show reading list", "my reading list", "saved pages"]
        case .showAllHighlights: ["all highlights", "my highlights", "show all highlights", "highlighted text"]
        case .switchProfile: ["switch profile", "change profile", "profiles", "profile", "other profile", "manage profiles"]
        case .duplicateTab: ["duplicate tab", "duplicate", "copy tab", "clone tab", "duplicate this tab"]
        case .shareSpace: ["share space", "share this space", "export space", "export this space", "share tabs", "send space"]
        case .developerMode: ["developer mode", "developer mode for this site", "dev mode", "dev tab", "dev tools"]
        case .darkAppearance: ["dark appearance for this site", "dark", "dark mode", "night", "invert", "appearance"]
        case .lockPrivateWindows: ["lock private windows", "lock private", "lock incognito", "lock incognito windows",
                                   "lock private browsing", "touch id"]  // (Apps 2026-12-10)
        case .newPrivateWindow: ["new private window", "private window", "private browsing", "new incognito window",
                                 "incognito window", "incognito", "private mode"]
        case .openSharedSpace: ["open shared space", "import shared space", "add shared space", "import space", "open space file"]
        case .splitGrid: ["split grid", "grid split", "grid layout", "split layout", "split in four", "four panes"]
        // (Apps 2026-12-10) web apps
        case .addToDock: ["add to dock", "web app", "make web app", "install app", "install as app", "dock"]
        case .manageWebApps: ["manage web apps", "web apps", "dock apps", "installed apps"]
        // (Round 2 2026-12-10)
        case .privacyReport: ["privacy report", "tracker report", "trackers blocked", "blocked trackers"]
        case .agentPane: ["agent pane", "agent", "agents", "chat with an agent", "ask an agent", "coding agent"]
        case .newProject: ["new project", "project", "projects", "project from a folder", "open folder as project", "add project",
                           "create project", "project space", "new project space"]
        case .importPasswords: ["import passwords", "import passwords from csv", "csv passwords", "passwords from csv"]
        case .checkPasswords: ["check passwords", "password check", "compromised passwords", "breached passwords",
                               "reused passwords", "weak passwords"]
        case .listenToPage: ["listen to page", "listen", "read aloud", "read page aloud", "text to speech", "speak page"]
        case .addToReadingList: ["add to reading list", "read later", "save for later"]
        case .showHighlights: ["show highlights", "highlights"]
        case .highlightSelection: ["highlight selection", "highlight text", "mark text"]
        // (2026-12-13) No bare everyday word that also starts searches ("find", "zoom", "console", "inspector"); and the
        // page tools never match as "alias + more words" or by a single unfinished word (see `rank`), so "zoom",
        // "find flights" and "100% cotton" stay searches while "zoom i" or "find o" already find the command.
        case .reader: ["reader mode", "reader view", "reading mode", "reading view", "article view"]
        case .findOnPage: ["find on page", "find in page", "find on this page", "find in this page", "search this page",
                           "search in page"]
        case .zoomIn: ["zoom in", "make text bigger", "bigger text", "larger text", "enlarge page"]
        case .zoomOut: ["zoom out", "make text smaller", "smaller text", "shrink page"]
        case .actualSize: ["actual size", "reset zoom", "zoom reset", "default zoom", "normal size"]
        case .webInspector: ["web inspector", "inspect element", "developer tools", "devtools",
                             "javascript console", "show console"]
        }
    }
}

/// The panel: borderless, non-activating (taking keyboard focus never activates/raises the app on its own),
/// transparent so the card can draw its own checker shadow.
final class CommandBarPanel: NSPanel {
    /// Under tests AppKit's "no responder for this key" beep is counted by AereSound instead of played.
    override func noResponder(for eventSelector: Selector) {
        if AereSound.isSilenced, eventSelector == #selector(NSResponder.keyDown(with:)) {
            AereSound.beep()
            return
        }
        super.noResponder(for: eventSelector)
    }

    var onCancel: (() -> Void)?

    /// The zoom keys act on the page under the card, as with the caret in any browser's address bar. (The menu has only one of
    /// each: not ⇧⌘+, nor the number pad's.)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let shortcut = BrowserShortcut.match(event), shortcut.zoomDirection != nil,
           let browser = parent?.windowController as? BrowserWindowController {
            return browser.perform(shortcut)
        }
        return super.performKeyEquivalent(with: event)
    }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 600, height: 64),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = false
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = true
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        animationBehavior = .none
        identifier = NSUserInterfaceItemIdentifier("aere.commandBarPanel")
        setAccessibilityIdentifier("aere.commandBarPanel")
        setAccessibilityLabel("Command Bar")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

@MainActor
final class CommandBarController: NSObject {
    enum Mode { case newTab, currentTab, splitPane }

    /// As high as the card can get, and clear around it: another height for the window can cost a key 0.2 s, while AppKit waits for the
    /// window server. Clicks beside and under the card go through, as they do through any clear part of a window that has never been told
    /// about the mouse (`endDismissal`).
    private(set) var panel = CommandBarPanel()
    let card = CommandBarCardView()
    private let stage = FlippedView()
    var input: NSTextField { card.input }
    /// (M9) Site icons for rows (the window's profile).
    var faviconProvider: ((URL) -> NSImage?)? {
        get { card.faviconProvider }
        set { card.faviconProvider = newValue }
    }

    /// (2026-12-10) A Space's icon for its "Switch to Space" row (nil: the disc).
    var spaceIconProvider: ((UUID) -> String?)? {
        get { card.spaceIconProvider }
        set { card.spaceIconProvider = newValue }
    }
    /// (#1408) The Space's look, so a symbol icon is filled with its colour.
    var spaceLookProvider: ((UUID) -> SpaceIcon.Look?)? {
        get { card.spaceLookProvider }
        set { card.spaceLookProvider = newValue }
    }

    private(set) var mode: Mode = .newTab
    private(set) var suggestions: [CommandBarSuggestion] = []
    private(set) var selectedIndex = 0
    private weak var parentWindow: NSWindow?
    private var anchorRect: NSRect = .zero

    /// (M8) The chosen search engine (Settings / onboarding), or the `AERE_SEARCH_URL_TEMPLATE` test override.
    var searchTemplate: String { AereSettings.shared.searchTemplate }
    var isTesting = false
    /// Sidebar items of the window's current Space (Today tabs, pinned items, favorites).
    var entriesProvider: () -> [CommandBarSuggestion.Entry] = { [] }
    /// (Sync) What is open on the person's other devices.
    var elsewhereProvider: () -> [(device: String, tab: SyncTab)] = { [] }
    /// Spaces the window can switch to (not the current one).
    var spacesProvider: () -> [(id: UUID, name: String)] = { [] }
    /// (M6) App commands the window offers (Air Traffic Control, content blocking, …).
    var commandsProvider: () -> [AppCommand] = { [] }
    /// (Project Spaces, step 2) Whether a project's page is in front (the @agent rows say "thread").
    var agentThreadsInProjectProvider: () -> Bool = { false }
    /// (PR 3) The window profile's projects (Open project rows).
    /// (Agent experience PR C) "Open artifact" rows for the typed text (none in a private window).
    var artifactRowsProvider: (String) -> [CommandBarSuggestion] = { _ in [] }
    var projectsProvider: () -> [(id: UUID, name: String, icon: ProjectIcon)] = { [] }
    /// (Play-test 2026-12-12) Whether "@agent" rows can start anything (Agents on, not a private window); when not, "@…"
    /// text searches first.
    var agentsAvailableProvider: () -> Bool = { AereSettings.shared.agentsEnabled }
    /// (M13b) Site-search keywords (Settings ▸ Search).
    var siteSearchProvider: () -> [SiteSearchEngine] = { AereSettings.shared.siteSearch.engines }
    /// (M13b) The site the bar searches while in "Search <site>" mode (nil: the normal bar).
    private(set) var siteSearch: SiteSearchEngine?
    /// History search (off the main actor). Nil for incognito windows.
    var historyProvider: ((String) async -> [HistoryHit])?
    /// (M16d) Pages found by meaning (off the main actor; nil: no history index, or an incognito window).
    var meaningProvider: ((String) async -> [HistoryHit])?
    private var meaningHits: [HistoryHit] = []
    /// (M16d) The "Ask <provider>" row for the typed text (Settings ▸ Search ▸ "Ask AI with"); nil: no row.
    var askProvider: (String) -> AskAIDestination? = { AereSettings.shared.askDestination(for: $0) }
    /// (M14) Notes whose title or text matches (off the main actor). Nil for incognito windows.
    var noteProvider: ((String) async -> [NoteHit])?
    private var noteHits: [NoteHit] = []
    /// (AI extras) Answers about the user's own tabs and History (off the main actor where it embeds or reads; nil in
    /// incognito windows). The first rows never wait for it.
    var answerProvider: ((String) async -> TabsHistoryAnswers?)?
    /// (QA) Cheap switch check before any answer task exists: with AI off nothing is started per keystroke.
    var answersEnabled: () -> Bool = { true }
    private var answers: TabsHistoryAnswers?
    private var answerTask: Task<Void, Never>?
    /// Answers must arrive within this long of the last keystroke, or they are skipped (the rows are already on screen).
    var answerBudget: TimeInterval = 0.15
    /// Typing within this long of the previous key starts no answer work at all.
    var answerDebounce: TimeInterval = 0.04
    /// Test hook: extra delay inside the answer work (to exercise the budget and stale answers).
    var answerDelayForTesting: TimeInterval = 0
    /// Answer passes dropped because the text changed / because they ran past the budget (tests).
    private(set) var discardedAnswerResults = 0
    private(set) var skippedAnswerResults = 0
    /// Test hook: extra delay before history results are merged, to exercise stale-result dropping.
    var historyDelayForTesting: TimeInterval = 0
    private var history: [HistoryHit] = []
    private var historyQuery = ""
    private var generation = 0
    private var historyTask: Task<Void, Never>?
    /// Number of history answers dropped because the text had changed (tests).
    private(set) var discardedHistoryResults = 0
    var onCommit: ((CommandBarSuggestion, Mode) -> Void)?
    var onDismiss: (() -> Void)?
    /// (Learn Aere) The bar became "Search <site>".
    var onSiteSearch: (() -> Void)?
    /// (Apps 2026-12-10) Search suggestions as you type (Features/SearchSuggestions/), and whether this window may
    /// ask for them (false for incognito windows).
    let webSuggestions = SearchSuggestionsController()
    var webSuggestionsAllowed: () -> Bool = { true }
    /// (Decisions 2026-12-13) The remembered address of a name searched first (`jira.acme`) this profile opened before.
    var openedNameProvider: (String) -> URL? = { _ in nil }
    /// (Tips from Cue) Aere's own moves that answer a "how do I…".
    var movesProvider: (String) -> [AereMove] = { _ in [] }
    /// The bar is about to go, with this text typed in it.
    var willDismiss: ((String) -> Void)?
    private var prefill = ""

    /// (#486) The bar is up and not on its way out (a dismissed bar fades for 0.1 s, takes no clicks and counts as gone).
    var isVisible: Bool { panel.isVisible && !isDismissing }
    private(set) var isDismissing = false
    private var blendRun: AereMotion.Run?
    /// Command Bar blends started / finished (tests).
    private(set) var blendsStarted = 0
    private(set) var blendsFinished = 0

    override init() {
        super.init()
        stage.wantsLayer = true
        stage.addSubview(card)
        fillPanel()
        card.input.delegate = self
        card.onCommandReturn = { [weak self] in self?.commitSelection(inNewTab: true) }
        card.onRowClicked = { [weak self] index in
            self?.selectedIndex = index
            self?.commitSelection()
        }
        webSuggestions.onChange = { [weak self] in
            guard let self, self.panel.isVisible, !self.isDismissing else { return }
            self.render(self.input.stringValue, keepingSelection: true)
        }
    }

    private func fillPanel() {
        panel.contentView = stage
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.dismiss() }
    }

    /// Shows the bar over `window`, centred over `anchor` (window coordinates, typically the page card).
    /// (Basics) The tab closes by itself while an address is typed for it: that opens in a new one, not over the next page.
    func tabGoesAway() {
        if mode == .currentTab { mode = .newTab }
    }

    func show(mode: Mode, prefill: String?, over window: NSWindow, anchor: NSRect) {
        // (#486) A bar still fading out goes at once; the new one starts from scratch.
        blendRun?.finish()
        self.mode = mode
        parentWindow = window
        anchorRect = anchor
        siteSearch = nil
        card.siteChipTitle = nil
        applyPlaceholder()
        input.stringValue = prefill ?? ""
        self.prefill = input.stringValue
        updateSuggestions()

        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        reposition()
        if isTesting {
            // Under the test host stay behind the user's apps: order relative to our own window only.
            panel.order(.above, relativeTo: window.windowNumber)
            panel.makeKey()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
        panel.makeFirstResponder(input)
        input.currentEditor()?.selectAll(nil)
        blendIn(over: window)
    }

    private func blendIn(over window: NSWindow) {
        guard let plan = AereMotion.plan(.commandBarIn, window: window) else { return }
        card.wantsLayer = true
        guard let layer = card.layer else { return }
        var steps = [AereMotion.Step(layer: layer, keyPath: "opacity", from: Float(0), to: Float(1))]
        if !plan.reduced {
            steps.append(.init(layer: layer, keyPath: "transform", from: AereMotion.scaleAboutCenter(0.97, size: card.bounds.size),
                               to: AereMotion.identityTransform))
        }
        blendsStarted += 1
        blendRun = AereMotion.start(.commandBarIn, plan: plan, steps: steps) { [weak self] in
            self?.blendRun = nil
            self?.blendsFinished += 1
        }
    }

    /// Gone in this moment, with no fade: it lists tab titles.
    func dismissAtOnce() {
        dismiss()
        blendRun?.finish()
    }

    /// The fade-out ended (or was cut short): the panel really goes now.
    private func endDismissal() {
        isDismissing = false
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        // Not `ignoresMouseEvents = false`: from then on its clear part would take clicks too. A new one doesn't.
        panel.delegate = nil
        panel.onCancel = nil
        panel.contentView = nil
        panel = CommandBarPanel()
        fillPanel()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.layer?.opacity = 1
        card.layer?.transform = CATransform3DIdentity
        CATransaction.commit()
    }

    private func applyPlaceholder() {
        if let siteSearch {
            card.placeholder = "Search \(siteSearch.name)"
            return
        }
        switch mode {
        case .newTab: card.placeholder = "Search or enter address"
        case .currentTab: card.placeholder = "Search or enter address — opens here"
        case .splitPane: card.placeholder = "Open beside this tab — address or tab"
        }
    }

    /// (M13b) Turns the bar into "Search <site>": a chip before the field, the field emptied, one row per query.
    func enterSiteSearch(_ engine: SiteSearchEngine) {
        siteSearch = engine
        onSiteSearch?()
        card.siteChipTitle = engine.name
        applyPlaceholder()
        input.stringValue = ""
        updateSuggestions()
    }

    /// (M13b) Back to the normal bar (Backspace in an empty field), keeping the keyword typed so far.
    func leaveSiteSearch() {
        guard let engine = siteSearch else { return }
        siteSearch = nil
        card.siteChipTitle = nil
        applyPlaceholder()
        input.stringValue = engine.keyword
        input.currentEditor()?.selectedRange = NSRange(location: (engine.keyword as NSString).length, length: 0)
        updateSuggestions()
    }

    func dismiss() {
        webSuggestions.cancel()
        historyTask?.cancel()
        historyTask = nil
        answerTask?.cancel()
        answerTask = nil
        answers = nil
        generation += 1
        guard !isDismissing, panel.isVisible || panel.parent != nil else { return }
        if input.stringValue != prefill { willDismiss?(input.stringValue) }
        // The picture on screen now is where the fade starts (the bar may still be coming in).
        let fromOpacity = card.layer?.presentation()?.opacity ?? 1
        let fromTransform = card.layer?.presentation()?.transform
        blendRun?.finish()
        if panel.isVisible, let plan = AereMotion.plan(.commandBarOut, window: parentWindow) {
            card.wantsLayer = true
            if let layer = card.layer {
                isDismissing = true
                panel.ignoresMouseEvents = true
                var steps = [AereMotion.Step(layer: layer, keyPath: "opacity", from: fromOpacity, to: Float(0))]
                if !plan.reduced {
                    steps.append(.init(layer: layer, keyPath: "transform",
                                       from: fromTransform.map { NSValue(caTransform3D: $0) } ?? AereMotion.identityTransform,
                                       to: AereMotion.scaleAboutCenter(0.98, size: card.bounds.size)))
                }
                blendsStarted += 1
                blendRun = AereMotion.start(.commandBarOut, plan: plan, steps: steps) { [weak self] in
                    self?.blendRun = nil
                    self?.blendsFinished += 1
                    self?.endDismissal()
                }
                // (#489) The window behind takes the keyboard back now, not when the fade ends: keys typed in the
                // next 0.1 s would otherwise go to the bar's own field, which nobody can see any more.
                panel.makeFirstResponder(nil)
                if let parentWindow, panel.isKeyWindow { parentWindow.makeKey() }
                onDismiss?()
                return
            }
        }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        onDismiss?()
    }

    /// True while a history query for the current text is outstanding.
    private(set) var isQueryingHistory = false

    func updateSuggestions() {
        let text = input.stringValue
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep the previous history rows only while they still answer a prefix of what is typed, so rows
        // don't flicker away on every keystroke; anything else is stale.
        if historyQuery.isEmpty || !query.lowercased().hasPrefix(historyQuery.lowercased()) {
            history = []
            noteHits = []
            meaningHits = []
        }
        // (Apps 2026-12-10) Restarts the suggestion debounce (the only per-keystroke work) and drops rows that no
        // longer answer a prefix of the text, before the rows are drawn.
        webSuggestions.textDidChange(text, allowed: siteSearch == nil && AereSettings.shared.searchSuggestionsEnabled
                                     && webSuggestionsAllowed())
        // (AI extras) An answer belongs to the exact text it was made for.
        answers = nil
        answerTask?.cancel()
        answerTask = nil
        render(text)

        generation += 1
        historyTask?.cancel()
        historyTask = nil
        startAnswers(for: query)
        guard historyProvider != nil || noteProvider != nil, !query.isEmpty, siteSearch == nil else {
            isQueryingHistory = false
            history = []
            noteHits = []
            meaningHits = []
            historyQuery = ""
            return
        }
        let historyProvider = self.historyProvider
        let noteProvider = self.noteProvider
        let ticket = generation
        let delay = historyDelayForTesting
        isQueryingHistory = true
        historyTask = Task { [weak self] in
            async let historyAnswer = historyProvider?(query) ?? []
            async let noteAnswer = noteProvider?(query) ?? []
            let (hits, notes) = await (historyAnswer, noteAnswer)
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self else { return }
            guard ticket == self.generation, !Task.isCancelled else {
                self.discardedHistoryResults += 1
                return
            }
            self.isQueryingHistory = false
            self.history = hits
            self.noteHits = notes
            self.historyQuery = query
            // (Review) A cursor the user hasn't moved stays on the first row: the top site can arrive above Search, and
            // Return must then open it, not search (the same rule the answers use).
            self.render(self.input.stringValue, keepingSelection: self.selectedIndex > 0)
            // (M16d) Fewer than 3 text matches: the history index adds pages by meaning below them.
            if hits.count < 3, query.count >= 3, let meaningProvider = self.meaningProvider {
                let found = await meaningProvider(query)
                guard ticket == self.generation, !Task.isCancelled else { return }
                self.meaningHits = found
                self.render(self.input.stringValue, keepingSelection: self.selectedIndex > 0)
            }
        }
    }

    /// (AI extras) Looks for answers about the user's own tabs / History after a short pause in typing, within a time budget,
    /// and merges them in when they arrive; a text that changed meanwhile drops them.
    private func startAnswers(for query: String) {
        guard let provider = answerProvider, !query.isEmpty, siteSearch == nil, answersEnabled() else { return }
        let ticket = generation
        let started = ContinuousClock.now
        let budget = answerBudget
        let delay = answerDelayForTesting
        let debounce = answerDebounce
        answerTask = Task { [weak self] in
            if debounce > 0 { try? await Task.sleep(for: .seconds(debounce)) }
            guard let self, ticket == self.generation, !Task.isCancelled else { self?.discardedAnswerResults += 1; return }
            let elapsed = ContinuousClock.now - started
            let remaining = max(0.02, budget - Double(elapsed.components.seconds) - Double(elapsed.components.attoseconds) / 1e18)
            let found: TabsHistoryAnswers?? = await withTaskGroup(of: TabsHistoryAnswers??.self) { group in
                group.addTask {
                    if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                    return .some(await provider(query))
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(remaining))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            guard ticket == self.generation, !Task.isCancelled else { self.discardedAnswerResults += 1; return }
            guard let found else { self.skippedAnswerResults += 1; return }
            guard let answers = found else { return }
            let moved = self.selectedIndex > 0
            self.answers = answers
            self.render(self.input.stringValue, keepingSelection: moved)
        }
    }

    private func render(_ text: String, keepingSelection: Bool = false) {
        let previous = suggestions.indices.contains(selectedIndex) ? suggestions[selectedIndex] : nil
        if let siteSearch {
            // (M13b) One row: this site's search for what is typed (nothing while the field is empty).
            suggestions = siteSearch.url(for: text).map {
                [CommandBarSuggestion(kind: .search, title: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                      subtitle: "Search \(siteSearch.name)", action: .open($0))]
            } ?? []
        } else {
            CommandBarSuggestion.agentThreadsInProject = agentThreadsInProjectProvider()
            CommandBarSuggestion.projects = projectsProvider()
            suggestions = CommandBarSuggestion.suggestions(for: text, entries: entriesProvider(), spaces: spacesProvider(),
                                                           history: history, searchTemplate: searchTemplate,
                                                           commands: commandsProvider(),
                                                           siteSearches: siteSearchProvider(), notes: noteHits,
                                                           askDestination: askProvider(text), meaning: meaningHits,
                                                           answers: answers, webSuggestions: webSuggestions.results,
                                                           agentsAvailable: agentsAvailableProvider(),
                                                           openedName: openedNameProvider(text), moves: movesProvider(text), elsewhere: elsewhereProvider())
            suggestions = ArtifactCommandRows.adding(artifactRowsProvider(text), to: suggestions)
        }
        // Late history rows append below; keep the cursor on the row the user had. New text starts at the top.
        if keepingSelection, let previous, let index = suggestions.firstIndex(of: previous) {
            selectedIndex = index
        } else if keepingSelection, let previous, let url = previous.pageURL,
                  let index = suggestions.firstIndex(where: { $0.pageURL == url }) {
            // (QA) The chosen row was replaced by an answer for the same page: the cursor follows it.
            selectedIndex = index
        } else {
            selectedIndex = suggestions.isEmpty ? -1 : 0
        }
        card.setRows(suggestions, selected: selectedIndex)
        reposition()
    }

    func moveSelection(_ delta: Int) {
        guard !suggestions.isEmpty else { return }
        selectedIndex = (max(0, selectedIndex) + delta + suggestions.count) % suggestions.count
        card.setRows(suggestions, selected: selectedIndex)
    }

    /// (Agent experience PR C) ⌥Return: an artifact opens beside the chat. False on any other row (the key does what it did).
    func commitArtifactBeside() -> Bool {
        guard suggestions.indices.contains(selectedIndex), case .openArtifact(let id, _) = suggestions[selectedIndex].action else { return false }
        let row = suggestions[selectedIndex]
        let mode = self.mode
        dismiss()
        onCommit?(CommandBarSuggestion(kind: row.kind, title: row.title, subtitle: row.subtitle, action: .openArtifact(id, beside: true),
                                       projectIcon: row.projectIcon), mode)
        return true
    }

    /// `inNewTab` (Basics): ⌘Return, and ⌥Return as in other browsers, keep the page in front.
    func commitSelection(inNewTab: Bool = false) {
        guard suggestions.indices.contains(selectedIndex) else { return }
        let suggestion = suggestions[selectedIndex]
        if case .siteSearch(let id) = suggestion.action {
            if let engine = siteSearchProvider().first(where: { $0.id == id }) { enterSiteSearch(engine) }
            return
        }
        // (2026-12-13) The "Open" row under a searched-first word was typed without a scheme: like any typed address it may
        // fall back to http (noted only when chosen, so words typed in passing don't crowd out real typed addresses).
        if suggestion.kind == .address, case .open(let url) = suggestion.action,
           AddressResolver.searchFirstAddress(from: input.stringValue, remember: false) == url {
            SchemelessAddresses.note(url)
        }
        let mode = inNewTab && self.mode == .currentTab ? .newTab : self.mode
        dismiss()
        onCommit?(suggestion, mode)
    }

    private func reposition() {
        guard let window = parentWindow else { return }
        let width = min(640, max(360, anchorRect.width - 80))
        let cardHeight = card.preferredHeight
        let anchorInScreen = window.convertToScreen(anchorRect)
        let x = anchorInScreen.midX - width / 2
        let top = anchorInScreen.maxY - min(140, anchorRect.height * 0.18)
        let height = Self.panelHeight(card: cardHeight, below: window.screen.map { top - $0.frame.minY })
        card.frame = NSRect(x: 0, y: 0, width: width, height: cardHeight)
        panel.setFrame(NSRect(x: x, y: top - height, width: width, height: height), display: true)
    }

    /// The same for every number of rows. Only where the screen ends sooner (`below`: how far down it goes) does it follow the card: a
    /// window that is mostly on the next screen would be shown there.
    static func panelHeight(card: CGFloat, below: CGFloat?) -> CGFloat {
        let highest = CommandBarCardView.height(rows: CommandBarSuggestion.maxRows)
        return max(card, min(highest, below.map { floor($0) } ?? highest))
    }
}

extension CommandBarController: NSTextFieldDelegate, NSWindowDelegate {
    func controlTextDidChange(_ obj: Notification) {
        updateSuggestions()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertTab(_:)):
            // (M13b) Tab after a site-search keyword enters "Search <site>"; otherwise it moves down, as before.
            if siteSearch == nil, let engine = siteSearchProvider().first(where: {
                $0.keyword == input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }) {
                enterSiteSearch(engine)
            } else {
                moveSelection(1)
            }
            return true
        case #selector(NSResponder.deleteBackward(_:)) where siteSearch != nil && input.stringValue.isEmpty:
            leaveSiteSearch()
            return true
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(1)
            return true
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
            moveSelection(-1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            commitSelection()
            return true
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            if !commitArtifactBeside() { commitSelection(inNewTab: true) }  // ⌥Return
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss()
            return true
        default:
            return false
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking anywhere else dismisses (only meaningful while the app is frontmost).
        if NSApp.isActive, panel.isVisible { dismiss() }
    }
}

// MARK: - Views

/// The card: input row with a red cursor bar, then the suggestion rows.
final class CommandBarCardView: ScribbleDrawnView {
    let input = NSTextField(string: "")
    private let results = FlippedView()
    private var rows: [CommandBarRowView] = []
    var onRowClicked: ((Int) -> Void)?
    /// (Basics) No text field makes anything of ⌘Return, so it is taken here.
    var onCommandReturn: (() -> Void)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard [36, 76].contains(event.keyCode), event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
              let onCommandReturn else { return super.performKeyEquivalent(with: event) }
        if !event.isARepeat { onCommandReturn() }
        return true
    }
    /// (M9) Site icons for rows that stand for a page.
    var faviconProvider: ((URL) -> NSImage?)?
    var spaceIconProvider: ((UUID) -> String?)?
    var spaceLookProvider: ((UUID) -> SpaceIcon.Look?)?

    /// (M13b) "Search <site>" mode: the site's name in a chip before the field (nil: no chip).
    var siteChipTitle: String? {
        didSet {
            guard siteChipTitle != oldValue else { return }
            siteChip.stringValue = siteChipTitle ?? ""
            siteChip.isHidden = siteChipTitle == nil
            siteChip.setAccessibilityValue(siteChipTitle)
            needsLayout = true
            needsDisplay = true
        }
    }
    private let siteChip = NSTextField(labelWithString: "")

    var placeholder = "" {
        didSet {
            input.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
                .font: AereTheme.nsBodyFont(size: 19),
                .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor,
            ])
        }
    }

    static let inputHeight: CGFloat = 58
    static let rowHeight: CGFloat = 42

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = NSUserInterfaceItemIdentifier("aere.commandBarCard")
        ScribbleLabels.identify(input, "aere.commandBarInput", label: "Search or enter address")
        ScribbleLabels.makePlain(input, font: AereTheme.nsBodyFont(size: 19), multiline: false)
        ScribbleLabels.identify(results, "aere.commandBarResults")
        results.setAccessibilityElement(true)
        results.setAccessibilityRole(.list)
        results.setAccessibilityLabel("Suggestions")
        addSubview(input)
        addSubview(results)
        siteChip.font = AereTheme.nsBodyFont(size: 14, weight: .semibold)
        siteChip.textColor = AereTheme.Swatch.ink.nsColor
        siteChip.isHidden = true
        ScribbleLabels.identify(siteChip, "aere.commandBarSiteChip", label: "Searching site")
        addSubview(siteChip)
    }

    /// (M13b) The chip's face (paper box, ink outline) in card coordinates.
    private var siteChipRect: NSRect {
        let card = cardRect
        let width = siteChip.isHidden ? 0 : ceil(siteChip.fittingSize.width) + 28
        return NSRect(x: card.minX + 40, y: card.minY + (Self.inputHeight - 30) / 2, width: width, height: 30)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    var preferredHeight: CGFloat { Self.height(rows: rows.count) }

    static func height(rows: Int) -> CGFloat {
        inputHeight + (rows == 0 ? 0 : CGFloat(rows) * rowHeight + 14) + AereTheme.shadowOffset + 2
    }

    func setRows(_ suggestions: [CommandBarSuggestion], selected: Int) {
        while rows.count > suggestions.count { rows.removeLast().removeFromSuperview() }
        while rows.count < suggestions.count {
            let index = rows.count
            let row = CommandBarRowView(index: index)
            row.onClick = { [weak self] in self?.onRowClicked?(index) }
            results.addSubview(row)
            rows.append(row)
        }
        var webOrdinal = 0
        for (index, suggestion) in suggestions.enumerated() {
            // (Apps 2026-12-10) Suggestion rows are numbered among themselves: aere.commandBarSuggestion.<n>.
            if suggestion.kind == .searchSuggestion {
                rows[index].suggestionOrdinal = webOrdinal
                webOrdinal += 1
            } else {
                rows[index].suggestionOrdinal = nil
            }
            rows[index].configure(suggestion, selected: index == selected,
                                  favicon: suggestion.pageURL.flatMap { faviconProvider?($0) },
                                  spaceIcon: { if case .switchSpace(let id) = suggestion.action { spaceIconProvider?(id) } else { nil } }(),
                                  spaceLook: { if case .switchSpace(let id) = suggestion.action { spaceLookProvider?(id) } else { nil } }())
        }
        needsLayout = true
        needsDisplay = true
    }

    private var cardRect: NSRect {
        NSRect(x: 1, y: 1, width: bounds.width - AereTheme.shadowOffset - 2, height: bounds.height - AereTheme.shadowOffset - 2)
    }

    override func layout() {
        super.layout()
        let card = cardRect
        let inputHeight = input.fittingSize.height
        let chip = siteChipRect
        let inputX = siteChip.isHidden ? card.minX + 44 : chip.maxX + 10
        input.frame = NSRect(x: inputX, y: card.minY + (Self.inputHeight - inputHeight) / 2 - 1,
                             width: card.maxX - 16 - inputX, height: inputHeight)
        if !siteChip.isHidden {
            let height = siteChip.fittingSize.height
            siteChip.frame = NSRect(x: chip.minX + 14, y: chip.midY - height / 2 - 1, width: chip.width - 26, height: height)
        }
        results.frame = NSRect(x: card.minX + 8, y: card.minY + Self.inputHeight + 6, width: card.width - 16,
                               height: CGFloat(rows.count) * Self.rowHeight)
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * Self.rowHeight, width: results.bounds.width, height: Self.rowHeight)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "commandBar")
        let card = cardRect
        let off = AereTheme.shadowOffset
        ScribbleTexture.fillChecker(ctx, area: ScribblePen.roughRoundedRect(card.offsetBy(dx: off, dy: off), radius: 14,
                                                                            seed: seed, wobble: 0.6, outline: false).cgPath,
                                    color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: AereTheme.checkerCell)
        ctx.addPath(ScribblePen.roughRoundedRect(card, radius: 14, seed: seed, wobble: 0.6, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.roughRoundedRect(card, radius: 14, seed: seed, wobble: 0.6, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(AereTheme.line)
        ctx.setLineCap(.round)
        ctx.strokePath()

        // The red text cursor from the mark, standing at the start of the input.
        let cursor = CGRect(x: card.minX + 20, y: card.minY + (Self.inputHeight - 26) / 2, width: 6, height: 26)
        ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.fill(cursor)

        // (M13b) "Search <site>": the site's name in a small hand-drawn paper chip (ink outline, checker shadow).
        if !siteChip.isHidden {
            ScribbleCardPainter.drawCard(ctx, rect: siteChipRect.insetBy(dx: 1, dy: 1),
                                         seed: AereTheme.seed(for: "commandBarSiteChip"), dark: dark, radius: 9,
                                         offset: AereTheme.compactShadowOffset, face: .paper, lineWidth: AereTheme.hairline + 0.4,
                                         wobble: 0.4)
        }

        if !rows.isEmpty {
            let y = card.minY + Self.inputHeight
            ctx.addPath(ScribblePen.curve(through: ScribblePen.linePoints(
                from: CGPoint(x: card.minX + 14, y: y), to: CGPoint(x: card.maxX - 14, y: y), seed: seed, wobble: 0.5)).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.hairline)
            ctx.strokePath()
        }
    }
}

final class CommandBarRowView: NSView {
    let index: Int
    var onClick: (() -> Void)?
    private(set) var suggestion: CommandBarSuggestion?
    private(set) var isSelected = false
    let titleLabel = NSTextField(labelWithString: "")
    let subtitleLabel = NSTextField(labelWithString: "")

    init(index: Int) {
        self.index = index
        super.init(frame: .zero)
        let id = "aere.commandBarResult.\(index)"
        ScribbleLabels.identify(self, id)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        titleLabel.font = AereTheme.nsBodyFont(size: 14, weight: .medium)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.font = AereTheme.nsBodyFont(size: 12)
        subtitleLabel.textColor = AereTheme.Swatch.inkSecondary.nsColor
        subtitleLabel.alignment = .right
        subtitleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)
        addSubview(subtitleLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// (M9) The row's site icon (tabs, pinned items, favorites, history), drawn instead of its glyph.
    private(set) var favicon: NSImage?
    /// (2026-12-10) The icon of the Space this row switches to, drawn instead of the disc.
    private(set) var spaceIcon: String?
    private(set) var spaceLook: SpaceIcon.Look?
    /// (Apps 2026-12-10) The row's number among the search-suggestion rows (nil: not one).
    var suggestionOrdinal: Int?

    func configure(_ suggestion: CommandBarSuggestion, selected: Bool, favicon: NSImage? = nil, spaceIcon: String? = nil,
                   spaceLook: SpaceIcon.Look? = nil) {
        self.suggestion = suggestion
        self.favicon = favicon
        self.spaceIcon = spaceIcon
        self.spaceLook = spaceLook
        isSelected = selected
        titleLabel.stringValue = suggestion.title
        subtitleLabel.stringValue = suggestion.subtitle
        setAccessibilityLabel("\(suggestion.subtitle): \(suggestion.title)")
        setAccessibilityValue(selected ? "selected" : "")
        setAccessibilityHelp(suggestion.isMeaningMatch ? "history.meaning" : suggestion.kind.rawValue)
        // (M16d) The Ask row has its own id.
        let id = suggestion.kind == .askAI ? "aere.commandBarAskAIRow"
            : suggestionOrdinal.map { "aere.commandBarSuggestion.\($0)" } ?? "aere.commandBarResult.\(index)"
        ScribbleLabels.identify(self, id)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let isAnswer = suggestion?.kind == .tabAnswer || suggestion?.kind == .historyAnswer
        // (Play-test 2026-12-13) A long note ("New chat · Claude Code · did you mean @claude?") was cut at 150 pt with
        // no ellipsis while the title left most of the row free. The note takes the room a short title leaves (up to
        // ~55 % of the row); a long title keeps at least the old share, and what still doesn't fit ends in "…".
        let cap: CGFloat = isAnswer ? 240 : 150
        let free = bounds.width - 14 - 40 - 10 - titleLabel.fittingSize.width - 16
        let room = max(cap, min(free, bounds.width * 0.55))
        let subtitleWidth = min(room, subtitleLabel.fittingSize.width)
        subtitleLabel.frame = NSRect(x: bounds.width - subtitleWidth - 14, y: (h - subtitleLabel.fittingSize.height) / 2,
                                     width: subtitleWidth, height: subtitleLabel.fittingSize.height)
        titleLabel.frame = NSRect(x: 40, y: (h - titleLabel.fittingSize.height) / 2,
                                  width: subtitleLabel.frame.minX - 50, height: titleLabel.fittingSize.height)
    }

    override func mouseDown(with event: NSEvent) { onClick?() }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let suggestion else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "row\(index)")
        if isSelected {
            ctx.addPath(ScribblePen.roughRoundedRect(bounds.insetBy(dx: 2, dy: 2), radius: 9, seed: seed, wobble: 0.5,
                                                     outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.35)!)
            ctx.fillPath()
            ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.fill(CGRect(x: 8, y: bounds.midY - 9, width: 3.5, height: 18))
        }
        let glyph: ScribbleGlyph = switch suggestion.kind {
        case .address: .forward
        case .search: .reload
        case .tab, .elsewhere: .sidebar
        case .pinned, .favorite: .folder
        case .space: .plus
        case .note: .note
        case .history: .back
        case .command: .sliders
        case .askAI: .forward
        case .tabAnswer: .sidebar
        case .historyAnswer: .back
        case .searchSuggestion: .reload
        case .agentThread: .agent
        case .project: .folder
        case .artifact: .note
        }
        let glyphRect = CGRect(x: 16, y: bounds.midY - 9, width: 18, height: 18)
        if let favicon {
            favicon.draw(in: glyphRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                         hints: [.interpolation: NSImageInterpolation.high.rawValue])
            return
        }
        if [.project, .artifact].contains(suggestion.kind), let icon = suggestion.projectIcon {
            ProjectStampPainter.draw(icon, in: glyphRect.insetBy(dx: -2, dy: -2), ctx: ctx, dark: dark, seed: 5)
            return
        } else if suggestion.kind == .space, let spaceIcon {
            SpaceIcon.draw(spaceIcon, in: glyphRect, dark: dark, look: spaceLook)
            return
        }
        if suggestion.kind == .space {
            // A Space: a small hand-drawn disc.
            ctx.addPath(ScribblePen.loop(in: glyphRect.insetBy(dx: 3, dy: 3), seed: seed, extraTurn: 0.08, tilt: 0,
                                         drift: 0.02, wobble: 0.03).cgPath)
        } else if suggestion.kind == .search || suggestion.kind == .searchSuggestion {
            // A hand-drawn magnifier: loop + handle.
            let lens = CGRect(x: glyphRect.minX + 1, y: glyphRect.minY + 1, width: 11, height: 11)
            ctx.addPath(ScribblePen.loop(in: lens, seed: seed, extraTurn: 0.08, tilt: 0, drift: 0.02, wobble: 0.03).cgPath)
            ctx.move(to: CGPoint(x: lens.maxX - 1, y: lens.maxY - 1))
            ctx.addLine(to: CGPoint(x: glyphRect.maxX - 1, y: glyphRect.maxY - 1))
        } else {
            ctx.addPath(glyph.path(in: glyphRect, seed: seed))
        }
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

/// (Project Spaces, step 2) "@claude fix the flaky test" in the Command Bar: one row per agent the word names (all of
/// them for a bare "@"), whose task is the rest of the text. Aliases are the names people type, never model names.
enum AgentThreadCommand {
    /// (2026-12-13, agent lists) From the roster (`AereAgent`): its order, names and words. (Agents redesign PR 1) Every
    /// agent of the roster chats in Aere, so there are no "Aere can't run its chats" rows any more.
    static let aliases: [(kind: AgentPaneAgentKind, name: String, words: [String])] = AereAgent.allCases.map { agent in
        (agent.paneKind, agent.displayName, agent.words)
    }

    /// The agent word and the task of "@word task" (nil when the text doesn't start with "@").
    static func parse(_ text: String) -> (word: String, task: String)? {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.hasPrefix("@") else { return nil }
        let body = query.dropFirst()
        let word = body.prefix { !$0.isWhitespace }.lowercased()
        let task = body.dropFirst(word.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return (word, task)
    }

    /// The rows for `text`, or nil when it isn't an @agent text (an "@" followed by something no agent matches is
    /// left to the other rows, e.g. "@media query").
    static func rows(for text: String, inProject: Bool) -> [CommandBarSuggestion]? {
        guard let (word, task) = parse(text) else { return nil }
        let matches = aliases.filter { agent in word.isEmpty || agent.words.contains { $0.hasPrefix(word) } }
        guard !matches.isEmpty else { return nil }
        // A whole word with a task: only that agent.
        let exact = matches.filter { $0.words.contains(word) }
        let shown = !task.isEmpty && !exact.isEmpty ? exact : matches
        let noun = inProject ? "thread" : "chat"
        var rows = shown.map { agent in
            if task.isEmpty {
                return CommandBarSuggestion(kind: .agentThread, title: "New \(noun) with \(agent.name)",
                                            subtitle: "Type what it should do", action: .startThread(agent.kind, task: ""))
            }
            return CommandBarSuggestion(kind: .agentThread, title: task, subtitle: "New \(noun) · \(agent.name)",
                                        action: .startThread(agent.kind, task: task))
        }
        // (Front door) Outside a project, a task for one agent can also start a project: a second row picks the folder.
        if !inProject, !task.isEmpty, shown.count == 1, let agent = shown.first {
            rows.append(CommandBarSuggestion(kind: .agentThread, title: "Start a project for this task…",
                                             subtitle: "\(agent.name) · Pick a folder",
                                             action: .startThreadInNewProject(agent.kind, task: task)))
        }
        return rows
    }

    /// (Play-test, beta 25) "@cluade fix it" (a word no agent starts with, but one or two letters off an agent's name):
    /// one row for that agent, right under the search row, instead of the text silently becoming a search. Only a word
    /// with the same first letter, one edit off (two for 8+ letters); shorter than 4 letters or further off ("@media
    /// query", "@claudia") get none.
    static func nearRows(for text: String, inProject: Bool) -> [CommandBarSuggestion] {
        guard let (word, task) = parse(text), word.count >= 4 else { return [] }
        var best: (agent: (kind: AgentPaneAgentKind, name: String, words: [String]), distance: Int)?
        for agent in aliases {
            for alias in agent.words where alias.count >= 4 && alias.first == word.first {
                let distance = editDistance(word, alias)
                if distance <= (word.count >= 8 ? 2 : 1), distance < (best?.distance ?? .max) { best = (agent, distance) }
            }
        }
        guard let agent = best?.agent else { return [] }
        let noun = inProject ? "thread" : "chat"
        let hint = "did you mean @\(agent.words[0])?"
        if task.isEmpty {
            return [CommandBarSuggestion(kind: .agentThread, title: "New \(noun) with \(agent.name)", subtitle: hint.capitalizedFirst,
                                         action: .startThread(agent.kind, task: ""))]
        }
        return [CommandBarSuggestion(kind: .agentThread, title: task, subtitle: "New \(noun) · \(agent.name) · \(hint)",
                                     action: .startThread(agent.kind, task: task))]
    }

    /// Optimal string alignment distance (a swap of two neighbours counts as one edit).
    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
            }
        }
        return d[a.count][b.count]
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
