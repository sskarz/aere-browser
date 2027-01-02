//
//  CoordinatorRelay.swift
//  AereAgentKit
//
//  (a19 Option A) Shared grouping and presentation state machine for consecutive coordinator↔thread
//  handoff/update rows across Mac (Aere Browser) and iPhone/Duo (Aere Agents).
//
//  Single isolated handoffs stay as compact quiet note lines; consecutive runs of 2+ logical handoffs
//  collapse into one quiet Option A disclosure row with live/settled states and an expandable Grouped Thread Drawer
//  supporting `By thread` and `Timeline` views while preserving full unclipped text, replies, and steps.
//  Pure Foundation, Linux SwiftPM-safe.
//

import Foundation

nonisolated public enum CoordinatorRelay {
    /// Minimum consecutive logical handoffs required before collapsing into an Ink Relay Capsule.
    public static let defaultMinimumRun = 2

    /// Deterministic, order-preserving handoff ID tied to the source transcript entry ID so
    /// prepending earlier entries never shifts event identity or breaks drawer focus/state.
    public static func stableHandoffID(entryID: Int, offset: Int = 0) -> Int {
        guard entryID >= 0 else { return entryID }
        return (entryID << 8) | min(max(0, offset), 255)
    }

    /// Resolves live status for a thread or coordinator UUID across ALL reachable remote projects.
    public static func threadStatus(for id: UUID, in projects: [RemoteProject]?) -> ThreadStatus {
        guard let projects else { return .done }
        for project in projects {
            if let coordinator = project.coordinator, coordinator.id == id {
                return ThreadStatus.from(remoteGroup: coordinator.group)
            }
            if let thread = project.threads.first(where: { $0.id == id }) {
                return ThreadStatus.from(remoteGroup: thread.group)
            }
        }
        return .done
    }

    public enum Direction: String, Codable, Equatable, Sendable {
        case outgoing
        case incoming

        public var glyph: String {
            switch self {
            case .outgoing: "\u{21B3}" // ↳
            case .incoming: "\u{21B1}" // ↱
            }
        }

        public var spoken: String {
            switch self {
            case .outgoing: "sent to"
            case .incoming: "received from"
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

        public var spoken: String {
            switch self {
            case .running: "working"
            case .needsYou: "needs you"
            case .failed: "failed"
            case .stuck: "stuck"
            case .done: "done"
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
        /// Optional owning project scope so identical `tN` labels in different projects never collide,
        /// while unresolved and resolved references to the same `tN` inside one project merge cleanly.
        public var projectScope: String?
        /// "t3", or "" if none.
        public var label: String
        /// Thread title without the "tN ·" prefix.
        public var title: String
        /// Short action verb ("Started", "Asked", "Caught up on", etc.), or "" when implicit.
        public var verb: String
        /// Full unclipped message/report detail shown inside the expanded drawer.
        public var detail: String
        /// Optional folded step/reply count label ("2 steps, reply").
        public var meta: String
        /// Full unclipped folded coordinator replies attached to this handoff.
        public var foldedReplies: [String]
        /// Full step titles attached to this handoff.
        public var foldedSteps: [String]
        /// Outcome status intrinsic to this handoff (e.g. `.failed` / `.stuck` for an ended card).
        public var outcomeStatus: ThreadStatus
        public var timestamp: Date?

        public init(
            id: Int,
            entryID: Int? = nil,
            direction: Direction,
            threadID: UUID? = nil,
            projectScope: String? = nil,
            label: String = "",
            title: String,
            verb: String = "",
            detail: String = "",
            meta: String = "",
            foldedReplies: [String] = [],
            foldedSteps: [String] = [],
            outcomeStatus: ThreadStatus = .done,
            timestamp: Date? = nil
        ) {
            self.id = id
            self.entryID = entryID ?? id
            self.direction = direction
            self.threadID = threadID
            self.projectScope = projectScope?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            self.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
            self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            self.verb = verb.trimmingCharacters(in: .whitespacesAndNewlines)
            self.detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            self.meta = meta.trimmingCharacters(in: .whitespacesAndNewlines)
            self.foldedReplies = foldedReplies.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            self.foldedSteps = foldedSteps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            self.outcomeStatus = outcomeStatus
            self.timestamp = timestamp
        }

        /// Scoped label key used when resolving unresolved `tN` references against UUID-bearing ones.
        public var scopedLabelKey: String? {
            guard !label.isEmpty else { return nil }
            let scope = projectScope ?? "default"
            return "scope:\(scope)|label:\(label.lowercased())"
        }

        /// Fallback grouping key when neither a UUID nor a resolvable label matches.
        public var threadKey: String {
            if let threadID { return "uuid:\(threadID.uuidString)" }
            if let scopedLabelKey { return scopedLabelKey }
            if !title.isEmpty {
                let scope = projectScope ?? "default"
                return "scope:\(scope)|title:\(title.lowercased())"
            }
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

        /// Whether this handoff carries expandable full text, folded replies, or steps.
        public var hasExpandableContent: Bool {
            !detail.isEmpty || !foldedReplies.isEmpty || !foldedSteps.isEmpty
        }

        /// VoiceOver description including direction, label/title, verb, meta, and detail.
        public var spokenSummary: String {
            var parts: [String] = [direction.spoken, fullName]
            if !verb.isEmpty { parts.append(verb.lowercased()) }
            if outcomeStatus == .failed || outcomeStatus == .stuck { parts.append(outcomeStatus.spoken) }
            if !meta.isEmpty { parts.append(meta) }
            if !detail.isEmpty { parts.append(detail) }
            if !foldedReplies.isEmpty {
                parts.append("\(foldedReplies.count) \(foldedReplies.count == 1 ? "reply" : "replies")")
            }
            return parts.joined(separator: ", ")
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
            let trimmed = AgentMessageReply.stripMarkdown(latest.detail)
                .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
                .joined(separator: " ")
            if !trimmed.isEmpty { return trimmed }
            if let lastReply = latest.foldedReplies.last {
                let stripped = AgentMessageReply.stripMarkdown(lastReply)
                    .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
                    .joined(separator: " ")
                if !stripped.isEmpty { return stripped }
            }
            if !latest.meta.isEmpty { return latest.meta }
            return latest.lineText
        }

        public var hasExpandableContent: Bool {
            handoffs.contains(where: \.hasExpandableContent) || handoffs.count > 1
        }

        /// VoiceOver label including thread identity, live/outcome status, count, and preview.
        public var spokenSummary: String {
            [fullName, status.spoken, "\(count) handoff\(count == 1 ? "" : "s")", previewText]
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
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

        /// Primary phrase matching `a23` Option A (`Working` / `N handoffs`).
        public var headline: String {
            if isLive { return "Working" }
            return "\(handoffCount) handoff\(handoffCount == 1 ? "" : "s")"
        }

        /// Live rows count active threads; settled rows count every thread in the run (`a23` Option A).
        public var countLabel: String {
            let shown = isLive && activeThreadCount > 0 ? activeThreadCount : threadCount
            return "\(shown) thread\(shown == 1 ? "" : "s")"
        }

        /// Quiet borderless disclosure row title (`Working · 3 threads` / `4 handoffs · 4 threads`).
        public var rowTitle: String { "\(headline) \u{00B7} \(countLabel)" }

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
                parts.append("latest: \(latest.direction.spoken) \(latest.fullName)")
            }
            return parts.joined(separator: ", ")
        }

        /// Resolves stable group keys and unambiguous UUIDs across `handoffs` so an unresolved `tN`
        /// merges with a UUID-bearing `tN` in the same `projectScope`, without ever conflating two
        /// distinct UUIDs that happen to share `tN` across different projects.
        static func resolveIdentities(_ handoffs: [Handoff]) -> (keys: [Int: String], uuids: [Int: UUID]) {
            var uuidByScopedLabel: [String: UUID] = [:]
            var ambiguousScopedLabels: Set<String> = []
            for handoff in handoffs {
                guard let labelKey = handoff.scopedLabelKey, let tid = handoff.threadID else { continue }
                if let existing = uuidByScopedLabel[labelKey], existing != tid {
                    ambiguousScopedLabels.insert(labelKey)
                } else {
                    uuidByScopedLabel[labelKey] = tid
                }
            }
            var resolvedKeys: [Int: String] = [:]
            var resolvedUUIDs: [Int: UUID] = [:]
            resolvedKeys.reserveCapacity(handoffs.count)
            for handoff in handoffs {
                if let tid = handoff.threadID {
                    resolvedKeys[handoff.id] = "uuid:\(tid.uuidString)"
                    resolvedUUIDs[handoff.id] = tid
                } else if let labelKey = handoff.scopedLabelKey,
                          !ambiguousScopedLabels.contains(labelKey),
                          let tid = uuidByScopedLabel[labelKey] {
                    resolvedKeys[handoff.id] = "uuid:\(tid.uuidString)"
                    resolvedUUIDs[handoff.id] = tid
                } else {
                    resolvedKeys[handoff.id] = handoff.threadKey
                }
            }
            return (resolvedKeys, resolvedUUIDs)
        }

        static func resolveGroupKeys(_ handoffs: [Handoff]) -> [Int: String] {
            resolveIdentities(handoffs).keys
        }

        /// Grouped `By thread` summary with active threads first, then failure/stuck, then most recent handoff descending.
        public static func groupThreads(
            _ handoffs: [Handoff],
            isLive: Bool,
            resolveStatus: (Handoff) -> ThreadStatus,
            resolvedKeys: [Int: String]? = nil
        ) -> [ThreadGroup] {
            let keys = resolvedKeys ?? resolveGroupKeys(handoffs)
            var order: [String] = []
            var map: [String: ThreadGroupBuilder] = [:]
            for (index, handoff) in handoffs.enumerated() {
                let key = keys[handoff.id] ?? handoff.threadKey
                if map[key] == nil {
                    order.append(key)
                    map[key] = ThreadGroupBuilder(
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
                // Backfill threadID on latest for status resolution when the latest event was an unresolved `tN`.
                var probe = latest
                if probe.threadID == nil { probe.threadID = builder.threadID }
                let resolved = resolveStatus(probe)
                let finalStatus: ThreadStatus
                if isLive, resolved.isActive {
                    finalStatus = resolved
                } else if resolved == .failed || resolved == .stuck {
                    finalStatus = resolved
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

    // Enum-scoped helpers (Swift forbids nominal types nested inside generic functions).
    private struct ThreadGroupBuilder {
        var id: String
        var threadID: UUID?
        var label: String
        var title: String
        var handoffs: [Handoff] = []
        var lastOrder: Int = 0
    }

    private struct RawRun {
        var indices: [Int]
        var handoffs: [Handoff]
    }

    /// Groups consecutive handoff items into `Segment.run` values when at least `minimumRun` logical
    /// handoffs appear without an intervening break item (human message, visible coordinator reply, card, etc.).
    /// Single pre-folded rows carrying multiple logical handoffs also collapse when `minimumRun` is met.
    /// Transparent items (folded steps, hidden relays) pass through without splitting a run or dropping indices.
    public static func segment<Item>(
        _ items: [Item],
        minimumRun: Int = defaultMinimumRun,
        handoffs: (Item) -> [Handoff],
        isTransparent: (Item) -> Bool = { _ in false },
        resolveStatus: (Handoff) -> ThreadStatus = { _ in .done },
        isCoordinatorActive: Bool = false
    ) -> [Segment] {
        let threshold = max(1, minimumRun)
        var segments: [Segment] = []
        var pendingIndices: [Int] = []
        var pendingHandoffs: [Handoff] = []
        var insideTransparent: [Int] = []
        var trailingTransparent: [Int] = []
        var rawRuns: [(segmentIndex: Int, raw: RawRun)] = []

        // Collect all handoffs across ALL items (including isolated singles) so key resolution and
        // latest-reference tracking never let a historical capsule light up for a later isolated restart.
        var extractedByIndex: [[Handoff]] = []
        extractedByIndex.reserveCapacity(items.count)
        var allHandoffs: [Handoff] = []
        for item in items {
            let itemHandoffs = handoffs(item)
            extractedByIndex.append(itemHandoffs)
            allHandoffs.append(contentsOf: itemHandoffs)
        }
        let identities = Run.resolveIdentities(allHandoffs)
        let globalResolvedKeys = identities.keys
        let globalResolvedUUIDs = identities.uuids
        var lastItemIndexForKey: [String: Int] = [:]
        for (index, itemHandoffs) in extractedByIndex.enumerated() {
            for handoff in itemHandoffs {
                let key = globalResolvedKeys[handoff.id] ?? handoff.threadKey
                lastItemIndexForKey[key] = index
            }
        }

        func flushPending() {
            guard !pendingIndices.isEmpty else {
                for idx in insideTransparent { segments.append(.single(index: idx)) }
                for idx in trailingTransparent { segments.append(.single(index: idx)) }
                insideTransparent = []
                trailingTransparent = []
                return
            }
            if pendingHandoffs.count >= threshold {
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
            let itemHandoffs = extractedByIndex[index]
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

        let lastNonTransparentIndex = items.indices.last { !isTransparent(items[$0]) }

        for entry in rawRuns {
            let runMaxIndex = entry.raw.indices.max() ?? -1
            let isTrailing = lastNonTransparentIndex.map { entry.raw.indices.contains($0) } ?? false
            // Carry unambiguous resolved UUIDs onto timeline handoffs too.
            let resolvedHandoffs = entry.raw.handoffs.map { handoff -> Handoff in
                guard handoff.threadID == nil, let resolvedUUID = globalResolvedUUIDs[handoff.id] else { return handoff }
                var updated = handoff
                updated.threadID = resolvedUUID
                return updated
            }
            let effectiveStatus: (Handoff) -> ThreadStatus = { handoff in
                var probe = handoff
                if probe.threadID == nil { probe.threadID = globalResolvedUUIDs[handoff.id] }
                let rawStatus = resolveStatus(probe)
                // Scope ALL current resolved statuses (.running, .needsYou, .failed, .stuck) to the
                // latest reference so older historical capsules keep only their recorded outcomes.
                guard rawStatus != .done else { return .done }
                let key = globalResolvedKeys[handoff.id] ?? handoff.threadKey
                let lastIndex = lastItemIndexForKey[key] ?? -1
                return lastIndex <= runMaxIndex ? rawStatus : .done
            }
            let provisionalGroups = Run.groupThreads(
                resolvedHandoffs,
                isLive: true,
                resolveStatus: effectiveStatus,
                resolvedKeys: globalResolvedKeys
            )
            let activeCount = provisionalGroups.count { $0.status.isActive }
            let isLive = activeCount > 0 || (isTrailing && isCoordinatorActive)
            let groups = isLive
                ? provisionalGroups
                : Run.groupThreads(
                    resolvedHandoffs,
                    isLive: false,
                    resolveStatus: effectiveStatus,
                    resolvedKeys: globalResolvedKeys
                )
            let leadID = resolvedHandoffs.first?.id ?? entry.raw.indices[0]
            let run = Run(
                id: leadID,
                handoffs: resolvedHandoffs,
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

private extension String {
    nonisolated var nilIfEmpty: String? { isEmpty ? nil : self }
}
