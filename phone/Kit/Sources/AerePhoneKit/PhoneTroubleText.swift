//
//  PhoneTroubleText.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-23) Why a Mac can't be opened, in words that say what to do. `RemoteTroubleText` is the same for a Mac.
//

import AereAgentKit
import Foundation

public struct PhoneTroubleText: Equatable, Sendable {
    public enum Help: Equatable, Sendable {
        case tryAgain
        /// Connect that Mac again.
        case setUp
        /// This app's page in iOS's Settings.
        case settings
    }

    /// What is known besides, when a Mac can't be reached.
    public enum Hint: Equatable, Sendable {
        case offline
        case localNetworkOff
        /// Something at one of its addresses takes no SSH.
        case maybeLoginOff
    }

    public var title: String
    public var detail: String
    public var help = Help.tryAgain

    /// It was updated from here, and doesn't answer since.
    init(neverBack name: String) {
        title = "Aere didn\u{2019}t open again"
        detail = "Someone has to open it on \(name)."
    }

    /// `isAdded`: false while the Mac is being set up.
    public init(_ trouble: RemoteTrouble, name: String, isAdded: Bool = true, hint: Hint? = nil) {
        switch trouble {
        // It isn't tried again by itself.
        case .unreachable where hint == .offline && !isAdded, .lost where hint == .offline && !isAdded, .offline where !isAdded:
            title = "Your iPhone is offline"
            detail = "Turn on Wi-Fi or mobile data, then try again."
        case .unreachable where hint == .offline, .lost where hint == .offline:
            title = "Your iPhone is offline"
            detail = "\(name) opens again when the connection is back."
        case .unreachable where hint == .localNetworkOff:
            title = "iOS doesn\u{2019}t let Aere find \(name)"
            detail = "Turn Local Network on for \(PhoneFirstRun.app): Settings, Apps, \(PhoneFirstRun.app)."
            help = .settings
        case .unreachable where hint == .maybeLoginOff:
            title = "Can\u{2019}t reach \(name)"
            detail = "If it is awake, look whether Remote Login is on there: System Settings, General, Sharing. Away from home, Tailscale has to be on, here and on the Mac."
        case .keyRefused where !isAdded:
            title = "That code doesn\u{2019}t work any more"
            detail = "Each one lets in one device, within 10 minutes. Make a new one on \(name)."
            help = .setUp
        case .unreachable, .lost, .unknownName, .tailscaleCheck:
            title = "Can\u{2019}t reach \(name)"
            detail = "It may be asleep or off. Away from home, or on a Wi-Fi that keeps devices apart, Tailscale has to be on, here and on the Mac."
        case .remoteLoginOff:
            title = "Remote Login is off on \(name)"
            detail = "Turn it on there: System Settings, General, Sharing, Remote Login."
        case .keyRefused, .firstConnection:
            title = "\(name) doesn\u{2019}t let this iPhone in"
            detail = "It doesn\u{2019}t know this iPhone\u{2019}s key any more, or the code ran out. Connect it again."
            help = .setUp
        case .hostKeyChanged:
            title = "\(name) isn\u{2019}t the Mac it was"
            detail = "Another Mac answers in its place, or it was set up again. If you know why, connect it again."
            help = .setUp
        case .otherMachine(let other):
            title = "Another Mac answers there"
            detail = "\(other) answers where \(name) did. Nothing was sent to it. If it is yours, connect it again."
            help = .setUp
        case .aereMissing, .aereMissingOnLinux:
            title = "Aere isn\u{2019}t on \(name)"
            detail = "Install Aere there, in the Applications folder, and open it."
        case .aereNotOpen, .nothingAnswers:
            title = "Aere isn\u{2019}t open on \(name)"
            detail = "Open it there. If it is open, turn agents on: Settings, AI Agents. Settings, Your Machines can keep them working when it\u{2019}s closed."
        case .hostNeedsUpdate:
            title = "\(name) needs a newer Aere"
            detail = "Update it there: Aere, Check for Updates."
        case .thisMacNeedsUpdate:
            title = "This app is too old for \(name)"
            detail = "Update \(PhoneFirstRun.app) on this iPhone."
        case .sharingOff:
            title = "\(name) doesn\u{2019}t let other devices in"
            detail = "Turn it on there: Settings, Your Machines."
        case .agentsOff:
            title = "Agents are off on \(name)"
            detail = "Turn them on there: Settings, AI Agents."
        case .denied, .unanswered, .notLooking:
            title = "\(name) said no"
            detail = "Nobody pressed Allow there."
        case .tryLater:
            title = "\(name) can\u{2019}t ask right now"
            detail = "Another device is asking, or it was asked too often. Try again in a few minutes."
        case .removed:
            title = "\(name) doesn\u{2019}t let this iPhone in any more"
            detail = "It was taken off the list there. If that was a mistake, connect it again."
            help = .setUp
        case .localNetworkOff:
            title = "iOS doesn\u{2019}t let Aere look for your Mac"
            detail = "Turn on Local Network for \(PhoneFirstRun.app) in the Settings app."
            help = .settings
        case .offline:
            title = "This iPhone is offline"
            detail = "It connects again by itself."
        case .other(let line):
            title = "\(name) couldn\u{2019}t be opened"
            detail = line ?? "Aere there said no and didn\u{2019}t say why."
        }
    }

    public init(_ problem: RemoteSetupLink.Problem) {
        help = .setUp
        switch problem {
        case .unreadable:
            title = "That isn\u{2019}t a setup code"
            detail = "On your Mac: Aere, Settings, Your Machines, It Doesn\u{2019}t Show Up, Connect an iPhone."
        case .expired:
            title = "That code ran out"
            detail = "Each one works for 10 minutes. Make a new one on your Mac."
        case .newer:
            title = "This app is too old for that Mac"
            detail = "Update \(PhoneFirstRun.app) on this iPhone, then try again."
        }
    }
}
