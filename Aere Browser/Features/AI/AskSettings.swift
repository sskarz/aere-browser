//
//  AskSettings.swift
//  Aere Browser
//
//  Who "Ask AI with" asks (`AskProvider`), as Settings keeps it.
//

import Foundation

extension AereSettings {
    static let askProviderKey = "aere.ai.askProvider"
    static let askCustomTemplateKey = "aere.ai.askCustomTemplate"

    var askProvider: AskProvider {
        defaults.string(forKey: Self.askProviderKey).flatMap(AskProvider.init(rawValue:)) ?? .none
    }

    var askCustomTemplate: String { defaults.string(forKey: Self.askCustomTemplateKey) ?? "" }

    func setAskProvider(_ provider: AskProvider) {
        guard provider != askProvider else { return }
        if provider == .none { defaults.removeObject(forKey: Self.askProviderKey) } else { defaults.set(provider.rawValue, forKey: Self.askProviderKey) }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// Saves the custom address when it is a valid template (returns the problem otherwise; nothing is saved).
    @discardableResult
    func setAskCustomTemplate(_ template: String) -> SiteSearchEngine.Problem? {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: Self.askCustomTemplateKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
            return nil
        }
        switch SiteSearchEngine.validated(keyword: "ask", name: "Custom", template: trimmed, existing: []) {
        case .failure(let problem): return problem
        case .success(let engine):
            defaults.set(engine.template, forKey: Self.askCustomTemplateKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
            return nil
        }
    }

    /// The destination the Command Bar's "Ask" row would open for `question` (nil: no row).
    func askDestination(for question: String) -> AskAIDestination? {
        AskAI.destination(for: question, provider: askProvider, customTemplate: askCustomTemplate)
    }
}
