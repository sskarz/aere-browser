//
//  RemoteJoinGuide.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) The setup guide on the Mac the person sits at (docs/features/your-machines.md, "The
//  setup guide"). It asks what they have and shows only the steps that need:
//
//    ask        at home, anywhere (Tailscale), or "I already use SSH"
//    tailscale  only for anywhere, and only while it isn't on; goes on by itself
//    other      what to do on the other Mac, then Paste Setup Link
//    pick       only for people with SSH: their machines, or an address they type
//    linux      only for a machine with Linux that has no Aere yet, or an old one: put it there
//    connect    connecting, then the six digits
//    trouble    what went wrong and what helps
//    done
//
//  ids: `aere.guide.join` and `.home/.away/.ssh`, `.tailscale`, `.paste`, `.machine.<n>`, `.address`, `.connect`, `.code`,
//  `.problem`, `.again`, `.other`, `.install`, `.newProject`, `.lookAgain`, `.close`.
//

import AereAgentKit
import AppKit

@MainActor
final class RemoteJoinGuide: NSObject, NSTextFieldDelegate {
    enum Page: Equatable { case ask, tailscale, other, pick, linux, installing, connect, trouble(RemoteTrouble), done }
    enum Way: Equatable { case home, away, ssh }

    private static var current: RemoteJoinGuide?
    /// (Tests) The guide on screen.
    static var shown: RemoteJoinGuide? { current }

    let view = RemoteGuideView(identifier: "aere.guide.join", label: "Use another Mac\u{2019}s projects here")
    private var sheet: RemoteGuideSheet?
    private(set) var page: Page = .ask
    private(set) var way: Way?
    /// The Mac that is being connected.
    private(set) var link: RemoteMachineLink?
    private var isAdded = false
    /// Its lasting key is saved in the keychain, and that Mac hasn't taken it yet.
    private var unregisteredKey: UUID?
    private var poll: Task<Void, Never>?
    private let field = RemoteGuideField(identifier: "aere.guide.join.address", placeholder: "Or type it: me@mini.local")

    /// Over `window`. `again`: a Mac that needs setting up once more, which starts at the step for the other Mac.
    static func show(in window: NSWindow?, again machine: RemoteMachine? = nil) {
        if current != nil { return }
        guard let window else { return }
        let guide = RemoteJoinGuide()
        current = guide
        guide.sheet = RemoteGuideSheet(guide.view)
        guide.start(machine)
        guide.sheet?.begin(in: window) { guide.ended() }
    }

    private func start(_ machine: RemoteMachine?) {
        guard let machine else { return open(.ask) }
        guard machine.isLinux == true, let address = machine.address else { return open(.other) }
        way = .ssh
        // Connecting turns them on: not without saying so.
        guard AereSettings.shared.agentsEnabled else {
            startsAtPick = true
            field.box.field.stringValue = address
            return open(.pick)
        }
        let link = RemoteMachines.shared.link(machine.id)
        // Also while it isn't connected: "Update Aere There…" means that.
        if !RemoteLinuxInstaller.isOld(link?.linuxProgram) {
            switch link?.state {
            case .trouble(.aereMissing), .trouble(.aereMissingOnLinux), .trouble(.hostNeedsUpdate): break
            default: return connect(address: address, isLinux: true)
            }
        }
        linux = RemoteMachine(name: machine.name, address: address, isLinux: true)
        open(.linux)
    }

    override init() {
        super.init()
        field.box.field.delegate = self
    }

    private func ended() {
        poll?.cancel()
        installing?.cancel()
        letLinkGo()
        Self.current = nil
    }

    private func letLinkGo() {
        guard let link, !isAdded else { return }
        link.onChange = nil
        link.close()
        self.link = nil
        if let key = unregisteredKey {
            unregisteredKey = nil
            Task { await RemoteMac.keys.remove(RemoteKeyName.ssh(key)) }
        }
    }

    // MARK: Pages

    func open(_ page: Page) {
        poll?.cancel()
        self.page = page
        switch page {
        case .ask: showAsk()
        case .tailscale: showTailscale()
        case .other: showOther(problem: nil)
        case .pick: showPick(nil)
        case .linux: showLinux(problem: nil)
        case .installing: showInstalling()
        case .connect: showConnect()
        case .trouble(let trouble): showTrouble(trouble)
        case .done: showDone()
        }
    }

    private func button(_ title: String, _ id: String, _ action: Selector, primary: Bool = true) -> ScribbleNSButton {
        .flat(title, identifier: "aere.guide.join." + id, style: primary ? .primary : .secondary, target: self, action: action)
    }

    /// The projects show on the Agents side: connecting is what the person came for, so it turns agents on, and says so on the
    /// page the guide opens with.
    private var agentsAreOff: [any SettingsMeasured] {
        AereSettings.shared.agentsEnabled ? [] : [RemoteGuideText("AI agents are off in this Aere. Connecting turns them on.", identifier: "aere.guide.join.agentsOff")]
    }

    private func showAsk() {
        view.show([RemoteGuideText("Use your other Mac\u{2019}s projects here", .title)] + agentsAreOff + [
            RemoteGuideText("Where will you use this Mac?"),
            RemoteGuideChoice("At home", "Both Macs are on the same Wi-Fi.", identifier: "aere.guide.join.home") { [weak self] in self?.pick(.home) },
            RemoteGuideChoice("Anywhere", "Also when you\u{2019}re out. Needs Tailscale, a free app.", identifier: "aere.guide.join.away") { [weak self] in self?.pick(.away) },
            RemoteGuideChoice("I already use SSH", RemoteLinuxInstaller.isOffered ? "You connect to the other Mac or a Linux machine today." : "You connect to the other Mac today.", identifier: "aere.guide.join.ssh") { [weak self] in self?.pick(.ssh) },
        ])
    }

    func pick(_ way: Way) {
        self.way = way
        switch way {
        case .home: open(.other)
        case .ssh: open(.pick)
        case .away: open(.tailscale)
        }
    }

    // MARK: Tailscale

    private let tailscaleNote = RemoteGuideText("Aere moves on by itself when it\u{2019}s ready.", identifier: "aere.guide.join.tailscaleNote")

    private func showTailscale() {
        view.show([
            RemoteGuideText("First, get Tailscale", .title),
            RemoteGuideText("It lets your two Macs find each other from anywhere. It\u{2019}s a separate app with its own sign-in."),
            RemoteGuideStep(.number(1), "Install Tailscale on this Mac", "Aere opens the download page."),
            RemoteGuideStep(.number(2), "Sign in", "You\u{2019}ll use the same sign-in on the other Mac."),
            tailscaleNote,
        ], buttons: [button("Get Tailscale", "tailscale", #selector(tailscalePressed))])
        poll = Task { [weak self] in
            while !Task.isCancelled {
                let state = await RemoteChecks.tailscale()
                guard let self, !Task.isCancelled, self.page == .tailscale else { return }
                if case .on = state { return self.open(.other) }
                self.tailscaleNote.text = state == .signedOut ? "Tailscale is here. Open it and sign in; Aere moves on by itself." : "Aere moves on by itself when it\u{2019}s ready."
                self.view.relayout()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    @objc private func tailscalePressed() { RemoteGuideLinks.getTailscale() }

    // MARK: The other Mac

    private func showOther(problem: String?) {
        var parts: [any SettingsMeasured] = [RemoteGuideText("Now go to your other Mac", .title)]
        // "Set Up Again…" starts here.
        if way == nil { parts += agentsAreOff }
        parts += [
            RemoteGuideStep(.number(1), "Install Aere there", "The same download as here."),
            RemoteGuideStep(.number(2), "Open Settings, Your Machines", "Then press Set Up This Mac."),
            RemoteGuideStep(.number(3), "Copy the setup link it shows", "If both Macs use the same Apple Account, you can copy there and paste here. If not, send it to yourself."),
        ]
        if let problem { parts.append(RemoteGuideText(problem, .problem, identifier: "aere.guide.join.problem")) }
        var buttons = [button("Paste Setup Link", "paste", #selector(pastePressed))]
        if homeOnly != nil { buttons.insert(button("Use It at Home Only", "homeOnly", #selector(homeOnlyPressed), primary: false), at: 0) }
        view.show(parts, buttons: buttons)
    }
    /// A link without a Tailscale address, pasted by someone who wants to use it anywhere.
    private var homeOnly: RemoteSetupLink?

    @objc private func pastePressed() { take(NSPasteboard.general.string(forType: .string) ?? "") }
    @objc private func homeOnlyPressed() { if let homeOnly { connect(homeOnly) } }

    /// What was pasted.
    func take(_ text: String) {
        homeOnly = nil
        switch RemoteSetupLink.read(text) {
        case .failure(.unreadable):
            showOther(problem: text.isEmpty ? "There\u{2019}s nothing to paste yet. Press Copy Link on the other Mac first."
                : "That isn\u{2019}t a setup link. Press Copy Link on the other Mac, then try again.")
        case .failure(.expired): showOther(problem: "This link ran out. Press Make a New Link on the other Mac.")
        case .failure(.newer): showOther(problem: "The other Mac has a newer Aere. Update this one: Aere, Check for Updates.")
        case .success(let link):
            if way == .away, !link.addresses.contains(where: RemoteGuideLinks.isTailscale) {
                homeOnly = link
                return showOther(problem: "This link only works at home: Tailscale isn\u{2019}t on yet on the other Mac. Turn it on there and copy the link again.")
            }
            Task { [weak self] in
                // (Tests play both Macs in one app.)
                let isThisMac = RemoteMachines.pipeOverride == nil ? await RemoteMac.identity()?.id == link.host : false
                guard let self, self.page == .other else { return }
                isThisMac ? self.showOther(problem: "This link was made on this Mac. Paste it in Aere on the other one.") : self.connect(link)
            }
        }
    }

    // MARK: People with SSH

    private struct Found { var title: String; var note: String; var address: String }

    private func showPick(_ found: [Found]?, problem: String? = nil) {
        var parts: [any SettingsMeasured] = [
            RemoteGuideText(RemoteLinuxInstaller.isOffered ? "Pick your other machine" : "Pick your other Mac", .title),
            RemoteGuideText("From your SSH settings and Tailscale. " + (RemoteLinuxInstaller.isOffered ? "On a Mac, Aere has to be open. On Linux, Aere sets itself up." : "Aere has to be open there too.")),
        ]
        if startsAtPick { parts += agentsAreOff }
        // A long list would leave the screen: the rest can be typed.
        for (index, machine) in (found ?? []).prefix(6).enumerated() {
            parts.append(RemoteGuideChoice(machine.title, machine.note, identifier: "aere.guide.join.machine.\(index)") { [weak self] in self?.connect(address: machine.address) })
        }
        if found == nil { parts.append(RemoteGuideText("Looking\u{2026}")) }
        parts.append(field)
        if let problem { parts.append(RemoteGuideText(problem, .problem, identifier: "aere.guide.join.problem")) }
        view.show(parts, buttons: [button("Connect", "connect", #selector(connectPressed))])
        guard found == nil else { return }
        poll = Task { [weak self] in
            let machines = await Self.machines()
            guard let self, !Task.isCancelled, self.page == .pick else { return }
            self.known = machines
            self.showPick(machines)
        }
    }
    private var known: [Found] = []
    /// The page with the first question, which says that agents are off, was left out.
    private var startsAtPick = false

    @objc private func connectPressed() {
        let typed = field.box.field.stringValue
        guard let target = RemoteTarget(typed) else {
            return showPick(known, problem: typed.trimmingCharacters(in: .whitespaces).isEmpty ? "Pick a Mac, or type its address." : "That isn\u{2019}t an address. Type what comes after \u{201C}ssh\u{201D} in Terminal.")
        }
        connect(address: target.text)
    }

    private static func machines() async -> [Found] {
        let isUITesting = AereLaunchOptions.current.isUITesting
        let names = isUITesting ? [] : await Task.detached { RemoteGuideLinks.sshHosts() }.value
        var found = names.map { Found(title: $0, note: "From your SSH settings.", address: $0) }
        if RemoteChecks.override == nil, let answer = await RemoteCommand.tailscale(["status", "--json"]) {
            for machine in RemoteSSH.tailscaleMachines(inStatus: answer.output, linux: RemoteLinuxInstaller.isOffered) where !names.contains(machine.address) {
                found.append(Found(title: machine.name, note: machine.isOnline ? "On Tailscale, online now." : "On Tailscale, offline now.", address: machine.address))
            }
        }
        return found
    }

    // MARK: A machine with Linux

    /// The one that gets Aere's program.
    private var linux: RemoteMachine?
    private var installing: Task<Void, Never>?
    /// The new program is there. An old one that has agents at work goes on until they are done.
    private var hasInstalled = false

    private func showLinux(problem: String?) {
        guard let linux else { return open(.ask) }
        let isUpdate = RemoteMachines.shared.list.contains { $0.isLinux == true && $0.address == linux.address }
        var parts: [any SettingsMeasured] = [RemoteGuideText(isUpdate ? "Put the newest Aere on \(linux.name)?" : "Put Aere on \(linux.name)?", .title)]
        parts += isUpdate ? [RemoteGuideText("Your projects and chats there stay. Agents that work now finish first.")] : [
            RemoteGuideText("It runs Linux. Aere can put a small program into your own folder there. Your agents then work on it, also while this Mac is asleep."),
            RemoteGuideText("It needs no administrator. Only devices you allow can use it, over your own SSH."),
        ]
        if let problem { parts.append(RemoteGuideText(problem, .problem, identifier: "aere.guide.join.problem")) }
        view.show(parts, buttons: [button("Start Over", "other", #selector(startOverPressed), primary: false),
                                   button(problem != nil ? "Try Again" : isUpdate ? "Update" : "Put It There", "install", #selector(installPressed))])
    }

    private func showInstalling() {
        let name = linux?.name ?? ""
        view.show([RemoteGuideText("Putting Aere on \(name)", .title), RemoteGuideText("This can take a few minutes on a slow connection.", identifier: "aere.guide.join.installing")])
    }

    @objc private func installPressed() {
        guard let linux, page == .linux else { return }
        letLinkGo()
        open(.installing)
        // Closing the guide ends it.
        installing = Task { [weak self] in
            let problem = await RemoteLinuxInstaller.install(on: linux)
            guard let self, !Task.isCancelled, self.page == .installing, Self.current === self else { return }
            guard let problem else {
                self.hasInstalled = true
                return self.connect(linux, setupKey: nil)
            }
            self.page = .linux
            self.showLinux(problem: problem)
        }
    }

    // MARK: Connecting

    private func connect(address: String, isLinux: Bool = false) {
        connect(RemoteMachine(name: RemoteNames.cleaned(address), address: address, isLinux: isLinux ? true : nil), setupKey: nil)
    }

    private func connect(_ link: RemoteSetupLink) {
        let machine = RemoteMachine(name: link.name, host: link.host, ownKey: RemoteOwnKeyRoute(user: link.user, addresses: link.addresses, hostKey: link.hostKey))
        connect(machine, setupKey: RemoteSSHKey(secret: link.secret))
    }

    private func connect(_ machine: RemoteMachine, setupKey: RemoteSSHKey?) {
        letLinkGo()
        AereSettings.shared.setAgentsEnabled(true)
        homeOnly = nil
        isAdded = false
        sentKey = nil
        spareKey = nil
        let link = RemoteMachineLink(machine: machine)
        link.setupKey = setupKey
        self.link = link
        link.onChange = { [weak self] in self?.linkChanged() }
        open(.connect)
        link.connect()
    }

    private func linkChanged() {
        guard let link, !isAdded else { return }
        switch link.state {
        case .off: break
        case .connecting: if page == .connect { showConnect() } else { open(.connect) }
        case .waiting:
            if page == .connect { showConnect() } else { open(.connect) }
            askWhatItRuns(link)
        case .trouble(.keyRefused) where spareKey != nil:
            // That Mac never got the lasting key: the link's own still works.
            link.setupKey = spareKey
            sentKey = nil
            spareKey = nil
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if self?.link === link { link.connect() } } }
        case .trouble(let trouble):
            if hasInstalled, trouble == .hostNeedsUpdate { return open(.trouble(.other(Self.takesOver))) }
            // Aere can help itself there.
            if RemoteLinuxInstaller.isOffered, trouble.isForLinux(link.machine) {
                linux = RemoteMachine(name: link.name, address: link.machine.address, isLinux: true)
                return open(.linux)
            }
            open(.trouble(trouble))
            if [.hostNeedsUpdate, .aereNotOpen].contains(trouble) { askWhatItRuns(link) }
        case .on: Task { await self.keep(link) }
        }
    }
    private static let takesOver = "The new Aere is there. It takes over when the agents that work there now are done."

    /// A machine says what it runs only after it let this Mac in. Until then the words would be those for a Mac: "Press Allow
    /// there", on a machine that has nothing to press.
    private func askWhatItRuns(_ link: RemoteMachineLink) {
        guard way == .ssh, link.machine.isLinux == nil, asked !== link else { return }
        asked = link
        Task { [weak self] in
            guard await RemoteLinuxInstaller.runsLinux(link.machine), let self, self.link === link, !self.isAdded else { return }
            link.noteLinux()
            self.linkChanged()
        }
    }
    private weak var asked: RemoteMachineLink?

    private func showConnect() {
        guard let link else { return }
        if case .waiting(let code) = link.state {
            view.show([
                RemoteGuideText("Check the number", .title),
                RemoteGuideText(link.machine.isLinux == true ? "Run this in a terminal on \(link.name): aere devices allow. It should show the same one."
                    : "Your other Mac should show the same one. Press Allow there."),
                RemoteGuideCode(code, identifier: "aere.guide.join.code"),
                RemoteGuideText("Waiting for \(link.name)\u{2026}"),
            ])
        } else {
            view.show([
                RemoteGuideText("Connecting to \(link.name)", .title),
                RemoteGuideStep(link.hasAnswered ? .done : .todo, "Reach it", "It has to be on and awake.", identifier: "aere.guide.join.reach"),
                RemoteGuideStep(.todo, "Compare a number", link.machine.isLinux == true ? "Only if this Mac is new there." : "Both Macs show it.", identifier: "aere.guide.join.compare"),
            ])
        }
    }

    private var isKeeping = false
    /// The lasting key that was sent, until that Mac said it has it; and the link's key meanwhile.
    private var sentKey: RemoteSSHKey?
    private var spareKey: RemoteSSHKey?

    /// It let this Mac in: with a setup link it now learns this Mac's lasting key; then it is in the list.
    private func keep(_ link: RemoteMachineLink) async {
        guard !isKeeping, !isAdded else { return }
        isKeeping = true
        defer { isKeeping = false }
        if let sentKey, link.setupKey?.publicLine == sentKey.publicLine {
            // It got in with the lasting key: that Mac had written it down before the connection dropped.
            unregisteredKey = nil
            link.setupKey = nil
        } else if link.setupKey != nil {
            let key = RemoteSSHKey()
            unregisteredKey = link.id
            guard await RemoteMac.keys.save(key.secret, as: RemoteKeyName.ssh(link.id)) else {
                return give(up: link, .other("Aere couldn\u{2019}t write to your keychain. Unlock it and try again."))
            }
            guard self.link === link, link.isOn else { return }
            sentKey = key
            let problem: String? = await withCheckedContinuation { continuation in
                link.press({ .register(id: $0, key: key.publicLine) }, done: { continuation.resume(returning: $0) })
            }
            guard self.link === link else { return }
            if let problem { return give(up: link, .other(problem)) }
            unregisteredKey = nil
            link.setupKey = nil
        }
        guard self.link === link else { return }
        isAdded = true
        link.onChange = nil
        var machine = link.machine
        // Set up a second time: it keeps the name the person gave it.
        if let old = RemoteMachines.shared.list.first(where: { $0.host != nil && $0.host == machine.host }), old.isRenamed == true {
            machine.name = old.name
            machine.isRenamed = true
        }
        machine.projects = link.projects?.map { .init(id: $0.id, name: $0.name, icon: $0.icon) }
        machine.lastSeen = Date()
        RemoteMachines.shared.add(machine, link: link)
        open(.done)
    }

    private func give(up link: RemoteMachineLink, _ trouble: RemoteTrouble) {
        guard self.link === link else { return }
        letLinkGo()
        open(.trouble(trouble))
        troubleName = link.name
    }
    private var troubleName: String?

    // MARK: What went wrong, and the end

    private func showTrouble(_ trouble: RemoteTrouble) {
        let name = link?.name ?? troubleName ?? "The other Mac"
        if trouble == .denied {
            return view.show([RemoteGuideText("\(name) said no", .title, identifier: "aere.guide.join.problem"),
                              RemoteGuideText("Nothing was shared. You can ask again when you\u{2019}re ready.")],
                             buttons: [button("Ask Again", "again", #selector(againPressed))])
        }
        // The link's own key, not the lasting one: that Mac has thrown it away.
        if trouble == .keyRefused, link?.setupKey != nil, sentKey == nil {
            return view.show([RemoteGuideText("This link doesn\u{2019}t work any more", .title, identifier: "aere.guide.join.problem"),
                              RemoteGuideText("A link works once, for ten minutes. On \(name), open Settings, Your Machines, press Set Up This Mac and copy the new link.")],
                             buttons: [button("Paste a New Link", "other", #selector(otherPressed))])
        }
        let usesLink = link?.machine.ownKey != nil || way != .ssh
        let words = RemoteTroubleText(trouble, name: name, usesOwnKey: usesLink, isLinux: link?.machine.isLinux == true, isInGuide: true)
        var buttons = [button("Start Over", "other", #selector(startOverPressed), primary: false)]
        switch words.help {
        case .open: buttons.append(button(words.help.title, "page", #selector(pagePressed)))
        case .guide: buttons = [button("Use a Setup Link", "other", #selector(otherPressed))]
        case .tryAgain: if link != nil { buttons.append(button("Try Again", "again", #selector(againPressed))) }
        }
        view.show([RemoteGuideText(words.title, .title, identifier: "aere.guide.join.problem"), RemoteGuideText(words.detail)], buttons: buttons)
    }

    @objc private func againPressed() {
        guard let link else { return open(.ask) }
        // The connection dropped after that Mac was told the lasting key: it may have thrown the link's away already.
        if let sentKey, spareKey == nil, link.setupKey?.publicLine != sentKey.publicLine {
            spareKey = link.setupKey
            link.setupKey = sentKey
        }
        open(.connect)
        link.connect()
    }
    @objc private func startOverPressed() { letLinkGo(); linux = nil; open(.ask) }
    @objc private func otherPressed() { letLinkGo(); if way == .ssh { way = nil }; open(.other) }
    @objc private func pagePressed() {
        guard case .trouble(.tailscaleCheck(let url)) = page else { return }
        RemoteGuideLinks.open(url)
    }

    private func showDone() {
        let name = link?.name ?? ""
        if link?.machine.isLinux == true || linux != nil { return showDoneOnLinux(name) }
        let count = link?.projects?.count ?? 0
        let projects = link?.projects != nil && count == 0 ? "It has no projects yet. Make one there and it shows up in your sidebar here."
            : "Its projects are in your sidebar now, on the Agents side."
        view.show([RemoteGuideText("\(name) is ready", .title, identifier: "aere.guide.join.done"), RemoteGuideText(projects),
                   RemoteGuideText("Close this laptop whenever you like. \(name) keeps working.")], close: "Done")
    }

    private func showDoneOnLinux(_ name: String) {
        // Which agents are there comes a moment after the connection.
        link?.onChange = { [weak self] in if let self, self.page == .done { self.showDoneOnLinux(name) } }
        let hasAgent = link?.looksForAgents == true || link?.agents.map { !$0.isEmpty } ?? true
        let isWaiting = hasInstalled && RemoteLinuxInstaller.isOld(link?.linuxProgram)
        view.show([RemoteGuideText("\(name) is ready", .title, identifier: "aere.guide.join.done")] + (isWaiting ? [RemoteGuideText(Self.takesOver)] : []) + [
            hasAgent ? RemoteGuideText("Make a project of a folder there. It shows in your sidebar, on the Agents side.")
                : RemoteGuideText("Aere sees no agent there yet. Install Claude Code, Codex or another one on \(name) and sign in to it there.", .problem, identifier: "aere.guide.join.noAgent"),
            RemoteGuideText("Close this laptop whenever you like. \(name) keeps working."),
        ], buttons: [hasAgent ? button("New Project\u{2026}", "newProject", #selector(newProjectPressed)) : button("Look Again", "lookAgain", #selector(lookAgainPressed))], close: "Done")
    }

    /// The page follows what it finds.
    @objc private func lookAgainPressed() { link?.press({ .project(id: $0, .lookForAgents) }, done: { _ in }) }

    @objc private func newProjectPressed() {
        guard let id = link?.id else { return }
        view.onClose?()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let app = AereAppController.shared
                guard let browser = app.currentBrowser.flatMap({ $0.isIncognito ? nil : $0 }) ?? app.openBrowserWindow() else { return }
                // The guide was over Settings, say: under that the question would go unseen.
                if !AereLaunchOptions.current.isUITesting { browser.window?.makeKeyAndOrderFront(nil) }
                browser.newRemoteProject(on: id)
            }
        }
    }
}

/// Pages and settings the guide opens, and what it reads.
@MainActor
enum RemoteGuideLinks {
    /// (Tests) Instead of opening it.
    static var onOpen: ((URL) -> Void)?

    static func open(_ url: URL) {
        if let onOpen { return onOpen(url) }
        guard !AereLaunchOptions.current.isUITesting, !AereBuildIdentity.isTestProcess else { return }
        guard let scheme = url.scheme, ["http", "https"].contains(scheme), let browser = AereAppController.shared.currentBrowser else {
            NSWorkspace.shared.open(url)
            return
        }
        browser.openTab(url: url)
        // Under the guide's own window it would go unseen.
        browser.window?.makeKeyAndOrderFront(nil)
    }

    static func getTailscale() { URL(string: "https://tailscale.com/download/mac").map(open) }

    static func openRemoteLogin() {
        URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension?Services_RemoteLogin").map(open)
    }

    /// A name or number of a Tailscale network (100.64.0.0/10).
    nonisolated static func isTailscale(_ address: String) -> Bool {
        if address.hasSuffix(".ts.net") { return true }
        let parts = address.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    /// The names in the person's `~/.ssh/config`. Off the main thread, so the caller checks for a UI test session.
    nonisolated static func sshHosts() -> [String] {
        guard !AereBuildIdentity.isTestProcess else { return [] }
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)
        func text(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0.prefix(200_000), as: UTF8.self) } }
        guard let config = text(folder.appendingPathComponent("config")) else { return [] }
        return RemoteSSH.hosts(inConfig: config) { path in
            let full = path.hasPrefix("~/") ? NSHomeDirectory() + path.dropFirst(1) : path.hasPrefix("/") ? path : folder.path + "/" + path
            let url = URL(fileURLWithPath: full)
            guard url.lastPathComponent.contains("*") else { return text(url).map { [$0] } ?? [] }
            let files = (try? FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
            return files.sorted { $0.path < $1.path }.filter { fnmatch(url.lastPathComponent, $0.lastPathComponent, FNM_PERIOD) == 0 }.prefix(50).compactMap(text)
        }
    }
}
