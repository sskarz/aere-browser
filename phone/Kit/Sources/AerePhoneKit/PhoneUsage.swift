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
        public var name: String
        public var meter: Meter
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
                return Row(id: "\(group.id) \(meter.id)", heading: hasGroups && !isAlone && index == 0 ? group.name : nil, name: isAlone ? group.name ?? meter.name : meter.name, meter: meter)
            }
        }
    }

    /// The limit that has the least left, once that is little. Nil: there is enough of all.
    public func scarce(_ now: Date = Date()) -> Meter? {
        limits.flatMap(\.meters).filter { $0.tone(now) != .calm }.max { ($0.tone(now), $0.used ?? 1) < ($1.tone(now), $1.used ?? 1) }
    }
}
