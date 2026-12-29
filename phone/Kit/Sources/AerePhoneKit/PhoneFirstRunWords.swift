//
//  PhoneFirstRunWords.swift
//  AerePhoneKit
//
//  (First run, 2026-12-24) What each page says. At most two buttons on any of them.
//

import AereAgentKit
import Foundation

public struct PhoneFirstRunWords: Equatable, Sendable {
    public var title: String
    public var detail = ""
    public var checks: [String] = []
    /// What the film on the drawn Mac shows, one after the other. Empty: no film.
    public var steps: [String] = []
    /// What it waits for, where a button would be.
    public var wait: String?
    /// Nil: there is nothing to do but wait.
    public var button: String?
    public var other: String?
    /// The drawing, for people who can't see it.
    public var picture: String
}

extension PhoneFirstRun {
    /// It is called that on the Home Screen and in the Settings app.
    public nonisolated static let app = "Aere Agents"

    public var words: PhoneFirstRunWords {
        let tangled = "A phone and a Mac with a tangled line between them"
        switch page {
        case .hello:
            return PhoneFirstRunWords(title: Self.app, detail: "The agents on your Mac, wherever you are.", button: "Connect Your Mac", other: "Look Around First", picture: "Cue, a card with two eyes")
        case .find:
            return PhoneFirstRunWords(title: "Open Aere on your Mac", steps: Self.steps, wait: "Looking for your Mac", other: "It Doesn\u{2019}t Show Up", picture: "A Mac that opens Settings, Your Machines in Aere")
        case .mac where isBusy:
            return PhoneFirstRunWords(title: "Found \(name)", wait: "Connecting", other: "Cancel", picture: tangled)
        case .mac where isFromCode && !isSeen:
            return PhoneFirstRunWords(title: "Connect to \(name)?", detail: "Open Aere there first, on Settings, Your Machines.", button: "Connect", other: "Not This One",
                                      picture: "The line between the phone and the Mac is half untangled")
        case .mac:
            return PhoneFirstRunWords(title: "Found \(name)", button: "Connect", other: "Not This One", picture: "The line between the phone and the Mac is half untangled")
        case .several: return PhoneFirstRunWords(title: "Which Mac?", other: "Not Now", picture: "A phone and the Macs near it")
        case .digits: return PhoneFirstRunWords(title: "Same number on both?", button: "Yes, Allow", other: "No", picture: "The number stands over \(name)")
        case .wait:
            return PhoneFirstRunWords(title: "Press Allow on \(name)", detail: link?.isDirect == false ? "Check that it shows this number." : "", wait: "Waiting for your Mac", other: "Cancel", picture: "The number stands over \(name)")
        case .ready:
            return PhoneFirstRunWords(title: "You\u{2019}re connected", button: hasContinue ? "Continue" : nil, picture: "A straight line between the phone and \(name), with a tick")
        case .alerts:
            if let alertProblem {
                return PhoneFirstRunWords(title: "Notifications aren\u{2019}t on yet", detail: alertProblem, button: "Continue", picture: "A phone with an alert")
            }
            return PhoneFirstRunWords(title: "Hear from your agents", detail: "Only when one needs you.", button: "Turn On Notifications", other: "Not Now",
                                      picture: "A phone with an alert: An agent needs you")
        case .help:
            return PhoneFirstRunWords(title: "Can\u{2019}t see your Mac?", checks: ["Aere is on it, from aere.\u{200B}sanskar\u{200B}.dev", "AI agents are on in its Settings", "Same Wi-Fi, or Tailscale on both"],
                                      button: "Scan Its Code Instead", other: "Not Now", picture: tangled)
        case .scan where isBusy: return PhoneFirstRunWords(title: "Found \(name)", wait: "Connecting", other: "Cancel", picture: "The camera")
        case .scan:
            return PhoneFirstRunWords(title: "Point it at the code", detail: "On your Mac: Settings, Your Machines, It Doesn\u{2019}t Show Up, Connect an iPhone.", other: "Back", picture: "The camera")
        case .trouble(let trouble): return words(for: trouble, tangled)
        case .done: return PhoneFirstRunWords(title: "", picture: "")
        }
    }

    /// As long as `FilmReel` has them.
    private static let steps = ["Open Settings", "Pick Your Machines"]

    private func words(for trouble: Trouble, _ tangled: String) -> PhoneFirstRunWords {
        func say(_ title: String, _ detail: String = "", checks: [String] = [], wait: String? = nil, _ button: String? = "Try Again", _ other: String = "Not Now") -> PhoneFirstRunWords {
            PhoneFirstRunWords(title: title, detail: detail, checks: checks, wait: wait, button: button, other: other, picture: tangled)
        }
        let silent = "\(name) isn\u{2019}t answering", wake = "Wake it up"
        return switch trouble {
        case .refused: say("Aere can\u{2019}t look for your Mac", "Turn on Local Network for \(Self.app) in Settings.", "Open Settings", "Connect Another Way")
        case .nobody: say("Not connected", "It needs a yes on both.")
        case .differs: say("Good that you looked", "Another device may have answered. Nothing was shared with it.", "Look Again")
        // It goes on by itself once the Mac is back.
        case .gone: say(silent, checks: [wake, "Open Aere on it"], wait: "Still looking")
        case .dropped: say(silent, checks: [wake, "Keep Aere open on it"])
        case .apart(let why): say(silent, checks: [wake] + checks(for: why))
        case .notOpen: say("Open Aere on \(name)", "Then go to Settings, Your Machines.")
        case .old: say("\(name) needs a newer Aere", "In Aere there: Check for Updates.")
        case .other(let text): say(text.title, text.detail)
        case .code(let text): say(text.title, text.detail)
        }
    }

    /// Two devices that don't reach each other over their Wi-Fi do over Tailscale.
    private func checks(for apart: RemoteWhere.Apart) -> [String] {
        switch apart {
        case .older: ["Update Aere on it", "Turn on Tailscale on both"]
        case .offOnBoth: ["Turn on Tailscale on both"]
        case .offHere: ["Turn on Tailscale on this iPhone"]
        case .offThere: ["Turn on Tailscale on your Mac"]
        case .onBoth: ["Use the same Tailscale account on both"]
        }
    }
}
