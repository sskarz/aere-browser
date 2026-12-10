//
//  FakeTidyResponder.swift
//  Aere Browser
//
//  (M16b) What the fake engine answers for Tidy Tabs under the XCTest host and `--ui-testing`: deterministic, from a
//  small keyword table over the title and host (never the real model). Tests replace it per task with
//  `fake.respond(to: .tidyGroups) { … }` to script malformed answers, and can build on `plan(for:)` / `TidyPlanValidator.groupsOnlyJSON(for:)`.
//
//  Partition: tabs whose lower-cased title or host contains a keyword of a topic share that topic; a topic with two or
//  more tabs becomes a group named after it; the rest stay ungrouped; tabs with no keyword group by host when two share
//  one. Merge: units whose names (or topics) match are merged.
//

import Foundation

nonisolated enum FakeTidyResponder {
    /// Topic name → keywords (lower case).
    static let topics: [(name: String, words: [String])] = [
        ("Travel", ["flight", "hotel", "trip", "itinerary", "rome", "kyoto", "train", "travel", "airline", "booking"]),
        ("Cooking", ["recipe", "cook", "kitchen", "dinner", "grocery", "restaurant", "menu", "noodle"]),
        ("Swift Coding", ["swift", "xcode", "github", "code", "api", "docs", "developer", "stack overflow"]),
        ("Shopping", ["cart", "basket", "order", "shop", "store", "deliver", "vacuum"]),
        ("Project Notes", ["notes", "tasks", "task board", "project", "meeting"]),
        ("Music", ["song", "album", "playlist", "music", "concert"]),
    ]

    /// Parses `id | title | host | group` lines.
    static func tabs(in text: String) -> [(id: String, title: String, host: String)] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.components(separatedBy: " | ")
            guard parts.count >= 2 else { return nil }
            return (parts[0], parts[1], parts.count > 2 ? parts[2] : "")
        }
    }

    static func topic(title: String, host: String) -> String? {
        let text = (title + " " + host).lowercased()
        return topics.first { entry in entry.words.contains { text.contains($0) } }?.name
    }

    /// The block named `label` in a recorded request.
    static func block(_ label: String, in request: FakeAIEngine.RecordedRequest) -> String {
        request.untrusted.first { $0.label == label }?.text ?? ""
    }

    /// The fake's partition of a request's tab lines.
    static func plan(for request: FakeAIEngine.RecordedRequest) -> TidyPlan {
        let isMerge = request.taskID == AITask.tidyGroupsMerge.id
        let tabs = tabs(in: block(isMerge ? "units" : "tabs", in: request))
        if isMerge { return mergePlan(tabs) }
        var order: [String] = []
        var members: [String: [String]] = [:]
        var loose: [String] = []
        for tab in tabs {
            if let name = topic(title: tab.title, host: tab.host) {
                if members[name] == nil { order.append(name) }
                members[name, default: []].append(tab.id)
            } else {
                loose.append(tab.id)
            }
        }
        // No topic: two tabs of one host belong together.
        var byHost: [String: [String]] = [:]
        for tab in tabs where loose.contains(tab.id) && !tab.host.isEmpty && tab.host != "-" { byHost[tab.host, default: []].append(tab.id) }
        var groups: [TidyGroup] = []
        var ungrouped: [String] = []
        for name in order {
            if let ids = members[name], ids.count >= 2 { groups.append(TidyGroup(name: name, ids: ids)) } else { ungrouped += members[name] ?? [] }
        }
        var hosted = Set<String>()
        for tab in tabs where loose.contains(tab.id) {
            if let ids = byHost[tab.host], ids.count >= 2, !hosted.contains(tab.host) {
                hosted.insert(tab.host)
                groups.append(TidyGroup(name: String(tab.host.prefix(24)), ids: ids))
            }
        }
        let grouped = Set(groups.flatMap(\.ids))
        ungrouped += loose.filter { !grouped.contains($0) }
        let ungroupedSet = Set(ungrouped)
        return TidyPlan(groups: groups, ungrouped: tabs.map(\.id).filter { ungroupedSet.contains($0) })
    }

    /// Merge units (`g0 | Name (4 tabs) | titles`, or a tab `t5 | Title | host`): same topic merges.
    private static func mergePlan(_ units: [(id: String, title: String, host: String)]) -> TidyPlan {
        var order: [String] = []
        var members: [String: [String]] = [:]
        var none: [String] = []
        for unit in units {
            let isGroup = unit.id.hasPrefix("g")
            let name = isGroup ? String(unit.title.split(separator: "(").first ?? "").trimmingCharacters(in: .whitespaces) : ""
            let key = isGroup ? name.lowercased() : (topic(title: unit.title, host: unit.host)?.lowercased() ?? "")
            if key.isEmpty { none.append(unit.id); continue }
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(unit.id)
        }
        var groups: [TidyGroup] = []
        var ungrouped = none
        for key in order {
            let ids = members[key] ?? []
            if ids.count >= 2 {
                let display = topics.first { $0.name.lowercased() == key }?.name ?? key.capitalized
                groups.append(TidyGroup(name: String(display.prefix(24)), ids: ids))
            } else { ungrouped += ids }
        }
        let set = Set(ungrouped)
        return TidyPlan(groups: groups, ungrouped: units.map(\.id).filter { set.contains($0) })
    }

    /// The fake's categories: the topics that two or more of the (sampled) tabs share.
    static func vocabJSON(for request: FakeAIEngine.RecordedRequest) -> String {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for tab in tabs(in: block("tabs", in: request)) {
            if let name = topic(title: tab.title, host: tab.host) {
                if counts[name] == nil { order.append(name) }
                counts[name, default: 0] += 1
            }
        }
        let names = order.filter { counts[$0, default: 0] >= 2 }
        let data = (try? JSONSerialization.data(withJSONObject: ["categories": names], options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The fake's assignment: a tab's topic when it is one of the offered categories, else none.
    static func assignJSON(for request: FakeAIEngine.RecordedRequest) -> String {
        let categories = Set(block("categories", in: request).split(separator: "\n").map(String.init))
        let entries = tabs(in: block("tabs", in: request)).map { tab -> [String: String] in
            let name = topic(title: tab.title, host: tab.host) ?? "none"
            return ["id": tab.id, "category": categories.contains(name) ? name : "none"]
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["assignments": entries], options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The fake's cluster names: `c3 | 4 tabs | Title (host); Title (host)` -> the topic most samples share, else "none".
    static func nameJSON(for request: FakeAIEngine.RecordedRequest) -> String {
        let entries = block("clusters", in: request).split(separator: "\n").compactMap { line -> [String: String]? in
            let parts = line.components(separatedBy: " | ")
            guard parts.count >= 3 else { return nil }
            var counts: [String: Int] = [:]
            var order: [String] = []
            for sample in parts[2].components(separatedBy: "; ") {
                if let name = topic(title: sample, host: "") {
                    if counts[name] == nil { order.append(name) }
                    counts[name, default: 0] += 1
                }
            }
            let best = order.max { counts[$0, default: 0] < counts[$1, default: 0] }
            return ["id": parts[0], "name": best ?? "none"]
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["clusters": entries], options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The fake's refine answer: a left-over tab joins the group named like its topic, else none.
    static func refineJSON(for request: FakeAIEngine.RecordedRequest) -> String {
        let names = Set(block("groups", in: request).split(separator: "\n").compactMap { $0.components(separatedBy: " (").first })
        let entries = tabs(in: block("tabs", in: request)).map { tab -> [String: String] in
            let name = topic(title: tab.title, host: tab.host) ?? "none"
            return ["id": tab.id, "category": names.contains(name) ? name : "none"]
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["assignments": entries], options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Installs the default answers on the fake engine.
    static func install(on fake: FakeAIEngine) {
        for task in [AITask.tidyGroups, AITask.tidyGroupsMerge] {
            fake.respond(to: task) { request in .json(TidyPlanValidator.groupsOnlyJSON(for: plan(for: request))) }
        }
        fake.respond(to: .tidyVocab) { request in .json(vocabJSON(for: request)) }
        fake.respond(to: .tidyAssign) { request in .json(assignJSON(for: request)) }
        fake.respond(to: .tidyName) { request in .json(nameJSON(for: request)) }
        fake.respond(to: .tidyRefine) { request in .json(refineJSON(for: request)) }
    }
}
