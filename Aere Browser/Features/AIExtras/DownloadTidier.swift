//
//  DownloadTidier.swift
//  Aere Browser
//
//  (AI extras, Tidy Downloads) Gives a finished download with an ugly name ("IMG_20261207_8841.jpg", "f8a1c3e9.pdf") a
//  readable one, from the page's title and the download's address. Never reads the file. Owned by `DownloadCenter`
//  (`tidier`), called when a download finishes.
//
//  Order: switches (AI and "Give downloads readable names") → who may be renamed (not private, not "ask where to save",
//  not already readable) → the rules (`DownloadNaming.plan`: page title, then address words; allowed with no model, so
//  also on a low battery) → only when the rules can't make a decent name, one guided model call (automatic work: the
//  battery rule applies; refused → nothing) → every output validated → the rename, after checking again that the
//  file is the one that finished (not moved, changed, opened or taken off the list).
//
//  `outcomes` records, per item, why it ended the way it did (a stable code, never a name), for tests and logs.
//

import Foundation
import FoundationModels
import Observation

/// The model's whole answer: one file name, no extension.
@Generable
nonisolated struct DownloadNameSuggestion {
    @Guide(description: "A clear, short file name of at most six words, without a file extension, using only words from the data.")
    var name: String
}

extension AITask {
    static let downloadNameGuided = AITask(id: "downloadNameGuided",
        instructions: "You are a helpful assistant inside a web browser, running on the user's Mac. Suggest a clear, short file name (no extension) for a download, using only words that appear in the data.",
        maxResponseTokens: 40)
}

@MainActor
@Observable
final class DownloadTidier {
    enum Outcome: String {
        case switchedOff, privateDownload, askedWhereToSave, alreadyReadable, noInputs
        case renamedByRules, renamedByModel
        case modelRefused, modelFailed, invalidName, modelBusy
        case fileChanged, openedMeanwhile, removedMeanwhile, renameFailed
    }

    @ObservationIgnored private weak var center: DownloadCenter?
    @ObservationIgnored private(set) var tasks: [UUID: Task<Void, Never>] = [:]
    /// Why each considered item ended up as it did.
    private(set) var outcomes: [UUID: Outcome] = [:]
    /// How long a model answer may take.
    static var modelTimeout: TimeInterval = 20
    /// Model jobs waiting or running at once; a burst beyond it keeps the rules' result only (no unbounded queue).
    static var maxPendingModelJobs = 8

    init(center: DownloadCenter) {
        self.center = center
    }

    /// Called by `DownloadCenter` once a download has finished.
    func consider(_ item: DownloadItem) {
        let settings = AereSettings.shared
        guard settings.aiEnabled, settings.aiFeatureSwitch(.tidyDownloads) else { return }  // nothing is even recorded
        guard !item.tidyAttempted else { return }
        item.tidyAttempted = true
        guard !item.isPrivate else { return finish(item, .privateDownload) }
        guard !item.askedWhereToSave else { return finish(item, .askedWhereToSave) }
        guard let destination = item.destination, item.finishedSignature != nil else { return finish(item, .noInputs) }
        let original = destination.lastPathComponent
        let inputs = DownloadNaming.inputs(originalName: original, sourceURL: item.sourceURL, pageTitle: item.pageTitle)
        switch DownloadNaming.plan(inputs) {
        case .keep:
            finish(item, .alreadyReadable)
        case .none:
            finish(item, .noInputs)
        case .rules(let base):
            apply(base, to: item, inputs: inputs, outcome: .renamedByRules)
        case .needsModel:
            askModel(for: item, inputs: inputs)
        }
    }

    private func finish(_ item: DownloadItem, _ outcome: Outcome) {
        outcomes[item.id] = outcome
        tasks[item.id] = nil
    }

    /// The one model call for a download's name (shared with `RealAIExtrasE2ETests`, so the real-model check sends exactly this).
    static func modelRequest(_ inputs: DownloadNaming.Inputs) -> AIRequest {
        var blocks = [AIUntrustedBlock(label: "file name", text: inputs.originalName)]
        let address = [inputs.hostLabel, inputs.pathPhrase].compactMap { $0 }.joined(separator: " ")
        if !address.isEmpty { blocks.append(AIUntrustedBlock(label: "address words", text: address)) }
        if let title = inputs.title, !title.isEmpty { blocks.append(AIUntrustedBlock(label: "page title", text: title)) }
        let request = AIRequest(feature: .tidyDownloads, task: .downloadNameGuided,
                                prompt: AIPrompt("Give the downloaded file a clear, short name of at most six words, using only words from the data. No file extension.",
                                                 untrusted: blocks),
                                priority: .automatic, kind: .automatic, isIncognito: false,
                                deadline: Date().addingTimeInterval(Self.modelTimeout))
        return request
    }

    private func askModel(for item: DownloadItem, inputs: DownloadNaming.Inputs) {
        let service = AereAppController.shared.aiService
        if service.refusal(for: .tidyDownloads, kind: .automatic, isIncognito: false) != nil {
            return finish(item, .modelRefused)  // low battery, Low Power Mode, model not ready…: rules only
        }
        guard tasks.count < Self.maxPendingModelJobs else { return finish(item, .modelBusy) }
        let request = Self.modelRequest(inputs)
        let id = item.id
        tasks[id] = Task { [weak self, weak item] in
            defer { self?.tasks[id] = nil }  // (also when the download was cleared from the list meanwhile)
            do {
                let answer = try await service.generate(request, as: DownloadNameSuggestion.self)
                guard let self, let item else { return }
                guard let base = DownloadNaming.validate(answer.name, inputs: inputs) else { return self.finish(item, .invalidName) }
                self.apply(base, to: item, inputs: inputs, outcome: .renamedByModel)
            } catch {
                guard let self, let item else { return }
                self.finish(item, (error as? AIFailure).map { if case .unavailable = $0 { Outcome.modelRefused } else { .modelFailed } } ?? .modelFailed)
            }
        }
    }

    /// The last checks, then the rename.
    private func apply(_ base: String, to item: DownloadItem, inputs: DownloadNaming.Inputs, outcome: Outcome) {
        guard let center else { return }
        let settings = AereSettings.shared
        guard settings.aiEnabled, settings.aiFeatureSwitch(.tidyDownloads) else { return finish(item, .switchedOff) }
        guard center.items.contains(where: { $0.id == item.id }) else { return finish(item, .removedMeanwhile) }
        guard !item.wasOpenedOrRevealed else { return finish(item, .openedMeanwhile) }
        guard center.fileIsUnchanged(item) else { return finish(item, .fileChanged) }
        let name = DownloadNaming.filename(base: base, originalName: inputs.originalName)
        // An extension too long to leave room for any name: leave the file alone rather than cut the extension.
        guard name.utf8.count <= DownloadNaming.maxFilenameBytes else { return finish(item, .invalidName) }
        let isRenamed = center.renameFinished(item, to: name, remembersOriginal: true)
        if isRenamed { AereMoveLog.note(.downloads) }
        finish(item, isRenamed ? outcome : .renameFailed)
    }
}
