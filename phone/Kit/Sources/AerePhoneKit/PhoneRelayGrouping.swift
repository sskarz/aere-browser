//
//  PhoneRelayGrouping.swift
//  AerePhoneKit
//
//  (a19 Option A) Bridges `PhoneChatRow` transcripts to `CoordinatorRelay` so consecutive
//  coordinator↔thread handoff rows collapse into one Ink Relay Capsule on iPhone and Duo,
//  while keeping `PhoneChatRow.rows(...)` unchanged for single-line note behavior and tests.
//  Preserves full unclipped messages, folded replies, and attached steps so nothing is lost.
//  Pure SwiftPM Linux-safe.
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
        projectScope: String? = nil,
        minimumRun: Int = CoordinatorRelay.defaultMinimumRun,
        threadStatus: (UUID) -> CoordinatorRelay.ThreadStatus = { _ in .done },
        isCoordinatorActive: Bool = false
    ) -> [PhoneRelayDisplayItem] {
        guard inCoordinator, !rows.isEmpty else {
            return rows.map { .row($0) }
        }

        var nextHandoffID = 1
        func makeHandoffs(from row: PhoneChatRow) -> [CoordinatorRelay.Handoff] {
            guard case .note(let line, let steps) = row.kind else { return [] }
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
                let id = nextHandoffID
                nextHandoffID += 1
                let fallbackTitle = line.kind == .caughtUp ? "its threads" : "Thread"
                return [CoordinatorRelay.Handoff(
                    id: id,
                    entryID: row.id,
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
                let id = nextHandoffID
                nextHandoffID += 1
                let rawWords = line.words(of: thread)
                // Preserve full unclipped text so the expanded drawer never drops content.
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
                    entryID: row.id,
                    direction: direction,
                    threadID: thread.id,
                    projectScope: projectScope,
                    label: thread.label,
                    title: RemoteNames.oneLine(PhoneText.visible(thread.title.isEmpty ? thread.label : thread.title), limit: 120),
                    verb: verb,
                    detail: detail,
                    meta: offset == 0 ? meta : "",
                    foldedReplies: offset == 0 ? foldedReplies : [],
                    foldedSteps: offset == 0 ? foldedSteps : [],
                    outcomeStatus: outcome
                )
            }
        }

        // Precompute handoffs once per row so IDs stay strictly deterministic and unique.
        let extracted: [[CoordinatorRelay.Handoff]] = rows.map(makeHandoffs)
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
                for row in groupedRows {
                    if case .note(_, let steps) = row.kind, !steps.isEmpty {
                        stepsByEntry[row.id] = steps
                        attachedSteps.append(contentsOf: steps)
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
