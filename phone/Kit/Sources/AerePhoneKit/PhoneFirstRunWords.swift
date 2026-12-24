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
            return PhoneFirstRunWords(title: Self.app, detail: "Read, answer and steer the agents on your Mac.", button: "Connect Your Mac", other: "Look Around First", picture: tangled)
        case .find:
            return PhoneFirstRunWords(title: "Open Aere on your Mac", detail: "Go to Settings, Your Machines. Your Mac shows up here.", other: "It Doesn\u{2019}t Show Up", picture: tangled)
        case .mac where isBusy:
            return PhoneFirstRunWords(title: "Connecting to \(name)", detail: "It needs a moment to answer.", other: "Cancel", picture: tangled)
        case .mac:
            return PhoneFirstRunWords(title: "There it is", detail: "\(name) is ready to connect.", button: "Connect", other: "Not This One", picture: "The line between the phone and the Mac is half untangled")
        case .several: return PhoneFirstRunWords(title: "Which Mac?", detail: "You can add another one later.", other: "Not Now", picture: "A phone and the Macs near it")
        case .digits: return PhoneFirstRunWords(title: "Same number on your Mac?", button: "Yes, Allow", other: "No", picture: "The number stands over \(name)")
        case .wait:
            return PhoneFirstRunWords(title: "Now press Allow on \(name)", detail: link?.isDirect == false ? "Check that it shows this number." : "", other: "Cancel", picture: "The number stands over \(name)")
        case .ready:
            return PhoneFirstRunWords(title: "\(name) is connected", detail: "Its agents are in your pocket now.", button: hasContinue ? "Continue" : nil, picture: "A straight line between the phone and the Mac, with a tick")
        case .alerts:
            if let alertProblem {
                return PhoneFirstRunWords(title: "Alerts aren\u{2019}t on yet", detail: "\(alertProblem) You can turn them on later, under Your Macs.", button: "Continue", picture: "A phone with an alert")
            }
            return PhoneFirstRunWords(title: "Know when an agent needs you", detail: "Also while your iPhone is locked. Only you can read it.", button: "Turn On Alerts", other: "Not Now",
                                      picture: "A phone with an alert: An agent needs you")
        case .help:
            return PhoneFirstRunWords(title: "Can\u{2019}t see your Mac?", checks: ["Aere is open there, on Settings, Your Machines", "Both are on the same Wi-Fi", "No Aere there yet? It\u{2019}s at aere.sanskar.dev"],
                                      button: "Scan Its Code Instead", other: "Not Now", picture: tangled)
        case .scan where isBusy: return PhoneFirstRunWords(title: "Connecting to \(name)", detail: "It needs a moment to answer.", other: "Cancel", picture: "The camera")
        case .scan:
            return PhoneFirstRunWords(title: "Point it at the code", detail: "On your Mac: Settings, Your Machines, Connect an iPhone.", other: "Back", picture: "The camera")
        case .trouble(let trouble): return words(for: trouble, tangled)
        case .done: return PhoneFirstRunWords(title: "", picture: "")
        }
    }

    private func words(for trouble: Trouble, _ tangled: String) -> PhoneFirstRunWords {
        func say(_ title: String, _ detail: String, _ button: String?) -> PhoneFirstRunWords {
            PhoneFirstRunWords(title: title, detail: detail, button: button, other: "Not Now", picture: tangled)
        }
        return switch trouble {
        case .refused: say("Aere can\u{2019}t look for your Mac", "Turn on Local Network for \(Self.app) in Settings. This page goes on by itself.", "Open Settings")
        case .nobody: say("Not connected", "Nobody pressed Allow on \(name), so nothing was shared.", "Try Again")
        case .differs: say("Good that you looked", "Another device may have answered. Nothing was shared with it.", "Look Again")
        case .gone: say("\(name) went away", "It may be asleep. Wake it, and this page goes on by itself.", "Try Again")
        case .old: say("\(name) needs a newer Aere", "On your Mac: Aere, Check for Updates. Then try again.", "Try Again")
        case .other(let text): say(text.title, text.detail, "Try Again")
        case .code(let text): say(text.title, text.detail, "Scan Again")
        }
    }
}
