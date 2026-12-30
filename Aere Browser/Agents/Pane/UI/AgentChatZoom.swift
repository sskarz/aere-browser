//
//  AgentChatZoom.swift
//  Aere Browser
//
//  (2026-12-29) How big agent chats are drawn: ⌘+, ⌘− and ⌘0 in a chat (docs/features/zoom.md). One size for every chat, in
//  every window, kept across launches. `AgentPaneStyle.scale` draws it.
//

import AppKit

@MainActor
enum AgentChatZoom {
    static let key = "aere.agentChat.zoom"
    /// The size changed: every chat on screen draws itself again.
    static let didChange = Notification.Name("aere.agentChatZoomDidChange")
    /// A page's steps, without those a chat has no use for (its text is small to begin with, and its column narrow).
    static let steps = Workspace.zoomSteps.filter { (0.75...2).contains($0) }

    private static var defaults: UserDefaults { AereSettings.shared.defaults }

    /// 1 is 100 %.
    static var value: CGFloat {
        let kept = defaults.double(forKey: key)
        // (Never set reads as 0; what someone wrote there by hand is held to the steps' ends.)
        return kept.isFinite && kept > 0 ? CGFloat(min(max(kept, steps.first!), steps.last!)) : 1
    }

    /// One step bigger (1) or smaller (−1), or back to 100 % (0). Returns the size now.
    @discardableResult
    static func step(_ direction: Int) -> Double {
        let current = Double(value), next = Workspace.zoomStep(direction, from: current, in: steps)
        guard abs(next - current) > 0.001 else { return next }
        if abs(next - 1) < 0.001 { defaults.removeObject(forKey: key) } else { defaults.set(next, forKey: key) }
        NotificationCenter.default.post(name: didChange, object: nil)
        return next
    }
}
