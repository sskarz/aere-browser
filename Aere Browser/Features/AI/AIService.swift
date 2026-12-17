//
//  AIService.swift
//  Aere Browser
//
//  (M16a) The one place features ask for AI. One `AIService` per app session (`AereAppController.aiService`, rebuilt
//  with each test session), holding the engine (Apple's on-device model in the app, `FakeAIEngine` under tests), the
//  queue, the power source and the metrics.
//
//  Using it from a feature (all on the main actor; the model work runs off it):
//
//      let request = AIRequest(feature: .summarise, task: .summary,
//                              prompt: AIPrompt("Summarise the page in three bullets.",
//                                               untrusted: [AIUntrustedBlock(label: "page", text: pageText)]),
//                              isIncognito: workspace.isIncognito, language: pageLanguage)
//      // Streamed text (each element is the whole text so far):
//      do { for try await text in service.stream(request) { card.show(text) } }
//      catch let failure as AIFailure { card.show(AINotice.content(for: failure)) }
//      // Guided output (`@Generable` type; wrong shapes are `.malformedOutput`):
//      let tidy: TidyResult = try await service.generate(request, as: TidyResult.self)
//
//  Cancelling the calling Task (or ending iteration of the stream) cancels the request: a running one stops, a queued
//  one never starts. A request is refused before it queues (`AIFailure.unavailable(reason)`) when AI or the feature
//  is off, the window is incognito, the model isn't available, the language isn't supported, or (automatic work)
//  the power rules say wait. Features show `AINoticeView` for those.
//

import AppKit
import Foundation
import FoundationModels
import Observation
import os

/// Counters per task. Counts and timings only; never prompts, titles or page text.
nonisolated struct AIMetrics: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        var requests = 0
        var completed = 0
        var failed = 0
        var cancelled = 0
        var refused = 0
        /// Rough token estimates (the model's own count isn't asked for on every request).
        var tokensIn = 0
        var tokensOut = 0
        /// Seconds from start of the run to the first snapshot / the answer, one per completed request.
        var firstResultSeconds: [Double] = []
    }

    var tasks: [String: Entry] = [:]

    var total: Entry {
        var sum = Entry()
        for entry in tasks.values {
            sum.requests += entry.requests; sum.completed += entry.completed; sum.failed += entry.failed
            sum.cancelled += entry.cancelled; sum.refused += entry.refused
            sum.tokensIn += entry.tokensIn; sum.tokensOut += entry.tokensOut
            sum.firstResultSeconds += entry.firstResultSeconds
        }
        return sum
    }
}

@MainActor
@Observable
final class AIService {
    /// Posted (object: the service) when the status, availability or power restrictions change.
    static let statusDidChangeNotification = Notification.Name("AIServiceStatusDidChange")

    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "ai")
    /// The URL "Open Apple Intelligence Settings" opens.
    static let appleIntelligenceSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!

    @ObservationIgnored let queue = AIQueue()
    @ObservationIgnored private let isTesting: Bool
    @ObservationIgnored private let engineFactory: () -> AIEngine
    @ObservationIgnored private let powerFactory: () -> AIPowerSource
    @ObservationIgnored private var builtEngine: AIEngine?
    @ObservationIgnored private var builtPower: AIPowerSource?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    /// Set by `shutDown()`: a later `activate()` (something still asks the service for its engine) builds the engine only,
    /// and starts neither the power source nor the availability watcher, which nothing would stop again.
    @ObservationIgnored private var isShutDown = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Settings URLs opened (recorded, not opened, under tests).
    @ObservationIgnored private(set) var openedSystemURLs: [URL] = []
    /// Notice actions taken (`AINotice` buttons), as the reason code; tests read it.
    @ObservationIgnored private(set) var noticeActions: [String] = []

    private(set) var engineAvailability: AIAvailability = .unavailable(.turnedOff)
    private(set) var metrics = AIMetrics()

    /// True once the engine, the power source and the availability watcher exist. With AI switched off (the default)
    /// the real app builds none of them: no `FoundationModels` load, no Observation watcher, no IOKit run-loop source.
    var isActive: Bool { builtEngine != nil }

    /// The engine (built on first use).
    var engine: AIEngine { activate(); return builtEngine! }
    /// The power source (built on first use).
    var power: AIPowerSource { activate(); return builtPower! }

    /// The scriptable engine under tests; nil when the real one is in use.
    var fake: FakeAIEngine? { engine as? FakeAIEngine }

    /// `lazily`: build the engine and the power source when AI is first needed (the master switch on, or something asks
    /// for the model); otherwise now.
    init(engineFactory: @escaping () -> AIEngine, powerFactory: @escaping () -> AIPowerSource, isTesting: Bool,
         lazily: Bool = false) {
        self.engineFactory = engineFactory
        self.powerFactory = powerFactory
        self.isTesting = isTesting
        queue.onChange = { [weak self] in self?.statusMayHaveChanged() }
        observers.append(NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if AereSettings.shared.aiEnabled { self.activate() }
                self.statusMayHaveChanged()
            }
        })
        if !lazily || AereSettings.shared.aiEnabled { activate() }
    }

    /// Builds the engine, starts the power source and the availability watcher (once).
    private func activate() {
        guard builtEngine == nil else { return }
        let engine = engineFactory()
        let power = powerFactory()
        builtEngine = engine
        builtPower = power
        engineAvailability = engine.availability
        guard !isShutDown else { return }
        power.onChange = { [weak self] in self?.statusMayHaveChanged() }
        power.start()
        // Availability changes (the model finishes downloading, Apple Intelligence is switched on) arrive as events.
        let updates = engine.availabilityUpdates()
        watcher = Task { [weak self] in
            for await _ in updates {
                // Read the engine again: a queued event can be older than a refusal's fresh read (`refreshAvailability`).
                guard let self, let engine = self.builtEngine else { return }
                let live = engine.availability
                guard live != self.engineAvailability else { continue }
                self.engineAvailability = live
                self.statusMayHaveChanged()
            }
        }
    }

    /// The service for a launch: Apple's on-device model and the system's power state in the app; the fake engine and a
    /// simulated power state under the XCTest host / `--ui-testing` (unless the opt-in real-model test asked for the
    /// real engine: `AERE_REAL_AI=1` and `--ai-engine=apple`).
    /// `lazily` (tests only) overrides the default: lazy in the real app, eager under the test host.
    static func make(for options: AereLaunchOptions, lazily: Bool? = nil) -> AIService {
        let lazily = lazily ?? lazyOverride
        let testing = options.isXCTestHost || options.isUITesting
        let engineFactory: () -> AIEngine = {
            if options.aiUsesRealEngine { return AppleFoundationEngine() }
            let fake = FakeAIEngine()
            FakeTidyResponder.install(on: fake)  // (M16b) the fake's Tidy Tabs answers
            // `--ai-model-ready-after=N` (play-tests): counted from when the engine is built (launch, under --ui-testing).
            if let seconds = options.aiModelReadyAfter {
                fake.availability = .unavailable(.modelNotReady)
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { fake.availability = .available }
            }
            return fake
        }
        let powerFactory: () -> AIPowerSource = {
            testing ? SimulatedAIPowerSource(options.aiPower) : SystemAIPowerSource()
        }
        // The real app builds the model watcher and the power source only once AI is on (default off): zero work until then.
        return AIService(engineFactory: engineFactory, powerFactory: powerFactory, isTesting: testing, lazily: lazily ?? !testing)
    }

    /// Tests only: `make(for:)` without an explicit `lazily` uses this (a relaunched session then gets a lazy service,
    /// as the real app has). Reset it in `tearDown`.
    static var lazyOverride: Bool?

    /// Stops watching (the session ends).
    func shutDown() {
        isShutDown = true
        watcher?.cancel()
        watcher = nil
        builtPower?.stop()
        builtPower?.onChange = nil
        queue.onChange = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    // MARK: Status

    /// What Settings ▸ AI shows: the master switch, then the model's availability.
    var status: AIAvailability {
        guard AereSettings.shared.aiEnabled else { return .unavailable(.turnedOff) }
        activate()
        return engineAvailability
    }

    /// The model's availability alone (ignoring the Settings switch).
    var modelAvailability: AIAvailability { activate(); return engineAvailability }

    var powerSnapshot: AIPowerSnapshot { power.snapshot }

    /// (2026-12-17) Reads the model's availability again before saying no. The watcher's events can come late or not at
    /// all (after a macOS update re-downloads the model), and a stale "still downloading" must never outlive the download.
    private func refreshAvailability() {
        guard !isShutDown, let builtEngine else { return }
        let live = builtEngine.availability
        guard live != engineAvailability else { return }
        engineAvailability = live
        statusMayHaveChanged()
    }

    private func statusMayHaveChanged() {
        NotificationCenter.default.post(name: Self.statusDidChangeNotification, object: self)
    }

    /// Why `feature` can't run now for `kind` of work from this window; nil when it can. The same checks `stream` /
    /// `generate` make, for features that want to hide or disable a control.
    func refusal(for feature: AIFeature, kind: AIWorkKind? = nil, isIncognito: Bool, language: String? = nil) -> AIFailure? {
        if let failure = AIPolicy.allows(inIncognito: isIncognito) { return failure }
        let settings = AereSettings.shared
        guard settings.aiEnabled else { return .unavailable(.turnedOff) }
        guard settings.aiFeatureSwitch(feature) else { return .unavailable(.featureOff) }
        activate()
        refreshAvailability()
        if case .unavailable(let reason) = engineAvailability { return .unavailable(reason) }
        if let language, !language.isEmpty, !engine.supports(language: language) { return .unsupportedLanguage(language) }
        if let why = AIPolicy.powerRestriction(for: kind ?? feature.kind, power.snapshot) {
            return .unavailable(.powerRestricted(why))
        }
        return nil
    }

    // MARK: Requests

    /// Free text as growing snapshots. Finishes with an `AIFailure` (including `.cancelled` when the request was
    /// cancelled from elsewhere). Ending iteration cancels the request.
    func stream(_ request: AIRequest) -> AsyncThrowingStream<String, Error> {
        if let failure = refuse(request) { return AsyncThrowingStream { $0.finish(throwing: failure) } }
        return AsyncThrowingStream { continuation in
            let engine = self.engine
            let started = ContinuousClock.now
            let first = OSAllocatedUnfairLock<Duration?>(initialState: nil)
            let output = OSAllocatedUnfairLock(initialState: "")
            let id = queue.submit(priority: request.priority, deadline: request.deadline, run: { [weak self] in
                if let failure = await self?.recheck(request) { throw failure }
                var last = ""
                for try await snapshot in engine.stream(request) {
                    first.withLock { if $0 == nil { $0 = ContinuousClock.now - started } }
                    last = snapshot
                    output.withLock { $0 = snapshot }
                    continuation.yield(snapshot)
                }
                // A cancelled stream ends without throwing.
                try Task.checkCancellation()
                _ = last
            }, complete: { [weak self] result in
                self?.finishRequest(request, result, output: output.withLock { $0 }, first: first.withLock { $0 })
                switch result {
                case .success: continuation.finish()
                case .failure(let failure): continuation.finish(throwing: failure)
                }
            })
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.queue.cancel(id) }
            }
        }
    }

    /// The whole answer of a free-text request (the last snapshot).
    func respond(_ request: AIRequest) async throws -> String {
        var last = ""
        for try await snapshot in stream(request) { last = snapshot }
        try Task.checkCancellation()
        return last
    }

    /// Guided output for `schema` (use a `@Generable` type's `generationSchema`; prefer `generate(_:as:)`).
    func generate(_ request: AIRequest, schema: GenerationSchema) async throws -> GeneratedContent {
        if let failure = refuse(request) { throw failure }
        let engine = self.engine
        let started = ContinuousClock.now
        let handle = RequestHandle()
        let box = ResultBox<GeneratedContent>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<GeneratedContent, Error>) in
                let id = queue.submit(priority: request.priority, deadline: request.deadline, run: { [weak self] in
                    if let failure = await self?.recheck(request) { throw failure }
                    box.value = try await engine.generate(request, schema: schema)
                }, complete: { [weak self] result in
                    let elapsed = ContinuousClock.now - started
                    self?.finishRequest(request, result, output: box.value?.jsonString ?? "", first: elapsed)
                    switch result {
                    case .success:
                        if let value = box.value { continuation.resume(returning: value) }
                        else { continuation.resume(throwing: AIFailure.failed("noResult")) }
                    case .failure(let failure): continuation.resume(throwing: failure)
                    }
                })
                if handle.markSubmitted(id) { queue.cancel(id) }
            }
        } onCancel: { [weak self] in
            if let id = handle.cancel() { Task { @MainActor in self?.queue.cancel(id) } }
        }
    }

    /// Guided output decoded as `T`; a shape the model (or the fake) got wrong is `.malformedOutput`.
    func generate<T: Generable>(_ request: AIRequest, as type: T.Type = T.self) async throws -> T {
        let content = try await generate(request, schema: T.generationSchema)
        do {
            return try T(content)
        } catch {
            metrics.tasks[request.task.id, default: AIMetrics.Entry()].failed += 1
            Self.log.error("ai task=\(request.task.id, privacy: .public) malformed output")
            throw AIFailure.malformedOutput
        }
    }

    // MARK: Token budgets

    /// Exact (macOS 26.4+) or estimated tokens of `text`.
    func tokenCount(_ text: String) async -> Int { await engine.tokenCount(of: text) }

    /// The model's context window.
    var contextSize: Int { engine.contextSize }

    /// The input budget for `task` with `schemaTokens` reserved for a guided schema (≈ 100–250 for a small one;
    /// `estimatedSchemaTokens(for:)`). Chunk and pack with `AITokenBudget.chunks` / `.pack` using `.inputTokens`.
    func budget(for task: AITask, schemaTokens: Int = 0) async -> AITokenBudget {
        AITokenBudget(contextSize: engine.contextSize,
                      instructionTokens: await tokenCount(task.instructions + "\n\n" + AIPrompt.dataWarning),
                      schemaTokens: schemaTokens, answerTokens: task.maxResponseTokens)
    }

    nonisolated static func estimatedSchemaTokens(for schema: GenerationSchema) -> Int {
        AITokenBudget.estimateTokens(String(reflecting: schema))
    }

    // MARK: Settings actions

    /// "Open Apple Intelligence Settings" (recorded, not opened, under tests).
    func openAppleIntelligenceSettings() {
        openedSystemURLs.append(Self.appleIntelligenceSettingsURL)
        guard !isTesting else { return }
        NSWorkspace.shared.open(Self.appleIntelligenceSettingsURL)
    }

    /// What a notice's action button does for `reason` (see `AINotice`).
    func performNoticeAction(for reason: AIUnavailableReason) {
        noticeActions.append(reason.code)
        switch reason {
        case .turnedOff, .featureOff:
            AereAppController.shared.showSettings().tabsView.select("ai", animated: false)
        case .appleIntelligenceOff:
            openAppleIntelligenceSettings()
        case .modelNotReady, .deviceNotEligible, .incognito, .powerRestricted:
            break
        }
    }

    // MARK: Internals

    private func refuse(_ request: AIRequest) -> AIFailure? {
        let failure = refusal(for: request.feature, kind: request.kind, isIncognito: request.isIncognito,
                              language: request.language)
        if let failure {
            metrics.tasks[request.task.id, default: AIMetrics.Entry()].requests += 1
            metrics.tasks[request.task.id, default: AIMetrics.Entry()].refused += 1
            if isTesting { print("M16-METRIC task=\(request.task.id) result=refused reason=\(Self.code(failure))") }
        }
        return failure
    }

    /// The same checks when a queued request finally starts (the switch, the model or the battery may have changed).
    private func recheck(_ request: AIRequest) -> AIFailure? {
        refusal(for: request.feature, kind: request.kind, isIncognito: request.isIncognito, language: request.language)
    }

    private func finishRequest(_ request: AIRequest, _ result: Result<Void, AIFailure>, output: String, first: Duration?) {
        var entry = metrics.tasks[request.task.id] ?? AIMetrics.Entry()
        entry.requests += 1
        entry.tokensIn += AITokenBudget.estimateTokens(request.task.instructions + request.prompt.rendered)
        entry.tokensOut += AITokenBudget.estimateTokens(output)
        let seconds = first.map { Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18 }
        let label: String
        switch result {
        case .success:
            entry.completed += 1
            if let seconds { entry.firstResultSeconds.append(seconds) }
            label = "completed"
        case .failure(.cancelled):
            entry.cancelled += 1
            label = "cancelled"
        case .failure(let failure):
            if case .unavailable = failure { entry.refused += 1 } else { entry.failed += 1 }
            label = "failed reason=\(Self.code(failure))"
        }
        metrics.tasks[request.task.id] = entry
        // (#1415) .notice, so macOS keeps it: at .info nobody could tell afterwards whether a feature reached the model.
        Self.log.notice("ai task=\(request.task.id, privacy: .public) result=\(label, privacy: .public)")
        if isTesting {
            print("M16-METRIC task=\(request.task.id) result=\(label) firstSeconds=\(seconds.map { String(format: "%.3f", $0) } ?? "-") tokensIn=\(entry.tokensIn) tokensOut=\(entry.tokensOut)")
        }
    }

    nonisolated static func code(_ failure: AIFailure) -> String {
        switch failure {
        case .unavailable(let reason): "unavailable.\(reason.code)"
        case .tooLong: "tooLong"
        case .unsupportedLanguage: "unsupportedLanguage"
        case .blockedBySafety: "blockedBySafety"
        case .refused: "refused"
        case .busy: "busy"
        case .cancelled: "cancelled"
        case .timedOut: "timedOut"
        case .malformedOutput: "malformedOutput"
        case .failed(let code): "failed.\(code)"
        }
    }
}

// MARK: - Small thread-safe helpers

private nonisolated final class ResultBox<Value: Sendable>: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Value?>(initialState: nil)
    var value: Value? {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
}

/// Links a calling Task's cancellation to the queued job, whichever happens first.
private nonisolated final class RequestHandle: @unchecked Sendable {
    private struct State { var id: UUID?; var cancelled = false }
    private let lock = OSAllocatedUnfairLock(initialState: State())

    /// The job was queued; true when the caller was already cancelled.
    func markSubmitted(_ id: UUID) -> Bool { lock.withLock { $0.id = id; return $0.cancelled } }

    /// The caller was cancelled; the job's id when it is already queued.
    func cancel() -> UUID? { lock.withLock { $0.cancelled = true; return $0.id } }
}
