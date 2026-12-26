//
//  SyncChoices.swift
//  Aere Browser
//
//  (Sync) The choices a person made in Settings that are the same on every Mac: the search engine, who is asked ("Ask AI with"), search keywords, keyboard
//  shortcuts and Flight Paths. Read as entities, and a plan for them carried out through the places Settings itself uses.
//

import Foundation

enum SyncChoices {
    /// Record ids; they never change.
    static let searchEngine = "searchEngine", flightPathFallback = "flightPathFallback", flightPathsInAere = "flightPathsInAere", askProvider = "askProvider"

    static func entities(_ settings: AereSettings, _ paths: AirTrafficControl) -> [SyncEntity] {
        var result = [
            SyncEntity(kind: .choice, id: searchEngine, fields: ["value": settings.searchEngine.rawValue]),
            SyncEntity(kind: .choice, id: flightPathFallback, fields: ["space": paths.fallbackSpaceID?.uuidString]),
            SyncEntity(kind: .choice, id: flightPathsInAere, fields: ["value": paths.routesInAppLinks ? "1" : "0"]),
        ]
        // (Only once there is one: an Aere that is new here with none must not take away the others'.)
        if let ask = AskProvider.synced(settings.askProvider, customTemplate: settings.askCustomTemplate) { result.append(SyncEntity(kind: .choice, id: askProvider, fields: ["value": ask])) }
        result += settings.siteSearch.engines.map { engine in
            SyncEntity(kind: .keyword, id: engine.id.uuidString, fields: ["keyword": engine.keyword, "name": engine.name, "template": SiteSearchEngine.withoutSignIn(engine.template)],
                       list: SyncKind.keyword.rawValue, isShipped: SiteSearchEngine.defaults.contains(engine))
        }
        result += BrowserShortcut.all.compactMap { shortcut in
            settings.shortcuts.overrides[shortcut].map { combos in
                SyncEntity(kind: .shortcut, id: shortcut.id, fields: ["keys": combos.map(\.storageString).joined(separator: "\n")])
            }
        }
        result += paths.rules.map { rule in
            SyncEntity(kind: .route, id: rule.id.uuidString,
                       fields: ["match": rule.kind.rawValue, "pattern": rule.pattern, "space": rule.targetSpaceID?.uuidString, "on": rule.isEnabled ? "1" : "0"],
                       list: SyncKind.route.rawValue)
        }
        return result
    }

    static func apply(_ plan: SyncPlan, _ settings: AereSettings, _ paths: AirTrafficControl) {
        let gone = Set(plan.removals.map { $0.kind.recordName($0.id) })
        func puts(_ kind: SyncKind) -> [SyncEntity] { plan.puts.filter { $0.kind == kind } }
        /// A list with the plan's things put in and taken out, in the plan's order.
        func changed<Thing>(_ old: [Thing], _ kind: SyncKind, id: (Thing) -> UUID, make: (SyncEntity, Thing?) -> Thing?) -> [Thing] {
            var list = old.filter { !gone.contains(kind.recordName(id($0).uuidString)) }
            for put in puts(kind) {
                let index = list.firstIndex { id($0).uuidString == put.id }
                guard let new = make(put, index.map { list[$0] }) else { continue }
                if let index { list[index] = new } else { list.append(new) }
            }
            let order = Workspace.syncOrder(list.map(id), following: (plan.lists[kind.rawValue] ?? list.map { id($0).uuidString }).compactMap(UUID.init(uuidString:)))
            return order.compactMap { wanted in list.first { id($0) == wanted } }
        }

        for put in puts(.choice) {
            switch put.id {
            case searchEngine: if let engine = put["value"].flatMap(SearchEngine.init(rawValue:)) { settings.setSearchEngine(engine) }
            case flightPathFallback: paths.setFallback(spaceID: put["space"].flatMap(UUID.init(uuidString:)))
            case flightPathsInAere: paths.setRoutesInAppLinks(put["value"] == "1")
            case askProvider:
                guard let ask = put["value"].flatMap(AskProvider.fromSync) else { continue }
                if let template = ask.customTemplate, template != SiteSearchEngine.withoutSignIn(settings.askCustomTemplate) { settings.setAskCustomTemplate(template) }
                settings.setAskProvider(ask.provider)
            default: break
            }
        }
        if gone.contains(SyncKind.choice.recordName(askProvider)) { settings.setAskProvider(.none) }
        if !puts(.keyword).isEmpty || plan.lists[SyncKind.keyword.rawValue] != nil || plan.removals.contains(where: { $0.kind == .keyword }) {
            settings.siteSearch.replaceAll(changed(settings.siteSearch.engines, .keyword, id: \.id) { put, old in
                guard let id = UUID(uuidString: put.id), let keyword = put["keyword"], let name = put["name"], var template = put["template"] else { return nil }
                if let own = old?.template, SiteSearchEngine.withoutSignIn(own) == template { template = own }
                return SiteSearchEngine(id: id, keyword: keyword, name: String(Workspace.cleanedName(name).prefix(SiteSearchEngine.maxNameLength)), template: template)
            })
        }
        var keys: [BrowserShortcut: [KeyCombo]?] = [:]
        for shortcut in BrowserShortcut.all where gone.contains(SyncKind.shortcut.recordName(shortcut.id)) { keys[shortcut] = .some(nil) }
        for put in puts(.shortcut) {
            guard let shortcut = BrowserShortcut.all.first(where: { $0.id == put.id }), let text = put["keys"] else { continue }
            keys[shortcut] = text.split(separator: "\n").compactMap { KeyCombo(storageString: String($0)) }
        }
        if !keys.isEmpty { settings.shortcuts.apply(keys) }
        if !puts(.route).isEmpty || plan.lists[SyncKind.route.rawValue] != nil || plan.removals.contains(where: { $0.kind == .route }) {
            paths.replaceRules(changed(paths.rules, .route, id: \.id) { put, old in
                guard let id = UUID(uuidString: put.id), let kind = put["match"].flatMap(ATCMatchKind.init(rawValue:)), let pattern = put["pattern"] else { return nil }
                return ATCRuleRecord(id: id, sortOrder: 0, kind: kind, pattern: pattern, targetSpaceID: put["space"].flatMap(UUID.init(uuidString:)),
                                     isEnabled: put["on"] != "0", createdAt: old?.createdAt ?? Date())
            })
        }
    }
}
