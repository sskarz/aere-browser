@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 finish) Settings ▸ Agents ▸ Allowed agents: the clients remembered with "Always" on the consent card, each with
/// Forget (#1555). (#1660) Entries are Connect keys (`agent:<sha256>`) shown by the name Connect gave them; old
/// name-keyed entries are never listed.
extension AgentSettingsE2ETests {
    /// A registered Connect key for `name`, its client id.
    private func connectKey(_ name: String) -> String {
        AgentClientTokens.shared.register(token: AgentClientTokens.newToken(), name: name, target: "test-\(name)", via: "mcp").clientID
    }

    func testAllowedAgentsListAndForget() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let consent = AgentBridgeConsent.shared
        addTeardownBlock { @MainActor in
            AereSettings.shared.defaults.removeObject(forKey: AgentBridgeConsent.allowedClientsKey)
            AereSettings.shared.defaults.removeObject(forKey: AgentClientTokens.storeKey)
        }
        let codex = connectKey("Codex"), claude = connectKey("Claude Code"), zed = connectKey("Zed Agent")
        // An old name-keyed answer (before #1660) sits beside them: never listed.
        AereSettings.shared.defaults.set(["codex": "Codex", claude: "Claude Code", codex: "Codex"],
                                         forKey: AgentBridgeConsent.allowedClientsKey)
        XCTAssertEqual(consent.allowedClients, [claude: "Claude Code", codex: "Codex"])

        // Off: the list is the user's own and shows, but Forget is disabled and a press changes nothing.
        let (window, _) = openAgentsSettings()
        let page = try page(in: window)
        page.layoutSubtreeIfNeeded()
        XCTAssertFalse(isShown("aere.settings.agents.allowedClientsEmpty", in: window))
        XCTAssertEqual(agentText("aere.settings.agents.allowedClient.0", in: window), "Claude Code")
        XCTAssertEqual(agentValue("aere.settings.agents.allowedClient.0", in: window), claude)
        XCTAssertEqual(agentText("aere.settings.agents.allowedClient.1", in: window), "Codex")
        XCTAssertEqual(agentValue("aere.settings.agents.allowedClient.1", in: window), codex)
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.allowedClient.2", in: window), "the old entry isn't listed")
        let forgetOff = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.forgetClient.0", in: window) as? NSButton)
        XCTAssertFalse(forgetOff.isEnabled)
        _ = driver.pressElement(identifier: "aere.settings.agents.forgetClient.0", in: window)
        XCTAssertNotNil(consent.allowedClients[claude], "nothing is forgotten while agents are off")

        // On: Forget… asks, then takes the client out; the next connection would meet the card again.
        AereSettings.shared.setAgentsEnabled(true)
        page.layoutSubtreeIfNeeded()
        press("aere.settings.agents.forgetClient.1", in: window)
        XCTAssertNotNil(consent.allowedClients[codex], "it asks first")
        XCTAssertEqual(ItemDeleteConfirm.last?.questionLabel.stringValue, "Forget Codex? Aere asks you again the next time it connects.")
        ItemDeleteConfirm.last?.confirm()
        XCTAssertNil(consent.allowedClients[codex])
        XCTAssertNotNil(consent.allowedClients[claude])
        XCTAssertNotNil(AgentClientTokens.shared.entries.first { $0.clientID == codex },
                        "Forget drops the Always answer, not the key: the agent is still known and asked")
        XCTAssertEqual(agentText("aere.settings.agents.allowedClient.0", in: window), "Claude Code")
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.allowedClient.1", in: window))

        // A client remembered while the page is open (the consent card's Always) appears without reopening it.
        var clients = consent.allowedClients
        clients[zed] = "Zed Agent"
        AereSettings.shared.defaults.set(clients, forKey: AgentBridgeConsent.allowedClientsKey)
        NotificationCenter.default.post(name: AereSettings.didChangeNotification, object: AereSettings.shared)
        XCTAssertEqual(agentValue("aere.settings.agents.allowedClient.1", in: window), zed)

        // ⌫ on the row, then the button; the keyboard goes to the row that is left.
        let row = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.allowedClientRow.0", in: window) as? KeyedItemView)
        XCTAssertEqual(ItemMenuRule.problems(in: try XCTUnwrap(row.itemMenu?().build()), needs: [.delete]), [])
        XCTAssertTrue(window.makeFirstResponder(row))
        driver.pressKey("\u{7F}", keyCode: 51, in: window)
        ItemDeleteConfirm.last?.confirm()
        XCTAssertEqual((window.firstResponder as? KeyedItemView)?.itemID, zed)
        press("aere.settings.agents.forgetClient.0", in: window)
        ItemDeleteConfirm.last?.confirm()
        XCTAssertTrue(consent.allowedClients.isEmpty, "\(consent.allowedClients)")
        XCTAssertTrue(isShown("aere.settings.agents.allowedClientsEmpty", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.forgetClient.0", in: window))
        let section = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.allowedClients", in: window))
        XCTAssertGreaterThan(section.frame.height, 0)
        AereSettings.shared.setAgentsEnabled(false)
    }
}
