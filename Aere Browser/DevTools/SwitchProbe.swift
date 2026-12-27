//
//  SwitchProbe.swift
//  Aere Browser
//
//  PROBE BUILD ONLY, never merged: what a flip between Tabs and Agents spends its time on, and trials that leave a part out.
//  Times are inclusive (a part counts inside the part that called it).
//

import Foundation

@MainActor
enum SwitchProbe {
    static var isOn = false
    /// `norestyle`: a chat about to be thrown away isn't drawn again in the side style.
    /// `widthfirst`: the pane gets its real size before its rows are made.
    /// `onlyend`: only the chat's last 14 rows are made (what a chat that makes only what shows would cost at least).
    static var trials: Set<String> = []
    private static var totals: [String: (count: Int, ns: UInt64)] = [:]
    private static var depth: [String: Int] = [:]

    static func time<T>(_ name: String, _ body: () -> T) -> T {
        guard isOn else { return body() }
        depth[name, default: 0] += 1
        let start = DispatchTime.now().uptimeNanoseconds
        defer {
            let took = DispatchTime.now().uptimeNanoseconds - start
            depth[name, default: 1] -= 1
            var now = totals[name] ?? (0, 0)
            now.count += 1
            if depth[name] == 0 { now.ns += took }
            totals[name] = now
        }
        return body()
    }

    static func count(_ name: String, by number: Int = 1) {
        guard isOn else { return }
        totals[name, default: (0, 0)].count += number
    }

    static func take() -> [(name: String, count: Int, ms: Double)] {
        defer { totals = [:]; depth = [:] }
        return totals.map { ($0.key, $0.value.count, Double($0.value.ns) / 1e6) }.sorted { $0.2 > $1.2 }
    }
}
