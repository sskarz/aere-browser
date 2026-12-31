//
//  PhoneUsage.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-25) An agent's limits as a page shows them (docs/features/inkwell.md, "On the iPhone").
//

import AereAgentKit
import Foundation

extension RemoteUsage {
    public struct Row: Equatable, Identifiable, Sendable {
        public var id: String
        /// Over the first of a group.
        public var heading: String?
        /// Pool name when multiple groups have multiple limits (kept on every row for compact horizontal layouts).
        public var groupName: String?
        public var name: String
        public var meter: Meter

        public init(id: String, heading: String? = nil, groupName: String? = nil, name: String, meter: Meter) {
            self.id = id
            self.heading = heading
            self.groupName = groupName
            self.name = name
            self.meter = meter
        }

        /// Display and VoiceOver label preserving pool context when multiple groups exist.
        public var qualifiedName: String {
            guard let groupName, !groupName.isEmpty else { return name }
            return "\(groupName) \u{B7} \(name)"
        }
    }

    /// Several groups have more than one limit, as Antigravity's two families of models: their names are needed then.
    private var hasGroups: Bool { limits.filter { $0.meters.count > 1 }.count > 1 }

    /// Beside the agent's name.
    public var title: String? { plan ?? (hasGroups ? nil : limits.first?.name) }

    public var rows: [Row] {
        limits.enumerated().flatMap { place, group in
            group.meters.enumerated().map { index, meter in
                // "Opus weekly" has one limit, called "Weekly limit" like the plan's own.
                let isAlone = place > 0 && group.meters.count == 1
                let showHeading = hasGroups && !isAlone
                let groupName = !isAlone && (hasGroups || (limits.count > 1 && limits.allSatisfy { $0.meters.count == 1 })) ? group.name : nil
                return Row(id: "\(group.id) \(meter.id)", heading: index == 0 && showHeading ? group.name : nil, groupName: groupName, name: isAlone ? group.name ?? meter.name : meter.name, meter: meter)
            }
        }
    }

    /// The limit that has the least left, once that is little. Nil: there is enough of all.
    public func scarce(_ now: Date = Date()) -> Meter? {
        limits.flatMap(\.meters).filter { $0.tone(now) != .calm }.max { ($0.tone(now), $0.used ?? 1) < ($1.tone(now), $1.used ?? 1) }
    }
}
