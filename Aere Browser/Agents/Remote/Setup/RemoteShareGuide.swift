//
//  RemoteShareGuide.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) The setup guide on the Mac whose projects are to be opened from others: "Set up this
//  Mac". Aere looks every few seconds what is there and ticks it off; once all of it is, it shows the setup link. The Allow
//  question comes up in the guide too, so nobody has to look for it in another window.
//
//  Closing it keeps the link working for its ten minutes: the person may have copied it already.
//
//  ids: `aere.guide.host` and `.login`, `.awake`, `.agent`, `.tailscale` (each with `…Button`), `.copy`, `.linkNote`, `.qr`, `.problem`,
//  `.code`, `.allow`, `.deny`, `.close`.
//

import AereAgentKit
import AppKit

@MainActor
final class RemoteShareGuide: NSObject {
    enum Page: Equatable { case checks, allow(code: String), done(name: String), refused }

    private static var current: RemoteShareGuide?
    /// (Tests) The guide on screen.
    static var shown: RemoteShareGuide? { current }

    let view = RemoteGuideView(identifier: "aere.guide.host", label: "Set up this Mac")
    private var sheet: RemoteGuideSheet?
    private(set) var page: Page = .checks
    private(set) var checks: RemoteChecks?
    private var poll: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    private var before: Set<String> = []
    private var problem: String?
    private var isMaking = false
    /// The Tailscale names in the link that is shown: a new one is made when Tailscale comes on later.
    private var linkNames: [String] = []
    private var isCopied = false
    private var allowShownAt: TimeInterval = 0

    private lazy var login = step("login", "Remote Login", "", "Open System Settings", #selector(loginPressed))
    private lazy var awake = step("awake", "Stay awake", "So agents can work while you\u{2019}re away.", "Keep It Awake", #selector(awakePressed))
    private lazy var agent = step("agent", "An agent to do the work", "", "Set Up", #selector(agentPressed))
    private lazy var tailscale = step("tailscale", "Tailscale", "", "Get Tailscale", #selector(tailscalePressed))
    private lazy var linkBox = RemoteGuideLinkBox(button: button("Copy Link", "copy", #selector(copyPressed)))
    private lazy var qr = RemoteGuideQR()
    /// The iPhone app isn't out yet: its code, here and in Settings, Your Machines, shows only where this was set by hand.
    static let phoneKey = "aere.machines.offersPhone"
    static var offersPhone: Bool { AereSettings.shared.defaults.bool(forKey: phoneKey) }
    private let problemText = RemoteGuideText("", .problem, identifier: "aere.guide.host.problem")

    static func show(in window: NSWindow?) {
        guard current == nil, let window else { return }
        let guide = RemoteShareGuide()
        current = guide
        guide.sheet = RemoteGuideSheet(guide.view)
        guide.start()
        guide.sheet?.begin(in: window) { guide.ended() }
    }

    private func start() {
        before = Set(RemoteHost.shared.devices.map(\.id))
        wasSharing = RemoteHost.shared.isSharing
        observer = NotificationCenter.default.addObserver(forName: RemoteHost.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hostChanged() }
        }
        showChecks()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                let found = await RemoteChecks.look()
                guard let self, !Task.isCancelled else { return }
                self.checks = found
                await self.makeLinkIfReady()
                guard !Task.isCancelled else { return }
                if self.page == .checks { self.showChecks() }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        hostChanged()
    }

    private func ended() {
        poll?.cancel()
        observer.map(NotificationCenter.default.removeObserver)
        Self.current = nil
        // Left before the link was copied: this Mac is as it was.
        if page == .checks, madeLink != nil, !isCopied {
            RemoteSetupHost.shared.withdrawLink()
            if !wasSharing { RemoteHost.shared.setSharing(false) }
        }
    }

    private func button(_ title: String, _ id: String, _ action: Selector, primary: Bool = true) -> ScribbleNSButton {
        .flat(title, identifier: "aere.guide.host." + id, style: primary ? .primary : .secondary, target: self, action: action)
    }

    private func step(_ id: String, _ label: String, _ note: String, _ title: String, _ action: Selector) -> RemoteGuideStep {
        RemoteGuideStep(.todo, label, note, identifier: "aere.guide.host." + id, button: button(title, id + "Button", action, primary: false))
    }

    // MARK: The list

    /// What the link needs. An agent that isn't signed in yet can wait; agents switched off can't.
    private var isReady: Bool {
        guard let checks else { return false }
        return checks.login == .on && checks.staysAwake && AereSettings.shared.agentsEnabled
    }

    private func showChecks() {
        login.mark = checks?.login == .on ? .done : .todo
        login.note.stringValue = checks?.login == .notForMe ? "It\u{2019}s on, but not for you. Press the \u{24D8} beside Remote Login and add yourself."
            : checks?.login == .on ? "Your other Mac can reach this one." : "Switch it on in System Settings. Aere opens the page."
        awake.mark = checks?.staysAwake == true ? .done : .todo
        let isOn = AereSettings.shared.agentsEnabled
        agent.mark = checks?.agent != nil ? .done : .todo
        agent.note.stringValue = !isOn ? "Agents are off in Aere on this Mac." : checks?.agent.map { "\($0) is signed in." } ?? "None is signed in yet. You can do this later."
        agent.button?.title = isOn ? "Open AI Agents" : "Turn On"
        if case .on? = checks?.tailscale { tailscale.mark = .done } else { tailscale.mark = .todo }
        tailscale.note.stringValue = switch checks?.tailscale {
        case .on?: "Your other Mac can reach this one from anywhere."
        case .signedOut?: "Open it and sign in as you did on the other Mac. Skip it if you only use both at home."
        case .missing?, nil: "Only if you\u{2019}ll use the other Mac away from home. Sign in there and here with the same account."
        }
        tailscale.button?.title = checks?.tailscale == .signedOut ? "Open Tailscale" : "Get Tailscale"
        var parts: [any SettingsMeasured] = [RemoteGuideText("Set up this Mac", .title),
                                             RemoteGuideText("Aere checks each of these by itself."), login, awake, agent, tailscale]
        if let problem {
            problemText.text = problem
            parts.append(problemText)
        }
        if isReady, let link = RemoteSetupHost.shared.link, RemoteSetupHost.shared.hasOpenLink {
            linkBox.show(link: link.text, note: "Paste it in Aere on your other Mac. It works once, for 10 minutes. Send it to nobody else.", button: isCopied ? "Copied" : "Copy Link")
            parts.append(linkBox)
            if Self.offersPhone {
                qr.show(link: link.text)
                parts.append(qr)
            }
        } else if isReady, hadLink {
            linkBox.show(link: nil, note: "It ran out or was used.", button: "Make a New Link")
            parts.append(linkBox)
        }
        view.show(parts, close: isCopied ? "Close" : "Cancel")
    }
    private var hadLink = false
    /// The last one this guide made.
    private var madeLink: RemoteSetupLink?
    private var wasSharing = false

    /// All of it is there: the link is made by itself, once. After it ran out the person asks for the next.
    private func makeLinkIfReady() async {
        guard page == .checks, isReady, !isMaking else { return }
        var names: [String] = []
        if case .on(let own)? = checks?.tailscale { names = own }
        guard !hadLink || (RemoteSetupHost.shared.hasOpenLink && names != linkNames) else { return }
        isMaking = true
        defer { isMaking = false }
        switch await RemoteSetupHost.shared.makeLink(tailscale: names) {
        case .success(let link):
            guard Self.current === self else {
                // Closed meanwhile: nobody saw it.
                if RemoteSetupHost.shared.link == link { RemoteSetupHost.shared.withdrawLink() }
                return
            }
            // A link is of no use while other devices may not come in: pressing Set Up This Mac was asking for that.
            RemoteHost.shared.setSharing(true)
            hadLink = true
            madeLink = link
            linkNames = names
            isCopied = false
            problem = nil
        case .failure(let why): problem = why.text
        }
    }

    // MARK: Buttons

    @objc private func loginPressed() { RemoteGuideLinks.openRemoteLogin() }
    @objc private func awakePressed() {
        RemoteAwake.shared.set(true)
        checks?.staysAwake = true
        showChecks()
    }
    @objc private func agentPressed() {
        guard AereSettings.shared.agentsEnabled else {
            AereSettings.shared.setAgentsEnabled(true)
            return showChecks()
        }
        sheet?.end()
        AereAppController.shared.showSettings().tabsView.select("agents", animated: false)
    }
    @objc private func tailscalePressed() {
        let app = URL(fileURLWithPath: "/Applications/Tailscale.app")
        if checks?.tailscale == .signedOut, FileManager.default.fileExists(atPath: app.path) { return RemoteGuideLinks.open(app) }
        RemoteGuideLinks.getTailscale()
    }

    @objc private func copyPressed() {
        guard RemoteSetupHost.shared.hasOpenLink, let link = RemoteSetupHost.shared.link else {
            hadLink = false
            Task { await makeLinkIfReady(); if page == .checks { showChecks() } }
            return
        }
        let board = NSPasteboard.general
        board.clearContents()
        // Clipboard managers leave out what is marked as a secret; Universal Clipboard still carries it.
        let item = NSPasteboardItem()
        item.setString(link.text, forType: .string)
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        board.writeObjects([item])
        isCopied = true
        showChecks()
    }

    // MARK: Another Mac asks

    private func hostChanged() {
        if let asking = RemoteHost.shared.asking {
            guard page != .allow(code: asking.code) else { return }
            page = .allow(code: asking.code)
            allowShownAt = ProcessInfo.processInfo.systemUptime
            return view.show([
                RemoteGuideText("Let \u{201C}\(asking.name)\u{201D} open this Mac\u{2019}s projects?", .title),
                RemoteGuideText(asking.powers + " You can remove it in Settings."),
                RemoteGuideCode(asking.code, identifier: "aere.guide.host.code"),
                RemoteGuideText("Press Allow only if your \(asking.itself) shows this number too."),
            ], buttons: [button("Don\u{2019}t Allow", "deny", #selector(denyPressed), primary: false), button("Allow", "allow", #selector(allowPressed))], close: "Close")
        }
        // One that was allowed before comes in without a question; the link is gone then.
        if let new = RemoteHost.shared.devices.first(where: {
            !before.contains($0.id) || (madeLink != nil && RemoteSetupHost.shared.registered == $0.id)
        }) {
            guard page != .done(name: new.name) else { return }
            page = .done(name: new.name)
            return view.show([RemoteGuideText("Done", .title, identifier: "aere.guide.host.done"),
                              RemoteGuideText("\u{201C}\(new.name)\u{201D} can open this Mac\u{2019}s projects. Remove it any time in Settings, Your Machines."),
                              RemoteGuideText(KeepWorking.shared.isOn
                                  ? "Its agents keep working when you close Aere here."
                                  : "Leave Aere open here: the agents work inside it. Settings, Your Machines can keep them working when Aere is closed.")],
                             close: "Done")
        }
        if case .allow = page {
            page = .refused
            return view.show([RemoteGuideText("Nothing was shared", .title), RemoteGuideText("Your other device can ask again.")],
                             buttons: [button("Back", "back", #selector(backPressed), primary: false)], close: "Close")
        }
        if page == .checks { showChecks() }
    }

    @objc private func backPressed() { page = .checks; showChecks() }
    @objc private func denyPressed() { answer(false) }
    @objc private func allowPressed() { answer(true) }
    private func answer(_ allow: Bool) {
        // The page came up by itself: a press meant for the one before it doesn't count.
        guard ScreenHands.isPersonHere, case .allow(let code) = page, ProcessInfo.processInfo.systemUptime - allowShownAt >= RemoteAllowCardView.answerGuardDelay else { return }
        RemoteHost.shared.answer(allow: allow, code: code)
    }
}
