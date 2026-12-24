//
//  SearchSuggestions.swift
//  Aere Browser
//
//  (Apps 2026-12-10) Search suggestions as you type in the Command Bar (Safari / Chrome). ON by default since 2026-12-12
//  (Sanskar: like Zen / Firefox); onboarding and Settings ▸ Search turn them off.
//
//  • What is sent: only the text typed in the Command Bar, to the chosen search engine's documented OpenSearch
//    suggestion address (`SearchEngine.suggestionTemplate`), and only when `SearchSuggestionPolicy` says the text is
//    an ordinary search (2+ characters; not an address, a host, an address on this Mac, a path, an email, a run of 6+
//    digits or something shaped like a password or key). Never from an incognito window, never in "Search <site>"
//    mode, never for a custom template (`AERE_SEARCH_URL_TEMPLATE`) unless a test sets `endpointOverride`.
//  • How: one shared ephemeral `URLSession` (no cookies sent or stored, no cache, no credentials or auth prompts, no
//    Referer), a 0.12 s debounce timer restarted per keystroke (the only per-keystroke work), at most one request in
//    flight (each keystroke cancels it), 1.5 s for the whole request, at most 64 KB read, JSON parsed off the main
//    actor; wrong shapes give no rows. At most 8 rows, each one line, ≤ 120 characters, control / bidi / zero-width
//    characters dropped, deduplicated against the typed text. A generation counter drops stale answers.
//

import AppKit
import Foundation

// MARK: - Settings

extension AereSettings {
    static let searchSuggestionsKey = "aere.searchSuggestions.enabled"

    /// "Show search suggestions as you type" (Settings ▸ Search). On unless the user turns it off (2026-12-12).
    var searchSuggestionsEnabled: Bool { defaults.object(forKey: Self.searchSuggestionsKey) as? Bool ?? true }

    func setSearchSuggestionsEnabled(_ on: Bool) {
        guard on != searchSuggestionsEnabled else { return }
        defaults.set(on, forKey: Self.searchSuggestionsKey)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// The one line under the Settings switch: what is sent, and to whom.
    var searchSuggestionsExplanation: String {
        guard searchEngine.suggestionTemplate != nil else {
            return "\(searchEngine.displayName) offers no suggestions; nothing is sent."
        }
        // One Settings line (#1405): longer text was cut off in the Privacy tab.
        return "Sent to \(searchEngine.displayName) as you type; never addresses or numbers."
    }
}

// MARK: - Per Command Bar controller

/// Asks for suggestions as the Command Bar's text changes; one per Command Bar.
@MainActor
final class SearchSuggestionsController {
    /// (Tests) A suggestion template used instead of the engine's (a fixture route); reset in tearDown.
    static var endpointOverride: String?
    /// (Tests) The debounce, shortened or lengthened; reset in tearDown.
    static var debounceOverride: TimeInterval?
    static let debounce: TimeInterval = 0.12
    /// The User-Agent the web views send (Safari's), so the request looks like any other from this browser.
    static var userAgent: String {
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) "
            + WebKitTabEngine.safariApplicationName
    }

    /// Suggestions for `resultsQuery` (or a prefix of what is typed now), best first.
    private(set) var results: [String] = []
    private(set) var resultsQuery = ""
    /// Called when `results` changed (on the main actor).
    var onChange: (() -> Void)?

    private var timer: Timer?
    private var task: Task<Void, Never>?
    private var generation = 0

    // Counters (tests and the doc's numbers).
    private(set) var requestsStarted = 0
    private(set) var requestsCancelled = 0
    private(set) var staleAnswersDropped = 0
    private(set) var failedRequests = 0
    private(set) var inFlight = 0
    private(set) var maxInFlight = 0
    private(set) var lastVerdict: SearchSuggestionPolicy.Verdict?
    private(set) var lastFailure: String?

    /// The template the next request would use: the test override, else the chosen engine's; nil when the search
    /// template itself is overridden (a custom engine) or, under the XCTest host, outside opt-in real-site runs.
    static var currentTemplate: String? {
        if let endpointOverride { return endpointOverride }
        let settings = AereSettings.shared
        guard settings.searchTemplate == settings.searchEngine.template else { return nil }
        if AereLaunchOptions.current.isXCTestHost, ProcessInfo.processInfo.environment["AERE_REAL_SITES"] != "1" { return nil }
        return settings.searchEngine.suggestionTemplate
    }

    /// The text changed: cancels what is pending and restarts the debounce. `allowed` is false for incognito windows,
    /// site-search mode, or with the setting off; then the rows go.
    func textDidChange(_ text: String, allowed: Bool) {
        generation += 1
        timer?.invalidate()
        timer = nil
        cancelTask()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowed, !query.isEmpty else {
            clearResults(notify: false)
            return
        }
        // Rows stay while the text still extends what they answered (no flicker while typing a word).
        if !resultsQuery.isEmpty, !query.lowercased().hasPrefix(resultsQuery.lowercased()) {
            clearResults(notify: false)
        }
        let ticket = generation
        let interval = Self.debounceOverride ?? Self.debounce
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire(query, ticket: ticket) }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The bar closed: nothing pending survives it.
    func cancel() {
        lastVerdict = nil
        generation += 1
        timer?.invalidate()
        timer = nil
        cancelTask()
        clearResults(notify: false)
    }

    private func cancelTask() {
        guard let task else { return }
        task.cancel()
        self.task = nil
        requestsCancelled += 1
    }

    private func clearResults(notify: Bool) {
        let had = !results.isEmpty
        results = []
        resultsQuery = ""
        if notify, had { onChange?() }
    }

    private func fire(_ query: String, ticket: Int) {
        timer = nil
        guard ticket == generation else { return }
        // The switch may have been turned off since the key press (Settings is open in another window).
        guard AereSettings.shared.searchSuggestionsEnabled else {
            clearResults(notify: true)
            return
        }
        let verdict = SearchSuggestionPolicy.verdict(for: query)
        lastVerdict = verdict
        guard verdict == .send, let template = Self.currentTemplate,
              let url = AddressResolver.searchURL(for: query, template: template) else {
            clearResults(notify: true)
            return
        }
        requestsStarted += 1
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        let agent = Self.userAgent
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = await SearchSuggestionFetcher.fetch(url, for: query, userAgent: agent)
            let cancelled = Task.isCancelled
            await MainActor.run { self?.finish(outcome, query: query, ticket: ticket, cancelled: cancelled) }
        }
    }

    private func finish(_ outcome: SearchSuggestionFetcher.Outcome, query: String, ticket: Int, cancelled: Bool) {
        inFlight -= 1
        guard ticket == generation, !cancelled else {
            staleAnswersDropped += 1
            return
        }
        task = nil
        switch outcome {
        case .suggestions(let list):
            lastFailure = nil
            results = list
            resultsQuery = query
            onChange?()
        case .failed(let reason):
            failedRequests += 1
            lastFailure = reason
            clearResults(notify: true)
        }
    }
}
