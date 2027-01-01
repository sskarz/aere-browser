//
//  PhoneRelayGrouping.swift
//  AerePhoneKit
//
//  (a19 Option A) Bridges `PhoneChatRow` transcripts to `CoordinatorRelay` so consecutive
//  coordinator↔thread handoff rows collapse into one Ink Relay Capsule on iPhone and Duo,
//  while keeping `PhoneChatRow.rows(...)` unchanged for single-line note behavior and tests.
//  When `rawEntries` is supplied, reads raw note events directly (`PhoneNoteLine.of`) so
//  repeated same-kind reports from the same thread are never overwritten and every event
//  keeps its stable original transcript entry ID and order. Pure SwiftPM Linux-safe.
//

import AereAgentKit
import Foundation

public enum PhoneRelayDisplayItem: Equatable, Sendable, Identifiable {
    case row(PhoneChatRow)
    case relay(id: Int, run: CoordinatorRelay.Run, rows: [PhoneChatRow], gap: Double, steps: [RemoteEntry], stepsByEntry: [Int: [RemoteEntry]])

    public var id: Int {
        switch self {
        case .row(let row): row.id
        case .relay(let id, _, _, _, _, _): id
        }
    }

    public var gap: Double {
        switch self {
        case .row(let row): row.gap
        case .relay(_, _, _, let gap, _, _): gap
        }
    }
}

public extension PhoneChatRow {
    /// Folds consecutive `.note` rows in a coordinator chat into `.relay` Ink Relay Capsules
    /// using `CoordinatorRelay.segment(...)`. Non-coordinator chats pass through 1:1 unchanged.
    static func displayItems(
        from rows: [PhoneChatRow],
        inCoordinator: Bool,
        rawEntries: [RemoteEntry] = [],
        projectScope: String? = nil,
        minimumRun: Int = CoordinatorRelay.defaultMinimumRun,
        threadStatus: (UUID) -> CoordinatorRelay.ThreadStatus = { _ in .done },
        isCoordinatorActive: Bool = false
    ) -> [PhoneRelayDisplayItem] {
        guard inCoordinator, !rows.isEmpty else {
            return rows.map { .row($0) }
        }

        // Index raw note entries in original transcript order so merged rows do not lose
        // repeated same-kind events (e.g. two consecutive reports from t1) or their true IDs.
        let rawIndexByID: [Int: Int] = Dictionary(
            rawEntries.enumerated().map { ($1.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let knownThreadsByLabel: [String: PhoneNoteLine.Thread] = {
            var map: [String: PhoneNoteLine.Thread] = [:]
            for row in rows {
                guard case .note(let line, _) = row.kind else { continue }
                for thread in line.threads where !thread.label.isEmpty && thread.id != nil {
                    map[thread.label] = thread
                }
            }
            return map
        }()

        func handoffs(fromLine line: PhoneNoteLine, entryID: Int, steps: [RemoteEntry]) -> [CoordinatorRelay.Handoff] {
            let meta = Self.stepsMeta(for: steps)
            let foldedReplies = steps.filter { $0.kind == "agent" }.map { PhoneText.visible($0.text) }
            let foldedSteps = steps.compactMap { entry -> String? in
                guard let activity = entry.activity else { return PhoneText.savedSteps(entry) }
                let toolTitles = activity.tools.map(\.title).filter { !$0.isEmpty }
                if !toolTitles.isEmpty { return toolTitles.joined(separator: ", ") }
                return PhoneText.activity(entry)
            }
            let direction: CoordinatorRelay.Direction = line.isOutgoing ? .outgoing : .incoming
            let verb: String
            let outcome: CoordinatorRelay.ThreadStatus
            switch line.kind {
            case .started:
                verb = "Started"
                outcome = .done
            case .asked:
                verb = line.threads.allSatisfy(\.label.isEmpty) ? "Wrote to" : "Asked"
                outcome = .done
            case .forwarded:
                verb = "Forwarded"
                outcome = .done
            case .caughtUp:
                verb = "Caught up on"
                outcome = .done
            case .ended(let how):
                verb = ""
                if how == "Failed" { outcome = .failed }
                else if how == PhoneNoteLine.stuck { outcome = .stuck }
                else { outcome = .done }
            case .reported, .wrote, .told:
                verb = ""
                outcome = .done
            }

            if line.threads.isEmpty {
                let id = CoordinatorRelay.stableHandoffID(entryID: entryID, offset: 0)
                let fallbackTitle = line.kind == .caughtUp ? "its threads" : "Thread"
                return [CoordinatorRelay.Handoff(
                    id: id,
                    entryID: entryID,
                    direction: direction,
                    threadID: nil,
                    projectScope: projectScope,
                    label: "",
                    title: fallbackTitle,
                    verb: verb,
                    detail: "",
                    meta: meta,
                    foldedReplies: foldedReplies,
                    foldedSteps: foldedSteps,
                    outcomeStatus: outcome
                )]
            }

            return line.threads.enumerated().map { offset, thread in
                let id = CoordinatorRelay.stableHandoffID(entryID: entryID, offset: offset)
                let resolved = (thread.id == nil && !thread.label.isEmpty) ? knownThreadsByLabel[thread.label] : nil
                let effectiveID = thread.id ?? resolved?.id
                let effectiveTitle = thread.title.isEmpty ? (resolved?.title ?? thread.label) : thread.title
                let rawWords = line.words(of: thread)
                let detail: String
                if !rawWords.isEmpty {
                    detail = PhoneText.visible(rawWords)
                } else if case .ended(let how) = line.kind {
                    detail = how
                } else {
                    detail = ""
                }
                return CoordinatorRelay.Handoff(
                    id: id,
                    entryID: entryID,
                    direction: direction,
                    threadID: effectiveID,
                    projectScope: projectScope,
                    label: thread.label,
                    title: RemoteNames.oneLine(PhoneText.visible(effectiveTitle), limit: 120),
                    verb: verb,
                    detail: detail,
                    meta: offset == 0 ? meta : "",
                    foldedReplies: offset == 0 ? foldedReplies : [],
                    foldedSteps: offset == 0 ? foldedSteps : [],
                    outcomeStatus: outcome
                )
            }
        }

        // Track note-entry positions spanned by each `PhoneChatRow` when `rawEntries` is provided.
        let nonNoteBoundaries: [Int] = rows.compactMap { row in
            guard case .note = row.kind else { return rawIndexByID[row.id] }
            return nil
        }.sorted()

        func makeHandoffs(from row: PhoneChatRow, rowPosition: Int) -> ([CoordinatorRelay.Handoff], [Int: [RemoteEntry]]) {
            guard case .note(let line, let steps) = row.kind else { return ([], [:]) }
            guard !rawEntries.isEmpty, let startIdx = rawIndexByID[row.id] else {
                let items = handoffs(fromLine: line, entryID: row.id, steps: steps)
                let stepMap = steps.isEmpty ? [:] : [row.id: steps]
                return (items, stepMap)
            }

            // Find the end boundary (next rendered row's raw index, or end of rawEntries).
            var endIdx = rawEntries.count
            for nextRow in rows[(rowPosition + 1)...] {
                if let idx = rawIndexByID[nextRow.id] {
                    endIdx = idx
                    break
                }
            }
            // Stop at any non-note boundary inside the span just in case.
            if let cut = nonNoteBoundaries.first(where: { $0 > startIdx && $0 < endIdx }) {
                endIdx = cut
            }

            var collected: [CoordinatorRelay.Handoff] = []
            var stepMap: [Int: [RemoteEntry]] = [:]
            var attachedFirst = false
            for idx in startIdx..<endIdx {
                let entry = rawEntries[idx]
                guard let rawLine = PhoneNoteLine.of(entry, inCoordinator: true) else { continue }
                // Skip duplicate `caughtUp` notice when `PhoneNoteLine.lines` already folded it.
                if rawLine.kind == .caughtUp, idx != startIdx { continue }
                let rowSteps = (!attachedFirst && !steps.isEmpty) ? steps : []
                if !rowSteps.isEmpty {
                    stepMap[entry.id] = rowSteps
                    attachedFirst = true
                }
                collected.append(contentsOf: handoffs(fromLine: rawLine, entryID: entry.id, steps: rowSteps))
            }
            if collected.isEmpty {
                let items = handoffs(fromLine: line, entryID: row.id, steps: steps)
                let fallbackMap = steps.isEmpty ? [:] : [row.id: steps]
                return (items, fallbackMap)
            }
            return (collected, stepMap)
        }

        var extracted: [[CoordinatorRelay.Handoff]] = []
        var stepMapsByRow: [[Int: [RemoteEntry]]] = []
        extracted.reserveCapacity(rows.count)
        stepMapsByRow.reserveCapacity(rows.count)
        for (idx, row) in rows.enumerated() {
            let (items, map) = makeHandoffs(from: row, rowPosition: idx)
            extracted.append(items)
            stepMapsByRow.append(map)
        }

        let segments = CoordinatorRelay.segment(
            Array(rows.indices),
            minimumRun: minimumRun,
            handoffs: { extracted[$0] },
            isTransparent: { idx in
                if case .entry(let entry, _) = rows[idx].kind {
                    return entry.kind == "activity" && rows[idx].isLive
                }
                return false
            },
            resolveStatus: { handoff in
                handoff.threadID.map(threadStatus) ?? .done
            },
            isCoordinatorActive: isCoordinatorActive
        )

        var output: [PhoneRelayDisplayItem] = []
        output.reserveCapacity(segments.count)
        for segment in segments {
            switch segment {
            case .single(let index):
                output.append(.row(rows[index]))
            case .run(let indices, let run):
                guard let firstIndex = indices.first else { continue }
                let groupedRows = indices.map { rows[$0] }
                var stepsByEntry: [Int: [RemoteEntry]] = [:]
                var attachedSteps: [RemoteEntry] = []
                for idx in indices {
                    for (entryID, entrySteps) in stepMapsByRow[idx] {
                        stepsByEntry[entryID, default: []].append(contentsOf: entrySteps)
                        attachedSteps.append(contentsOf: entrySteps)
                    }
                }
                let leadRow = rows[firstIndex]
                output.append(.relay(
                    id: leadRow.id,
                    run: run,
                    rows: groupedRows,
                    gap: leadRow.gap,
                    steps: attachedSteps,
                    stepsByEntry: stepsByEntry
                ))
            }
        }
        return output
    }

    private static func stepsMeta(for steps: [RemoteEntry]) -> String {
        let count = steps.reduce(0) { $0 + ($1.activity.map { $0.tools.count + max(0, $0.dropped) } ?? 0) }
        let thought = count == 0 ? steps.first { $0.activity != nil }.map(PhoneText.activity) : nil
        let replies = steps.count { $0.kind == "agent" }
        let parts = [
            count > 0 ? "\(count) \(count == 1 ? "step" : "steps")" : thought,
            replies == 0 ? nil : replies == 1 ? "reply" : "\(replies) replies",
        ].compactMap { $0 }
        return parts.joined(separator: ", ")
    }
}
