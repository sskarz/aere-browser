//
//  RemoteSettingsView.swift
//  Aere Browser
//
//  (Your Machines, step 1, 2026-12-22) Settings ▸ Your Machines (`aere.settings.page.machines`).
//    `aere.settings.machines.machine.<n>`, `.options.<n>`     a Mac whose projects open here, and its menu
//    `aere.settings.machines.browser.<n>`                     whether its agents may use this Mac's browser
//    `aere.settings.machines.add`                             "Add a Machine…": the setup guide
//    `aere.settings.machines.pages`                           "Open their pages here", once there is a machine
//    `aere.settings.machines.setUp`                           "Set Up This Mac…": the guide's other half
//    `aere.settings.machines.keepWorking`, `.shares`, `.awake`  the switches of this Mac
//    `aere.settings.machines.asking`, `.allow`, `.deny`       a Mac that is asking now
//    `aere.settings.machines.device.<n>`, `.remove.<n>`       the devices that were allowed
//

import AereAgentKit
import AppKit

final class RemoteSettingsView: SettingsFormView {
    let rowSet = SettingsRowSet()
    private var machinesGroup: SettingsGroupView!
    private let devicesGroup = SettingsGroupView("Allowed on this Mac", [])
    private var askingGroup: SettingsGroupView!
    private var askingRow: SettingsRowView!
    private(set) var addRow: SettingsRowView!
    private var pagesRow: SettingsRowView!
    private(set) var machineRows: [SettingsRowView] = []
    /// The rows that come and go with the machines.
    private(set) var machineSet = SettingsRowSet()
    private(set) var deviceRows: [SettingsRowView] = []
    private var machines: [String] = []
    private var devices: [String] = []
    private var observers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.settings.page.machines", label: "Your Machines")
        addRow = rowSet.row(SettingsRowSpec(
            label: "Another Mac",
            control: .buttons([SettingsButtonSpec(identifier: "aere.settings.machines.add", title: "Add a Machine\u{2026}") { [weak self] in
                RemoteJoinGuide.show(in: self?.window)
            }]),
            notes: [SettingsNote { "A guide shows what you need. No Aere account." }]))
        pagesRow = rowSet.row(SettingsRowSpec(
            label: "Open their pages here",
            control: .toggle(identifier: "aere.settings.machines.pages", isOn: { RemotePages.shared.isOn }, set: { RemotePages.shared.set($0) }),
            notes: [SettingsNote { "For links like localhost:3000 in their chats. The address then says which Mac it is." }],
            isEnabled: { AereSettings.shared.agentsEnabled }))
        machinesGroup = SettingsGroupView("Machines you can open from here", [addRow])

        askingRow = rowSet.row(SettingsRowSpec(
            label: "Another device asks",
            control: .buttons([
                SettingsButtonSpec(identifier: "aere.settings.machines.deny", title: "Don\u{2019}t Allow") { Self.answer(false) },
                SettingsButtonSpec(identifier: "aere.settings.machines.allow", title: "Allow") { Self.answer(true) },
            ]),
            notes: [SettingsNote("aere.settings.machines.asking") {
                RemoteHost.shared.asking.map { "It should show \($0.code). \($0.powers)" } ?? ""
            }]))
        askingGroup = SettingsGroupView([askingRow])

        let thisMac = SettingsGroupView("This Mac", [
            rowSet.row(SettingsRowSpec(
                label: "Keep agents working when Aere is closed",
                control: .toggle(identifier: "aere.settings.machines.keepWorking", isOn: { KeepWorking.shared.isOn }, set: { KeepWorking.shared.set($0) }),
                notes: [SettingsNote { Self.unlessAgentsAreOff("They finish what they started. Aere\u{2019}s mark stays in the menu bar until they are done.") }],
                isEnabled: { AereSettings.shared.agentsEnabled })),
            rowSet.row(SettingsRowSpec(
                label: "Open this Mac\u{2019}s projects on your other devices",
                control: .buttons([SettingsButtonSpec(identifier: "aere.settings.machines.setUp", title: "Set Up This Mac\u{2026}") { [weak self] in
                    RemoteShareGuide.show(in: self?.window)
                }]),
                notes: [SettingsNote { "A guide checks what\u{2019}s needed and makes the setup link." }])),
            rowSet.row(SettingsRowSpec(
                label: "Let my other devices open this Mac\u{2019}s projects",
                control: .toggle(identifier: "aere.settings.machines.shares", isOn: { RemoteHost.shared.isSharing }, set: { RemoteHost.shared.setSharing($0) }),
                notes: [SettingsNote {
                    Self.unlessAgentsAreOff("Only devices you allow, over SSH. " + (KeepWorking.shared.isOn
                        ? "It works with Aere closed too. After a restart, open Aere once." : "Aere has to be open here."))
                }],
                isEnabled: { AereSettings.shared.agentsEnabled })),
            rowSet.row(SettingsRowSpec(
                label: "Keep this Mac awake for them",
                control: .toggle(identifier: "aere.settings.machines.awake", isOn: { RemoteAwake.shared.isOn }, set: { RemoteAwake.shared.set($0) }),
                notes: [SettingsNote { "The screen can still go dark. A laptop sleeps when you close it." }],
                isIndented: true, isEnabled: { RemoteHost.shared.isSharing && AereSettings.shared.agentsEnabled })),
        ])
        setGroups([askingGroup, machinesGroup, thisMac, devicesGroup])
        let center = NotificationCenter.default
        for name in [RemoteMachines.didChange, RemoteHost.didChange, AereSettings.agentsEnabledDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        rowSet.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// What a greyed-out row says instead of its usual words.
    private static func unlessAgentsAreOff(_ words: String) -> String {
        AereSettings.shared.agentsEnabled ? words : "Turn on agents first, in the AI Agents section."
    }

    private static var askedAt: TimeInterval = 0
    private static func answer(_ allow: Bool) {
        // The row came up by itself and moved the others down: a press meant for one of those doesn't count.
        guard let code = RemoteHost.shared.asking?.code, ProcessInfo.processInfo.systemUptime - askedAt >= RemoteAllowCardView.answerGuardDelay else { return }
        RemoteHost.shared.answer(allow: allow, code: code)
    }

    // MARK: State

    override func refresh() {
        rowSet.refresh()
        let asking = RemoteHost.shared.asking
        if askingRow.isHidden, asking != nil { Self.askedAt = ProcessInfo.processInfo.systemUptime }
        askingRow.isHidden = asking == nil
        askingGroup.isHidden = asking == nil
        if let asking { askingRow.label.stringValue = "Let \u{201C}\(asking.name)\u{201D} open this Mac\u{2019}s projects?" }
        refreshMachines()
        refreshDevices()
        settingsHeightChanged()
    }

    static func status(_ machine: RemoteMachine) -> String {
        guard AereSettings.shared.agentsEnabled else { return "Agents are off on this Mac." }
        let place = machine.shownAddress, link = RemoteMachines.shared.link(machine.id)
        switch link?.state {
        case .on: return "Connected. \(place)" + (RemoteLinuxInstaller.isOld(link?.linuxProgram) ? ". A newer Aere is ready for it: Options, Update Aere There." : "")
        case .connecting: return "Connecting\u{2026}"
        case .waiting(let code) where machine.isLinux == true: return "Run \u{201C}aere devices allow\u{201D} in a terminal there. It shows \(code)."
        case .waiting(let code): return "Press Allow there. It shows \(code)."
        case .trouble(let trouble):
            let words = RemoteTroubleText(trouble, name: machine.name, usesOwnKey: machine.ownKey != nil, isLinux: machine.isLinux == true)
            return words.title + ". " + words.detail
        case .off, nil: return "Not connected. \(place)"
        }
    }

    private func refreshMachines() {
        let list = RemoteMachines.shared.list
        // Whether it runs Linux is known once it is connected.
        let shown = list.map { "\($0.id) \($0.isLinux == true)" }
        if shown != machines {
            machines = shown
            machineRows = list.enumerated().map { index, machine in
                let options = ScribbleMenuButton.flat(identifier: "aere.settings.machines.options.\(index)", title: "Options")
                let id = machine.id
                options.menuProvider = { [weak self, weak options] in self?.menu(id, at: options) ?? NSMenu() }
                return SettingsRowView(rowID: "aere.settings.machines.machine.\(index)", label: machine.name, notes: [SettingsText.note("")], controls: [options])
            }
            machineSet = SettingsRowSet()
            machineSet.onChange = { [weak self] in self?.refresh() }
            // An agent on a Linux machine can't ask for this Mac's browser yet.
            let blocks = zip(machineRows, list.enumerated()).flatMap { row, machine in machine.element.isLinux == true ? [row] : [row, browserRow(machine.element, machine.offset)] }
            machinesGroup.setBlocks(blocks + [addRow] + (list.isEmpty ? [] : [pagesRow]))
        }
        machineSet.refresh()
        for (row, machine) in zip(machineRows, list) {
            row.label.stringValue = machine.name
            row.notes.first?.stringValue = Self.status(machine)
            row.needsLayout = true
        }
    }

    private func browserRow(_ machine: RemoteMachine, _ index: Int) -> SettingsRowView {
        let id = machine.id
        return machineSet.row(SettingsRowSpec(
            label: "Let its agents use this browser",
            control: .menu(identifier: "aere.settings.machines.browser.\(index)", choices: RemoteGuests.Use.allCases.map { ($0.rawValue, $0.title) },
                           selected: { RemoteGuests.shared.use(of: id).rawValue },
                           set: { if let use = RemoteGuests.Use(rawValue: $0) { RemoteGuests.shared.set(use, for: id) } }),
            notes: [SettingsNote { "To show you a page here. In tabs of their own, without any of your sign-ins." }],
            isIndented: true, isEnabled: { AereSettings.shared.agentsEnabled }))
    }

    private func menu(_ id: UUID, at anchor: NSView?) -> NSMenu? {
        guard let machine = RemoteMachines.shared.machine(id) else { return nil }
        let link = RemoteMachines.shared.link(id), isOn = link?.isOn ?? false
        let setUp = RemoteLinuxInstaller.isOld(link?.linuxProgram) ? "Update Aere There\u{2026}" : "Set Up Again\u{2026}"
        return ItemMenu(
            open: [.init("Try Again", "aere.menu.machine.connect", isEnabled: !isOn && AereSettings.shared.agentsEnabled) { RemoteMachines.shared.link(id)?.connect() }],
            own: [.action(.init(setUp, "aere.menu.machine.setUp") { [weak self] in RemoteJoinGuide.show(in: self?.window, again: machine) })],
            rename: .init("Rename\u{2026}", "aere.menu.machine.rename") { [weak self] in RemoteSettings.rename(machine, in: self?.window) },
            delete: [.init("Remove\u{2026}", "aere.menu.machine.remove") { [weak self] in
                guard let self else { return }
                RemoteSettings.remove(machine, at: anchor ?? self)
            }]).build()
    }

    private static func text(_ device: RemoteAllowedDevice) -> String {
        let kind = device.isPhone ? "iPhone. " + (device.alerts == true ? "Gets alerts. " : "") : ""
        if RemoteHost.shared.isConnected(device.id) { return kind + "Connected now." }
        let date = (device.lastSeen ?? device.allowedAt).formatted(date: .abbreviated, time: .shortened)
        return kind + "Last here \(date)."
    }

    private func refreshDevices() {
        let list = RemoteHost.shared.devices
        devicesGroup.isHidden = list.isEmpty
        if list.map(\.id) != devices {
            devices = list.map(\.id)
            deviceRows = list.enumerated().map { index, device in
                let button = ScribbleNSButton.flat("Remove\u{2026}", identifier: "aere.settings.machines.remove.\(index)", target: self, action: #selector(removePressed(_:)))
                button.setAccessibilityLabel("Remove \(device.name)\u{2026}")
                return SettingsRowView(rowID: "aere.settings.machines.device.\(index)", label: device.name, notes: [SettingsText.note("")], controls: [button])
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
        guard let index = deviceRows.firstIndex(where: { $0.controls.contains { $0 === sender } }), devices.indices.contains(index) else { return }
        let device = devices[index], name = deviceRows[index].name
        ItemDeleteConfirm.ask("Remove \(name)? It can\u{2019}t open this Mac\u{2019}s projects any more, until you allow it again.",
                              identifier: "aere.settings.machines.removeConfirm", deleteTitle: "Remove", at: sender) {
            RemoteHost.shared.remove(device)
        }
    }
}

/// What a machine's menus do, in Settings and in the sidebar.
@MainActor
enum RemoteSettings {
    static func open() { AereAppController.shared.showSettings().tabsView.select("machines", animated: false) }

    /// (Tests) Instead of asking.
    static var testName: String?

    static func rename(_ machine: RemoteMachine, in window: NSWindow?) {
        askName("Rename \(machine.name)", note: machine.isLinux == true ? "Only here. That machine keeps its own name." : "Only here. The other Mac keeps its own name.",
                name: machine.name, in: window) { RemoteMachines.shared.rename(machine.id, to: $0) }
    }

    static func askName(_ title: String, note: String, name: String, in window: NSWindow?, done: @escaping (String) -> Void) {
        if let testName { return done(testName) }
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = note
        let field = NSTextField(string: name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        field.setAccessibilityIdentifier("aere.machine.rename.field")
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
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
        ItemDeleteConfirm.ask("Remove \(machine.name)? Its projects leave this sidebar. On \(machine.name) nothing changes.",
                              identifier: "aere.machine.removeConfirm", deleteTitle: "Remove", at: anchor) {
            RemoteMachines.shared.remove(machine.id)
        }
    }
}
