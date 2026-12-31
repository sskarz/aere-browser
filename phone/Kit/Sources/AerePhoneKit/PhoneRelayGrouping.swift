//
//  PhoneRelayGrouping.swift
//  AerePhoneKit
//
//  (a19 Option A) Bridges `PhoneChatRow` transcripts to `CoordinatorRelay` so consecutive
//  coordinator↔thread handoff rows collapse into one Ink Relay Capsule on iPhone and Duo,
//  while keeping `PhoneChatRow.rows(...)` unchanged for single-line note behavior and tests.
//  Pure SwiftPM Linux-safe.
//

import AereAgentKit
import Foundation

public enum PhoneRelayDisplayItem: Equatable, Sendable, Identifiable {
    case row(PhoneChatRow)
    case relay(id: Int, run: CoordinatorRelay.Run, rows: [PhoneChatRow], gap: Double, steps: [RemoteEntry])

    public var id: Int {
        switch self {
        case .row(let row): row.id
        case .relay(let id, _, _, _, _): id
        }
    }

    public var gap: Double {
        switch self {
        case .row(let row): row.gap
        case .relay(_, _, _, let gap, _): gap
        }
    }
}

public extension PhoneChatRow {
    /// Folds consecutive `.note` rows in a coordinator chat into `.relay` Ink Relay Capsules
    /// using `CoordinatorRelay.segment(...)`. Non-coordinator chats pass through 1:1 unchanged.
    static func displayItems(
        from rows: [PhoneChatRow],
        inCoordinator: Bool,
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
                    label: "",
                    title: fallbackTitle,
                    verb: verb,
                    detail: "",
                    meta: meta,
                    outcomeStatus: outcome
                )]
            }

            return line.threads.enumerated().map { offset, thread in
                let id = nextHandoffID
                nextHandoffID += 1
                let rawWords = line.words(of: thread)
                let detail: String
                if !rawWords.isEmpty {
                    detail = line.cutsWords ? Self.plainPreview(rawWords) : PhoneText.visible(rawWords)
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
                    label: thread.label,
                    title: RemoteNames.oneLine(PhoneText.visible(thread.title.isEmpty ? thread.label : thread.title), limit: 120),
                    verb: verb,
                    detail: detail,
                    meta: offset == 0 ? meta : "",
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
                let attachedSteps = groupedRows.flatMap { row -> [RemoteEntry] in
                    if case .note(_, let steps) = row.kind { return steps }
                    return []
                }
                let leadRow = rows[firstIndex]
                output.append(.relay(
                    id: leadRow.id,
                    run: run,
                    rows: groupedRows,
                    gap: leadRow.gap,
                    steps: attachedSteps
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

    private static func plainPreview(_ text: String) -> String {
        let lines = text.prefix(1200).split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces).drop { "#>".contains($0) }
        }
        return PhoneText.visible(RemoteNames.oneLine(lines.joined(separator: " "), limit: 240))
    }
}
