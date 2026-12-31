//
//  OpenCodeAccountsView.swift
//  Aere Browser
//
//  (2026-12-27) The accounts OpenCode is signed in to, a line each under its row in Settings ▸ AI Agents: "OpenAI
//  me@example.com [Sign Out…]". It can have several, also of one provider. OpenCode is asked itself, through its own local
//  service (`OpenCodeSignInServer`), whenever Settings comes to the front: a sign-in or sign-out in a terminal shows too.
//  Adding one is the row's own "Add account…".
//
//    aere.settings.agents.openCodeAccounts               the lines
//    aere.settings.agents.openCodeAccount.<n>            one (right-click or ⌫: Sign Out…)
//      .title  .status (value: signedIn | ended | signingOut)  .remove ("Sign Out…", asks `aere.settings.agents.signOutAsk`)
//    aere.settings.agents.openCodeAccounts.problem       why a sign-out didn't work
//

import AereAgentKit
import AppKit
import Foundation

final class OpenCodeAccountsView: FlippedDrawnView {
    private struct Row {
        let account: OpenCodeAccount
        let view: KeyedItemView
        let title: NSTextField
        let status: AgentsValueLabel
        let remove: ScribbleNSButton
    }

    var onNeedsRelayout: (() -> Void)?
    /// The accounts, for the row's own line. Nil: OpenCode is being asked for the first time.
    var onAccounts: (([OpenCodeAccount]?) -> Void)?

    /// As OpenCode last said them, so that a Settings window opened again has them at once.
    private static var lastSaid: [OpenCodeAccount]?
    /// Settings coming to the front asks again at most this often (each ask starts OpenCode briefly).
    static var refreshInterval: TimeInterval = 5
    static func resetForTests() { lastSaid = nil }

    private var rows: [Row] = []
    private let keyed = KeyedItemList(markIdentifier: "aere.settings.agents.openCodeAccountFocusMark")
    private let problem = ScribbleLabels.body("", size: 12, swatch: .accent)
    private var signingOut: Set<String> = []
    /// What the lines were made from: made again only when it changed (a question may be open on one).
    private var drawn: (accounts: [OpenCodeAccount], signingOut: Set<String>) = ([], [])
    private var askedAt: Date?
    private var generation = 0
    private var observer: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.settings.agents.openCodeAccounts", label: "OpenCode accounts")
        ScribbleLabels.identify(problem, "aere.settings.agents.openCodeAccounts.problem")
        AgentsLayout.wrap(problem)
        addSubview(problem)
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            let key = note.object.map { ObjectIdentifier($0 as AnyObject) }
            MainActor.assumeIsolated { if let self, let window = self.window, key == ObjectIdentifier(window) { self.refresh() } }
        }
        render()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { observer.map(NotificationCenter.default.removeObserver) }

    // MARK: Asking OpenCode

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        refresh()
    }

    /// Asks OpenCode again. `force`: also when it was asked just now (after a sign-in or sign-out).
    func refresh(force: Bool = false) {
        guard window?.isVisible == true, !isHiddenOrHasHiddenAncestor, AereSettings.shared.agentsEnabled, let launcher = AgentPaneServices.launcher,
              AgentCredentials.isRealApp || !(launcher is AgentPaneLauncher) || AgentPaneServices.testSignInRoute != nil else { return }
        if !force, let askedAt, Date().timeIntervalSince(askedAt) < Self.refreshInterval { return }
        askedAt = Date()
        generation += 1
        let mine = generation
        onAccounts?(Self.lastSaid)
        Task { [weak self] in
            let found = await Self.withServer(launcher) { try await $0.accounts() }
            guard let self, self.generation == mine else { return }
            // No answer (an OpenCode too old to say, or one that didn't start): what it said before stands.
            Self.lastSaid = found ?? Self.lastSaid ?? []
            if found?.contains(where: { !$0.hasEnded }) == true { RemoteHostSignIns.shared.isBackHere(.opencode) }
            self.render()
        }
    }

    /// OpenCode's sign-in service for as long as `body` runs. Nil: it couldn't be asked.
    private static func withServer<T: Sendable>(_ launcher: any AgentPaneLaunching, _ body: (OpenCodeSignInServer) async throws -> T) async -> T? {
        guard case .openCode(let program, let environment, let folder)? = await launcher.signInRoute(.opencode),
              AereSettings.shared.agentsEnabled else { return nil }
        let server = OpenCodeSignInServer(program: program, environment: environment, workingDirectory: folder)
        let answer: T?
        do {
            try await server.start()
            answer = try await body(server)
        } catch {
            answer = nil
        }
        await server.close()
        return answer
    }

    // MARK: Signing out

    private static func name(_ account: OpenCodeAccount) -> String {
        account.integrationID == OpenCodeIntegration.ownID ? "OpenCode account" : account.provider
    }

    @objc private func removePressed(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        askSignOut(rows[sender.tag].account.credentialID)
    }

    private func askSignOut(_ id: String) {
        guard AereSettings.shared.agentsEnabled, !signingOut.contains(id), let row = rows.first(where: { $0.account.credentialID == id }) else { return }
        let whose = row.account.label.map { " (\($0))" } ?? ""
        ItemDeleteConfirm.ask("Sign OpenCode out of \(Self.name(row.account))\(whose)? You can sign in again in your browser. Its chats stay.",
                              identifier: "aere.settings.agents.signOutAsk", deleteTitle: "Sign Out", at: row.remove) { [weak self] in
            self?.signOut(row.account)
        }
    }

    private func signOut(_ account: OpenCodeAccount) {
        guard AereSettings.shared.agentsEnabled, let launcher = AgentPaneServices.launcher, signingOut.insert(account.credentialID).inserted else { return }
        // An answer from before the sign-out would put the account back.
        generation += 1
        problem.stringValue = ""
        render()
        Task { [weak self] in
            let left = await Self.withServer(launcher) { server in
                try await server.signOut(account)
                // It is signed out, whether or not OpenCode then says what is left.
                return try? await server.accounts()
            }
            let isOut = left.map { $0?.contains { $0.credentialID == account.credentialID } != true } ?? false
            if isOut {
                // (Only this one is taken out: another sign-out may have ended meanwhile.)
                Self.lastSaid?.removeAll { $0.credentialID == account.credentialID }
                if Self.lastSaid?.isEmpty != false {
                    RemoteHostOptions.markExplicitSignOut(.opencode, true)
                    RemoteHostSignIns.shared.signedOutHere(.opencode)
                }
            }
            guard let self else { return }
            self.generation += 1
            self.askedAt = Date()
            self.signingOut.remove(account.credentialID)
            if !isOut {
                self.problem.stringValue = "OpenCode couldn’t sign out of \(Self.name(account)). Try again."
            }
            self.render()
        }
    }

    // MARK: Drawing

    private func render() {
        let accounts = Self.lastSaid ?? []
        if drawn != (accounts, signingOut) {
            drawn = (accounts, signingOut)
            keyed.update {
                rows.forEach { $0.view.removeFromSuperview() }
                rows = accounts.enumerated().map(makeRow)
                return rows.map(\.view)
            }
        }
        problem.isHidden = problem.stringValue.isEmpty
        if let said = Self.lastSaid { onAccounts?(said) }
        needsLayout = true
        onNeedsRelayout?()
    }

    private func makeRow(_ index: Int, _ account: OpenCodeAccount) -> Row {
        let base = "aere.settings.agents.openCodeAccount.\(index)", id = account.credentialID, leaving = signingOut.contains(id)
        let title = ScribbleLabels.body(Self.name(account), size: 12, swatch: .ink, weight: .medium)
        ScribbleLabels.identify(title, base + ".title")
        let status = AgentsLayout.valueLabel(leaving ? "Signing out…" : account.hasEnded ? ["Sign-in ended", account.label].compactMap { $0 }.joined(separator: " · ") : account.label ?? "Signed in", size: 12)
        status.lineBreakMode = .byTruncatingTail
        status.maximumNumberOfLines = 1
        AgentsLayout.expose(status, base + ".status", value: leaving ? "signingOut" : account.hasEnded ? "ended" : "signedIn")
        let remove = ScribbleNSButton.flat("Sign Out…", identifier: base + ".remove", target: self, action: #selector(removePressed(_:)))
        remove.tag = index
        remove.isEnabled = !leaving && AereSettings.shared.agentsEnabled
        let spoken = Self.name(account) + (account.label.map { ", \($0)" } ?? "")
        remove.setAccessibilityLabel("Sign out of \(spoken)")
        let view = KeyedItemView(itemID: id)
        ScribbleLabels.identify(view, base, label: spoken)
        view.onDelete = { [weak self] in self?.askSignOut(id) }
        view.itemMenu = { [weak self] in
            guard let self, AereSettings.shared.agentsEnabled, !self.signingOut.contains(id) else { return ItemMenu() }
            return ItemMenu(delete: [.init("Sign Out…", "aere.menu.openCodeAccount.signOut") { [weak self] in self?.askSignOut(id) }])
        }
        [title, status, remove].forEach(view.addSubview)
        addSubview(view)
        return Row(account: account, view: view, title: title, status: status, remove: remove)
    }

    // MARK: Layout

    func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    /// As the "ChatGPT plan" line under Codex: the name, whose it is, the button at the right.
    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 0
        for row in rows {
            let button = row.remove.intrinsicContentSize, height = max(36, button.height + 2), title = row.title.fittingSize
            if apply {
                row.view.cover(NSRect(x: 0, y: y, width: width, height: height))
                row.remove.frame = NSRect(x: width - button.width, y: y + (height - button.height) / 2, width: button.width, height: button.height)
                let titleWidth = min(ceil(title.width), max(40, row.remove.frame.minX - 12)), textY = y + (height - ceil(title.height)) / 2
                row.title.frame = NSRect(x: 0, y: textY, width: titleWidth, height: ceil(title.height))
                row.status.frame = NSRect(x: titleWidth + 10, y: textY, width: max(0, row.remove.frame.minX - titleWidth - 22), height: ceil(title.height))
            }
            y += height
        }
        if !problem.isHidden {
            let height = AgentsLayout.height(of: problem, width: width)
            if apply { problem.frame = NSRect(x: 0, y: y + 2, width: width, height: height) }
            y += height + 4
        }
        return y
    }
}
