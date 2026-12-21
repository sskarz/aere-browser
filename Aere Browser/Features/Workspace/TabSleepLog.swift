//
//  TabSleepLog.swift
//  Aere Browser
//
//  (Dog-ear, 2026-12-18) Why a background tab went to sleep or stayed awake, for diagnosing idle CPU and wakeups:
//  `log show --last 10m --predicate 'subsystem BEGINSWITH "com.sanskarthapa.Aere-Browser" AND category == "tab-sleep"'`.
//  Only the tab's id, the rule and the reason are written (never an address or a title). A tab kept for the same reason
//  is logged at most once every 5 minutes. The last 200 decisions are also kept in memory (tests).
//

import Foundation
import os

@MainActor
enum TabSleepLog {
    /// Why a background tab stays awake (`Workspace.awakeReason`, or the page's own answer).
    enum Reason: String, Sendable {
        case prompt, saveBanner, agent, pictureInPicture, playback, loading, notifications
        /// The page answered `checkCanSleep` with no: camera or microphone, audible playback, a running download, typed text.
        case pageBusy
    }

    struct Entry: Equatable {
        let itemID: UUID
        let rule: String
        /// nil: it went to sleep.
        let kept: Reason?
    }

    private static let logger = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "tab-sleep")
    private(set) static var recent: [Entry] = []
    private static var lastKept: [UUID: (reason: Reason, at: Date)] = [:]

    static func kept(_ id: UUID, _ reason: Reason, rule: String, now: Date = Date()) {
        remember(Entry(itemID: id, rule: rule, kept: reason))
        if let last = lastKept[id], last.reason == reason, now.timeIntervalSince(last.at) < 300 { return }
        lastKept[id] = (reason, now)
        if lastKept.count > 500 { lastKept = lastKept.filter { now.timeIntervalSince($0.value.at) < 300 } }
        logger.notice("kept awake \(id.uuidString, privacy: .public) rule=\(rule, privacy: .public) reason=\(reason.rawValue, privacy: .public)")
    }

    static func slept(_ id: UUID, rule: String) {
        remember(Entry(itemID: id, rule: rule, kept: nil))
        lastKept[id] = nil
        logger.notice("slept \(id.uuidString, privacy: .public) rule=\(rule, privacy: .public)")
    }

    static func reset() {
        recent.removeAll()
        lastKept.removeAll()
    }

    private static func remember(_ entry: Entry) {
        recent.append(entry)
        if recent.count > 200 { recent.removeFirst(recent.count - 200) }
    }
}
