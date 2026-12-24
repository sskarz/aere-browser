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
        /// Scan a new code on that Mac.
        case setUp
    }

    public var title: String
    public var detail: String
    public var help = Help.tryAgain

    public init(_ trouble: RemoteTrouble, name: String) {
        switch trouble {
        case .unreachable, .lost, .unknownName, .tailscaleCheck:
            title = "Can\u{2019}t reach \(name)"
            detail = "It may be asleep or off. Away from home, Tailscale has to be on, here and on the Mac."
        case .remoteLoginOff:
            title = "Remote Login is off on \(name)"
            detail = "Turn it on there: System Settings, General, Sharing, Remote Login."
        case .keyRefused, .firstConnection:
            title = "\(name) doesn\u{2019}t let this iPhone in"
            detail = "It doesn\u{2019}t know this iPhone\u{2019}s key any more, or the code ran out. Make a new code there and scan it."
            help = .setUp
        case .hostKeyChanged:
            title = "\(name) isn\u{2019}t the Mac it was"
            detail = "Another Mac answers in its place, or it was set up again. If you know why, make a new code there and scan it."
            help = .setUp
        case .otherMachine(let other):
            title = "Another Mac answers there"
            detail = "\(other) answers where \(name) did. Nothing was sent to it."
        case .aereMissing, .aereMissingOnLinux:
            title = "Aere isn\u{2019}t on \(name)"
            detail = "Install Aere there, in the Applications folder, and open it."
        case .aereNotOpen, .nothingAnswers:
            title = "Aere isn\u{2019}t open on \(name)"
            detail = "Agents work inside it. On that Mac, Settings, Your Machines can keep them working when it\u{2019}s closed."
        case .hostNeedsUpdate:
            title = "\(name) needs a newer Aere"
            detail = "Update it there: Aere, Check for Updates."
        case .thisMacNeedsUpdate:
            title = "This app is too old for \(name)"
            detail = "Update Aere Agents on this iPhone."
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
            title = "\(name) is busy with another request"
            detail = "Wait a moment, then try again."
        case .removed:
            title = "\(name) removed this iPhone"
            detail = "Somebody took it off the list there. If that was a mistake, make a new code there and scan it."
            help = .setUp
        case .localNetworkOff:
            title = "iOS doesn\u{2019}t let Aere look for your Mac"
            detail = "Turn on Local Network for Aere Agents in the Settings app."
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
            detail = "On your Mac: Aere, Settings, Your Machines, Connect an iPhone."
        case .expired:
            title = "That code ran out"
            detail = "Each one works for 10 minutes. Make a new one on your Mac."
        case .newer:
            title = "This app is too old for that Mac"
            detail = "Update Aere Agents on this iPhone, then scan it again."
        }
    }
}
