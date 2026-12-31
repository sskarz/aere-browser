//
//  CoordinatorRelay.swift
//  AereAgentKit
//
//  (a19 Option A) Shared grouping and presentation state machine for consecutive coordinator↔thread
//  handoff/update rows across Mac (Aere Browser) and iPhone/Duo (Aere Agents).
//
//  Single isolated handoffs stay as compact quiet note lines; consecutive runs of 2+ handoffs collapse
//  into one Ink Relay Capsule with live/settled states and an expandable Grouped Thread Drawer
//  supporting `By thread` and `Timeline` views. Pure Foundation, Linux SwiftPM-safe.
//

import Foundation

nonisolated public enum CoordinatorRelay {
    /// Minimum consecutive handoffs required before collapsing into an Ink Relay Capsule.
    public static let defaultMinimumRun = 2

    public enum Direction: String, Codable, Equatable, Sendable {
        case outgoing
        case incoming

        public var glyph: String {
            switch self {
            case .outgoing: "\u{21B3}" // ↳
            case .incoming: "\u{21B1}" // ↱
            }
        }
    }

    public enum ThreadStatus: String, Codable, Equatable, Sendable {
        case running
        case needsYou
        case failed
        case stuck
        case done

        public var isActive: Bool {
            switch self {
            case .running, .needsYou: true
            case .failed, .stuck, .done: false
            }
        }

        public var sortRank: Int {
            switch self {
            case .needsYou: 0
            case .running: 1
            case .failed: 2
            case .stuck: 3
            case .done: 4
            }
        }

        /// Maps a remote `RemoteThread.group` string to a `ThreadStatus`.
        public static func from(remoteGroup group: String?) -> ThreadStatus {
            switch group {
            case "working", "starting", "waiting": .running
            case "needsYou": .needsYou
            default: .done
            }
        }
    }

    public enum Tab: String, Codable, Equatable, Sendable, CaseIterable {
        case byThread
        case timeline
    }

    public struct Handoff: Equatable, Sendable, Identifiable {
        public var id: Int
        public var entryID: Int
        public var direction: Direction
        public var threadID: UUID?
        /// "t3", or "" if none.
        public var label: String
        /// Thread title without the "tN ·" prefix.
        public var title: String
        /// Short action verb ("Started", "Asked", "Caught up on", etc.), or "" when implicit.
        public var verb: String
        /// Optional message/report detail shown inside the expanded drawer.
        public var detail: String
        /// Optional folded step/reply count label ("2 steps, reply").
        public var meta: String
        /// Outcome status intrinsic to this handoff (e.g. `.failed` / `.stuck` for an ended card).
        public var outcomeStatus: ThreadStatus
        public var timestamp: Date?

        public init(
            id: Int,
            entryID: Int? = nil,
            direction: Direction,
            threadID: UUID? = nil,
            label: String = "",
            title: String,
            verb: String = "",
            detail: String = "",
            meta: String = "",
            outcomeStatus: ThreadStatus = .done,
            timestamp: Date? = nil
        ) {
            self.id = id
            self.entryID = entryID ?? id
            self.direction = direction
            self.threadID = threadID
            self.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
            self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            self.verb = verb.trimmingCharacters(in: .whitespacesAndNewlines)
            self.detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            self.meta = meta.trimmingCharacters(in: .whitespacesAndNewlines)
            self.outcomeStatus = outcomeStatus
            self.timestamp = timestamp
        }

        /// Stable key for grouping multiple handoffs of the same thread.
        public var threadKey: String {
            if let threadID { return "uuid:\(threadID.uuidString)" }
            if !label.isEmpty { return "label:\(label.lowercased())" }
            if !title.isEmpty { return "title:\(title.lowercased())" }
            return "entry:\(id)"
        }

        /// Short readable name without "tN ·" clutter.
        public var displayName: String {
            if !title.isEmpty { return title }
            if !label.isEmpty { return label }
            return "Thread"
        }

        /// Full name including "tN ·" when both are known (used for VoiceOver / tooltips).
        public var fullName: String {
            if !label.isEmpty, !title.isEmpty { return "\(label) \u{00B7} \(title)" }
            return displayName
        }

        /// Single-line headline used on the capsule subtitle and timeline rows.
        public var lineText: String {
            if verb.isEmpty { return displayName }
            return "\(verb) \(displayName)"
        }
    }

    public struct ThreadGroup: Equatable, Sendable, Identifiable {
        public var id: String
        public var threadID: UUID?
        public var label: String
        public var title: String
        public var count: Int
        public var latest: Handoff
        public var status: ThreadStatus
        public var handoffs: [Handoff]

        public init(
            id: String,
            threadID: UUID?,
            label: String,
            title: String,
            count: Int,
            latest: Handoff,
            status: ThreadStatus,
            handoffs: [Handoff]
        ) {
            self.id = id
            self.threadID = threadID
            self.label = label
            self.title = title
            self.count = count
            self.latest = latest
            self.status = status
            self.handoffs = handoffs
        }

        public var displayName: String {
            if !title.isEmpty { return title }
            if !label.isEmpty { return label }
            return "Thread"
        }

        public var fullName: String {
            if !label.isEmpty, !title.isEmpty { return "\(label) \u{00B7} \(title)" }
            return displayName
        }

        public var countBadge: String { "\(count)\u{00D7}" }

        public var previewText: String {
            let trimmed = latest.detail.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
            if !trimmed.isEmpty { return trimmed }
            if !latest.meta.isEmpty { return latest.meta }
            return latest.lineText
        }
    }

    public struct Run: Equatable, Sendable, Identifiable {
        public var id: Int
        public var handoffs: [Handoff]
        public var groups: [ThreadGroup]
        public var isLive: Bool
        public var isTrailing: Bool
        public var activeThreadCount: Int

        public init(
            id: Int,
            handoffs: [Handoff],
            groups: [ThreadGroup],
            isLive: Bool,
            isTrailing: Bool,
            activeThreadCount: Int
        ) {
            self.id = id
            self.handoffs = handoffs
            self.groups = groups
            self.isLive = isLive
            self.isTrailing = isTrailing
            self.activeThreadCount = activeThreadCount
        }

        public var threadCount: Int { groups.count }
        public var handoffCount: Int { handoffs.count }
        public var latest: Handoff? { handoffs.last }

        /// Reverse-chronological handoffs for the `Timeline` tab (matches `a19`).
        public var timeline: [Handoff] { Array(handoffs.reversed()) }

        /// Up to 5 compact status dots for the capsule header row.
        public var statusDots: [ThreadStatus] { groups.prefix(5).map(\.status) }

        /// Primary headline matching `a19` Option A.
        public var headline: String {
            if isLive {
                return "Coordinating \(threadCount) thread\(threadCount == 1 ? "" : "s")"
            }
            return "\(handoffCount) thread handoff\(handoffCount == 1 ? "" : "s")"
        }

        /// Secondary count chip matching `a19` Option A.
        public var countLabel: String {
            if isLive {
                return "\(handoffCount) handoff\(handoffCount == 1 ? "" : "s")"
            }
            return "\(threadCount) thread\(threadCount == 1 ? "" : "s")"
        }

        /// Live subtitle showing the latest handoff direction and target.
        public var latestSubtitle: String? {
            guard let latest else { return nil }
            return "\(latest.direction.glyph) \(latest.lineText)"
        }

        /// Sheet / drawer header title matching `a19`.
        public var drawerTitle: String {
            "\(threadCount) thread\(threadCount == 1 ? "" : "s") \u{00B7} \(handoffCount) handoff\(handoffCount == 1 ? "" : "s")"
        }

        public var hasProblem: Bool {
            groups.contains { $0.status == .failed || $0.status == .stuck }
        }

        public var needsYou: Bool {
            groups.contains { $0.status == .needsYou }
        }

        /// VoiceOver description summarizing live/settled state, counts, and latest handoff.
        public var spokenSummary: String {
            var parts = ["\(headline), \(countLabel)"]
            if isLive, activeThreadCount > 0 {
                parts.append("\(activeThreadCount) active")
            }
            if needsYou { parts.append("needs you") }
            if hasProblem { parts.append("has an issue") }
            if isLive, let latest {
                parts.append("latest: \(latest.lineText)")
            }
            return parts.joined(separator: ", ")
        }

        /// Grouped `By thread` summary with `active` threads first, then most recent handoff descending.
        public static func groupThreads(
            _ handoffs: [Handoff],
            isLive: Bool,
            resolveStatus: (Handoff) -> ThreadStatus
        ) -> [ThreadGroup] {
            struct Builder {
                var id: String
                var threadID: UUID?
                var label: String
                var title: String
                var handoffs: [Handoff] = []
                var lastOrder: Int = 0
            }
            var order: [String] = []
            var map: [String: Builder] = [:]
            for (index, handoff) in handoffs.enumerated() {
                let key = handoff.threadKey
                if map[key] == nil {
                    order.append(key)
                    map[key] = Builder(
                        id: key,
                        threadID: handoff.threadID,
                        label: handoff.label,
                        title: handoff.title
                    )
                }
                if map[key]?.threadID == nil, let tid = handoff.threadID {
                    map[key]?.threadID = tid
                }
                if map[key]?.label.isEmpty == true, !handoff.label.isEmpty {
                    map[key]?.label = handoff.label
                }
                if !handoff.title.isEmpty, (map[key]?.title.isEmpty == true || handoff.title.count > (map[key]?.title.count ?? 0)) {
                    map[key]?.title = handoff.title
                }
                map[key]?.handoffs.append(handoff)
                map[key]?.lastOrder = index
            }

            let built: [(group: ThreadGroup, lastOrder: Int)] = order.compactMap { key in
                guard let builder = map[key], let latest = builder.handoffs.last else { return nil }
                let liveStatus = isLive ? resolveStatus(latest) : .done
                let finalStatus: ThreadStatus
                if isLive, liveStatus.isActive {
                    finalStatus = liveStatus
                } else if latest.outcomeStatus == .failed || latest.outcomeStatus == .stuck {
                    finalStatus = latest.outcomeStatus
                } else {
                    finalStatus = .done
                }
                let group = ThreadGroup(
                    id: builder.id,
                    threadID: builder.threadID,
                    label: builder.label,
                    title: builder.title,
                    count: builder.handoffs.count,
                    latest: latest,
                    status: finalStatus,
                    handoffs: builder.handoffs
                )
                return (group, builder.lastOrder)
            }

            return built.sorted { lhs, rhs in
                if lhs.group.status.sortRank != rhs.group.status.sortRank {
                    return lhs.group.status.sortRank < rhs.group.status.sortRank
                }
                return lhs.lastOrder > rhs.lastOrder
            }.map(\.group)
        }
    }

    public enum Segment: Equatable, Sendable {
        case single(index: Int)
        case run(indices: [Int], run: Run)
    }

    /// Groups consecutive handoff items into `Segment.run` values when at least `minimumRun` items
    /// appear without an intervening break item (human message, visible coordinator reply, card, etc.).
    /// Transparent items (folded steps, hidden relays) pass through without splitting a run.
    public static func segment<Item>(
        _ items: [Item],
        minimumRun: Int = defaultMinimumRun,
        handoffs: (Item) -> [Handoff],
        isTransparent: (Item) -> Bool = { _ in false },
        resolveStatus: (Handoff) -> ThreadStatus = { _ in .done },
        isCoordinatorActive: Bool = false
    ) -> [Segment] {
        let threshold = max(1, minimumRun)
        struct RawRun {
            var indices: [Int]
            var handoffs: [Handoff]
        }

        var segments: [Segment] = []
        var pendingIndices: [Int] = []
        var pendingHandoffs: [Handoff] = []
        var insideTransparent: [Int] = []
        var trailingTransparent: [Int] = []

        var rawRuns: [(segmentIndex: Int, raw: RawRun)] = []

        func flushPending() {
            guard !pendingIndices.isEmpty else {
                for idx in insideTransparent { segments.append(.single(index: idx)) }
                for idx in trailingTransparent { segments.append(.single(index: idx)) }
                insideTransparent = []
                trailingTransparent = []
                return
            }
            if pendingIndices.count >= threshold {
                let placeholder = Run(id: pendingHandoffs[0].id, handoffs: pendingHandoffs, groups: [], isLive: false, isTrailing: false, activeThreadCount: 0)
                let segIdx = segments.count
                segments.append(.run(indices: pendingIndices, run: placeholder))
                rawRuns.append((segIdx, RawRun(indices: pendingIndices, handoffs: pendingHandoffs)))
                for idx in insideTransparent { segments.append(.single(index: idx)) }
            } else {
                let singles = (pendingIndices + insideTransparent).sorted()
                for idx in singles { segments.append(.single(index: idx)) }
            }
            for idx in trailingTransparent { segments.append(.single(index: idx)) }
            pendingIndices = []
            pendingHandoffs = []
            insideTransparent = []
            trailingTransparent = []
        }

        for (index, item) in items.enumerated() {
            let itemHandoffs = handoffs(item)
            if !itemHandoffs.isEmpty {
                pendingIndices.append(index)
                pendingHandoffs.append(contentsOf: itemHandoffs)
                if !trailingTransparent.isEmpty {
                    insideTransparent.append(contentsOf: trailingTransparent)
                    trailingTransparent = []
                }
            } else if isTransparent(item) {
                if !pendingIndices.isEmpty {
                    trailingTransparent.append(index)
                } else {
                    segments.append(.single(index: index))
                }
            } else {
                flushPending()
                segments.append(.single(index: index))
            }
        }
        flushPending()

        guard !rawRuns.isEmpty else { return segments }

        // Determine the newest run referencing each thread key so historical runs do not pulse
        // when the same thread starts a new turn later in the transcript.
        var latestRunForThread: [String: Int] = [:]
        for (runOrder, entry) in rawRuns.enumerated() {
            for handoff in entry.raw.handoffs {
                latestRunForThread[handoff.threadKey] = runOrder
            }
        }

        // Trailing run is the final non-transparent segment in the transcript.
        let lastNonTransparentIndex = items.indices.last { !isTransparent(items[$0]) }

        for (runOrder, entry) in rawRuns.enumerated() {
            let isTrailing = lastNonTransparentIndex.map { entry.raw.indices.contains($0) } ?? false
            let effectiveStatus: (Handoff) -> ThreadStatus = { handoff in
                let rawStatus = resolveStatus(handoff)
                guard rawStatus.isActive else { return rawStatus }
                return latestRunForThread[handoff.threadKey] == runOrder ? rawStatus : .done
            }
            let provisionalGroups = Run.groupThreads(entry.raw.handoffs, isLive: true, resolveStatus: effectiveStatus)
            let activeCount = provisionalGroups.count { $0.status.isActive }
            let isLive = activeCount > 0 || (isTrailing && isCoordinatorActive)
            let groups = isLive
                ? provisionalGroups
                : Run.groupThreads(entry.raw.handoffs, isLive: false, resolveStatus: effectiveStatus)
            let leadID = entry.raw.handoffs.first?.id ?? entry.raw.indices[0]
            let run = Run(
                id: leadID,
                handoffs: entry.raw.handoffs,
                groups: groups,
                isLive: isLive,
                isTrailing: isTrailing,
                activeThreadCount: activeCount
            )
            segments[entry.segmentIndex] = .run(indices: entry.raw.indices, run: run)
        }

        return segments
    }
}
