//
//  AgentsSitesSection.swift
//  Aere Browser
//
//  (M18 Phase 4, settings-ui) Settings ▸ Agents ▸ "Sites": the folder grants (an origin an agent may read, or read and
//  act on, until an expiry). Reads and edits through `AgentServices.shared.grantEditor`; with none the section says so and
//  shows nothing else. A refused edit (`AgentError`) shows its message in `grantAddProblem`.
//
//    `aere.settings.agents.sites`                 the section
//    `aere.settings.agents.sitesUnavailable`      note while there is no source
//    `aere.settings.agents.sitesEmpty`            note while there are no grants
//    `aere.settings.agents.grant.<n>`             the origin of row n (accessibility value = the origin); (2026-12-12) the
//                                                 reserved history key (`AgentOrigin.historyKey(profileID:)`, the `history` tool's "Always
//                                                 allow") reads "Your history" (value too) and has no level menu
//    `aere.settings.agents.grantLevel.<n>`        menu: items `….read` / `….act`
//    `aere.settings.agents.grantExpiry.<n>`       menu: items `….never` / `….day` / `….week` / `….month`
//    `aere.settings.agents.grantRemove.<n>`       "Remove…"; (Managing things) the shared question `aere.settings.agents.grantRemoveAsk`,
//                                                 also from the row's right-click menu and ⌫
//    `aere.settings.agents.grantAddField` / `grantAddLevel` (items `….read` / `….act`) / `grantAdd` / `grantAddProblem`
//                                                 the user typing an origin is a grant (never an agent's call)
//

import AppKit
import Foundation

final class AgentsSitesSection: AgentsSectionView, NSTextFieldDelegate {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    enum Expiry: String, CaseIterable {
        case never, day, week, month
        var title: String {
            switch self { case .never: "No expiry"; case .day: "1 day"; case .week: "1 week"; case .month: "30 days" }
        }
        func date(from now: Date) -> Date? {
            switch self {
            case .never: nil
            case .day: now.addingTimeInterval(86_400)
            case .week: now.addingTimeInterval(7 * 86_400)
            case .month: now.addingTimeInterval(30 * 86_400)
            }
        }
    }

    private final class Row {
        let grant: AgentStoredGrant
        let view: KeyedItemView
        let origin: AgentsValueLabel
        let level: ScribbleMenuButton
        let expiry: ScribbleMenuButton
        let remove: ScribbleNSButton
        init(grant: AgentStoredGrant, view: KeyedItemView, origin: AgentsValueLabel, level: ScribbleMenuButton, expiry: ScribbleMenuButton,
             remove: ScribbleNSButton) {
            self.grant = grant; self.view = view; self.origin = origin; self.level = level; self.expiry = expiry; self.remove = remove
        }
        var views: [NSView] { [origin, level, expiry, remove] }
    }

    private var rows: [Row] = []
    private let keyed = KeyedItemList(markIdentifier: "aere.settings.agents.grantFocusMark")
    private(set) var grants: [AgentStoredGrant] = []
    /// (Agents redesign, PR 1) Told the number of sites (not counting the reserved history key) after each render,
    /// nil until the list has loaded: the page's "Browse with Aere" row shows it.
    var onSitesCounted: ((Int?) -> Void)?
    /// The number of sites shown in "Browse with Aere" (nil until loaded).
    var siteCount: Int? { hasLoaded ? grants.filter { !AgentOrigin.isReserved($0.origin) }.count : nil }
    private var hasLoaded = false
    private var loadedAt: Date?
    private var generation = 0
    /// Rows drawn at most (a source with tens of thousands of grants must not build tens of thousands of views).
    static let maxRows = 200
    let unavailableLabel = ScribbleLabels.body("Site grants aren't available in this build.", size: 12, swatch: .settingsInkSecondary)
    let emptyLabel = ScribbleLabels.body("No sites yet. An agent asks first; you can also add one here.", size: 12, swatch: .settingsInkSecondary)
    let moreLabel = ScribbleLabels.body("", size: 12, swatch: .settingsInkSecondary)
    let addField = ScribbleFieldBox(identifier: "aere.settings.agents.grantAddField", placeholder: "example.com")
    let addLevel = ScribbleMenuButton.popUp(identifier: "aere.settings.agents.grantAddLevel", title: "Read",
                                            label: "What agents may do on it")
    let addButton: ScribbleNSButton
    let addProblem = ScribbleBanner(identifier: "aere.settings.agents.grantAddProblem")
    private var addLevelValue: AgentGrantLevel = .read
    private var source: (any AgentGrantEditing)? { AgentServices.shared.grantEditor }

    init() {
        addButton = ScribbleNSButton.flat("Add", identifier: "aere.settings.agents.grantAdd", target: nil, action: nil)
        super.init(title: "Sites agents can use", identifier: "aere.settings.agents.sites")
        addButton.target = self
        addButton.action = #selector(addPressed)
        ScribbleLabels.identify(unavailableLabel, "aere.settings.agents.sitesUnavailable")
        ScribbleLabels.identify(emptyLabel, "aere.settings.agents.sitesEmpty")
        AgentsLayout.wrap(unavailableLabel)
        AgentsLayout.wrap(emptyLabel)
        AgentsLayout.wrap(moreLabel)
        ScribbleLabels.identify(moreLabel, "aere.settings.agents.sitesMore")
        moreLabel.isHidden = true
        addField.field.delegate = self
        addLevel.menuProvider = { [weak self] in self?.levelMenu(prefix: "aere.settings.agents.grantAddLevel", current: self?.addLevelValue ?? .read) {
            self?.addLevelValue = $0
            self?.addLevel.title = $0 == .read ? "Read" : "Read and act"
        } ?? NSMenu() }
        [unavailableLabel, emptyLabel, moreLabel, addField, addLevel, addButton, addProblem].forEach(addSubview)
        render()
    }


    // MARK: Loading

    override func refresh() {
        guard agentsOn, window != nil, source != nil else { render(); return }
        if hasLoaded, let loadedAt, Date().timeIntervalSince(loadedAt) < AgentsLayout.staleAfter { return }
        reload()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    func reload() {
        guard agentsOn, let source else { render(); return }
        generation += 1
        let mine = generation
        Task { [weak self] in
            // Switched off before this began: nothing is read while off, and it is read again when they are switched back on.
            guard self?.agentsOn == true else { self?.loadedAt = nil; return }
            let list = await source.storedGrants(profileID: nil)
            guard let self, self.generation == mine, self.agentsOn else { return }
            self.grants = list.sorted { ($0.origin, $0.createdAt) < ($1.origin, $1.createdAt) }
            self.hasLoaded = true
            self.loadedAt = Date()
            self.render()
        }
    }

    // MARK: Menus

    private func levelMenu(prefix: String, current: AgentGrantLevel, choose: @escaping (AgentGrantLevel) -> Void) -> NSMenu {
        let menu = NSMenu()
        for (level, key, title) in [(AgentGrantLevel.read, "read", "Read"), (.act, "act", "Read and act")] {
            let item = ClosureMenuItem(title: title, identifier: "\(prefix).\(key)") { choose(level) }
            item.state = level == current ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    private func expiryMenu(prefix: String, choose: @escaping (Expiry) -> Void) -> NSMenu {
        let menu = NSMenu()
        for expiry in Expiry.allCases {
            let item = ClosureMenuItem(title: expiry.title, identifier: "\(prefix).\(expiry.rawValue)") { choose(expiry) }
            menu.addItem(item)
        }
        return menu
    }

    private static func expiryTitle(_ date: Date?) -> String {
        guard let date else { return "No expiry" }
        if date <= Date() { return "Expired" }
        return "Until " + date.formatted(date: .abbreviated, time: .omitted)
    }

    // MARK: Rows

    private func render() {
        let available = source != nil
        unavailableLabel.isHidden = available
        for view in [addField, addLevel, addButton] as [NSView] { view.isHidden = !available }
        emptyLabel.isHidden = !(available && hasLoaded && grants.isEmpty)
        moreLabel.stringValue = grants.count > Self.maxRows ? "\(grants.count - Self.maxRows) more sites aren't shown." : ""
        moreLabel.isHidden = moreLabel.stringValue.isEmpty
        keyed.update {
            rows.forEach { $0.view.removeFromSuperview() }
            rows = []
            if available { makeRows() }
            return rows.map(\.view)
        }
        AgentsLayout.setControls(in: self, enabled: agentsOn)
        onSitesCounted?(siteCount)
        relayout()
    }

    private func makeRows() {
        for (index, grant) in grants.prefix(Self.maxRows).enumerated() {
            let shown = AgentOrigin.isReserved(grant.origin) ? Self.reservedTitle(grant.origin) : grant.origin
            let origin = AgentsLayout.valueLabel(shown, size: 13, swatch: .ink, weight: .medium)
            AgentsLayout.expose(origin, "aere.settings.agents.grant.\(index)", value: shown)
            let level = ScribbleMenuButton.popUp(identifier: "aere.settings.agents.grantLevel.\(index)",
                                           title: grant.level == .read ? "Read" : "Read and act", label: "What agents may do on \(shown)")
            level.menuProvider = { [weak self] in
                self?.levelMenu(prefix: "aere.settings.agents.grantLevel.\(index)", current: grant.level) { new in
                    self?.edit(grant, level: new, expiresAt: grant.expiresAt)
                } ?? NSMenu()
            }
            let expiry = ScribbleMenuButton.popUp(identifier: "aere.settings.agents.grantExpiry.\(index)", title: Self.expiryTitle(grant.expiresAt),
                                                  label: "How long agents may use \(shown)")
            expiry.menuProvider = { [weak self] in
                self?.expiryMenu(prefix: "aere.settings.agents.grantExpiry.\(index)") { choice in
                    self?.edit(grant, level: grant.level, expiresAt: choice.date(from: Date()))
                } ?? NSMenu()
            }
            // History is only ever read: no Read / Read and act choice.
            level.isHidden = AgentOrigin.isReserved(grant.origin)
            let remove = ScribbleNSButton.flat("Remove…", identifier: "aere.settings.agents.grantRemove.\(index)", target: self,
                                               action: #selector(removePressed(_:)))
            remove.tag = index
            remove.setAccessibilityLabel("Remove \(shown)")
            let view = KeyedItemView(itemID: Self.rowID(grant))
            ScribbleLabels.identify(view, "aere.settings.agents.grantRow.\(index)", label: shown)
            view.onDelete = { [weak self] in self?.askRemove(grant) }
            // It has no name to change: Return shows the choice of what agents may do there.
            view.onOpen = { [weak level, weak expiry] in
                (level?.isHidden == false ? level : expiry)?.button.performClick(nil)
            }
            view.itemMenu = { [weak self] in self?.rowMenu(grant) ?? ItemMenu() }
            let row = Row(grant: grant, view: view, origin: origin, level: level, expiry: expiry, remove: remove)
            row.views.forEach(view.addSubview)
            addSubview(view)
            rows.append(row)
        }
    }

    private static func rowID(_ grant: AgentStoredGrant) -> String { "\(grant.profileID.uuidString) \(grant.origin)" }

    private func rowMenu(_ grant: AgentStoredGrant) -> ItemMenu {
        guard agentsOn else { return ItemMenu() }
        var menu = ItemMenu()
        if !AgentOrigin.isReserved(grant.origin) {
            menu.own.append(.submenu(title: "Agents May", identifier: "aere.menu.agentSite.level",
                                     levelMenu(prefix: "aere.menu.agentSite.level", current: grant.level) { [weak self] in
                self?.edit(grant, level: $0, expiresAt: grant.expiresAt)
            }))
        }
        menu.own.append(.submenu(title: "For How Long", identifier: "aere.menu.agentSite.expiry", expiryMenu(prefix: "aere.menu.agentSite.expiry") { [weak self] in
            self?.edit(grant, level: grant.level, expiresAt: $0.date(from: Date()))
        }))
        menu.delete = [.init("Remove…", "aere.menu.agentSite.remove") { [weak self] in self?.askRemove(grant) }]
        return menu
    }

    private func edit(_ grant: AgentStoredGrant, level: AgentGrantLevel, expiresAt: Date?) {
        guard agentsOn, let source else { return }
        var changed = grant
        changed.level = level
        changed.expiresAt = expiresAt
        Task { [weak self] in
            do { try await source.setStoredGrant(changed) } catch { self?.showRefusal(error) }
            self?.reload()
        }
    }

    @objc private func removePressed(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        askRemove(rows[sender.tag].grant)
    }

    private func askRemove(_ grant: AgentStoredGrant) {
        guard agentsOn, let row = rows.first(where: { Self.rowID($0.grant) == Self.rowID(grant) }) else { return }
        ItemDeleteConfirm.ask("Remove \(row.origin.stringValue)? Agents have to ask you before they use it again.",
                              identifier: "aere.settings.agents.grantRemoveAsk", deleteTitle: "Remove", at: row.remove) { [weak self] in
            guard let self, self.agentsOn, let source = self.source else { return }
            Task { [weak self] in
                await source.removeStoredGrant(origin: grant.origin, profileID: grant.profileID)
                self?.reload()
            }
        }
    }

    @objc private func addPressed() {
        guard agentsOn, let source else { return }
        guard let origin = AgentSettingsOrigin.normalize(addField.field.stringValue) else {
            addProblem.message = "Type a site like example.com or https://example.com."
            relayout()
            return
        }
        addProblem.message = nil
        addField.field.stringValue = ""
        guard let profileID = addProfileID() else {
            addProblem.message = "There is no profile to add the site to yet."
            relayout()
            return
        }
        let grant = AgentStoredGrant(profileID: profileID, origin: origin, level: addLevelValue, createdAt: Date(), expiresAt: nil)
        Task { [weak self] in
            do { try await source.setStoredGrant(grant) } catch { self?.showRefusal(error) }
            self?.reload()
        }
        relayout()
    }

    /// (Review) "Your history" / "Your page on host", with the profile's name when the person has more than one.
    private static func reservedTitle(_ key: String) -> String {
        let shown = AgentOrigin.display(key)
        guard let workspace = AereAppController.shared.workspace, let id = AgentOrigin.profileID(ofKey: key) else { return shown }
        let people = workspace.profiles.filter { !$0.isIncognito && $0.id != workspace.agentProfileID }
        guard people.count > 1, let name = people.first(where: { $0.id == id })?.name else { return shown }
        return shown + " (" + name + ")"
    }

    /// Typed sites go to the hidden Agent profile (where agents work), else the first profile.
    private func addProfileID() -> UUID? {
        let workspace = AereAppController.shared.workspace
        return workspace?.agentProfileID ?? workspace?.profiles.first?.id ?? grants.first?.profileID
    }

    /// The store refused an edit: its own message, inline (an origin that isn't a web origin, a hard-blocked site).
    private func showRefusal(_ error: Error) {
        let text = (error as? AgentError).map { $0.description } ?? error.localizedDescription
        addProblem.message = AgentsAuditSection.oneLine(text)
        relayout()
    }

    func controlTextDidChange(_ obj: Notification) {
        if addProblem.message != nil { addProblem.message = nil; relayout() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
        addPressed()
        return true
    }

    // MARK: Layout

    override func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 0
        y += headerBlock(width: width, apply: apply)
        if source == nil {
            let height = AgentsLayout.height(of: unavailableLabel, width: width)
            if apply { unavailableLabel.frame = NSRect(x: 0, y: y, width: width, height: height) }
            return y + height
        }
        if !emptyLabel.isHidden {
            let height = AgentsLayout.height(of: emptyLabel, width: width)
            if apply { emptyLabel.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height + 8
        }
        for row in rows {
            let remove = row.remove.intrinsicContentSize
            let expiry = row.expiry.intrinsicContentSize
            let level = row.level.intrinsicContentSize
            if apply {
                row.remove.frame = NSRect(x: width - remove.width, y: y, width: remove.width, height: remove.height)
                row.expiry.frame = NSRect(x: row.remove.frame.minX - 8 - expiry.width, y: y, width: expiry.width, height: expiry.height)
                row.level.frame = NSRect(x: row.expiry.frame.minX - 8 - level.width, y: y, width: level.width, height: level.height)
                let height = ceil(row.origin.fittingSize.height)
                row.origin.frame = NSRect(x: 0, y: y + (remove.height - height) / 2, width: max(40, row.level.frame.minX - 8), height: height)
                row.view.cover(NSRect(x: 0, y: y, width: width, height: remove.height))
            }
            y += remove.height + 6
        }
        if !moreLabel.isHidden {
            let height = AgentsLayout.height(of: moreLabel, width: width)
            if apply { moreLabel.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height + 6
        }
        // Add row: field | level | Add
        let add = addButton.intrinsicContentSize
        let level = addLevel.intrinsicContentSize
        if apply {
            addButton.frame = NSRect(x: width - add.width, y: y, width: add.width, height: add.height)
            addLevel.frame = NSRect(x: addButton.frame.minX - 8 - level.width, y: y, width: level.width, height: level.height)
            addField.frame = NSRect(x: 0, y: y, width: max(60, addLevel.frame.minX - 8), height: add.height)
        }
        y += add.height
        let problem = addProblem.height(forWidth: width)
        if apply { addProblem.frame = NSRect(x: 0, y: y + 2, width: width, height: problem) }
        return y + (problem > 0 ? problem + 2 : 0)
    }
}
