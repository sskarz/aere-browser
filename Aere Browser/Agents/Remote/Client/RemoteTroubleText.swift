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
        /// The person there is asked once more.
        case askAgain
        /// The setup guide: it makes a new link, or shows what is missing.
        case guide
        case open(URL)
        /// Settings, Your Machines: it is connected there again.
        case connect
        case update
        /// macOS' own switch for the local network.
        case localNetwork
        case tailscale(isInstalled: Bool)

        var title: String {
            switch self {
            case .tryAgain: "Try Again"
            case .askAgain: "Ask Again"
            case .guide: "Open the Guide…"
            case .open: "Open Page"
            case .connect: "Connect…"
            case .update: "Update Aere…"
            case .localNetwork: "Open System Settings"
            case .tailscale(let isInstalled): isInstalled ? "Open Tailscale" : "Get Tailscale"
            }
        }
    }

    var title: String
    var detail: String
    /// Nil: nothing to press, it comes back by itself.
    var help: Help?

    init(title: String, detail: String, help: Help?) {
        self.title = title
        self.detail = detail
        self.help = help
    }

    init(_ trouble: RemoteTrouble, machine: RemoteMachine, isPairing: Bool = false) {
        self.init(trouble, name: machine.name, usesOwnKey: machine.ownKey != nil, isLinux: machine.isLinux == true, isInGuide: isPairing)
        if let route = machine.direct, let direct = Self.direct(trouble, machine: machine, route: route, isPairing: isPairing) { (title, detail, help) = direct }
    }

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
            detail = usesOwnKey ? "It doesn\u{2019}t know this Mac\u{2019}s key any more. Connect it again in Settings, Your Machines."
                : "It doesn\u{2019}t accept this Mac\u{2019}s SSH key. You can connect it without SSH in Settings, Your Machines."
            help = .connect
        case .firstConnection:
            title = "Connect once in Terminal first"
            detail = "This Mac never connected to \(name) before. Run ssh once in Terminal and check its fingerprint, or connect it without SSH in Settings, Your Machines."
            help = .connect
        case .hostKeyChanged:
            title = "\(name) isn\u{2019}t the Mac it was"
            detail = "It shows another SSH key: it was set up again, or another Mac answers in its place. " + (usesOwnKey ? "If you know why, connect it again."
                : "If you know why, remove its old line from ~/.ssh/known_hosts.")
            if usesOwnKey { help = .connect }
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
        case .aereNotOpen, .nothingAnswers:
            title = "Aere isn\u{2019}t open on \(name)"
            detail = "Open it there and leave it open. Its agents work inside it."
        case .hostNeedsUpdate:
            title = "\(name) needs a newer Aere"
            detail = "Update Aere there: Aere, Check for Updates."
        case .thisMacNeedsUpdate:
            title = "This Mac needs a newer Aere"
            detail = "Update Aere here: Aere, Check for Updates."
            help = .update
        case .sharingOff:
            title = "\(name) doesn\u{2019}t open its projects to other devices"
            detail = "Connect them again: open Settings, Your Machines on both."
            help = .connect
        case .agentsOff:
            title = "Agents are off on \(name)"
            detail = "Turn them on there: Settings, AI Agents."
        case .denied, .unanswered:
            title = "\(name) said no"
            detail = "Nobody pressed Allow there."
        case .notLooking:
            title = "\(name) doesn\u{2019}t know this Mac"
            detail = "Open Settings, Your Machines on both Macs and connect them."
            help = .connect
        case .localNetworkOff:
            title = "macOS doesn\u{2019}t let Aere look for your Macs"
            detail = "Switch on Aere under Privacy & Security, Local Network."
            help = .localNetwork
        case .offline:
            title = "This Mac is offline"
            // Nothing goes on by itself before the first connection.
            detail = isInGuide ? "Connect it to the internet or your Wi-Fi, then try again." : "Aere connects to \(name) again by itself when it is back online."
            if !isInGuide { help = nil }
        case .tryLater:
            title = "\(name) is busy with another request"
            detail = "Wait a moment, then try again."
        case .removed:
            title = "\(name) removed this Mac"
            detail = "Somebody took it off the list there. If that was a mistake, " + (usesOwnKey ? "connect it again." : "ask again.")
            // The key it got with its link is gone there too: asking again can't work.
            if usesOwnKey { help = .connect }
        case .otherMachine(let other):
            title = "Another Mac answers there"
            detail = "\(other) answers where \(name) did. Nothing was sent to it."
        case .other(let line):
            title = "\(name) couldn\u{2019}t be opened"
            detail = line ?? "Aere there said no and didn\u{2019}t say why."
        }
    }

    /// Beside a machine's name, where there is room for a word or two.
    @MainActor static func short(_ trouble: RemoteTrouble, machine: RemoteMachine) -> String {
        switch trouble {
        case .unreachable, .unknownName:
            guard let route = machine.direct else { return "not reachable" }
            return switch RemoteWhere.why(route, own: RemoteMac.localAddresses(), hasTailscale: RemoteMac.isOnTailscale) {
            case .asleep: "asleep"
            case .elsewhere: "other network"
            case .tailscaleOff: "Tailscale is off"
            }
        case .lost: return "connecting again\u{2026}"
        case .nothingAnswers, .aereNotOpen: return "Aere is closed"
        case .hostNeedsUpdate: return "needs a newer Aere"
        case .thisMacNeedsUpdate: return "update Aere here"
        case .agentsOff: return "agents are off"
        case .offline: return "you\u{2019}re offline"
        case .removed, .notLooking, .sharingOff, .keyRefused: return "connect again"
        default: return "needs a look"
        }
    }

    /// For a Mac that is connected directly. Nil: the same words as for the others. `isPairing`: it is being connected now.
    private static func direct(_ trouble: RemoteTrouble, machine: RemoteMachine, route: RemoteDirectRoute, isPairing: Bool) -> (String, String, Help?)? {
        let name = machine.name
        switch trouble {
        case .unreachable, .unknownName:
            guard !isPairing else {
                let why = "This Wi-Fi may keep devices apart, or \(name) fell asleep. "
                let (detail, help): (String, Help) = switch RemoteWhere.apart(there: route.addresses, hasTailscale: RemoteMac.isOnTailscale) {
                case .offOnBoth, .older: (why + "Turn on Tailscale on both, or put both on another network.", .tryAgain)
                case .offHere: (why + "\(name) has Tailscale on. Turn it on here too, then try again.", .tailscale(isInstalled: true))
                case .offThere: (why + "This Mac has Tailscale on. Turn it on there too, with the newest Aere, then try again.", .tryAgain)
                case .onBoth: ("Both have Tailscale on. Wake \(name), and check that both use the same Tailscale account.", .tryAgain)
                }
                return ("Can\u{2019}t get through to \(name)", detail, help)
            }
            switch RemoteWhere.why(route, own: RemoteMac.localAddresses(), hasTailscale: RemoteMac.isOnTailscale) {
            case .tailscaleOff: return ("Tailscale is off on this Mac", "From here \(name) can only be reached with it.", .tailscale(isInstalled: true))
            case .elsewhere:
                return ("\(name) is on another network", "Or this Mac is. With Tailscale on both you can reach it from anywhere.", .tailscale(isInstalled: false))
            case .asleep:
                let seen = machine.lastSeen.map { "Last seen " + (Calendar.current.isDateInToday($0) ? "today at " + $0.formatted(date: .omitted, time: .shortened)
                                                                    : $0.formatted(date: .abbreviated, time: .shortened)) + ". " } ?? ""
                let apart = RemoteWhere.apart(there: route.addresses, hasTailscale: RemoteMac.isOnTailscale) == .onBoth ? " If it is awake, look whether Tailscale is on there."
                    : " If it is awake, this Wi-Fi may keep devices apart: turn on Tailscale on both."
                return ("\(name) is asleep or off", seen + "Wake it, and it connects again by itself." + apart, .tryAgain)
            }
        case .lost:
            return isPairing ? ("The connection to \(name) dropped", "Nothing was shared. Try again.", .tryAgain)
                : ("The connection to \(name) dropped", "Aere is connecting again.", .tryAgain)
        case .nothingAnswers, .aereNotOpen:
            return ("Aere isn\u{2019}t open on \(name)", isPairing ? "The Mac answers, Aere there doesn\u{2019}t. Open the newest Aere on it, then Settings, Your Machines."
                    : "The Mac answers, Aere there doesn\u{2019}t. Open Aere on it.", .tryAgain)
        case .notLooking:
            return isPairing ? ("Your Machines isn\u{2019}t open on \(name)", "Open it there: Settings, Your Machines.", .tryAgain)
                : ("\(name) doesn\u{2019}t know this Mac any more", "Connect again: open Settings, Your Machines on both.", .connect)
        case .denied: return ("\(name) said no", "Someone pressed Don\u{2019}t Allow there. Nothing was shared.", .askAgain)
        case .unanswered: return ("Nobody pressed Allow in time", "The number was good for 5 minutes. Nothing was shared.", .askAgain)
        // A first connection isn't tried again by itself.
        case .offline where isPairing: return ("This Mac is offline", "Connect it to a network, then press Connect again.", nil)
        case .tryLater where isPairing:
            return ("\(name) can\u{2019}t be asked right now", "It is busy with another request, or it was asked too often. Try again in a few minutes.", .tryAgain)
        case .removed where isPairing: return ("\(name) stopped connecting", "Nothing was shared. Try again when you\u{2019}re both ready.", .tryAgain)
        case .removed: return ("\(name) removed this Mac", "Connect again if that was a mistake.", .connect)
        case .otherMachine(let other): return ("Another Mac answers there", "\(other) answers where \(name) did. Nothing was sent to it.", .tryAgain)
        case .other(nil): return ("\(name) couldn\u{2019}t be connected safely", "Nothing was shared. Try again on a network you trust.", .tryAgain)
        default: return nil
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
