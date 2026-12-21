//
//  AskProvider.swift
//  Aere Browser
//
//  (M16d) "Ask <provider>" rows in the Command Bar (Arc's "Ask ChatGPT"). This is NOT on-device AI and does not use the
//  on-device master switch: the row opens the provider's own website in a new tab with the question filled in, signed
//  in with the user's own account in that profile. Only the typed question is used, only when the user picks the row;
//  never page text, tabs or history. Chosen in Settings ▸ Search ▸ "Ask AI with" (`aere.ai.askProvider`, default none = no
//  row; custom = `aere.ai.askCustomTemplate`, validated exactly like a site-search template).
//
//  Prefill evidence (docs/features/m16-previews-ask-history.md): a provider has a `prefillTemplate` only where a
//  public page or the vendor's own help documents a query parameter that fills the prompt box (and Aere's live tests
//  confirm it). (Ask auto-submit, 2026-12-13) Either way Aere then puts the question in the provider's box and sends it
//  (`submitPlan`, `AskAutoSubmit.swift`); the copy card is only the fallback when that can't be done.
//

import Foundation

nonisolated enum AskProvider: String, CaseIterable, Sendable, Equatable {
    case none, chatGPT, gemini, claude, perplexity, copilot, mistral, custom

    var title: String {
        switch self {
        case .none: "None"
        case .chatGPT: "ChatGPT"
        case .gemini: "Gemini"
        case .claude: "Claude"
        case .perplexity: "Perplexity"
        case .copilot: "Copilot"
        case .mistral: "Mistral Le Chat"
        case .custom: "Custom…"
        }
    }

    /// The prefill address with `%s` for the question; nil when the provider has no reliable one.
    var prefillTemplate: String? {
        switch self {
        case .chatGPT: "https://chatgpt.com/?q=%s"
        case .claude: "https://claude.ai/new?q=%s"
        case .perplexity: "https://www.perplexity.ai/search?q=%s"
        // (Ask auto-submit) Fills the box without sending (live probe 2026-12-13); Aere presses Send.
        case .mistral: "https://chat.mistral.ai/chat?q=%s"
        default: nil
        }
    }

    /// (Ask auto-submit) How Aere puts the question in the provider's box and sends it (`AskAutoSubmit.swift`). The
    /// selectors are only a head start: a generic search for the message box and send button follows them, so a site
    /// redesign degrades to the generic search, then to the copy card, never to a wrong action.
    ///
    /// Modes and selectors from a live probe of each site in WKWebView, signed out (2026-12-13): ChatGPT's and
    /// Perplexity's addresses send the question by themselves (watch); Mistral's `?q=` fills the box but doesn't send
    /// (prefill); Gemini ignores `?q=` (fill: its Quill box takes execCommand insertText, Send appears with text);
    /// Claude and Copilot need an account (signed out: Claude goes to /login keeping the question, Copilot moved to
    /// copilot.com and shows a sign-in wall), so Aere waits for the sign-in, then sends.
    var submitPlan: AskSubmitPlan? {
        switch self {
        case .chatGPT:
            AskSubmitPlan(mode: .watch, hosts: ["chatgpt.com", "chat.openai.com"],
                          composerSelectors: ["#prompt-textarea", "textarea[aria-label=\"Chat with ChatGPT\"]"],
                          sendSelectors: ["#composer-submit-button", "button[data-testid=\"send-button\"]",
                                          "button[aria-label=\"Send message\"]", "button[aria-label=\"Send prompt\"]"])
        case .claude:
            AskSubmitPlan(mode: .prefill, hosts: ["claude.ai"],
                          composerSelectors: ["div.ProseMirror[contenteditable=\"true\"]", "[data-testid=\"chat-input\"]"],
                          sendSelectors: ["button[aria-label=\"Send message\"]", "button[aria-label=\"Send Message\"]"])
        case .perplexity:
            AskSubmitPlan(mode: .watch, hosts: ["perplexity.ai"],
                          composerSelectors: ["#ask-input", "[contenteditable=\"true\"][aria-placeholder^=\"Ask\"]", "textarea[placeholder^=\"Ask\"]"],
                          sendSelectors: ["button[aria-label=\"Submit\"]", "button[data-testid=\"submit-button\"]"])
        case .gemini:
            AskSubmitPlan(mode: .fill, hosts: ["gemini.google.com"],
                          composerSelectors: ["div.ql-editor[contenteditable=\"true\"][aria-label*=\"prompt\"]", "rich-textarea div.ql-editor[contenteditable=\"true\"]"],
                          sendSelectors: ["button[aria-label=\"Send message\"]", "button.send-button"])
        case .copilot:
            AskSubmitPlan(mode: .fill, hosts: ["copilot.microsoft.com", "copilot.com"],
                          composerSelectors: ["textarea#userInput", "textarea[data-testid=\"composer-input\"]"],
                          sendSelectors: ["button[data-testid=\"submit-button\"]", "button[aria-label=\"Submit message\"]"])
        case .mistral:
            AskSubmitPlan(mode: .prefill, hosts: ["chat.mistral.ai"],
                          composerSelectors: ["div.ProseMirror[contenteditable=\"true\"]", "textarea[name=\"message.text\"]"],
                          sendSelectors: ["button[type=\"submit\"][aria-label=\"Send\"]", "button[aria-label=\"Send question\"]"])
        case .none, .custom:
            nil
        }
    }

    /// Where a provider without a prefill address is opened.
    var homeURL: URL? {
        switch self {
        case .gemini: URL(string: "https://gemini.google.com/app")
        case .copilot: URL(string: "https://copilot.microsoft.com/")
        case .mistral: URL(string: "https://chat.mistral.ai/chat")
        default: nil
        }
    }
}

/// What picking an "Ask" row does.
nonisolated struct AskAIDestination: Equatable, Sendable {
    var providerName: String
    var url: URL
    var question: String
    /// The question is NOT in the address: show it with a Copy button after opening `url`.
    var needsPaste: Bool
    /// The question was longer than `AskAI.maxQuestionLength` and was cut for the copy card.
    var wasShortened = false
    /// (Ask auto-submit) How Aere puts the question in the page's box and sends it; nil = the copy card at once (when
    /// `needsPaste`) or nothing more (the address did it all).
    var submit: AskSubmitPlan?
}

nonisolated enum AskAI {
    static let maxQuestionLength = 2000
    static let maxAddressLength = 4000

    /// The row's destination for `question`, or nil when there is no row (no provider, an empty question, a bad custom
    /// address).
    static func destination(for rawQuestion: String, provider: AskProvider, customTemplate: String) -> AskAIDestination? {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, provider != .none else { return nil }
        let template: String?
        let name: String
        switch provider {
        case .custom:
            guard case .success(let engine) = SiteSearchEngine.validated(keyword: "ask", name: "Custom", template: customTemplate, existing: []) else {
                return nil
            }
            template = engine.template
            name = URL(string: engine.template.replacingOccurrences(of: "%s", with: "x"))?.host(percentEncoded: false) ?? "AI"
        default:
            template = provider.prefillTemplate
            name = provider.title
        }
        if let template, question.count <= maxQuestionLength {
            let engine = SiteSearchEngine(id: UUID(), keyword: "ask", name: name, template: template)
            if let url = engine.url(for: question), url.absoluteString.count <= maxAddressLength {
                return AskAIDestination(providerName: name, url: url, question: question, needsPaste: false,
                                        submit: submitPlan(for: provider, url: url, addressHasQuestion: true))
            }
        }
        // No reliable prefill (or too long for an address): the provider's page, and the question to copy.
        let home: URL?
        if provider == .custom, let template {
            home = URL(string: template.replacingOccurrences(of: "%s", with: ""))
                .flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
                .flatMap { components -> URL? in var c = components; c.query = nil; return c.url }
        } else if let template, let url = URL(string: template.replacingOccurrences(of: "%s", with: "")) {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.query = nil
            home = components?.url
        } else {
            home = provider.homeURL
        }
        guard let home else { return nil }
        let shortened = question.count > maxQuestionLength
        return AskAIDestination(providerName: name, url: home, question: String(question.prefix(maxQuestionLength)), needsPaste: true,
                                wasShortened: shortened,
                                // A cut question is never sent as if it were whole: the card says it was shortened.
                                submit: shortened ? nil : submitPlan(for: provider, url: home, addressHasQuestion: false))
    }

    /// The auto-submit plan for a destination: built-in providers' own plan (`.fill` when the address can't carry the
    /// question); a custom address only gets `.watch` (press send if its page left the question unsent in a box), and
    /// nothing when the question isn't in its address (Aere never types into an arbitrary site).
    static func submitPlan(for provider: AskProvider, url: URL, addressHasQuestion: Bool) -> AskSubmitPlan? {
        if provider == .custom {
            guard addressHasQuestion, let host = url.host(percentEncoded: false)?.lowercased() else { return nil }
            return AskSubmitPlan(mode: .watch, hosts: [host], mayType: false)
        }
        guard var plan = provider.submitPlan else { return nil }
        if !addressHasQuestion { plan.mode = .fill }
        return plan
    }
}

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
