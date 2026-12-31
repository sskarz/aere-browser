//
//  SyncSettingsView.swift
//  Aere Browser
//
//  (Sync) Settings ▸ Sync (`aere.settings.page.sync`), in copies of Aere that can sync.
//    `aere.settings.sync.enabled`, `.status`, `.newer`       the switch and what it is doing
//    `aere.settings.sync.trouble`, `.troubleButton`          why it waits, and what helps
//    `aere.settings.sync.sidebar`, `.tabs`, `.choices`       what syncs
//    `aere.settings.sync.mac.<n>`, `.remove.<n>`             the person's Macs
//    `aere.settings.sync.deleteCopy`                         "Delete…"
//

import AppKit

final class SyncSettingsView: SettingsFormView {
    let rowSet = SettingsRowSet()
    private let troubleNote = SettingsText.note("")
    private(set) var troubleButton: ScribbleNSButton!
    private var troubleRow: SettingsRowView!
    private var partsGroup: SettingsGroupView!
    private let macsGroup = SettingsGroupView("Your Macs", [])
    private(set) var macRows: [SettingsRowView] = []
    private var macs: [SyncCenter.Mac] = []
    private var observers: [NSObjectProtocol] = []
    private var center: SyncCenter? { SyncCenter.shared }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.settings.page.sync", label: "Sync")
        let on = rowSet.row(SettingsRowSpec(
            label: "Sync with iCloud",
            control: .toggle(identifier: "aere.settings.sync.enabled", isOn: { SyncCenter.shared?.isOn ?? false },
                             set: { $0 ? SyncSetup.shared.turnOn() : SyncSetup.shared.turnOff() }),
            notes: [SettingsNote("aere.settings.sync.status") { Self.status },
                    SettingsNote("aere.settings.sync.newer") {
                        SyncCenter.shared.map { $0.isOn && $0.needsNewerAere } ?? false
                            ? "This Mac needs a newer Aere. It keeps syncing, but skips what it doesn’t know yet." : ""
                    }],
            isEnabled: { !SyncSetup.shared.isWorking }))
        troubleButton = ScribbleNSButton.flat("Open Settings…", identifier: "aere.settings.sync.troubleButton", target: self, action: #selector(helpPressed))
        ScribbleLabels.identify(troubleNote, "aere.settings.sync.trouble")
        troubleRow = SettingsRowView(rowID: "aere.settings.sync.troubleButton", label: "Sync is waiting", notes: [troubleNote], controls: [troubleButton])
        partsGroup = SettingsGroupView("The same on every Mac", [
            part(.sidebar, "aere.settings.sync.sidebar", "Spaces, tabs, Reading List and notes", otherWords: "pinned Favorites folders names colours highlights"),
            rowSet.row(SettingsRowSpec(label: "Open tabs, listed under Today",
                                       control: .toggle(identifier: "aere.settings.sync.tabs", isOn: { SyncCenter.shared?.sharesTabs ?? false }, set: { SyncCenter.shared?.setSharesTabs($0) }),
                                       isEnabled: { SyncCenter.shared?.isOn ?? false }, otherWords: "iPhone other devices")),
            part(.choices, "aere.settings.sync.choices", "Choices you’ve made in Settings", otherWords: "search engine keywords shortcuts Flight Paths"),
        ])
        let data = SettingsGroupView("Your data", [
            rowSet.row(SettingsRowSpec(label: "Stays on this Mac", control: .none(identifier: "aere.settings.sync.staysHere"),
                                       notes: [SettingsNote { "Passwords, website sign-ins, private windows, downloads and agents." }])),
            rowSet.row(SettingsRowSpec(label: "Copy in iCloud",
                                       control: .buttons([SettingsButtonSpec(identifier: "aere.settings.sync.deleteCopy", title: "Delete…") { [weak self] in
                                           self?.deletePressed()
                                       }]),
                                       notes: [SettingsNote { "Encrypted. Your Macs keep everything they have." }],
                                       isEnabled: { !SyncSetup.shared.isWorking })),
        ])
        setGroups([SettingsGroupView([on, troubleRow]), partsGroup, macsGroup, data])
        observers.append(NotificationCenter.default.addObserver(forName: SyncCenter.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func part(_ part: SyncPart, _ identifier: String, _ label: String, otherWords: String) -> SettingsRowView {
        rowSet.row(SettingsRowSpec(label: label,
                                   control: .toggle(identifier: identifier, isOn: { SyncCenter.shared?.parts.contains(part) ?? false },
                                                    set: { SyncCenter.shared?.setPart(part, $0) }),
                                   isEnabled: { SyncCenter.shared?.isOn ?? false }, otherWords: otherWords))
    }

    private static var status: String {
        guard let center = SyncCenter.shared else { return "" }
        if SyncSetup.shared.isWorking { return center.isOn ? "One moment…" : "Asking iCloud…" }
        return SyncSetup.shared.message ?? SyncText.status(center)
    }

    // MARK: State

    override func refresh() {
        rowSet.refresh()
        guard let center else { return }
        let problem = center.isOn ? center.problem : nil
        troubleRow.isHidden = problem == nil
        if let problem {
            let (title, detail) = SyncText.lines(problem, waiting: center.waitingCount)
            troubleRow.label.stringValue = title
            troubleNote.stringValue = detail
            let help = Self.help(problem)
            troubleButton.isHidden = help == nil
            troubleButton.title = help ?? ""
        }
        macsGroup.isHidden = !center.isOn
        refreshMacs(center.isOn ? center.macs : [])
        settingsHeightChanged()
    }

    private static func help(_ problem: SyncProblem) -> String? {
        switch problem {
        case .storageFull: "Open iCloud Settings…"
        case .signedOut, .notAllowed: "Open Settings…"
        case .otherAccount: "Choose…"
        case .offline, .failed: nil
        }
    }

    private func refreshMacs(_ new: [SyncCenter.Mac]) {
        if new.map(\.id) == macs.map(\.id) {
            for (row, mac) in zip(macRows, new) {
                row.label.stringValue = mac.name
                row.notes.first?.stringValue = SyncText.seen(mac)
            }
        } else {
            macRows = new.enumerated().map { index, mac in
                let note = SettingsText.note(SyncText.seen(mac))
                var controls: [NSView] = []
                if !mac.isThisOne {
                    let button = ScribbleNSButton.flat("Remove…", identifier: "aere.settings.sync.remove.\(index)", target: self, action: #selector(removePressed(_:)))
                    button.setAccessibilityLabel("Remove \(mac.name)…")
                    controls = [button]
                }
                let row = SettingsRowView(rowID: "aere.settings.sync.mac.\(index)", label: mac.name, notes: [note], controls: controls)
                SettingsText.singleLine(row.label)
                return row
            }
            macsGroup.setBlocks(macRows)
        }
        macs = new
    }

    // MARK: Buttons

    @objc private func helpPressed() {
        guard let problem = center?.problem else { return }
        if problem == .otherAccount { return SyncSetup.shared.chooseAccount() }
        guard !AereLaunchOptions.current.isUITesting, let url = URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func removePressed(_ sender: NSButton) {
        guard let index = macRows.firstIndex(where: { $0.controls.contains { $0 === sender } }), macs.indices.contains(index) else { return }
        let mac = macs[index]
        ItemDeleteConfirm.ask("Remove \(mac.name)? It stops syncing and keeps everything it has. You can turn sync on there again.",
                              identifier: "aere.settings.sync.removeConfirm", deleteTitle: "Remove", at: sender) {
            SyncCenter.shared?.remove(mac: mac.id)
        }
    }

    private func deletePressed() {
        guard let button = rowSet.buttons["aere.settings.sync.deleteCopy"] else { return }
        ItemDeleteConfirm.ask("Delete Aere’s copy in iCloud? Sync turns off on all your Macs. Each of them keeps everything it has.",
                              identifier: "aere.settings.sync.deleteConfirm", deleteTitle: "Delete Copy", at: button) {
            SyncSetup.shared.deleteCloudCopy()
        }
    }
}
