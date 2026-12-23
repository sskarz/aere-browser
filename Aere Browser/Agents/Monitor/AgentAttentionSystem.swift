//
//  AgentAttentionSystem.swift
//  Aere Browser
//
//  (M18b, stream attention) The Dock badge and the system notification of "an agent needs you", behind a seam:
//    SystemAgentAttentionSystem    the real Dock tile (`NSApp.dockTile.badgeLabel`) and UNUserNotificationCenter
//    RecordingAgentAttentionSystem used under the XCTest host / `--ui-testing`: records, never touches either
//  `AgentAttentionSignals` watches `AgentMonitorCenter`: the badge is the number of sessions that need the user (nil at
//  0); a notification "<Agent> needs you" with the note as its body is posted once per needs-you transition and only
//  while Aere is not in front, and is removed when the state clears.
//

import AppKit
import Foundation
import UserNotifications

@MainActor
protocol AgentAttentionSystem: AnyObject {
    /// The number of sessions that need the user; 0 = no badge.
    func setBadge(_ count: Int)
    func postNeedsYou(session: AgentSessionID, title: String, body: String)
    func removeNeedsYou(session: AgentSessionID)
    /// (Coordinator inbox) A project's note ("t3 needs you", "5 updates while you were away"), by its own identifier.
    func postNote(identifier: String, title: String, body: String)
    func removeNote(identifier: String)
}

@MainActor
final class SystemAgentAttentionSystem: AgentAttentionSystem {
    static let userInfoKey = "aere.agentSession"
    /// A note's identifier: a click goes to the chat it is about (`KeepWorkingActions.follow(note:)`).
    static let noteKey = "aere.note"
    private var requestedAuthorization = false

    func setBadge(_ count: Int) {
        NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
    }

    func postNeedsYou(session: AgentSessionID, title: String, body: String) {
        if !requestedAuthorization {
            requestedAuthorization = true
            SystemNotificationSink.shared.requestAuthorizationIfNeeded()  // also makes it the center's delegate
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.threadIdentifier = "aere.agentAttention"
        content.userInfo = [Self.userInfoKey: session.rawValue]
        let request = UNNotificationRequest(identifier: Self.identifier(session), content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func removeNeedsYou(session: AgentSessionID) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.identifier(session)])
        center.removeDeliveredNotifications(withIdentifiers: [Self.identifier(session)])
    }

    static func identifier(_ session: AgentSessionID) -> String { "aere.agentAttention.\(session.rawValue)" }

    func postNote(identifier: String, title: String, body: String) {
        if !requestedAuthorization {
            requestedAuthorization = true
            SystemNotificationSink.shared.requestAuthorizationIfNeeded()
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.threadIdentifier = "aere.projects"
        content.userInfo = [Self.noteKey: identifier]
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func removeNote(identifier: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }
}

@MainActor
final class RecordingAgentAttentionSystem: AgentAttentionSystem {
    struct Posted: Equatable {
        var session: AgentSessionID
        var title: String
        var body: String
    }

    /// Every badge value set, in order (nil = cleared).
    private(set) var badgeHistory: [String?] = []
    private(set) var badge: String?
    /// Every notification posted, in order.
    private(set) var posted: [Posted] = []
    /// What Notification Center would show now.
    private(set) var current: [Posted] = []
    private(set) var removals: [Posted] = []
    /// (Coordinator inbox) Project notes posted, in order, and those showing now (by identifier).
    private(set) var notes: [(identifier: String, title: String, body: String)] = []
    private(set) var currentNotes: [String] = []

    func setBadge(_ count: Int) {
        badge = count > 0 ? String(count) : nil
        badgeHistory.append(badge)
    }

    func postNeedsYou(session: AgentSessionID, title: String, body: String) {
        let item = Posted(session: session, title: title, body: body)
        posted.append(item)
        current.removeAll { $0.session == session }
        current.append(item)
    }

    func removeNeedsYou(session: AgentSessionID) {
        removals.append(contentsOf: current.filter { $0.session == session })
        current.removeAll { $0.session == session }
    }

    func postNote(identifier: String, title: String, body: String) {
        notes.append((identifier, title, body))
        currentNotes.removeAll { $0 == identifier }
        currentNotes.append(identifier)
    }

    func removeNote(identifier: String) {
        currentNotes.removeAll { $0 == identifier }
    }

    func reset() {
        notes = []
        currentNotes = []
        badgeHistory = []
        badge = nil
        posted = []
        current = []
        removals = []
    }
}

@MainActor
enum AgentAttentionSignals {
    /// Set by `AgentAttentionFeature.install()` (recording under tests).
    static var system: any AgentAttentionSystem = SystemAgentAttentionSystem()
    /// Tests pretend Aere is in front (true) or not.
    static var isAppActive: () -> Bool = { NSApp.isActive }
    /// (Project Spaces, step 2) A muted project's sessions post no system notification (the badge still counts them).
    static var isMuted: (AgentSessionID) -> Bool = { _ in false }

    private static var observer: NSObjectProtocol?
    /// What each session was last told about (its needs-you note + kind), so a transition notifies once.
    private static var told: [AgentSessionID: AgentNeedsYou] = [:]
    private static var lastBadge = 0

    static func install() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: AgentMonitorCenter.didChangeNotification, object: nil,
                                                          queue: .main) { _ in
            MainActor.assumeIsolated { sync() }
        }
    }

    static func resetForTests() {
        told = [:]
        lastBadge = 0
        isAppActive = { NSApp.isActive }
        if let recording = system as? RecordingAgentAttentionSystem { recording.reset() }
    }

    /// Brings badge and notifications in line with the entries.
    static func sync() {
        let entries = AgentMonitorCenter.shared.entries
        var waiting = 0
        var live = Set<AgentSessionID>()
        for entry in entries {
            guard case .needsYou(let need) = entry.state else { continue }
            waiting += 1
            live.insert(entry.sessionID)
            if told[entry.sessionID] != need {
                told[entry.sessionID] = need
                if !isAppActive() || KeepWorking.shared.hidesEverything, !isMuted(entry.sessionID) {
                    system.postNeedsYou(session: entry.sessionID, title: AgentAttentionCaption.singleLine("\(entry.agentName) needs you", limit: 60),
                                       body: AgentAttentionCaption.singleLine(need.note, limit: 60))
                }
            }
        }
        for session in Array(told.keys) where !live.contains(session) {
            told[session] = nil
            system.removeNeedsYou(session: session)
        }
        if waiting != lastBadge {
            lastBadge = waiting
            system.setBadge(waiting)
        }
    }
}
