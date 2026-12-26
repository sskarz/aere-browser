//
//  AirTrafficControl.swift
//  Aere Browser
//
//  Air Traffic Control (M6, F4.1): ordered rules that decide where a web link from another app opens — a
//  Space (and so that Space's profile) or Little Arc. The first enabled rule that matches wins; links no
//  rule matches go to the fallback (Little Arc unless the user picked a Space). A rule whose Space was
//  deleted is skipped, and a fallback Space that was deleted falls back to Little Arc, so a link always
//  opens somewhere.
//
//  The rules live in the persistent Workspace (`workspace.airTraffic`) and are stored in `atc_rules`
//  (v1 + the v4 `is_enabled` column); the fallback is the meta key `atc_fallback_space_id`.
//
//  (M15b) Optionally (off by default; meta key `atc_route_in_app_links`) links clicked inside Aere that open a
//  new tab — target=_blank, ⌘-click, middle-click — go through the same rules when they lead to another site.
//  Only an explicit rule moves such a link (never the fallback), and a rule pointing at the link's own Space
//  changes nothing, so ordinary browsing is untouched.
//

import Foundation

@MainActor
final class AirTrafficControl {
    static let fallbackKey = "atc_fallback_space_id"
    /// (M15b) "1" = route links clicked inside Aere too; absent = only links from other apps.
    static let inAppLinksKey = "atc_route_in_app_links"

    private(set) var rules: [ATCRuleRecord]
    /// Where unmatched links go: a Space, or nil for Little Arc.
    private(set) var fallbackSpaceID: UUID?
    /// (M15b) Whether links clicked inside Aere are routed too (off by default).
    private(set) var routesInAppLinks: Bool
    private let store: AereStore?
    /// Answers whether a Space still exists (the Workspace).
    private let spaceExists: (UUID) -> Bool

    init(rules: [ATCRuleRecord], fallbackSpaceID: UUID?, routesInAppLinks: Bool = false, store: AereStore?,
         spaceExists: @escaping (UUID) -> Bool) {
        self.rules = rules.sorted { ($0.sortOrder, $0.createdAt) < ($1.sortOrder, $1.createdAt) }
        self.fallbackSpaceID = fallbackSpaceID
        self.routesInAppLinks = routesInAppLinks
        self.store = store
        self.spaceExists = spaceExists
    }

    // MARK: Matching (`validated`, `matches`: FlightPathRule.swift)

    /// The first enabled rule that matches `url` and still has somewhere to send it.
    func matchingRule(for url: URL) -> ATCRuleRecord? {
        rules.first { rule in
            rule.isEnabled && Self.matches(rule.kind, pattern: rule.pattern, url: url)
                && (rule.targetSpaceID.map(spaceExists) ?? true)
        }
    }

    /// Where `url` opens: the first matching rule's target, else the fallback, else Little Arc.
    func route(_ url: URL) -> ExternalURLRoute {
        if let rule = matchingRule(for: url) {
            return rule.targetSpaceID.map { .space($0) } ?? .littleArc(spaceID: nil)
        }
        if let fallback = fallbackSpaceID, spaceExists(fallback) { return .space(fallback) }
        return .littleArc(spaceID: nil)
    }

    /// (M15b) Where a link clicked inside Aere (opening a new tab from a page in `sourceSpaceID` showing
    /// `sourceURL`) goes instead of a tab next to its opener, or nil to open it as usual: the setting is off, the
    /// link isn't http(s), it stays on the same site, no enabled rule matches, or the rule's Space is the
    /// opener's own.
    func inAppRoute(for url: URL, from sourceURL: URL?, sourceSpaceID: UUID?) -> ExternalURLRoute? {
        guard routesInAppLinks, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        if let sourceHost = sourceURL?.host()?.lowercased(), Workspace.site(ofHost: sourceHost) == Workspace.site(ofHost: host) {
            return nil
        }
        guard let rule = matchingRule(for: url) else { return nil }
        guard let target = rule.targetSpaceID else { return .littleArc(spaceID: sourceSpaceID) }
        return target == sourceSpaceID ? nil : .space(target)
    }

    // MARK: Editing

    /// (M15b) The "links clicked inside Aere" switch.
    func setRoutesInAppLinks(_ on: Bool) {
        guard on != routesInAppLinks else { return }
        routesInAppLinks = on
        store?.setMeta(Self.inAppLinksKey, on ? "1" : nil)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    @discardableResult
    func addRule(kind: ATCMatchKind, pattern: String, targetSpaceID: UUID?) throws -> ATCRuleRecord {
        let normalized = try Self.validated(pattern, kind: kind)
        let rule = ATCRuleRecord(id: UUID(), sortOrder: rules.count, kind: kind, pattern: normalized,
                                 targetSpaceID: targetSpaceID, isEnabled: true, createdAt: Date())
        rules.append(rule)
        save()
        return rule
    }

    func setEnabled(_ id: UUID, _ enabled: Bool) {
        guard let index = rules.firstIndex(where: { $0.id == id }), rules[index].isEnabled != enabled else { return }
        rules[index].isEnabled = enabled
        save()
    }

    /// Moves a rule one place up (earlier rules win).
    func moveUp(_ id: UUID) {
        guard let index = rules.firstIndex(where: { $0.id == id }), index > 0 else { return }
        rules.swapAt(index, index - 1)
        save()
    }

    /// Moves a rule one place down.
    func moveDown(_ id: UUID) {
        guard let index = rules.firstIndex(where: { $0.id == id }), index < rules.count - 1 else { return }
        rules.swapAt(index, index + 1)
        save()
    }

    /// Changes what a rule matches and where it sends links. It keeps its place and stays on or off.
    func updateRule(_ id: UUID, kind: ATCMatchKind, pattern: String, targetSpaceID: UUID?) throws {
        let normalized = try Self.validated(pattern, kind: kind)
        guard let index = rules.firstIndex(where: { $0.id == id }) else { throw ATCError.notFound }
        rules[index].kind = kind
        rules[index].pattern = normalized
        rules[index].targetSpaceID = targetSpaceID
        save()
    }

    /// Answers the deleted rule, for `restoreRule`.
    @discardableResult
    func deleteRule(_ id: UUID) -> ATCRuleRecord? {
        guard let rule = rules.first(where: { $0.id == id }) else { return nil }
        places.note(id, in: rules.map(\.id))
        rules.removeAll { $0.id == id }
        save()
        return rule
    }

    private var places = RemovedPlaces<UUID>()

    /// Undo of `deleteRule`: the same rule in its old place (the first match wins, so the place matters).
    func restoreRule(_ rule: ATCRuleRecord) {
        guard !rules.contains(where: { $0.id == rule.id }) else { return }
        rules.insert(rule, at: places.place(of: rule.id, in: rules.map(\.id)))
        save()
    }

    func setFallback(spaceID: UUID?) {
        guard fallbackSpaceID != spaceID else { return }
        fallbackSpaceID = spaceID
        store?.setMeta(Self.fallbackKey, spaceID?.uuidString)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// A Space went away: a fallback pointing at it reverts to Little Arc. Rules keep their (dead) target so
    /// the editor can show them, but `route` skips them.
    func spaceWasDeleted(_ id: UUID) {
        if fallbackSpaceID == id { setFallback(spaceID: nil) }
    }

    /// (Sync) The rules as another Mac left them, in order. One whose pattern isn't valid here is left out.
    func replaceRules(_ new: [ATCRuleRecord]) {
        let valid = new.compactMap { rule in
            // One that is here already stays, whatever the check says today.
            rules.contains(rule) ? rule : (try? Self.validated(rule.pattern, kind: rule.kind)).map { pattern in
                var rule = rule
                rule.pattern = pattern
                return rule
            }
        }
        guard valid != rules else { return }
        rules = valid
        save()
    }

    /// Posted after the rules, the fallback or the switch changed.
    nonisolated static let didChangeNotification = Notification.Name("AereFlightPathsDidChange")

    private func save() {
        for index in rules.indices { rules[index].sortOrder = index }
        store?.saveATCRules(rules)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
