//
//  RemoteSettingsView.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22; one simple way since 2026-12-23) Settings ▸ Your Machines (`aere.settings.page.machines`). The
//  same page on both Macs is the whole setup: while it is open they see each other (`RemoteNearbyFinder`), Connect on one and Allow on
//  both connects them both ways (`RemotePairing`). There is nothing to choose and nothing to look up.
//    `aere.settings.machines.this`                            this Mac, and the moving picture's row
//    `aere.settings.machines.reach`                           "Stay reachable"
//    `aere.settings.machines.pairing` …                       the question with the digits (RemotePairingView.swift)
//    `aere.settings.machines.problem`, `.help`                why the last try didn't work, and what helps
//    `aere.settings.machines.machine.<n>`, `.options.<n>`     a machine that is connected, and its menu
//    `aere.settings.machines.found.<n>`, `.connect.<n>`       one that was found
//    `aere.settings.machines.looking`                         nothing found yet, or why nothing can be
//    `aere.settings.machines.notThere`                        "It Doesn't Show Up…": what to check; `.tailscale`, `.address`, `.phone`
//    `aere.settings.machines.device.<n>`, `.remove.<n>`       a device that only opens this Mac: an iPhone, or one connected over SSH
//    `aere.settings.machines.system`, `….open`            macOS keeps back what a device may (hidden else)
//    `aere.settings.machines.grant.<n>`, `….<n>.terminal.On`  what each device may do here besides the projects
//    `aere.settings.machines.agents.this`, `….<n>`            whether agents of the other Macs may work here, and this one's there
//    `aere.settings.machines.asks`                            Touch ID before another Mac's terminal opens here
//

import AereAgentKit
import AppKit

final class RemoteSettingsView: SettingsFormView {
    let rowSet = SettingsRowSet()
    private var thisMacGroup: SettingsGroupView!
    private(set) var thisMacRow: SettingsRowView!
    private(set) var reachRow: SettingsRowView!
    private var pairingGroup: SettingsGroupView!
    let pairingView = RemotePairingView(frame: .zero)
    private(set) var problemRow: SettingsRowView?
    private let problemGroup = SettingsGroupView([])
    private var problem: RemoteTroubleText?
    private let machinesGroup = SettingsGroupView("Connected", [])
    private(set) var machineRows: [SettingsRowView] = []
    private let foundGroup: SettingsGroupView
    private(set) var foundRows: [SettingsRowView] = []
    private(set) var lookingRow: SettingsRowView!
    private let lookingSpinner = RemoteLookingMark()
    let notThereButton: ScribbleNSButton
    private(set) var helpGroup: SettingsGroupView!
    private let devicesGroup = SettingsGroupView("Can open this Mac", [])
    private(set) var deviceRows: [SettingsRowView] = []
    private var machines: [String] = []
    private var found: [RemoteNearbyFinder.Found] = []
    private var devices: [String] = []
    private let grantsGroup = SettingsGroupView("This Mac\u{2019}s screen and terminal", [])
    private(set) var grantRows: [SettingsRowView] = []
    /// Whose rows these are. Nil: not made yet.
    private var granted: [String]?
    private var asksRow: SettingsRowView!
    /// macOS keeps back what the person here allowed a device.
    private(set) var systemRow: SettingsRowView!
    private let workGroup = SettingsGroupView("Agents may work on", [])
    /// Made anew when there are other machines.
    private(set) var workSet = SettingsRowSet()
    private var worked: [String]?
    private var observers: [NSObjectProtocol] = []
    private var windowObservers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        notThereButton = .flat("It Doesn\u{2019}t Show Up\u{2026}", identifier: "aere.settings.machines.notThere", target: nil, action: #selector(notTherePressed))
        foundGroup = SettingsGroupView("Your other machines", accessory: notThereButton, [])
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.settings.page.machines", label: "Your Machines")
        notThereButton.target = self
        makeThisMac()
        pairingGroup = SettingsGroupView("Connecting", [pairingView])
        pairingView.onAllow = { Self.allow($0) }
        pairingView.onDeny = { Self.deny($0) }
        pairingView.onCancel = { Self.cancel() }
        lookingRow = SettingsRowView(rowID: "aere.settings.machines.looking", label: "", notes: [SettingsText.note("")], controls: [
            .flat("Turn On", identifier: "aere.settings.machines.looking.help", target: self, action: #selector(lookingPressed)) as ScribbleNSButton,
        ], leading: lookingSpinner)
        ScribbleLabels.identify(lookingRow, "aere.settings.machines.looking")
        systemRow = SettingsRowView(rowID: "aere.settings.machines.system", label: "", notes: [SettingsText.note("Switch on Aere Browser there.")], controls: [
            .flat("Open System Settings", identifier: "aere.settings.machines.system.open", target: self, action: #selector(systemPressed)) as ScribbleNSButton,
        ])
        ScribbleLabels.identify(systemRow, "aere.settings.machines.system")
        helpGroup = SettingsGroupView("If another device doesn\u{2019}t show up", helpRows())
        helpGroup.isHidden = true
        problemGroup.isHidden = true
        asksRow = rowSet.row(SettingsRowSpec(label: "Touch ID to open another Mac\u{2019}s screen or terminal", control: .toggle(identifier: "aere.settings.machines.asks", isOn: { RemoteUnlock.isOn }, set: { [weak self] in RemoteUnlock.set($0) { self?.refresh() } })))
        setGroups([thisMacGroup, pairingGroup, problemGroup, machinesGroup, foundGroup, helpGroup, devicesGroup, workGroup, grantsGroup])
        let center = NotificationCenter.default
        for name in [RemoteMachines.didChange, RemoteHost.didChange, RemotePairing.didChange, RemoteNearbyFinder.didChange, AereSettings.agentsEnabledDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        rowSet.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        (observers + windowObservers).forEach(NotificationCenter.default.removeObserver)
        // Counted off already when it left the screen: twice, and the search for other machines never stopped again.
        guard isLooking else { return }
        isLooking = false
        lookingChanged()
    }

    // MARK: Looking

    /// Whether this page looks for other machines now, and lets them see this one. Only while it is on screen.
    private(set) var isLooking = false

    private func lookingChanged() {
        if isLooking {
            RemoteDirectCenter.shared.startLooking()
            Self.pages += 1
            RemoteNearbyFinder.shared.start()
        } else {
            RemoteDirectCenter.shared.stopLooking()
            Self.pages -= 1
            guard Self.pages == 0 else { return }
            RemoteNearbyFinder.shared.stop()
            RemotePairing.shared.dismiss()
        }
    }
    private static var pages = 0

    /// Another window over this one changes nothing: the person may be looking at the other Mac's screen.
    private func followWindow(isClosing: Bool = false) {
        // While agents are off there is nothing to find, and macOS shouldn't ask about the local network yet.
        let now = !isClosing && AereSettings.shared.agentsEnabled && window.map { $0.isVisible && !$0.isMiniaturized } == true && !isHiddenOrHasHiddenAncestor
        guard now != isLooking else { return }
        isLooking = now
        lookingChanged()
        if now { refresh() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        if let window {
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification] {
                let isClosing = name == NSWindow.willCloseNotification
                windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.followWindow(isClosing: isClosing)
                        // (Back from System Settings.)
                        if name == NSWindow.didBecomeKeyNotification { self?.refresh() }
                    }
                })
            }
        }
        followWindow()
    }
    override func viewDidHide() { super.viewDidHide(); followWindow() }
    override func viewDidUnhide() { super.viewDidUnhide(); followWindow() }

    // MARK: This Mac

    private func makeThisMac() {
        thisMacRow = SettingsRowView(rowID: "aere.settings.machines.this", label: RemoteMac.name, notes: [SettingsText.note("")],
                                     tutorial: .yourMachines, leading: RemoteMachineIconView(RemoteMac.kind))
        reachRow = rowSet.row(SettingsRowSpec(
            label: "Stay reachable",
            control: .toggle(identifier: "aere.settings.machines.reach", isOn: { RemoteReach.isOn }, set: { RemoteReach.set($0) }),
            notes: [SettingsNote {
                guard AereSettings.shared.agentsEnabled else { return "Turn on AI agents first." }
                return "Agents keep working and your machines get in, also when you close Aere or restart this Mac."
            }],
            isEnabled: { AereSettings.shared.agentsEnabled }))
        thisMacGroup = SettingsGroupView("This Mac", [thisMacRow, reachRow])
    }

    // MARK: State

    override func refresh() {
        followWindow()
        rowSet.refresh()
        thisMacRow.notes.first?.stringValue = !AereSettings.shared.agentsEnabled ? "Your other machines can\u{2019}t see it while AI agents are off."
            : RemoteDirectCenter.shared.answersWithoutThePage ? "Your other machines can connect to it." : "Your other machines can see it while this page is open."
        thisMacRow.needsLayout = true
        let wasAsking = !pairingGroup.isHidden
        refreshPairing()
        refreshMachines()
        refreshFound()
        refreshDevices()
        refreshWork()
        refreshGrants()
        settingsHeightChanged()
        // The question comes up softly, and in sight.
        if !wasAsking, !pairingGroup.isHidden, window != nil {
            fadeIn(pairingGroup)
            DispatchQueue.main.async { [weak self] in self.map { _ = $0.pairingGroup.scrollToVisible($0.pairingGroup.bounds) } }
        }
    }

    private func fadeIn(_ view: NSView) {
        guard !AereTheme.reduceMotion else { return }
        view.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            view.animator().alphaValue = 1
        }
    }

    // MARK: Connecting

    private static func allow(_ code: String) {
        if RemoteHost.shared.asking?.code == code { RemoteHost.shared.answer(allow: true, code: code) } else { RemotePairing.shared.allow(code: code) }
    }

    private static func deny(_ code: String) {
        if RemoteHost.shared.asking?.code == code { RemoteHost.shared.answer(allow: false, code: code) } else { RemotePairing.shared.cancel() }
    }

    /// While it is the other Mac's turn, whichever began.
    private static func cancel() {
        if RemoteHost.shared.unconfirmed != nil { RemoteHost.shared.cancelUnconfirmed() } else { RemotePairing.shared.cancel() }
    }

    private func refreshPairing() {
        let host = RemoteHost.shared
        var shown: RemotePairingView.Shown?
        var heading = "Connecting"
        problem = nil
        var problemKind = RemoteMachineKind.mac
        if let asking = host.asking {
            shown = .asks(name: asking.name, code: asking.code, isPhone: asking.isPhone)
            heading = "\(asking.name) wants to connect"
        } else if let waiting = host.unconfirmed {
            shown = .waits(name: waiting.name, code: nil)
            heading = "Connecting to \(waiting.name)"
        } else {
            switch RemotePairing.shared.state {
            case .idle, .done: break
            case .waits(let name): shown = .opens(name: name); heading = "Connecting to \(name)"
            case .reaching(let name): shown = .reaching(name: name); heading = "Connecting to \(name)"
            case .asks(let name, let code, let iSaidYes):
                shown = iSaidYes ? .waits(name: name, code: code) : .asks(name: name, code: code, isPhone: false)
                heading = "Connecting to \(name)"
            // As it was when it failed: Tailscale may have come on since, and nothing was tried with it yet.
            case .failed where failed?.state == RemotePairing.shared.state: (problemKind, problem) = (failed!.kind, failed!.text)
            case .failed(let name, let trouble):
                let target = RemotePairing.shared.target
                problemKind = target?.kind ?? .mac
                problem = RemoteTroubleText(trouble, machine: RemoteMachine(name: name, direct: target?.route ?? RemoteDirectRoute(addresses: [], port: RemoteDirect.ports.lowerBound)), isPairing: true)
                failed = problem.map { (RemotePairing.shared.state, problemKind, $0) }
            case .left(let name):
                problem = RemoteTroubleText(title: "\(name) stopped connecting", detail: "Nothing was shared. Press Connect to try again.", help: nil)
            }
        }
        if case .failed = RemotePairing.shared.state {} else { failed = nil }
        pairingGroup.isHidden = shown == nil
        if let shown {
            pairingGroup.heading = heading
            pairingView.show(shown)
        }
        showProblem(kind: problemKind)
    }

    private var shownProblem: RemoteTroubleText?
    private var failed: (state: RemotePairing.State, kind: RemoteMachineKind, text: RemoteTroubleText)?

    private func showProblem(kind: RemoteMachineKind) {
        problemGroup.isHidden = problem == nil
        guard problem != shownProblem else { return }
        shownProblem = problem
        guard let problem else { problemRow = nil; return problemGroup.setBlocks([]) }
        let button = problem.help.map { ScribbleNSButton.flat($0.title, identifier: "aere.settings.machines.help", target: self, action: #selector(problemPressed)) }
        let row = SettingsRowView(rowID: "aere.settings.machines.problem", label: problem.title, notes: [SettingsText.note(problem.detail)],
                                  controls: button.map { [$0] } ?? [], leading: RemoteMachineIconView(kind))
        ScribbleLabels.identify(row, "aere.settings.machines.problem")
        problemRow = row
        problemGroup.setBlocks([row])
        if window != nil { fadeIn(problemGroup) }
        NSAccessibility.post(element: row, notification: .layoutChanged)
    }

    @objc private func problemPressed() {
        switch shownProblem?.help {
        case .tryAgain, .askAgain, .connect: RemotePairing.shared.tryAgain()
        case let help?: RemoteSettings.help(help, in: window)
        case nil: break
        }
    }

    // MARK: Machines that are connected

    static func status(_ machine: RemoteMachine) -> String {
        guard AereSettings.shared.agentsEnabled else { return "Agents are off on this Mac." }
        let link = RemoteMachines.shared.link(machine.id)
        switch link?.state {
        case .on:
            let connected = isOneWay(machine) ? "Connected one way. It can\u{2019}t open this Mac." : "Connected."
            if RemoteLinuxInstaller.isOld(link?.linuxProgram) { return "Connected. A newer Aere is ready for it: Options, Update Aere There." }
            guard let projects = link?.projects else { return connected }
            // It opens, but nothing can work there yet.
            if link?.agents?.isEmpty == true, link?.looksForAgents == false { return "\(connected) No agent is signed in there yet: do that in Aere on \(machine.name)." }
            let working = projects.flatMap { $0.threads + ($0.coordinator.map { [$0] } ?? []) }.filter { $0.group == "working" }.count
            return connected + " " + (projects.isEmpty ? "No projects yet" : projects.count == 1 ? "1 project" : "\(projects.count) projects")
                + (working == 0 ? "" : working == 1 ? ", 1 agent working" : ", \(working) agents working")
        case .connecting: return "Connecting\u{2026}"
        case .waiting(let code) where machine.isLinux == true: return "Run \u{201C}aere devices allow\u{201D} in a terminal there. It shows \(code)."
        case .waiting(let code): return "Press Allow there. It shows \(code)."
        case .trouble(let trouble):
            let words = RemoteTroubleText(trouble, machine: machine)
            return words.title + ". " + words.detail
        case .off, nil: return "Not connected."
        }
    }

    private func refreshMachines() {
        let list = RemoteMachines.shared.list
        machinesGroup.isHidden = list.isEmpty
        // Its kind is known once it is connected.
        let shown = list.map { "\($0.id) \($0.shownKind)" }
        if shown != machines {
            machines = shown
            machineRows = list.enumerated().map { index, machine in
                let options = ScribbleMenuButton.flat(identifier: "aere.settings.machines.options.\(index)", title: "Options")
                let id = machine.id
                options.menuProvider = { [weak self, weak options] in self?.menu(id, at: options) ?? NSMenu() }
                let row = SettingsRowView(rowID: "aere.settings.machines.machine.\(index)", label: machine.name, notes: [SettingsText.note("")], controls: [options],
                                          leading: RemoteMachineIconView(machine.shownKind))
                SettingsText.singleLine(row.label)
                return row
            }
            machinesGroup.setBlocks(machineRows)
        }
        for (row, machine) in zip(machineRows, list) {
            row.label.stringValue = machine.name
            row.notes.first?.stringValue = Self.status(machine)
            (row.leading as? RemoteMachineIconView)?.isOn = RemoteMachines.shared.link(machine.id)?.isOn ?? false
            row.needsLayout = true
        }
    }

    func menu(_ id: UUID, at anchor: NSView?) -> NSMenu? {
        guard let machine = RemoteMachines.shared.machine(id) else { return nil }
        let link = RemoteMachines.shared.link(id), isOn = link?.isOn ?? false
        var own: [ItemMenu.Entry] = []
        if machine.isLinux == true {
            own.append(.action(.init(RemoteLinuxInstaller.isOld(link?.linuxProgram) ? "Update Aere There\u{2026}" : "Set Up Again\u{2026}", "aere.menu.machine.setUp") { [weak self] in
                RemoteJoinGuide.show(in: self?.window, again: machine)
            }))
        } else {
            // An agent on a Linux machine can't ask for this Mac's browser yet.
            let uses = NSMenu()
            uses.autoenablesItems = false
            for use in RemoteGuests.Use.allCases {
                uses.addAction(use.title, "aere.menu.machine.browser.\(use.rawValue)") { RemoteGuests.shared.set(use, for: id) }.state = RemoteGuests.shared.use(of: id) == use ? .on : .off
            }
            own.append(.submenu(title: "Its Agents May Use This Browser", identifier: "aere.menu.machine.browser", uses))
        }
        own.append(.action(.init("Its Local Sites Work Here", "aere.menu.machine.pages", isOn: RemotePages.shared.isOn) { RemotePages.shared.set(!RemotePages.shared.isOn) }))
        return ItemMenu(
            open: isOn ? [] : [.init("Try Again", "aere.menu.machine.connect", isEnabled: AereSettings.shared.agentsEnabled) { RemoteMachines.shared.link(id)?.connect() }],
            own: own,
            rename: .init("Rename\u{2026}", "aere.menu.machine.rename") { [weak self] in RemoteSettings.rename(machine, in: self?.window) },
            delete: [.init("Remove\u{2026}", "aere.menu.machine.remove") { [weak self] in
                guard let self else { return }
                RemoteSettings.remove(machine, at: anchor ?? self)
            }]).build()
    }

    // MARK: Machines that were found

    /// Those that answer, and those that would if Aere were open there: each can be connected, the second kind as soon as it is.
    /// `oneWay`: those of `machines` that can't open this Mac. They can be connected again while they answer.
    static func connectable(_ found: [RemoteNearbyFinder.Found], machines: [RemoteMachine], oneWay: Set<UUID> = []) -> [RemoteNearbyFinder.Found] {
        let connected = machines.filter { $0.direct != nil && !oneWay.contains($0.id) }, signs = Set(connected.compactMap { $0.host.map(RemoteDirect.sign) })
        let others = found.filter { one in
            if let sign = one.sign { return !signs.contains(sign) }
            return !machines.contains { $0.name.caseInsensitiveCompare(one.name) == .orderedSame || $0.direct?.addresses.contains { one.route.addresses.contains($0) } == true }
        }
        return Array(others.prefix(8))
    }

    /// It is in the list, and only connecting it again helps: that Mac removed this one, or was set up anew.
    static func hasToBeConnectedAgain(_ machine: RemoteMachine) -> Bool {
        switch RemoteMachines.shared.link(machine.id)?.state {
        case .trouble(.removed), .trouble(.notLooking), .trouble(.otherMachine): true
        default: false
        }
    }

    /// This Mac opens it, and it can't open this one: it was added by its SSH address, or it isn't allowed here any more. (Linux never opens a Mac.)
    static func isOneWay(_ machine: RemoteMachine) -> Bool {
        guard machine.isLinux != true, let host = machine.host, let identity = RemoteMachines.shared.link(machine.id)?.identity else { return false }
        return !(RemoteHost.shared.isSharing && RemoteHost.shared.isVouched(host, by: identity))
    }

    private static func note(_ one: RemoteNearbyFinder.Found) -> String {
        guard let sign = one.sign else { return "Aere doesn\u{2019}t answer there yet" }
        let hosts = RemoteMachines.shared.list.compactMap(\.host) + RemoteHost.shared.devices.map(\.id)
        let pairing = RemotePairing.shared, host = RemoteHost.shared
        if pairing.isRunning && pairing.target?.sign == sign || [host.asking?.device, host.unconfirmed?.device].contains(where: { $0.map(RemoteDirect.sign) == sign }) {
            return "Connecting\u{2026}"
        }
        if RemoteMachines.shared.list.contains(where: { $0.host.map(RemoteDirect.sign) == sign && Self.hasToBeConnectedAgain($0) }) { return "Ready to connect again" }
        if hosts.contains(where: { RemoteDirect.sign(of: $0) == sign }) { return "Opens only one way. Connect opens both." }
        return one.isOverTailscale ? "Ready to connect, over Tailscale" : "Ready to connect"
    }

    private func isTriedAgainAbove(_ one: RemoteNearbyFinder.Found) -> Bool {
        guard case .failed = RemotePairing.shared.state, let target = RemotePairing.shared.target else { return false }
        switch problem?.help {
        case .tryAgain, .askAgain, .connect: return one.id == target.id || one.sign != nil && one.sign == target.sign
        default: return false
        }
    }

    private func refreshFound() {
        let finder = RemoteNearbyFinder.shared, isOn = AereSettings.shared.agentsEnabled
        let machines = RemoteMachines.shared.list.filter { !Self.hasToBeConnectedAgain($0) }
        let all = isOn ? Self.connectable(finder.found, machines: machines, oneWay: Set(machines.filter { Self.isOneWay($0) }.map(\.id))) : []
        // The one that didn't connect stands above, with its reason and a button that does the same.
        let list = all.filter { !isTriedAgainAbove($0) }
        if list != found || foundRows.count != list.count {
            found = list
            foundRows = list.enumerated().map { index, one in
                let button = ScribbleNSButton.flat("Connect", identifier: "aere.settings.machines.connect.\(index)", style: one.isReady ? .primary : .secondary, target: self, action: #selector(connectPressed(_:)))
                button.setAccessibilityLabel("Connect \(one.name)")
                return SettingsRowView(rowID: "aere.settings.machines.found.\(index)", label: one.name, notes: [SettingsText.note(Self.note(one))], controls: [button],
                                       leading: RemoteMachineIconView(one.kind))
            }
        }
        let isBusy = RemotePairing.shared.isRunning || RemoteHost.shared.asking != nil || RemoteHost.shared.unconfirmed != nil
        let waitsFor: String? = if case .waits = RemotePairing.shared.state { RemotePairing.shared.target?.id } else { nil }
        for (row, one) in zip(foundRows, list) {
            row.notes.first?.stringValue = Self.note(one)
            row.controls.forEach { ($0 as? NSButton)?.isEnabled = !isBusy && one.id != waitsFor }
        }
        let help = lookingRow.controls.first as? ScribbleNSButton
        var words = ("Looking for your other machines\u{2026}", list.isEmpty ? "Open Settings, Your Machines there too." : "", nil as String?)
        if !isOn {
            words = ("AI agents are off", "", "Turn On")
        } else if finder.isOffline {
            words = ("This Mac is offline", "Your other machines show up here when it\u{2019}s back.", nil)
        } else if finder.isDenied {
            words = ("macOS doesn\u{2019}t let Aere look for your Macs", "Switch on Aere Browser under Privacy & Security, Local Network.", "Open System Settings")
        }
        lookingRow.label.stringValue = words.0
        lookingRow.notes.first?.stringValue = words.1
        help?.isHidden = words.2 == nil
        if let title = words.2, let help, help.title != title { help.title = title }
        lookingSpinner.isSpinning = words.2 == nil && !finder.isOffline
        // Then there is one thing to do first. (Not where macOS keeps Aere from looking: an address or a phone's code still works.)
        notThereButton.isHidden = (!isOn || finder.isOffline) && helpGroup.isHidden
        // With one to connect in sight there is no need to say that Aere goes on looking.
        lookingRow.isHidden = isOn && !finder.isDenied && !finder.isOffline && all.contains(where: \.isReady)
        lookingRow.needsLayout = true
        foundGroup.heading = RemoteMachines.shared.list.isEmpty ? "Your other machines" : "Add another machine"
        let blocks = foundRows + [lookingRow!]
        foundGroup.isHidden = foundRows.isEmpty && lookingRow.isHidden
        if foundGroup.blocks.count != blocks.count || zip(foundGroup.blocks, blocks).contains(where: { $0 !== $1 }) { foundGroup.setBlocks(blocks) }
    }

    @objc private func connectPressed(_ sender: NSButton) {
        guard ScreenHands.isPersonHere, let index = foundRows.firstIndex(where: { $0.controls.contains { $0 === sender } }), found.indices.contains(index) else { return }
        RemotePairing.shared.connect(found[index])
    }

    @objc private func lookingPressed() {
        guard AereSettings.shared.agentsEnabled else {
            AereSettings.shared.setAgentsEnabled(true)
            RemoteDirectCenter.shared.follow()
            return refresh()
        }
        RemoteGuideLinks.openLocalNetwork()
        RemoteNearbyFinder.shared.lookAgain()
    }

    // MARK: It doesn't show up

    @objc private func notTherePressed() {
        helpGroup.isHidden.toggle()
        notThereButton.title = helpGroup.isHidden ? "It Doesn\u{2019}t Show Up\u{2026}" : "Hide Help"
        foundGroup.needsLayout = true
        settingsHeightChanged()
        guard !helpGroup.isHidden else { return }
        fadeIn(helpGroup)
        DispatchQueue.main.async { [weak self] in self.map { _ = $0.helpGroup.scrollToVisible($0.helpGroup.bounds) } }
    }

    private func helpRows() -> [SettingsRowView] {
        func row(_ id: String, _ label: String, _ note: String, _ button: String? = nil, _ action: @escaping @MainActor () -> Void = {}) -> SettingsRowView {
            let id = "aere.settings.machines." + id
            return rowSet.row(SettingsRowSpec(label: label, control: button.map { .buttons([SettingsButtonSpec(identifier: id, title: $0, action: action)]) } ?? .none(identifier: id),
                                              notes: [SettingsNote { note }]))
        }
        var rows = [
            row("help.open", "Is Aere open there, on this page?", "Settings, Your Machines. Both need the newest Aere: menu Aere, Check for Updates."),
            row("help.network", "Are both on the same network?", "Put both on the same Wi-Fi, or connect them with a cable. Some networks keep devices apart, a guest Wi-Fi often does."),
            row("tailscale", "Away from each other, or on a Wi-Fi that keeps devices apart?", "With Tailscale on both they reach each other from anywhere. Sign in with the same account; Aere does the rest.", "Get Tailscale") { RemoteGuideLinks.getTailscale() },
            row("address", RemoteLinuxInstaller.isOffered ? "A server or a Linux machine?" : "A Mac you reach with SSH?", "Connect with the address you use for SSH.", "Use an Address\u{2026}") { [weak self] in
                RemoteJoinGuide.show(in: self?.window)
            },
        ]
        // Nobody else can get Aere Agents for the iPhone yet.
        if RemoteShareGuide.offersPhone {
            rows.append(row("phone", "Your iPhone?", "Aere Agents there finds this Mac by itself. If it doesn\u{2019}t, let it scan this Mac\u{2019}s code.", "Connect an iPhone\u{2026}") { [weak self] in
                RemotePhoneGuide.show(in: self?.window)
            })
        }
        return rows
    }

    // MARK: What devices may do here

    private static func use(_ device: RemoteAllowedDevice) -> String {
        [device.oldName.map { "Used to be called \u{201C}\($0)\u{201D}." }, lastUse(device)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func lastUse(_ device: RemoteAllowedDevice) -> String {
        guard !RemoteHost.shared.isUsing(device.id) else { return "In use now." }
        guard let last = device.lastUsed else { return "" }
        return "Last used \(last.formatted(date: Calendar.current.isDateInToday(last) ? .omitted : .abbreviated, time: .shortened))."
    }

    private func refreshGrants() {
        let waiting = RemoteHost.shared.unconfirmed?.device
        let list = AereSettings.shared.agentsEnabled ? RemoteHost.shared.devices.filter { $0.isUnconfirmed != true && $0.id != waiting } : []
        // Another Mac's terminal can be opened from here only once there is another Mac.
        asksRow.isHidden = !RemoteMachines.shared.list.contains { $0.isLinux != true }
        grantsGroup.isHidden = list.isEmpty && asksRow.isHidden
        if RemoteMac.loadedIdentity == nil, list.contains(where: { $0.grants != nil }) {
            // Without this Mac's key it isn't known yet what is right (`RemoteHostGrants.grants(of:)`).
            Task { @MainActor [weak self] in if await RemoteMac.identity() != nil { self?.refresh() } }
        }
        if list.map(\.id) != granted {
            granted = list.map(\.id)
            grantRows = list.enumerated().map { index, device in
                let id = "aere.settings.machines.grant.\(index)"
                let pickers = RemoteGrantPicker.shown.filter(RemoteHostGrants.offers.contains).map { kind in
                    let picker = RemoteGrantPicker(kind, id: id, hasIcon: true)
                    picker.setAccessibilityLabel("\(RemoteGrantPicker.title(kind)), \(device.name)")
                    picker.onPick = { choice in RemoteHostGrants.shared.set(choice(RemoteHostGrants.shared.grants(of: device.id)), for: device.id) }
                    return picker
                }
                let row = SettingsRowView(rowID: id, label: device.name, notes: [SettingsText.note("")], controls: pickers,
                                          leading: RemoteMachineIconView(device.isPhone ? .phone : RemoteMachineKind(named: device.name)))
                SettingsText.singleLine(row.label)
                return row
            }
            grantsGroup.setBlocks(grantRows + [systemRow, asksRow])
        }
        for (row, device) in zip(grantRows, list) {
            row.label.stringValue = device.name
            row.notes.first?.stringValue = Self.use(device)
            row.notes.first?.isHidden = Self.use(device).isEmpty
            let grants = RemoteHostGrants.shared.grants(of: device.id)
            row.controls.forEach { ($0 as? RemoteGrantPicker)?.show(grants) }
            row.needsLayout = true
        }
        let missing = missing
        systemRow.isHidden = missing == nil
        systemRow.label.stringValue = missing == .control ? "macOS doesn\u{2019}t let Aere use the pointer and keys yet" : "macOS doesn\u{2019}t let Aere show this screen yet"
        // (macOS 27.3 has no switches there: Aere is behind the +, and the blue button allows single apps only.)
        systemRow.notes.first?.stringValue = missing == .control
            ? "Switch on Aere Browser there. If there\u{2019}s no switch, press +, pick Aere Browser, then Override System Protections." : "Switch on Aere Browser there."
        systemRow.needsLayout = true
    }

    /// What macOS doesn't let Aere do for a device that may do it: first the picture, then the hands.
    private var missing: RemoteScreenGrant? {
        let grants = granted?.map { RemoteHostGrants.shared.grants(of: $0).screen } ?? []
        if grants.contains(where: { $0 != .off }), !ScreenCamera.isAllowed { return .look }
        return grants.contains(.control) && !ScreenHands.isAllowed ? .control : nil
    }

    @objc private func systemPressed() {
        guard let missing else { return refresh() }
        // (Asked, Aere stands in the list there.)
        if missing == .look { MacScreen.askSystem() } else { ScreenHands.askSystem() }
        RemoteGuideLinks.openPrivacy(missing == .look ? "ScreenCapture" : "Accessibility")
    }

    // MARK: Agents on other machines (2026-12-29)

    private static let workRules: [(id: String, title: String)] = [
        (RemoteWorkRule.ask.rawValue, "Ask in each chat"), (RemoteWorkRule.always.rawValue, "Always"), (RemoteWorkRule.never.rawValue, "Never"),
    ]

    /// A device that uses this screen may only take it back: more is the person's at this Mac.
    private static func picked(_ choice: String) -> RemoteWorkRule? { RemoteWorkRule(rawValue: choice).flatMap { $0 == .never || ScreenHands.isPersonHere ? $0 : nil } }

    private func refreshWork() {
        let isOn = AereSettings.shared.agentsEnabled
        // (Agents reach a Linux machine by the person's own `ssh`.)
        let list = isOn ? RemoteMachines.shared.list.filter { $0.isLinux != true } : []
        let letsIn = isOn && RemoteHost.shared.devices.contains { !$0.isPhone && $0.isUnconfirmed != true }
        workGroup.isHidden = list.isEmpty && !letsIn
        let shown = (letsIn ? ["this"] : []) + list.map { "\($0.id) \($0.name) \($0.shownKind)" }
        if shown != worked {
            worked = shown
            workSet = SettingsRowSet()
            workSet.onChange = { [weak self] in self?.refresh() }
            var rows: [SettingsRowView] = []
            if letsIn {
                rows.append(workSet.row(SettingsRowSpec(
                    label: "This Mac", control: .menu(identifier: "aere.settings.machines.agents.this", choices: Self.workRules, selected: { RemoteHostWork.shared.rule.rawValue },
                                                      set: { Self.picked($0).map(RemoteHostWork.shared.set) }),
                    notes: [SettingsNote { "For the agents on your other Macs." }])))
            }
            for (index, machine) in list.enumerated() {
                let id = machine.id
                let row = workSet.row(SettingsRowSpec(
                    label: machine.name, control: .menu(identifier: "aere.settings.machines.agents.\(index)", choices: Self.workRules, selected: {
                        RemoteMachines.shared.machine(id).map { AgentMachineWork.shared.rule(for: $0).rawValue } ?? RemoteWorkRule.ask.rawValue
                    }, set: { choice in Self.picked(choice).map { AgentMachineWork.shared.set($0, for: id) } })))
                SettingsText.singleLine(row.label)
                rows.append(row)
            }
            workGroup.setBlocks(rows)
        }
        workSet.refresh()
    }

    // MARK: Devices that only open this Mac

    private static func text(_ device: RemoteAllowedDevice) -> String {
        let kind = device.isPhone ? "iPhone. " + (device.alerts == true ? "Gets notifications. " : "") : ""
        if RemoteHost.shared.isConnected(device.id) { return kind + "Connected now." }
        let date = (device.lastSeen ?? device.allowedAt).formatted(date: .abbreviated, time: .shortened)
        return kind + "Last here \(date)."
    }

    private func refreshDevices() {
        // One that is connected both ways is in the list above.
        let both = Set(RemoteMachines.shared.list.compactMap(\.host)), waiting = RemoteHost.shared.unconfirmed?.device
        let list = RemoteHost.shared.devices.filter { ($0.isPhone || !both.contains($0.id)) && $0.id != waiting }
        devicesGroup.isHidden = list.isEmpty
        if list.map(\.id) != devices {
            devices = list.map(\.id)
            deviceRows = list.enumerated().map { index, device in
                let button = ScribbleNSButton.flat("Remove\u{2026}", identifier: "aere.settings.machines.remove.\(index)", target: self, action: #selector(removePressed(_:)))
                button.setAccessibilityLabel("Remove \(device.name)\u{2026}")
                let row = SettingsRowView(rowID: "aere.settings.machines.device.\(index)", label: device.name, notes: [SettingsText.note("")], controls: [button],
                                          leading: RemoteMachineIconView(device.isPhone ? .phone : RemoteMachineKind(named: device.name)))
                SettingsText.singleLine(row.label)
                return row
            }
            devicesGroup.setBlocks(deviceRows)
        }
        for (row, device) in zip(deviceRows, list) {
            row.label.stringValue = device.name
            row.notes.first?.stringValue = Self.text(device)
            row.needsLayout = true
        }
    }

    @objc private func removePressed(_ sender: NSButton) {
        guard ScreenHands.isPersonHere, let index = deviceRows.firstIndex(where: { $0.controls.contains { $0 === sender } }), devices.indices.contains(index) else { return }
        let device = devices[index], name = deviceRows[index].name
        ItemDeleteConfirm.ask("Remove \(name)? It can\u{2019}t open this Mac\u{2019}s projects any more, until you allow it again.",
                              identifier: "aere.settings.machines.removeConfirm", deleteTitle: "Remove", at: sender) {
            if ScreenHands.isPersonHere { RemoteHost.shared.remove(device) }
        }
    }
}

/// A spinner where the other rows have their machine; empty while Aere can't look.
private final class RemoteLookingMark: NSView {
    private let spinner = AgentPaneSpinnerView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
    /// While Aere can't look: what it would look for.
    private let picture = RemoteMachineIconView(.mac)
    var isSpinning = true { didSet { spinner.isHidden = !isSpinning; picture.isHidden = isSpinning } }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        picture.isHidden = true
        picture.alphaValue = 0.5
        [spinner, picture].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize { NSSize(width: 40, height: 34) }
    override func layout() {
        super.layout()
        spinner.frame = NSRect(x: (bounds.width - 20) / 2, y: (bounds.height - 20) / 2, width: 20, height: 20)
        picture.frame = bounds
    }
}

/// What a machine's menus do, in Settings and in the sidebar.
@MainActor
enum RemoteSettings {
    static func open() { AereAppController.shared.showSettings().tabsView.select("machines", animated: false) }

    /// What a button under a trouble does, wherever it is pressed. Trying again is for whoever knows what to try.
    static func help(_ help: RemoteTroubleText.Help, in window: NSWindow?) {
        switch help {
        case .tryAgain, .askAgain: break
        case .connect: open()
        case .guide: RemoteJoinGuide.show(in: window)
        case .open(let url): RemoteGuideLinks.open(url)
        case .update: AereAppController.shared.updater.checkForUpdates()
        case .localNetwork: RemoteGuideLinks.openLocalNetwork()
        case .tailscale(let isInstalled): if isInstalled { RemoteGuideLinks.openTailscale() } else { RemoteGuideLinks.getTailscale() }
        }
    }

    /// (Tests) Instead of asking.
    static var testName: String?

    static func rename(_ machine: RemoteMachine, in window: NSWindow?) {
        askName("Rename \(machine.name)", note: machine.isLinux == true ? "Only here. That machine keeps its own name." : "Only here. The other Mac keeps its own name.",
                name: machine.name, in: window) { RemoteMachines.shared.rename(machine.id, to: $0) }
    }

    static func askName(_ title: String, note: String, name: String, button: String = "Rename", in window: NSWindow?, done: @escaping (String) -> Void) {
        if let testName { return done(testName) }
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = note
        let field = NSTextField(string: name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        field.setAccessibilityIdentifier("aere.machine.rename.field")
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated {
                let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { done(name) }
            }
        }
    }

    static func remove(_ machine: RemoteMachine, at anchor: NSView) {
        let link = RemoteMachines.shared.link(machine.id), isThere = link?.isOn == true
        // That Mac took this one off its list already, or never kept it.
        let isGone = link?.state == .trouble(.removed) || link?.state == .trouble(.notLooking)
        ItemDeleteConfirm.ask(machine.direct != nil && isGone
                                ? "Remove \(machine.name)? The projects themselves stay where they are."
                                : machine.direct != nil && !isThere
                                ? "Remove \(machine.name)? It isn\u{2019}t reachable now, so it still has this Mac in its list. Remove it there too."
                                : machine.direct != nil
                                ? "Remove \(machine.name)? Neither Mac opens the other\u{2019}s projects any more. The projects themselves stay where they are."
                                : "Remove \(machine.name)? Its projects leave this sidebar. On \(machine.name) nothing changes.",
                              identifier: "aere.machine.removeConfirm", deleteTitle: "Remove", at: anchor) {
            RemoteMachines.shared.remove(machine.id)
        }
    }
}
