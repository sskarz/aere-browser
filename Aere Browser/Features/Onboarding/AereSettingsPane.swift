//
//  AereSettingsPane.swift
//  Aere Browser
//
//  (M8) The Settings window (⌘,): the same choices onboarding's Customize step makes, read and written through
//  the same places — the search engine, "always reduce motion", (M12b) "ask where to save each download", (M12f) "offer to save and fill addresses" and (M13b) auto picture-in-picture and (M17 pass 2) matching the display's refresh rate in AereSettings, content blocking in the
//  Workspace — plus "Make Aere your default browser", "Import from Another Browser…" and "Replay
//  Onboarding". AppKit (wrapped for the SwiftUI Settings scene) so E2E tests can find and press everything.
//

import AppKit
import Foundation
import SwiftUI

final class AereSettingsPaneView: NSView {
    /// A toggle row's label: 13 pt medium ink.
    fileprivate static func rowLabel(_ text: String) -> NSTextField {
        ScribbleLabels.body(text, size: 13, swatch: .ink, weight: .medium)
    }

    /// Which settings a pane shows. `.all` is every setting on one page (the original pane; tests host it directly);
    /// the others are the Settings window's tabs, which together show each setting exactly once (docs/features/settings-tabs.md).
    enum Group: String, CaseIterable {
        case all, general, appearance, browsing, privacy

        var title: String {
            switch self {
            case .all: "Settings"
            case .general: "General"
            case .appearance: "Appearance"
            case .browsing: "Browsing"
            case .privacy: "Privacy & Security"
            }
        }
    }

    /// One line of a pane, top to bottom.
    private enum Row {
        case search
        case toggle(ScribbleToggle, NSTextField)
        case updateNote
        case gap(CGFloat)
        case resetSidebarWidth
        /// (2026-12-09) "Manage Extensions…" (the Extensions card: on / off, Remove).
        case manageExtensions
        case defaultBrowser
        case importReplay
        case version
        /// (Polish 2026-12-13) The plain line under "Use extra ad and tracker lists" (the lists' names live only here).
        case filterListsNote
        /// (2026-12-10) A row from `AereSettingsExtraRows`, by index into `extraViews`.
        case extra(Int)
    }

    /// The views of this page's `AereSettingsExtraRows` entries.
    private enum ExtraViews {
        case toggle(ScribbleToggle, NSTextField, AereSettingsExtraToggle)
        case buttons([ScribbleNSButton], [AereSettingsExtraButton])
        case note(NSTextField, @MainActor () -> String)
        case picker(NSTextField, ScribbleMenuButton, AereSettingsExtraPicker)
    }

    private var extraViews: [ExtraViews] = []

    let group: Group
    private let titleLabel = ScribbleLabels.title("Settings", size: 26)
    /// "Reset Sidebar Width": the same change as View ▸ Reset Sidebar Width (`AereSettings.setSidebarWidth(default)`).
    private(set) var resetSidebarWidthButton: ScribbleNSButton!
    private(set) var manageExtensionsButton: ScribbleNSButton!
    private let manageExtensionsNote = ScribbleLabels.body("Turn extensions on or off, or remove them.", size: 11.5)
    /// (Polish 2026-12-13) What the extra lists are, in one plain line (the list names only as a detail).
    let filterListsNote = ScribbleLabels.body(
        "Blocks more ads and trackers using well-known public lists, such as EasyList, kept up to date automatically.", size: 11.5)
    let searchPicker = ScribbleMenuButton(identifier: "aere.settings.searchEngine", title: "Google")
    private(set) var contentBlockingToggle: ScribbleToggle!
    /// (M9) "Use extra ad and tracker lists" (EasyList and EasyPrivacy; the names only in `filterListsNote`).
    private(set) var filterListsToggle: ScribbleToggle!
    private(set) var reduceMotionToggle: ScribbleToggle!
    /// (M12b) "Ask where to save each download".
    private(set) var askDownloadsToggle: ScribbleToggle!
    /// (M12e) "Allow websites to ask to send notifications".
    private(set) var notificationRequestsToggle: ScribbleToggle!
    /// (M12f) "Offer to save and fill addresses".
    private(set) var addressesToggle: ScribbleToggle!
    /// (M13a) Layout: the sidebar's side.
    private(set) var sidebarOnRightToggle: ScribbleToggle!
    private let sidebarOnRightLabel = AereSettingsPaneView.rowLabel("Show the sidebar on the right")
    /// (M13b) "Picture in picture when you leave a playing video".
    private(set) var autoPiPToggle: ScribbleToggle!
    /// (M17 pass 2) "Match the display's refresh rate (up to 120 Hz)".
    private(set) var refreshRateToggle: ScribbleToggle!
    /// "Show New Easel button in the sidebar".
    private(set) var showEaselButtonToggle: ScribbleToggle!
    private let showEaselButtonLabel = AereSettingsPaneView.rowLabel("Show New Sketchbook button in the sidebar")
    /// "Check for updates automatically" (Sparkle); disabled, with `autoUpdateNote` saying why, while the updater is inert.
    private(set) var autoUpdateToggle: ScribbleToggle!
    private let autoUpdateLabel = AereSettingsPaneView.rowLabel("Check for updates automatically")
    let autoUpdateNote = ScribbleLabels.body("", size: 12)
    /// "Download and install updates automatically" (Sparkle's `automaticallyDownloadsUpdates`; default from
    /// `SUAutomaticallyUpdate`, on): the update downloads in the background and installs when Aere quits.
    /// Enabled only while the updater is active and checks automatically.
    private(set) var autoInstallToggle: ScribbleToggle!
    private let autoInstallLabel = AereSettingsPaneView.rowLabel("Download and install updates automatically")
    /// "Version 1.0.0 (412)": CFBundleShortVersionString and CFBundleVersion of the running app (both flavors).
    let versionLabel = ScribbleLabels.body(AereSettingsPaneView.versionText(), size: 12, swatch: .inkSecondary)
    private(set) var defaultBrowserButton: ScribbleNSButton!
    private(set) var importButton: ScribbleNSButton!
    private(set) var replayButton: ScribbleNSButton!
    private let searchLabel = ScribbleLabels.body("Search with", size: 13, swatch: .inkSecondary, weight: .semibold)
    private let blockingLabel = AereSettingsPaneView.rowLabel("Block ads and trackers in every Space")
    private let motionLabel = AereSettingsPaneView.rowLabel("Always reduce motion")
    private let askDownloadsLabel = AereSettingsPaneView.rowLabel("Ask where to save each download")
    private let filterListsLabel = AereSettingsPaneView.rowLabel("Use extra ad and tracker lists")
    private let notificationRequestsLabel = AereSettingsPaneView.rowLabel("Allow websites to ask to send notifications")
    private let addressesLabel = AereSettingsPaneView.rowLabel("Offer to save and fill addresses")
    private let autoPiPLabel = AereSettingsPaneView.rowLabel("Keep a playing video in a floating window when you switch tabs")
    private let refreshRateLabel = AereSettingsPaneView.rowLabel("Smoother scrolling on 120 Hz displays")
    private let defaultNote = ScribbleLabels.body("macOS asks you to confirm.", size: 12)
    /// Which app this is, beside the title: "Dev build · <bundle id>" in the Dev build, hidden in Release.
    let buildLabel = ScribbleLabels.body(AereBuildIdentity.current.isDev
                                         ? "Dev build · \(AereBuildIdentity.current.bundleIdentifier)" : "",
                                         size: 11, swatch: .inkSecondary)
    private var observers: [NSObjectProtocol] = []

    static func versionText(_ info: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> String {
        let version = (info["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (info["CFBundleVersion"] as? String) ?? "?"
        return "Version \(version) (\(build))"
    }

    override convenience init(frame frameRect: NSRect) { self.init(frame: frameRect, group: .all) }

    init(frame frameRect: NSRect, group: Group) {
        self.group = group
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, group == .all ? "aere.settingsPane" : "aere.settings.page.\(group.rawValue)",
                                label: group.title)
        titleLabel.stringValue = group.title
        contentBlockingToggle = ScribbleToggle(identifier: "aere.settings.contentBlockingToggle",
                                               label: "Block ads and trackers", target: self, action: #selector(blockingToggled))
        reduceMotionToggle = ScribbleToggle(identifier: "aere.settings.reduceMotionToggle", label: "Always reduce motion",
                                            target: self, action: #selector(motionToggled))
        askDownloadsToggle = ScribbleToggle(identifier: "aere.settings.askDownloadLocationToggle",
                                            label: "Ask where to save each download", target: self,
                                            action: #selector(askDownloadsToggled))
        filterListsToggle = ScribbleToggle(identifier: "aere.settings.filterListsToggle", label: "Use extra ad and tracker lists",
                                           target: self, action: #selector(filterListsToggled))
        notificationRequestsToggle = ScribbleToggle(identifier: "aere.settings.notificationRequestsToggle",
                                                    label: "Allow websites to ask to send notifications", target: self,
                                                    action: #selector(notificationRequestsToggled))
        addressesToggle = ScribbleToggle(identifier: "aere.settings.addressesToggle",
                                         label: "Offer to save and fill addresses", target: self,
                                         action: #selector(addressesToggled))
        sidebarOnRightToggle = ScribbleToggle(identifier: "aere.settings.sidebarOnRightToggle",
                                              label: "Show the sidebar on the right", target: self,
                                              action: #selector(sidebarOnRightToggled))
        autoPiPToggle = ScribbleToggle(identifier: "aere.settings.autoPiPToggle",
                                       label: "Picture in picture when you leave a playing video",
                                       target: self, action: #selector(autoPiPToggled))
        refreshRateToggle = ScribbleToggle(identifier: "aere.settings.refreshRateToggle",
                                           label: "Match the display's refresh rate (up to 120 Hz)", target: self,
                                           action: #selector(refreshRateToggled))
        showEaselButtonToggle = ScribbleToggle(identifier: "aere.settings.showEaselButtonToggle",
                                               label: "Show New Sketchbook button in the sidebar", target: self,
                                               action: #selector(showEaselButtonToggled))
        autoUpdateToggle = ScribbleToggle(identifier: "aere.settings.autoUpdateToggle",
                                          label: "Check for updates automatically", target: self,
                                          action: #selector(autoUpdateToggled))
        autoInstallToggle = ScribbleToggle(identifier: "aere.settings.autoInstallToggle",
                                           label: "Download and install updates automatically", target: self,
                                           action: #selector(autoInstallToggled))
        ScribbleLabels.identify(autoUpdateNote, "aere.settings.autoUpdateNote")
        ScribbleLabels.identify(versionLabel, "aere.settings.versionLabel")
        defaultBrowserButton = ScribbleNSButton.make("Make \(AereBuildIdentity.current.shortName) Your Default Browser",
                                                     identifier: "aere.settings.defaultBrowserButton",
                                                     target: self, action: #selector(makeDefault))
        importButton = ScribbleNSButton.make("Import from Another Browser…", identifier: "aere.settings.importButton",
                                             target: self, action: #selector(importData))
        replayButton = ScribbleNSButton.make("Replay Onboarding", identifier: "aere.settings.replayOnboardingButton",
                                             target: self, action: #selector(replay))
        ScribbleLabels.identify(defaultNote, "aere.settings.defaultBrowserNote")
        ScribbleLabels.identify(buildLabel, "aere.settings.buildLabel")
        buildLabel.isHidden = !AereBuildIdentity.current.isDev
        searchPicker.menuProvider = { [weak self] in self?.searchMenu() ?? NSMenu() }
        resetSidebarWidthButton = ScribbleNSButton.make("Reset Sidebar Width", identifier: "aere.settings.resetSidebarWidthButton",
                                                        target: self, action: #selector(resetSidebarWidth))
        manageExtensionsButton = ScribbleNSButton.make("Manage Extensions…", identifier: "aere.settings.manageExtensionsButton",
                                                       target: self, action: #selector(manageExtensions))
        ScribbleLabels.identify(manageExtensionsNote, "aere.settings.manageExtensionsNote")
        ScribbleLabels.identify(filterListsNote, "aere.settings.filterListsNote")
        if group != .all {
            for entry in AereSettingsExtraRows.rows(for: group) {
                switch entry {
                case let .toggle(spec):
                    let toggle = ScribbleToggle(identifier: spec.identifier, label: spec.label, target: self,
                                                action: #selector(extraToggled(_:)))
                    extraViews.append(.toggle(toggle, AereSettingsPaneView.rowLabel(spec.label), spec))
                case let .buttons(_, specs):
                    let buttons = specs.map {
                        ScribbleNSButton.make($0.title, identifier: $0.identifier, target: self,
                                              action: #selector(extraButtonPressed(_:)))
                    }
                    extraViews.append(.buttons(buttons, specs))
                case let .note(_, identifier, text):
                    let label = ScribbleLabels.body("", size: 12)
                    ScribbleLabels.identify(label, identifier)
                    extraViews.append(.note(label, text))
                case let .picker(spec):
                    let button = ScribbleMenuButton(identifier: spec.identifier, title: "")
                    button.button.setAccessibilityLabel(spec.label)
                    button.menuProvider = { [weak self] in self?.extraPickerMenu(spec) ?? NSMenu() }
                    extraViews.append(.picker(AereSettingsPaneView.rowLabel(spec.label), button, spec))
                }
            }
        }
        addSubview(titleLabel)
        for row in rows {
            switch row {
            case .search: [searchLabel, searchPicker].forEach(addSubview)
            case let .toggle(toggle, label): [toggle, label].forEach(addSubview)
            case .updateNote: addSubview(autoUpdateNote)
            case .gap: break
            case .resetSidebarWidth: addSubview(resetSidebarWidthButton)
            case .manageExtensions: [manageExtensionsButton, manageExtensionsNote].forEach(addSubview)
            case .defaultBrowser: [defaultBrowserButton, defaultNote].forEach(addSubview)
            case .importReplay: [importButton, replayButton].forEach(addSubview)
            case .version: addSubview(versionLabel)
            case .filterListsNote: addSubview(filterListsNote)
            case let .extra(index):
                switch extraViews[index] {
                case let .toggle(toggle, label, _): [toggle, label].forEach(addSubview)
                case let .buttons(buttons, _): buttons.forEach(addSubview)
                case let .note(label, _): addSubview(label)
                case let .picker(label, button, _): [label, button].forEach(addSubview)
                }
            }
        }
        if group == .all || group == .general { addSubview(buildLabel) }
        observers.append(NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        MainActor.assumeIsolated {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 480, height: Self.height) }
    /// The height of the one-page pane (`.all`); a tab's page is `height(for:)`.
    static let height: CGFloat = 474 + 36 + 36 + 36 + 36 + 36 + 36 + 22 + 30 + 46  // rows of toggles, the notes, the buttons

    /// The rows of this pane's group, top to bottom. `.all` keeps the original order.
    private var rows: [Row] {
        let blocking = Row.toggle(contentBlockingToggle, blockingLabel), filters = Row.toggle(filterListsToggle, filterListsLabel)
        let motion = Row.toggle(reduceMotionToggle, motionLabel), ask = Row.toggle(askDownloadsToggle, askDownloadsLabel)
        let notifications = Row.toggle(notificationRequestsToggle, notificationRequestsLabel)
        let addresses = Row.toggle(addressesToggle, addressesLabel), side = Row.toggle(sidebarOnRightToggle, sidebarOnRightLabel)
        let pip = Row.toggle(autoPiPToggle, autoPiPLabel), rate = Row.toggle(refreshRateToggle, refreshRateLabel)
        let easel = Row.toggle(showEaselButtonToggle, showEaselButtonLabel)
        let update = Row.toggle(autoUpdateToggle, autoUpdateLabel)
        let install = Row.toggle(autoInstallToggle, autoInstallLabel)
        let extras: [Row] = extraViews.isEmpty ? [] : [.gap(8)] + extraViews.indices.map { Row.extra($0) }
        return baseRows(blocking: blocking, filters: filters, motion: motion, ask: ask, notifications: notifications,
                        addresses: addresses, side: side, pip: pip, rate: rate, easel: easel, update: update,
                        install: install) + extras
    }

    private func baseRows(blocking: Row, filters: Row, motion: Row, ask: Row, notifications: Row, addresses: Row,
                          side: Row, pip: Row, rate: Row, easel: Row, update: Row, install: Row) -> [Row] {
        switch group {
        case .all:
            return [.search, blocking, filters, motion, ask, notifications, addresses, side, pip, rate, easel, update,
                    install, .updateNote, .gap(8), .defaultBrowser, .importReplay, .resetSidebarWidth, .version]
        case .general: return [.search, .gap(4), .defaultBrowser, .importReplay, update, install, .updateNote, .gap(4), .version]
        case .appearance: return [side, easel, motion, .gap(8), .resetSidebarWidth]
        case .browsing: return [rate, pip, ask, .gap(8), .manageExtensions]
        case .privacy: return [blocking, filters, .filterListsNote, notifications, addresses]
        }
    }

    private static var pageHeights: [Group: CGFloat] = [:]

    /// How tall a pane of `group` is at the Settings window's width (measured once from a real layout, with room
    /// kept for the updater note).
    static func height(for group: Group) -> CGFloat {
        if group == .all { return height }
        if let known = pageHeights[group] { return known }
        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: 1000), group: group)
        let value = ceil(pane.plan(applying: false, reservingNote: true)) + 24
        pageHeights[group] = value
        return value
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    /// Reads the current values (they may have changed in onboarding or another window).
    func refresh() {
        let settings = AereSettings.shared
        searchPicker.title = "\(settings.searchEngine.displayName)  ▾"
        searchPicker.button.setAccessibilityValue(settings.searchEngine.rawValue)
        reduceMotionToggle.isOn = settings.alwaysReduceMotion
        askDownloadsToggle.isOn = settings.askWhereToSaveDownloads
        notificationRequestsToggle.isOn = settings.allowsNotificationRequests
        addressesToggle.isOn = settings.offersAddresses
        sidebarOnRightToggle.isOn = settings.sidebarOnRight
        autoPiPToggle.isOn = settings.autoPictureInPicture
        refreshRateToggle.isOn = settings.matchDisplayRefreshRate
        showEaselButtonToggle.isOn = settings.showsEaselButton
        resetSidebarWidthButton.isEnabled = settings.sidebarWidth != SidebarWidth.default
        let updater = AereAppController.shared.updater
        autoUpdateToggle.isEnabled = updater.isActive
        autoUpdateToggle.isOn = updater.automaticallyChecksForUpdates
        autoInstallToggle.isEnabled = updater.isActive && updater.automaticallyChecksForUpdates
        autoInstallToggle.isOn = updater.automaticallyDownloadsUpdates
        autoUpdateNote.stringValue = updater.status.reason ?? ""
        autoUpdateNote.isHidden = updater.isActive
        if let workspace = AereAppController.shared.workspace, let blocking = workspace.contentBlocking {
            contentBlockingToggle.isEnabled = true
            contentBlockingToggle.isOn = workspace.spaces.allSatisfy { blocking.isEnabled(inSpace: $0.id) }
            filterListsToggle.isEnabled = true
            filterListsToggle.isOn = blocking.filterListsEnabled
        } else {
            contentBlockingToggle.isEnabled = false
            filterListsToggle.isEnabled = false
        }
        for views in extraViews {
            switch views {
            case let .toggle(toggle, _, spec):
                toggle.isOn = spec.isOn()
                toggle.isEnabled = spec.isEnabled()
            case .buttons: break
            case let .note(label, text): label.stringValue = text()
            case let .picker(_, button, spec):
                let selected = spec.selected()
                button.title = "\(spec.choices.first { $0.id == selected }?.title ?? selected)  ▾"
                button.button.setAccessibilityValue(selected)
            }
        }
        needsLayout = true
    }

    @objc private func extraToggled(_ sender: ScribbleToggle) {
        for case let .toggle(toggle, _, spec) in extraViews where toggle === sender { spec.set(toggle.isOn) }
        refresh()
    }

    @objc private func extraButtonPressed(_ sender: ScribbleNSButton) {
        for case let .buttons(buttons, specs) in extraViews {
            if let index = buttons.firstIndex(where: { $0 === sender }) { specs[index].action() }
        }
        refresh()
    }

    /// (2026-12-13) The menu of an extra picker row: its choices, the selected one checked.
    private func extraPickerMenu(_ spec: AereSettingsExtraPicker) -> NSMenu {
        let menu = NSMenu()
        let selected = spec.selected()
        for choice in spec.choices {
            let item = ClosureMenuItem(title: choice.title, identifier: "\(spec.identifier).\(choice.id)") { [weak self] in
                spec.set(choice.id)
                self?.refresh()
            }
            item.state = choice.id == selected ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    private func searchMenu() -> NSMenu {
        let menu = NSMenu()
        for engine in SearchEngine.allCases {
            let item = NSMenuItem(title: engine.displayName, action: #selector(engineChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = engine.rawValue
            item.identifier = NSUserInterfaceItemIdentifier("aere.settings.searchEngine.\(engine.rawValue)")
            item.state = engine == AereSettings.shared.searchEngine ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func engineChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let engine = SearchEngine(rawValue: raw) else { return }
        AereSettings.shared.setSearchEngine(engine)
    }

    @objc private func blockingToggled() {
        guard let workspace = AereAppController.shared.workspace, let blocking = workspace.contentBlocking else { return }
        blocking.setEnabledEverywhere(contentBlockingToggle.isOn, spaces: workspace.spaces.map(\.id))
        refresh()
    }

    @objc private func motionToggled() { AereSettings.shared.setAlwaysReduceMotion(reduceMotionToggle.isOn) }
    @objc private func askDownloadsToggled() { AereSettings.shared.setAskWhereToSaveDownloads(askDownloadsToggle.isOn) }
    @objc private func notificationRequestsToggled() {
        AereSettings.shared.setAllowsNotificationRequests(notificationRequestsToggle.isOn)
    }

    @objc private func addressesToggled() { AereSettings.shared.setOffersAddresses(addressesToggle.isOn) }
    @objc private func sidebarOnRightToggled() { AereSettings.shared.setSidebarOnRight(sidebarOnRightToggle.isOn) }
    @objc private func autoPiPToggled() { AereSettings.shared.setAutoPictureInPicture(autoPiPToggle.isOn) }
    @objc private func showEaselButtonToggled() { AereSettings.shared.setShowsEaselButton(showEaselButtonToggle.isOn) }
    @objc private func refreshRateToggled() { AereSettings.shared.setMatchDisplayRefreshRate(refreshRateToggle.isOn) }

    @objc private func autoUpdateToggled() {
        AereAppController.shared.updater.automaticallyChecksForUpdates = autoUpdateToggle.isOn
        refresh()
    }

    @objc private func autoInstallToggled() {
        AereAppController.shared.updater.automaticallyDownloadsUpdates = autoInstallToggle.isOn
        refresh()
    }

    @objc private func filterListsToggled() {
        AereAppController.shared.workspace?.contentBlocking?.setFilterListsEnabled(filterListsToggle.isOn)
        refresh()
    }

    @objc private func makeDefault() {
        AereAppController.shared.requestDefaultBrowser()
        defaultNote.stringValue = AereBuildIdentity.current.isDev
            ? "Asked macOS to make Aere Browser Dev the default. Confirm in its dialog."
            : "Asked macOS to make Aere your default browser. Confirm in its dialog."
        needsLayout = true
    }

    @objc private func resetSidebarWidth() {
        AereSettings.shared.setSidebarWidth(SidebarWidth.default)
        refresh()
    }

    @objc private func manageExtensions() { AereAppController.shared.showExtensionsManager() }

    @objc private func importData() { AereAppController.shared.presentOnboarding(replay: true, startAt: .importData) }
    @objc private func replay() { AereAppController.shared.presentOnboarding(replay: true) }

    override func layout() {
        super.layout()
        _ = plan(applying: true, reservingNote: false)
    }

    /// Places every row (when `applying`) and returns the y below the last one.
    private func plan(applying: Bool, reservingNote: Bool) -> CGFloat {
        let x: CGFloat = 28
        var y: CGFloat = 24
        func put(_ view: NSView, _ frame: NSRect) { if applying { view.frame = frame } }
        let titleSize = titleLabel.fittingSize
        put(titleLabel, NSRect(x: x, y: y, width: bounds.width - 2 * x, height: titleSize.height))
        if applying, !buildLabel.isHidden, buildLabel.superview != nil {
            titleLabel.frame.size.width = titleLabel.fittingSize.width + 2
            let size = buildLabel.fittingSize
            let width = min(size.width + 2, bounds.width - 2 * x - titleLabel.frame.width - 12)
            buildLabel.frame = NSRect(x: bounds.width - x - width, y: titleLabel.frame.midY - size.height / 2,
                                      width: width, height: size.height)
        }
        y += titleSize.height + 20
        for row in rows {
            switch row {
            case .search:
                let labelHeight = searchLabel.fittingSize.height
                put(searchLabel, NSRect(x: x, y: y + (34 - labelHeight) / 2, width: 100, height: labelHeight))
                put(searchPicker, NSRect(x: x + 104, y: y, width: max(150, searchPicker.intrinsicContentSize.width + 8), height: 34))
                y += 34 + 18
            case let .toggle(toggle, label):
                put(toggle, NSRect(x: x - 3, y: y, width: 24, height: 24))
                let height = label.fittingSize.height
                put(label, NSRect(x: x + 28, y: y + (24 - height) / 2, width: bounds.width - x - 56, height: height))
                y += 24 + 12
            case .updateNote:
                if !autoUpdateNote.isHidden || reservingNote {
                    y -= 6
                    let height = max(autoUpdateNote.fittingSize.height, reservingNote ? 16 : 0)
                    put(autoUpdateNote, NSRect(x: x + 28, y: y, width: bounds.width - x - 56, height: height))
                    y += height + 8
                }
            case let .gap(height): y += height
            case .resetSidebarWidth:
                put(resetSidebarWidthButton, NSRect(x: x, y: y, width: resetSidebarWidthButton.intrinsicContentSize.width + 6, height: 34))
                y += 34 + 14
            case .manageExtensions:
                put(manageExtensionsButton, NSRect(x: x, y: y, width: manageExtensionsButton.intrinsicContentSize.width + 6, height: 34))
                y += 34 + 4
                put(manageExtensionsNote, NSRect(x: x + 2, y: y, width: bounds.width - 2 * x,
                                                 height: manageExtensionsNote.fittingSize.height))
                y += max(manageExtensionsNote.fittingSize.height, 16) + 14
            case .defaultBrowser:
                put(defaultBrowserButton, NSRect(x: x, y: y, width: defaultBrowserButton.intrinsicContentSize.width + 6, height: 34))
                y += 34 + 4
                put(defaultNote, NSRect(x: x + 2, y: y, width: bounds.width - 2 * x, height: defaultNote.fittingSize.height))
                y += max(defaultNote.fittingSize.height, 16) + 18
            case .importReplay:
                put(importButton, NSRect(x: x, y: y, width: importButton.intrinsicContentSize.width + 6, height: 34))
                put(replayButton, NSRect(x: importButton.frame.maxX + 12, y: y, width: replayButton.intrinsicContentSize.width + 6,
                                         height: 34))
                y += 34 + 14
            case .filterListsNote:
                y -= 6
                let height = max(filterListsNote.fittingSize.height, 16)
                put(filterListsNote, NSRect(x: x + 28, y: y, width: bounds.width - x - 56, height: height))
                y += height + 10
            case .version:
                put(versionLabel, NSRect(x: x + 2, y: y, width: bounds.width - 2 * x, height: versionLabel.fittingSize.height))
                y += versionLabel.fittingSize.height
            case let .extra(index):
                switch extraViews[index] {
                case let .toggle(toggle, label, _):
                    put(toggle, NSRect(x: x - 3, y: y, width: 24, height: 24))
                    let height = label.fittingSize.height
                    put(label, NSRect(x: x + 28, y: y + (24 - height) / 2, width: bounds.width - x - 56, height: height))
                    y += 24 + 12
                case let .buttons(buttons, _):
                    var bx = x
                    for button in buttons {
                        put(button, NSRect(x: bx, y: y, width: button.intrinsicContentSize.width + 6, height: 34))
                        bx = button.frame.maxX + 12
                    }
                    y += 34 + 14
                case let .picker(label, button, _):
                    let labelWidth = max(0, min(label.fittingSize.width + 4, bounds.width - 2 * x - 160))
                    let labelHeight = label.fittingSize.height
                    put(label, NSRect(x: x, y: y + (34 - labelHeight) / 2, width: labelWidth, height: labelHeight))
                    put(button, NSRect(x: x + labelWidth + 10, y: y, width: max(130, button.intrinsicContentSize.width + 8), height: 34))
                    y += 34 + 14
                case let .note(label, _):
                    guard !label.stringValue.isEmpty || reservingNote else { break }
                    let height = max(label.fittingSize.height, 16)
                    put(label, NSRect(x: x + 2, y: y - 6, width: bounds.width - 2 * x, height: height))
                    y += height + 8
                }
            }
        }
        return y
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleTexture.fillPaper(ctx, rect: bounds, dark: AereTheme.Swatch.isDark(effectiveAppearance),
                                  scale: window?.backingScaleFactor ?? 2)
    }
}
