//
//  PhoneSorter.swift
//  AereBrowserKit
//
//  (iPhone browser) Asks Apple's on-device model which tabs belong together, with the Mac's own prompts and checks (Tidy Tabs). Only titles,
//  hosts and the names of their folders are read, and nothing leaves the phone.
//

#if !os(Linux)
import Foundation
import FoundationModels

@MainActor
public enum PhoneSorter {
    public enum Answer {
        case groups([PhoneSort.Group])
        case trouble(String)
        case cancelled
    }

    /// This iPhone has the model, or can get it. Else sorting isn't offered.
    public static var isOffered: Bool { AppleFoundationEngine.map(SystemLanguageModel.default.availability) != .unavailable(.deviceNotEligible) }

    public static let mostTabs = 400

    /// `tabs`: `PhoneSidebar.sortable`. `folder`: the name of the folder a tab is in, a hint for the model.
    public static func sort(_ tabs: [PhoneItem], folder: (PhoneItem) -> String?) async -> Answer {
        let service = AIService()
        if case .unavailable(let reason) = service.availability { return .trouble(words(for: reason)) }
        let tabs = Array(tabs.prefix(mostTabs)), shown = tabs.enumerated().map { TidyTab(id: "t\($0)", title: $1.shownTitle, url: $1.url, group: folder($1)) }
        let planner = TidyTabsPlanner(service: service, isIncognito: false, deadline: Date(timeIntervalSinceNow: 90), strategy: .auto)
        do {
            let plan = try await planner.plan(for: shown, hadExistingGroups: shown.contains { $0.group != nil }).plan
            let ids = Dictionary(uniqueKeysWithValues: zip(shown.map(\.id), tabs.map(\.id)))
            return plan.groups.isEmpty ? .trouble("These tabs have no topic in common") : .groups(plan.groups.map { PhoneSort.Group(name: PhoneSort.Group.title($0.name), tabs: $0.ids.compactMap { ids[$0] }) })
        } catch let failure as AIFailure { return failure == .cancelled ? .cancelled : .trouble(words(for: failure)) } catch is CancellationError { return .cancelled } catch {
            return .trouble("Sorting didn\u{2019}t work")
        }
    }

    private static func words(for failure: AIFailure) -> String {
        switch failure {
        case .unavailable(let reason): words(for: reason)
        case .timedOut: "Sorting took too long"
        case .busy: "The model is busy, try again in a moment"
        case .unsupportedLanguage: "Apple\u{2019}s model can\u{2019}t read this language"
        default: "Sorting didn\u{2019}t work"
        }
    }

    private static func words(for reason: AIUnavailableReason) -> String {
        switch reason {
        case .appleIntelligenceOff: "Sorting needs Apple Intelligence: turn it on in the Settings app"
        case .deviceNotEligible: "This iPhone can\u{2019}t run Apple\u{2019}s model"
        default: "Apple Intelligence is still downloading, try again later"
        }
    }
}

// MARK: - What the Mac's files ask for by name

/// The Mac's has the person's switches, a queue and the battery rules. Here a press starts one run at a time.
final class AIService {
    private let engine = AppleFoundationEngine()
    var availability: AIAvailability { engine.availability }
    var contextSize: Int { engine.contextSize }
    func tokenCount(_ text: String) async -> Int { await engine.tokenCount(of: text) }
    func supports(language: String) -> Bool { engine.supports(language: language) }
    func stream(_ request: AIRequest) -> AsyncThrowingStream<String, Error> { engine.stream(request) }
    func generate(_ request: AIRequest, schema: GenerationSchema) async throws -> GeneratedContent {
        if let deadline = request.deadline, deadline < Date() { throw AIFailure.timedOut }
        return try await engine.generate(request, schema: schema)
    }
}

/// Sorting by meaning first, for long lists, needs a second model on the Mac. The phone doesn't have it: the planner then lets the first one read
/// every tab.
nonisolated protocol PageEmbedder: AnyObject, Sendable {
    var status: EmbedderStatus { get }
    func embed(_ text: String) -> EmbeddedVector?
}
nonisolated enum EmbedderStatus { case ready, assetsMissing }
nonisolated struct EmbeddedVector: Sendable { var values: [Float] }

nonisolated enum AIPowerRestriction: Sendable, Hashable {
    case none
    var code: String { "none" }
}

/// Where a feed may send Aere on to: never without protection.
nonisolated enum ChromeWebStore {
    static func isAllowedRedirect(to url: URL, from original: URL?) -> Bool { url.scheme?.lowercased() == "https" && url.host() != nil }
}

nonisolated struct AereBuildIdentity {
    static let current = AereBuildIdentity(), isTestProcess = false
    var keychainServicePrefix: String { "aere.phone." }
}
#endif
