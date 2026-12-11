//
//  ContentBlocker.swift
//  Aere Browser
//
//  Content blocking (M6, F4.2) on WKContentRuleListStore. Aere ships a small hand-written starter list (no
//  downloaded filter lists): it blocks requests whose URL contains /ads/, /trackers/ or /analytics/ and hides
//  common ad slots with a cosmetic `css-display-none` rule. User rules (WebKit content-blocker JSON) are
//  appended to it, and sites where the user switched blocking off get a trailing `ignore-previous-rules`
//  rule scoped with `if-top-url`, so one list per profile covers every site.
//
//  Flow: the JSON is assembled and validated off the main actor (`ContentRuleSource`, nonisolated), hashed
//  (SHA-256), and compiled by WebKit under the identifier `aere-<hash>` into a store inside the app's
//  storage root (the isolated test root under tests). A list whose hash was compiled before — in this
//  session or an earlier one — is looked up instead of compiled again.
//

import CryptoKit
import Foundation
import WebKit

/// Rule JSON assembly and validation. Pure functions, safe off the main actor.
nonisolated enum ContentRuleSource {
    /// The built-in starter list. (#1761) The three block rules have no `resource-type`, so WebKit would apply them to a
    /// page the user opens (`site.com/analytics/`) too; the `ignore-previous-rules` after them lets top-level pages
    /// through (as `FilterListConverter.topLevelDocumentAllowance` does for the filter lists). It sits before the
    /// hiding rule (which an ignore on the document load would cancel) and before custom rules (the user's own words).
    static let builtIn = """
    [
      {"trigger": {"url-filter": "/ads/"}, "action": {"type": "block"}},
      {"trigger": {"url-filter": "/trackers/"}, "action": {"type": "block"}},
      {"trigger": {"url-filter": "/analytics/"}, "action": {"type": "block"}},
      {"trigger": {"url-filter": ".*", "resource-type": ["document", "popup"], "load-context": ["top-frame"]},
       "action": {"type": "ignore-previous-rules"}},
      {"trigger": {"url-filter": ".*"},
       "action": {"type": "css-display-none", "selector": ".ad-banner-slot, .sponsored-ad, [data-ad-slot]"}}
    ]
    """

    enum RuleError: LocalizedError, Equatable {
        case notJSON(String)
        case notAnArray
        case badRule(Int, String)

        var errorDescription: String? {
            switch self {
            case .notJSON(let reason): "The custom rules aren't valid JSON: \(reason)"
            case .notAnArray: "The custom rules must be a JSON array of rules."
            case .badRule(let index, let reason): "Custom rule \(index + 1) \(reason)."
            }
        }
    }

    /// Parses and shape-checks user rules (each needs a `trigger` with a `url-filter` string and an `action`
    /// with a `type` string). Empty text = no rules.
    static func validatedCustomRules(_ json: String) throws -> [Any] {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: Data(trimmed.utf8))
        } catch {
            let reason = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? "it doesn't parse"
            throw RuleError.notJSON(reason)
        }
        guard let rules = parsed as? [Any] else { throw RuleError.notAnArray }
        for (index, rule) in rules.enumerated() {
            guard let object = rule as? [String: Any] else { throw RuleError.badRule(index, "isn't an object") }
            guard let trigger = object["trigger"] as? [String: Any], trigger["url-filter"] is String else {
                throw RuleError.badRule(index, "needs a trigger with a url-filter")
            }
            guard let action = object["action"] as? [String: Any], action["type"] is String else {
                throw RuleError.badRule(index, "needs an action with a type")
            }
        }
        return rules
    }

    /// `^http://127\.0\.0\.1:8080/` — an origin as an `if-top-url` pattern.
    static func topURLPattern(for origin: String) -> String {
        var escaped = ""
        for character in origin.lowercased() {
            if ".*+?^$[](){}|\\".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return "^" + escaped + "/"
    }

    /// The compiled source for one profile: built-in + custom (already validated; pass [] to leave them out)
    /// + an `ignore-previous-rules` rule for every origin with blocking switched off.
    static func merged(custom: [Any], disabledOrigins: [String]) -> String {
        var rules = (try? JSONSerialization.jsonObject(with: Data(builtIn.utf8))) as? [Any] ?? []
        rules.append(contentsOf: custom)
        if !disabledOrigins.isEmpty {
            rules.append([
                "trigger": ["url-filter": ".*", "if-top-url": disabledOrigins.map(topURLPattern(for:))],
                "action": ["type": "ignore-previous-rules"],
            ] as [String: Any])
        }
        let data = (try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])) ?? Data(builtIn.utf8)
        return String(decoding: data, as: UTF8.self)
    }

    static func hash(_ source: String) -> String {
        SHA256.hash(data: Data(source.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Everything a profile's list needs, computed off the main actor: the source, its hash and the custom
    /// rules error (custom rules that don't validate are left out, the rest still compiles).
    struct Prepared: Sendable {
        var source: String
        var hash: String
        var customError: String?
        /// Source without the custom rules (used if WebKit rejects the custom ones).
        var fallbackSource: String
    }

    static func prepare(custom: String, disabledOrigins: [String]) -> Prepared {
        var customRules: [Any] = []
        var customError: String?
        do {
            customRules = try validatedCustomRules(custom)
        } catch {
            customError = error.localizedDescription
        }
        let source = merged(custom: customRules, disabledOrigins: disabledOrigins)
        let fallback = customRules.isEmpty ? source : merged(custom: [], disabledOrigins: disabledOrigins)
        return Prepared(source: source, hash: hash(source), customError: customError, fallbackSource: fallback)
    }
}

/// Compiles and caches rule lists. One per process session (owned by WebContentServices).
@MainActor
final class ContentBlocker {
    private let store: WKContentRuleListStore?
    private var lists: [String: WKContentRuleList] = [:]
    /// Lists WebKit actually compiled (cache misses) — tests check the cache with it.
    private(set) var compileCount = 0
    /// Lists found already compiled on disk.
    private(set) var diskHits = 0
    /// (M15b QA) The session ended: its storage folder is about to go, so nothing more is compiled into it (a compile
    /// after the folder was deleted logged "Opening temporary file failed", lesson #348).
    private(set) var isShutDown = false
    /// Compiles refused because the session had ended (tests).
    private(set) var compilesSkippedAfterShutDown = 0

    func shutDown() { isShutDown = true }

    init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = WKContentRuleListStore(url: directory)
    }

    /// The compiled list for `source` (hash `hash`): memory, then the on-disk store, then a fresh compile.
    func list(source: String, hash: String) async throws -> WKContentRuleList {
        if let cached = lists[hash] { return cached }
        guard let store else { throw CocoaError(.featureUnsupported) }
        guard !isShutDown else {
            compilesSkippedAfterShutDown += 1
            throw CancellationError()
        }
        let identifier = "aere-\(hash)"
        if let existing = await storedList(identifier, hash: hash, in: store) { return existing }
        // (#1008) The session may have ended while the store was being asked.
        guard !isShutDown else {
            compilesSkippedAfterShutDown += 1
            throw CancellationError()
        }
        compileCount += 1
        guard let compiled = try await store.compileContentRuleList(forIdentifier: identifier,
                                                                    encodedContentRuleList: source) else {
            throw CocoaError(.featureUnsupported)
        }
        lists[hash] = compiled
        return compiled
    }

    /// A list compiled in an earlier session, found in the on-disk store (kept in memory from then on).
    private func storedList(_ identifier: String, hash: String, in store: WKContentRuleListStore) async -> WKContentRuleList? {
        guard let existing = try? await store.contentRuleList(forIdentifier: identifier) else { return nil }
        diskHits += 1
        lists[hash] = existing
        return existing
    }

    // MARK: (M9) Filter-list shards

    /// Rules WebKit refused in filter shards (found by bisection), and probe compiles spent finding them.
    private(set) var rejectedFilterRules = 0
    private(set) var probeCompiles = 0
    private(set) var filterShardCompileCount = 0
    /// (Tests / diagnostics) The hashes of the shards actually compiled (not found in the store) this session.
    private(set) var compiledFilterShardHashes: [String] = []
    static let maxProbeCompiles = 400

    /// Compiles one filter-list shard (`rules` + an optional trailing rule) under `hash`. WebKit fails a whole
    /// list for one rule it doesn't accept; if that happens the shard is bisected with throwaway identifiers,
    /// the refused rules are dropped, and the rest is compiled under the same hash (so the next launch finds it).
    func filterShard(rules: [String], trailer: String?, hash: String) async throws -> WKContentRuleList {
        if let cached = lists[hash] { return cached }
        guard let store else { throw CocoaError(.featureUnsupported) }
        guard !isShutDown else { throw CancellationError() }
        let identifier = "aere-\(hash)"
        if let existing = await storedList(identifier, hash: hash, in: store) { return existing }
        // (Fix round 2026-12-08) A cached plan carries only shard hashes: nothing to compile from, so a miss is an error
        // and FilterListManager falls back to the full conversion.
        guard !rules.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        let source = await Task.detached(priority: .userInitiated) {
            FilterListConverter.source(rules, trailer: trailer)
        }.value
        // (#1008) The session may have ended while the store was asked and the rules were turned into text.
        guard !isShutDown else {
            compilesSkippedAfterShutDown += 1
            throw CancellationError()
        }
        compileCount += 1
        filterShardCompileCount += 1
        compiledFilterShardHashes.append(hash)
        if let compiled = try? await store.compileContentRuleList(forIdentifier: identifier,
                                                                  encodedContentRuleList: source) {
            lists[hash] = compiled
            return compiled
        }
        var budget = Self.maxProbeCompiles
        var good: [String] = []
        var rejected = 0
        func probe(_ slice: ArraySlice<String>) async -> Bool {
            budget -= 1
            probeCompiles += 1
            let probeID = "aere-probe-\(UUID().uuidString)"
            let text = FilterListConverter.source(Array(slice), trailer: nil)
            let ok = (try? await store.compileContentRuleList(forIdentifier: probeID, encodedContentRuleList: text)) != nil
            if ok { try? await store.removeContentRuleList(forIdentifier: probeID) }
            return ok
        }
        func isolate(_ slice: ArraySlice<String>) async throws {
            guard budget > 0 else { throw CocoaError(.featureUnsupported) }
            if await probe(slice) {
                good.append(contentsOf: slice)
            } else if slice.count == 1 {
                rejected += 1
            } else {
                let middle = slice.startIndex + slice.count / 2
                try await isolate(slice[slice.startIndex..<middle])
                try await isolate(slice[middle..<slice.endIndex])
            }
        }
        try await isolate(rules[...])
        rejectedFilterRules += rejected
        let cleaned = await Task.detached(priority: .userInitiated) { [good] in
            FilterListConverter.source(good, trailer: trailer)
        }.value
        guard let compiled = try await store.compileContentRuleList(forIdentifier: identifier,
                                                                    encodedContentRuleList: cleaned) else {
            throw CocoaError(.featureUnsupported)
        }
        lists[hash] = compiled
        return compiled
    }

    /// Removes compiled filter shards (`aere-f…`) that aren't in `keep` from memory and disk.
    func removeFilterShards(keeping keep: Set<String>) async {
        for hash in lists.keys where hash.hasPrefix("f") && !keep.contains(hash) { lists[hash] = nil }
        guard let store else { return }
        let identifiers = await withCheckedContinuation { (continuation: CheckedContinuation<[String], Never>) in
            store.getAvailableContentRuleListIdentifiers { continuation.resume(returning: $0 ?? []) }
        }
        for identifier in identifiers where identifier.hasPrefix("aere-f") || identifier.hasPrefix("aere-probe-") {
            let hash = String(identifier.dropFirst("aere-".count))
            guard !keep.contains(hash) else { continue }
            try? await store.removeContentRuleList(forIdentifier: identifier)
        }
    }
}
