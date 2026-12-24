//
//  RemoteTroubleText.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) Why another Mac can't be opened, in words that say what to do. The same words in the
//  guide, in Settings ▸ Your Machines and on a project's page.
//

import AereAgentKit
import Foundation

struct RemoteTroubleText: Equatable {
    enum Help: Equatable {
        case tryAgain
        /// The setup guide: it makes a new link, or shows what is missing.
        case guide
        case open(URL)

        var title: String {
            switch self {
            case .tryAgain: "Try Again"
            case .guide: "Open the Guide…"
            case .open: "Open Page"
            }
        }
    }

    var title: String
    var detail: String
    var help: Help

    /// `usesOwnKey`: that Mac was set up with a link, so the person has no SSH of their own to look at. `isInGuide`: a first
    /// connection isn't tried again by itself.
    init(_ trouble: RemoteTrouble, name: String, usesOwnKey: Bool, isLinux: Bool = false, isInGuide: Bool = false) {
        help = .tryAgain
        if isLinux, let linux = Self.onLinux(trouble, name: name) {
            (title, detail, help) = linux
            return
        }
        let goesOn = isInGuide ? "" : " Aere keeps trying."
        switch trouble {
        case .unreachable, .lost:
            title = "\(name) isn\u{2019}t reachable"
            detail = "It may be asleep, off, or on another network." + goesOn
        case .unknownName:
            title = "No Mac answers to that name"
            detail = usesOwnKey ? "It may be asleep, or on another network." + goesOn : "Check how it is written. It is what you would type after \u{201C}ssh\u{201D} in Terminal."
        case .remoteLoginOff:
            title = "Remote Login is off on \(name)"
            detail = "Turn it on there: System Settings, General, Sharing, Remote Login."
        case .keyRefused:
            title = "\(name) doesn\u{2019}t let this Mac in"
            detail = usesOwnKey ? "It doesn\u{2019}t know this Mac\u{2019}s key any more. The guide sets it up again with a new link."
                : "It doesn\u{2019}t accept this Mac\u{2019}s SSH key. The guide can make a key only for Aere, with a setup link."
            help = .guide
        case .firstConnection:
            title = "Connect once in Terminal first"
            detail = "This Mac never connected to \(name) before. Run ssh once in Terminal and check its fingerprint, or use a setup link."
            help = .guide
        case .hostKeyChanged:
            title = "\(name) isn\u{2019}t the Mac it was"
            detail = usesOwnKey ? "It shows another SSH key: it was set up again, or another Mac answers in its place. If you know why, set it up again with a new link."
                : "It shows another SSH key: it was set up again, or another Mac answers in its place. If you know why, remove its old line from ~/.ssh/known_hosts."
            if usesOwnKey { help = .guide }
        case .tailscaleCheck(let url):
            title = "Tailscale wants to check that it\u{2019}s you"
            detail = "Sign in on its page. Aere goes on by itself after that."
            help = .open(url)
        case .aereMissing:
            title = "Aere isn\u{2019}t on \(name)"
            detail = "Install Aere there, in the Applications folder, and open it."
        case .aereMissingOnLinux:
            title = "Aere isn\u{2019}t on \(name) yet"
            detail = RemoteLinuxInstaller.isOffered ? "It runs Linux. Aere can put a small program into your own folder there." : "It runs Linux, and this Aere works only with Macs."
            help = RemoteLinuxInstaller.isOffered ? .guide : .tryAgain
        case .aereNotOpen:
            title = "Aere isn\u{2019}t open on \(name)"
            detail = "Open it there and leave it open. Its agents work inside it."
        case .hostNeedsUpdate:
            title = "\(name) needs a newer Aere"
            detail = "Update Aere there: Aere, Check for Updates."
        case .thisMacNeedsUpdate:
            title = "This Mac needs a newer Aere"
            detail = "Update Aere here: Aere, Check for Updates."
        case .sharingOff:
            title = "\(name) doesn\u{2019}t open its projects to other devices"
            detail = "Turn it on there: Settings, Your Machines, Let my other devices open this Mac\u{2019}s projects."
        case .agentsOff:
            title = "Agents are off on \(name)"
            detail = "Turn them on there: Settings, AI Agents."
        case .denied:
            title = "\(name) said no"
            detail = "Nobody pressed Allow there."
        case .tryLater:
            title = "\(name) is busy with another request"
            detail = "Wait a moment, then try again."
        case .removed:
            title = "\(name) removed this Mac"
            detail = "Somebody took it off the list there. If that was a mistake, " + (usesOwnKey ? "set it up again with a new link." : "ask again.")
            // The key it got with its link is gone there too: asking again can't work.
            if usesOwnKey { help = .guide }
        case .otherMachine(let other):
            title = "Another Mac answers there"
            detail = "\(other) answers where \(name) did. Nothing was sent to it."
        case .other(let line):
            title = "\(name) couldn\u{2019}t be opened"
            detail = line ?? "Aere there said no and didn\u{2019}t say why."
        }
    }

    /// Where a machine with Linux needs other words: it has no screen, no app and no setup link. Nil: the same as for a Mac.
    private static func onLinux(_ trouble: RemoteTrouble, name: String) -> (String, String, Help)? {
        switch trouble {
        case .unknownName: ("No machine answers to that name", "Check how it is written. It is what you would type after \u{201C}ssh\u{201D} in Terminal.", .tryAgain)
        case .remoteLoginOff: ("SSH is off on \(name)", "It answers, but no SSH server runs there.", .tryAgain)
        case .keyRefused: ("\(name) doesn\u{2019}t let this Mac in", "It doesn\u{2019}t accept this Mac\u{2019}s SSH key. Check in Terminal that ssh works without a password.", .tryAgain)
        case .firstConnection: ("Connect once in Terminal first", "This Mac never connected to \(name) before. Run ssh once in Terminal and check its fingerprint.", .tryAgain)
        case .hostKeyChanged: ("\(name) isn\u{2019}t the machine it was", "It shows another SSH key: it was set up again, or another machine answers in its place. If you know why, remove its old line from ~/.ssh/known_hosts.", .tryAgain)
        case .aereMissing: ("Aere isn\u{2019}t on \(name)", "Its program was removed there. The guide puts it back.", .guide)
        case .aereNotOpen: ("Aere isn\u{2019}t running on \(name)", "Run this in a terminal there: aere start. If it doesn\u{2019}t start, ~/.local/share/aere/host.log there says why.", .tryAgain)
        case .hostNeedsUpdate: ("\(name) needs a newer Aere", "The guide puts it there. Agents that work now finish first.", .guide)
        case .denied: ("\(name) said no", "Nobody allowed this Mac there.", .tryAgain)
        case .removed: ("\(name) removed this Mac", "Somebody took it off the list there. If that was a mistake, ask again.", .tryAgain)
        case .otherMachine(let other): ("Another machine answers there", "\(other) answers where \(name) did. Nothing was sent to it.", .tryAgain)
        default: nil
        }
    }
}
