//
//  PhoneArtifactIndex.swift
//  AerePhoneKit
//
//  The mobile Artifacts index (`a28`, Option C Quiet Ink Index): every artifact across all Macs and projects, newest first,
//  with light recency groups, one machine/kind chip filter, and no nested machine → project grids.
//

import AereAgentKit
import Foundation

/// What an artifact is, grouped for the filter chips.
public enum PhoneArtifactKind: Hashable, Sendable {
    case design, doc, slides, diagram, image
    case other(String)

    /// Legacy single-file pages are designs on the same canvas.
    public init(_ raw: String) {
        if raw == "design" || raw == "page" { self = .design }
        else if raw == "doc" { self = .doc }
        else if raw == "slides" { self = .slides }
        else if raw == "diagram" { self = .diagram }
        else if raw == "image" { self = .image }
        else { self = .other(raw) }
    }

    /// The order the kind chips keep, when present.
    public static let known: [PhoneArtifactKind] = [.design, .doc, .slides, .diagram, .image]

    public var title: String {
        switch self {
        case .design: "Designs"
        case .doc: "Docs"
        case .slides: "Slides"
        case .diagram: "Diagrams"
        case .image: "Images"
        case .other(let raw): raw.replacingOccurrences(of: "-", with: " ").capitalized
        }
    }

    public var isOther: Bool {
        if case .other = self { true } else { false }
    }
}

/// One artifact, and the Mac and project it lives on.
public struct PhoneArtifactEntry: Identifiable, Equatable, Sendable {
    public let item: RemoteArtifactItem
    public let machineID: UUID
    public let machineName: String
    public let isOnline: Bool
    public let projectID: UUID
    public let projectName: String

    /// Composite so two Macs that ever shared an artifact ID stay distinct rows.
    public var id: String { "\(machineID.uuidString) \(item.id.uuidString)" }

    public init(item: RemoteArtifactItem, machineID: UUID, machineName: String, isOnline: Bool, projectID: UUID, projectName: String) {
        (self.item, self.machineID, self.machineName, self.isOnline, self.projectID, self.projectName) = (item, machineID, machineName, isOnline, projectID, projectName)
    }
}

/// A Mac's chip, with whether it is online.
public struct PhoneArtifactMachine: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let isOnline: Bool

    public init(id: UUID, name: String, isOnline: Bool) {
        (self.id, self.name, self.isOnline) = (id, name, isOnline)
    }
}

/// One chip at a time: all artifacts, one Mac's, or one kind.
public enum PhoneArtifactFilter: Hashable, Sendable {
    case all
    case machine(UUID)
    case kind(PhoneArtifactKind)

    public func matches(_ entry: PhoneArtifactEntry) -> Bool {
        switch self {
        case .all: true
        case .machine(let id): entry.machineID == id
        case .kind(let kind): PhoneArtifactKind(entry.item.kind) == kind
        }
    }
}

/// Quiet recency groups (`a28`, Option C): today, then everything earlier.
public enum PhoneArtifactRecency: String, CaseIterable, Hashable, Sendable {
    case today = "Today"
    case earlier = "Earlier"

    public var title: String { rawValue }

    public static func group(for date: Date, now: Date, calendar: Calendar = .current) -> Self {
        calendar.isDate(date, inSameDayAs: now) ? .today : .earlier
    }
}

/// A recency group and its artifacts, newest first.
public struct PhoneArtifactSection: Identifiable, Equatable, Sendable {
    public let recency: PhoneArtifactRecency
    public let entries: [PhoneArtifactEntry]

    public var id: PhoneArtifactRecency { recency }

    public init(recency: PhoneArtifactRecency, entries: [PhoneArtifactEntry]) {
        (self.recency, self.entries) = (recency, entries)
    }
}

public enum PhoneArtifactIndex {
    /// Online Macs before away ones, each group in the order it was given.
    public static func orderedMachines(_ machines: [PhoneArtifactMachine]) -> [PhoneArtifactMachine] {
        machines.filter(\.isOnline) + machines.filter { !$0.isOnline }
    }

    /// Newest change first across every Mac and project, with the newest number breaking ties.
    public static func newestFirst(_ entries: [PhoneArtifactEntry]) -> [PhoneArtifactEntry] {
        entries.sorted { a, b in
            if a.item.changed != b.item.changed { return a.item.changed > b.item.changed }
            if a.item.number != b.item.number { return a.item.number > b.item.number }
            return a.item.id.uuidString < b.item.id.uuidString
        }
    }

    public static func filter(_ entries: [PhoneArtifactEntry], by filter: PhoneArtifactFilter) -> [PhoneArtifactEntry] {
        filter == .all ? entries : entries.filter(filter.matches)
    }

    /// The kinds present, in the chip order.
    public static func kinds(in entries: [PhoneArtifactEntry]) -> [PhoneArtifactKind] {
        let present = Set(entries.map { PhoneArtifactKind($0.item.kind) })
        let others = present.filter(\.isOther).sorted { $0.title < $1.title }
        return PhoneArtifactKind.known.filter(present.contains) + others
    }

    /// Groups in Today → Earlier order, newest first inside each, omitting empty groups.
    public static func sections(_ entries: [PhoneArtifactEntry], now: Date, calendar: Calendar = .current) -> [PhoneArtifactSection] {
        let ordered = newestFirst(entries)
        return PhoneArtifactRecency.allCases.compactMap { recency in
            let list = ordered.filter { PhoneArtifactRecency.group(for: $0.item.changed, now: now, calendar: calendar) == recency }
            return list.isEmpty ? nil : PhoneArtifactSection(recency: recency, entries: list)
        }
    }
}
