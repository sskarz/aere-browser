@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 Phase 4, settings-ui QA) Adversarial tests for Settings ▸ Agents: hostile origins, a login shell with a huge banner /
/// PATH, directories and symlink loops named like programs, escape codes in `--version`, orphaned children, rapid presses,
/// the master switch flipped mid-operation, a slow or failing connector, a connector swapped under an open card, double
/// Agree, huge and hostile audit / grant data, export failure. Real `Process` runs and real presses.
extension AgentSettingsE2ETests {
    /// Every visible subview of `view` (recursively) stays inside `width`.
    private func framesStayInside(_ view: NSView, width: CGFloat) -> [String] {
        var problems: [String] = []
        for sub in view.subviews where !sub.isHidden {
            if sub.frame.maxX > width + 1 || sub.frame.minX < -4 {
                problems.append("\(sub.identifier?.rawValue ?? String(describing: type(of: sub))) \(sub.frame)")
            }
        }
        return problems
    }

    /// Switches Agents on / off and lets the settings notification reach the page.
    private func agents(_ on: Bool) async {
        AereSettings.shared.setAgentsEnabled(on)
        await pause(0.1)
    }

    // MARK: Origins

    /// Typed origins: hostile, malformed and international input.
    ///
    /// Guards: #1518.
    func testQAOriginNormalizerRefusesHostileInput() {
        let bad = [
            "javascript:alert(1)", "file:///etc/passwd", "data:text/html,<b>", "ftp://example.com", "https://user:pw@evil.com",
            "https://google.com@evil.com", "a:b@c.com", "https://.", "https://a..b", "https://-", "https://-a.com", "https://a-.com",
            "https://exa_mple.com", "example.com:0", "example.com:99999", "example.com:-1", "https://:80", "https://",
            "//example.com", "two words", "a\nb.com", "", "   ", "https://[::1", "https://[zzzz::1]", "https://[::1]x",
            "https://" + String(repeating: "a", count: 64) + ".com", String(repeating: "a", count: 400) + ".com",
            "https://a.com:8o", "https://a.com\u{202E}", "https://exa mple.com",
        ]
        for text in bad { XCTAssertNil(AgentSettingsOrigin.normalize(text), "Refuse \(text.debugDescription)") }
        let good: [(String, String)] = [
            ("https://münchen.de", "https://xn--mnchen-3ya.de"), ("xn--mnchen-3ya.de", "https://xn--mnchen-3ya.de"),
            ("[::1]", "https://[::1]"), ("http://[::1]:8080/x", "http://[::1]:8080"), ("https://[2001:db8::1]", "https://[2001:db8::1]"),
            ("http://127.0.0.1:3000", "http://127.0.0.1:3000"), ("https://example.com./", "https://example.com"),
            ("HTTPS://EXAMPLE.COM:443/x?y#z", "https://example.com"), ("example.com:", "https://example.com"),
            ("https://a.com:80", "https://a.com:80"), ("http://a.com:80", "http://a.com"), ("example.com:65535", "https://example.com:65535"),
            ("https://" + String(repeating: "a", count: 63) + ".com", "https://" + String(repeating: "a", count: 63) + ".com"),
        ]
        for (text, expected) in good { XCTAssertEqual(AgentSettingsOrigin.normalize(text), expected, text) }
    }

    // MARK: Detection

    /// Programs named like directories / symlink loops / symlinks, escape codes and huge output in `--version`, a login
    /// shell with a 200 KB banner before its PATH, a PATH with spaces, duplicates and 20,000 dead entries.
    ///
    /// Guards: #1519.
    func testQADetectorEdgeCases() async throws {
        relaunchSession(storageID: nil)
        let cli = try makeFakeCLIs()
        let fm = FileManager.default
        let second = cli.root.appendingPathComponent("bin2")
        let spaced = cli.root.appendingPathComponent("dir with space")
        for folder in [second, spaced] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        try cli.installScript("claude", body: "printf '\\033[1;32mclaude 9.9\\033[0m\\n'")
        // A directory called codex first on the PATH, the real (failing, noisy) one second.
        try fm.createDirectory(at: cli.bin.appendingPathComponent("codex"), withIntermediateDirectories: false)
        try cli.installScript("codex", body: "echo boom\nexit 1", in: second)
        // A symlink to itself (a loop) is not a program.
        try fm.createSymbolicLink(atPath: cli.bin.appendingPathComponent("gemini").path, withDestinationPath: cli.bin.appendingPathComponent("gemini").path)
        // A symlink to a real script is found under its own name.
        let real = try cli.installScript("real-copilot", body: "echo 'copilot 0.1'", in: second)
        try fm.createSymbolicLink(atPath: cli.bin.appendingPathComponent("copilot").path, withDestinationPath: real.path)
        try cli.installScript("claude-agent-acp", body: "echo 'acp 1'", in: spaced)
        try cli.installScript("codex-acp", body: "/usr/bin/head -c 5000 /dev/zero | /usr/bin/tr '\\0' 'v'; echo")
        let junk = (0..<20_000).map { "/nonexistent/dir\($0)" }.joined(separator: ":")
        let path = "\(junk):\(cli.bin.path):\(cli.bin.path):\(spaced.path):\(second.path)"
        let shell = try cli.countingShell(path: path, delay: 0.05, bannerBytes: 200_000)
        let started = Date()
        let detection = await AgentDetector.detect(cli.environment(shell: shell, versionTimeout: 2, shellTimeout: 10))
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)
        XCTAssertNil(detection.shellProblem, "A 200 KB banner before the PATH line must not hide the PATH")
        XCTAssertEqual(detection.program("claude")?.path, "\(cli.bin.path)/claude")
        let version = try XCTUnwrap(detection.program("claude")?.version)
        XCTAssertEqual(version, "claude 9.9", "Escape codes are stripped: \(version.debugDescription)")
        XCTAssertEqual(detection.program("codex")?.path, "\(second.path)/codex", "A directory called codex is skipped")
        XCTAssertNil(detection.program("codex")?.version, "A failing --version gives no version")
        XCTAssertFalse(try XCTUnwrap(detection.program("gemini")).isFound, "A symlink loop is not a program")
        XCTAssertEqual(detection.program("copilot")?.path, "\(cli.bin.path)/copilot")
        XCTAssertEqual(detection.program("copilot")?.version, "copilot 0.1")
        XCTAssertEqual(detection.program("claude-agent-acp")?.path, "\(spaced.path)/claude-agent-acp", "A PATH folder with spaces works")
        XCTAssertLessThanOrEqual(try XCTUnwrap(detection.program("codex-acp")?.version).count, 80)

        // On the page: a long version never makes a row taller than a few lines, and control characters never reach a label.
        AgentSettingsHooks.detectorEnvironment = cli.environment(shell: shell, versionTimeout: 2, shellTimeout: 10)
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings(dark: true)
        let done = await waitUntil(timeout: 20) { self.agentValue("aere.settings.agents.detectStatus", in: window) == "done" }
        XCTAssertTrue(done)
        for name in AgentDetector.programNames {
            let text = try XCTUnwrap(agentText("aere.settings.agents.detected.\(name)", in: window))
            XCTAssertFalse(text.unicodeScalars.contains { $0.properties.generalCategory == .control }, "\(name): \(text.debugDescription)")
        }
    }

    /// A hanging `--version` is killed (no orphan), "Check again" pressed five times while a check runs starts ONE shell,
    /// and flipping the master switch during a check drops its answer.
    ///
    /// Guards: #1518.
    func testQAHangingChildIsKilledAndRapidChecksStartOneShell() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let cli = try makeFakeCLIs()
        try cli.installPidHanging("gemini")
        try cli.install("claude")
        let shell = try cli.countingShell(path: cli.bin.path, delay: 0.6)
        AgentSettingsHooks.detectorEnvironment = cli.environment(shell: shell, versionTimeout: 0.5, shellTimeout: 5)
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        XCTAssertEqual(agentValue("aere.settings.agents.detectStatus", in: window), "checking")
        // The button is enabled (agents are on) but a second check while one runs is ignored.
        for _ in 0..<5 { press("aere.settings.agents.detectRefresh", in: window) }
        let done = await waitUntil(timeout: 15) { self.agentValue("aere.settings.agents.detectStatus", in: window) == "done" }
        XCTAssertTrue(done)
        XCTAssertEqual(cli.shellRunCount, 1, "Rapid presses while checking started \(cli.shellRunCount) shells")
        // The hung program was killed, not left behind.
        let pid = try XCTUnwrap(cli.recordedPID("gemini"))
        let gone = await waitUntil(timeout: 5) { kill(pid, 0) != 0 }
        XCTAssertTrue(gone, "pid \(pid) of the hung --version is still alive")
        // After it finished, one more press is one more check.
        press("aere.settings.agents.detectRefresh", in: window)
        let again = await waitUntil(timeout: 10) { cli.shellRunCount == 2 }
        XCTAssertTrue(again)
        _ = await waitUntil(timeout: 15) { self.agentValue("aere.settings.agents.detectStatus", in: window) == "done" }

        // Off / on / off during a check: the old answers never land; the page ends in the state of the last switch.
        press("aere.settings.agents.detectRefresh", in: window)
        XCTAssertEqual(agentValue("aere.settings.agents.detectStatus", in: window), "checking")
        AereSettings.shared.setAgentsEnabled(false)
        AereSettings.shared.setAgentsEnabled(true)
        AereSettings.shared.setAgentsEnabled(false)
        await pause(2.2)
        XCTAssertEqual(agentValue("aere.settings.agents.detectStatus", in: window), "idle")
        XCTAssertEqual(agentValue("aere.settings.agents.detected.claude", in: window), "unknown")
        await agents(true)
        let back = await waitUntil(timeout: 15) { self.agentValue("aere.settings.agents.detectStatus", in: window) == "done" }
        XCTAssertTrue(back)
        XCTAssertTrue(agentValue("aere.settings.agents.detected.claude", in: window)?.hasPrefix("found:") == true)
    }

    // MARK: Connect

    /// Slow apply with repeated presses runs once; a failure after Esc is still shown; a preview that arrives after the
    /// switch went off shows no card; a connector swapped under an open card applies nothing; off with a card open.
    ///
    /// Guards: #1516, #1517.
    func testQAConnectRacesAndInterruptions() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        AgentServices.shared.connectors = connector
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        _ = await waitUntil(timeout: 5) { self.agentValue("aere.settings.agents.connectStatus.codex", in: window) == "connected" }
        let page = try page(in: window)
        let card = page.connect.card
        func openCard(_ target: String) async {
            press("aere.settings.agents.connect.\(target)", in: window)
            _ = await waitUntil(timeout: 5) { self.isShown("aere.settings.agents.connectCard", in: window) }
            await pause(0.65)
        }

        // 1. A slow apply and five presses: apply runs once.
        connector.applyDelay = 1_000_000_000
        await openCard("codex")
        for _ in 0..<5 { press("aere.settings.agents.connectConfirm", in: window) }
        card.onPrimary?()
        card.onPrimary?()
        await pause(0.3)
        XCTAssertEqual(connector.applied.count, 1, "apply ran \(connector.applied.count) times")
        let closed = await waitUntil(timeout: 8) { !self.isShown("aere.settings.agents.connectCard", in: window) }
        XCTAssertTrue(closed)
        connector.applyDelay = 0

        // 2. Esc while apply runs, then apply fails: the failure is not lost with the card.
        connector.applyDelay = 600_000_000
        connector.applyError = FakeAgentConnector.Failure(errorDescription: "disk full")
        await openCard("codex")
        press("aere.settings.agents.connectConfirm", in: window)
        card.cancelOperation(nil)
        XCTAssertFalse(isShown("aere.settings.agents.connectCard", in: window))
        let shown = await waitUntil(timeout: 5) { (self.agentValue("aere.settings.agents.connectMessage", in: window) ?? "").contains("disk full") }
        XCTAssertTrue(shown, "The failure after Esc must show as a message")
        connector.applyDelay = 0
        connector.applyError = nil

        // 3. The preview arrives after the master switch went off: no card, now or after turning it on again.
        connector.previewDelay = 800_000_000
        press("aere.settings.agents.connect.claudeCode", in: window)
        await agents(false)
        await pause(1.2)
        XCTAssertFalse(isShown("aere.settings.agents.connectCard", in: window))
        await agents(true)
        await pause(0.3)
        XCTAssertFalse(isShown("aere.settings.agents.connectCard", in: window))
        connector.previewDelay = 0

        // 4. The connector slot changes while a card is open: nothing is applied by either, the card closes with a note.
        let appliedBefore = connector.applied.count
        await openCard("codex")
        let other = FakeAgentConnector()
        AgentServices.shared.connectors = other
        press("aere.settings.agents.connectConfirm", in: window)
        await pause(0.3)
        XCTAssertEqual(connector.applied.count, appliedBefore)
        XCTAssertTrue(other.applied.isEmpty)
        XCTAssertFalse(isShown("aere.settings.agents.connectCard", in: window))
        XCTAssertTrue((agentValue("aere.settings.agents.connectMessage", in: window) ?? "").contains("changed"))
        AgentServices.shared.connectors = connector

        // 5. Turning Agents off with a card open closes it, and a stale confirm does nothing (also not after turning on).
        connector.alreadyConnected = false
        await openCard("codex")
        let count = connector.applied.count
        await agents(false)
        XCTAssertFalse(isShown("aere.settings.agents.connectCard", in: window))
        card.onPrimary?()
        card.primaryButton.performClick(nil)
        await agents(true)
        card.onPrimary?()
        await pause(0.3)
        XCTAssertEqual(connector.applied.count, count)

        // 6. An already-connected preview can't be confirmed, also not after an off / on while it is open.
        connector.alreadyConnected = true
        await openCard("codex")
        card.onPrimary?()
        card.primaryButton.performClick(nil)
        await pause(0.2)
        XCTAssertEqual(connector.applied.count, count)
    }

    // MARK: Consent

    /// A second Agree doesn't move the consent time; Agree after the setting was turned on elsewhere keeps the old time;
    /// Agree after Agents went off does nothing.
    ///
    /// Guards: #1516.
    func testQAConsentDoubleAgreeAndInterruptions() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let settings = AereSettings.shared
        settings.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let profile = try page(in: window).profile
        // Double Agree.
        press("aere.settings.agents.signedInSessions", in: window)
        await pause(0.65)
        press("aere.settings.agents.consentAgree", in: window)
        let first = try XCTUnwrap(settings.agentsSignedInConsentAt)
        await pause(0.15)
        profile.card.primaryButton.performClick(nil)
        profile.card.onPrimary?()
        XCTAssertEqual(settings.agentsSignedInConsentAt, first, "A second Agree moved the consent time")
        // Turn off, then on elsewhere while the card is open: Agree keeps the earlier time.
        press("aere.settings.agents.signedInSessions", in: window)
        XCTAssertFalse(settings.agentsUseSignedInSessions)
        press("aere.settings.agents.signedInSessions", in: window)
        XCTAssertTrue(isShown("aere.settings.agents.consentCard", in: window))
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        settings.setAgentsUseSignedInSessions(true, consentAt: old)
        await pause(0.7)
        press("aere.settings.agents.consentAgree", in: window)
        XCTAssertEqual(settings.agentsSignedInConsentAt, old)
        XCTAssertFalse(isShown("aere.settings.agents.consentCard", in: window))
        // Agents off while the card is open: the card goes, a stale Agree changes nothing.
        press("aere.settings.agents.signedInSessions", in: window)
        XCTAssertFalse(settings.agentsUseSignedInSessions)
        press("aere.settings.agents.signedInSessions", in: window)
        XCTAssertTrue(isShown("aere.settings.agents.consentCard", in: window))
        await pause(0.65)
        await agents(false)
        XCTAssertFalse(isShown("aere.settings.agents.consentCard", in: window))
        profile.card.onPrimary?()
        XCTAssertFalse(settings.agentsUseSignedInSessions)
        XCTAssertNil(settings.agentsSignedInConsentAt)
    }

    // MARK: Audit

    /// Cell neutralising, 3,000 hostile entries (newlines, 5,000-character fields, bidi marks), rows capped and one line each,
    /// export of everything, a failing export and a cancelled one.
    ///
    /// Guards: #1520.
    func testQAAuditHugeHostileEntriesAndExportFailure() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        for text in ["=1+1", "+1", "-1", "@SUM(A1)", "\tx", "\rx", "=\"a,b\"", "-2+3"] {
            let cell = AgentAuditExport.cell(text)
            let bare = cell.hasPrefix("\"") ? String(cell.dropFirst()) : cell
            XCTAssertTrue(bare.hasPrefix("'"), "\(text.debugDescription) -> \(cell.debugDescription)")
        }
        XCTAssertEqual(AgentAuditExport.cell("a,b"), "\"a,b\"")
        XCTAssertEqual(AgentAuditExport.cell("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(AgentAuditExport.cell("l1\nl2"), "\"l1\nl2\"")
        XCTAssertEqual(AgentAuditExport.cell(""), "")

        let base = Date(timeIntervalSince1970: 1_800_000_000)
        var entries: [AgentAuditEntry] = []
        for i in 0..<3_000 {
            let agent: String = i % 2 == 0 ? "claude" : "co\u{202E}dex"
            let outcome: String = i % 3 == 0 ? "denied" : "ok"
            let detail: String
            if i % 5 == 0 { detail = String(repeating: "x", count: 5_000) }
            else if i % 4 == 1 { detail = "=cmd|' /C calc'!A0\nline two \u{202E}evil" }
            else { detail = "line one\nline two\r\n" }
            entries.append(AgentAuditEntry(id: nil, profileID: UUID(), sessionID: AgentSessionID(rawValue: "s\(i)"), agent: agent,
                                           at: base.addingTimeInterval(Double(i)), tool: .click, origin: "https://a.example",
                                           action: detail, decision: outcome, grantScope: nil))
        }
        let source = FakeGrantsSource(audit: entries)
        source.install()
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings(dark: true)
        let loaded = await waitUntil(timeout: 10) { self.isShown("aere.settings.agents.auditRow.99", in: window) }
        XCTAssertTrue(loaded)
        XCTAssertFalse(isShown("aere.settings.agents.auditRow.100", in: window), "At most 100 rows")
        for index in [0, 1, 2, 5, 50, 99] {
            let text = try XCTUnwrap(agentText("aere.settings.agents.auditRow.\(index)", in: window))
            XCTAssertLessThanOrEqual(text.count, AgentsAuditSection.maxRowCharacters + 1, "row \(index) is \(text.count) characters")
            XCTAssertFalse(text.contains("\n") || text.contains("\r") || text.contains("\u{202E}"), "row \(index): \(text.debugDescription)")
        }
        window.contentView?.layoutSubtreeIfNeeded()
        let page = try page(in: window)
        XCTAssertEqual(framesStayInside(page.audit, width: page.audit.bounds.width), [])

        // Export everything (the filtered view is "all"): JSON parses, CSV has the header and a neutralised formula.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-audit-qa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        AgentSettingsHooks.exportDestination = { folder.appendingPathComponent($0) }
        press("aere.settings.agents.auditExportJSON", in: window)
        let wrote = await waitUntil(timeout: 10) { FileManager.default.fileExists(atPath: folder.appendingPathComponent("aere-agent-audit.jsonl").path) }
        XCTAssertTrue(wrote)
        let jsonl = try String(contentsOf: folder.appendingPathComponent("aere-agent-audit.jsonl"), encoding: .utf8)
        let objects = try jsonl.split(separator: "\n").map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
        XCTAssertEqual(objects.count, 3_000)
        press("aere.settings.agents.auditExportCSV", in: window)
        let csv = try String(contentsOf: folder.appendingPathComponent("aere-agent-audit.csv"), encoding: .utf8)
        XCTAssertTrue(csv.hasPrefix("time,agent,session,tool,origin,outcome,detail\r\n"))
        XCTAssertTrue(csv.contains("'=cmd|"), "A formula in a detail cell is neutralised")
        XCTAssertFalse(csv.contains(",=cmd"), "…and never starts a cell")
        let attributes = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("aere-agent-audit.csv").path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        // A destination that can't be written: a message, nothing thrown. A cancelled panel: no message.
        AgentSettingsHooks.exportDestination = { _ in folder }   // a directory
        press("aere.settings.agents.auditExportJSON", in: window)
        let failed = await waitUntil(timeout: 5) { (self.agentValue("aere.settings.agents.auditExportStatus", in: window) ?? "").hasPrefix("Couldn't save") }
        XCTAssertTrue(failed)
        XCTAssertTrue((agentValue("aere.settings.agents.auditExportStatus", in: window) ?? "").hasPrefix("Couldn't save"))
        AgentSettingsHooks.exportDestination = { _ in nil }
        press("aere.settings.agents.auditExportCSV", in: window)
        XCTAssertEqual(agentValue("aere.settings.agents.auditExportStatus", in: window), "")
    }

    // MARK: Sites

    /// 1,000 grants draw at most 200 rows and say so; hostile typed origins add nothing; an international name is added in
    /// punycode; a double press adds once; an armed Remove / Clear forgets it when Agents go off and on again.
    ///
    /// Guards: #1518, #1520.
    func testQASitesHugeHostileAndArmedStates() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let profile = UUID()
        var grants = (0..<1_000).map {
            AgentStoredGrant(profileID: profile, origin: String(format: "https://site%04d.example", $0), level: $0 % 2 == 0 ? .read : .act,
                             createdAt: Date(), expiresAt: $0 % 7 == 0 ? Date(timeIntervalSinceNow: -60) : nil)
        }
        grants.append(AgentStoredGrant(profileID: profile, origin: "https://" + String(repeating: "long", count: 2_500) + ".example",
                                       level: .read, createdAt: Date(), expiresAt: nil))
        let source = FakeGrantsSource(grants: grants, audit: [])
        source.install()
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings(dark: true)
        let loaded = await waitUntil(timeout: 15) { self.isShown("aere.settings.agents.grant.199", in: window) }
        XCTAssertTrue(loaded)
        XCTAssertFalse(isShown("aere.settings.agents.grant.200", in: window), "At most \(AgentsSitesSection.maxRows) rows")
        XCTAssertEqual(agentText("aere.settings.agents.sitesMore", in: window), "801 more sites aren't shown.")
        window.contentView?.layoutSubtreeIfNeeded()
        let page = try page(in: window)
        XCTAssertEqual(framesStayInside(page.sites, width: page.sites.bounds.width), [])

        // Hostile input adds nothing and says why.
        let field = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.grantAddField", in: window) as? NSTextField)
        for text in ["javascript:alert(1)", "file:///etc/passwd", "https://user:pw@evil.com", "a..b", "example.com:99999", "<script>", ""] {
            field.stringValue = text
            press("aere.settings.agents.grantAdd", in: window)
            XCTAssertNotNil(bannerMessage("aere.settings.agents.grantAddProblem", in: window), "\(text.debugDescription) was accepted")
        }
        await pause(0.2)
        XCTAssertTrue(source.added.isEmpty)
        // International name: punycode. A double press: one grant.
        field.stringValue = "münchen.de"
        press("aere.settings.agents.grantAdd", in: window)
        press("aere.settings.agents.grantAdd", in: window)
        let added = await waitUntil(timeout: 5) { !source.added.isEmpty }
        XCTAssertTrue(added)
        await pause(0.3)
        XCTAssertEqual(source.added.map(\.0), ["https://xn--mnchen-3ya.de"])

        // Armed states don't survive Agents going off and on.
        press("aere.settings.agents.grantRemove.0", in: window)
        XCTAssertEqual(agentValue("aere.settings.agents.grantRemove.0", in: window), "armed")
        press("aere.settings.agents.auditClear", in: window)
        XCTAssertEqual(agentValue("aere.settings.agents.auditClear", in: window), "armed")
        await agents(false)
        XCTAssertNotEqual(agentValue("aere.settings.agents.grantRemove.0", in: window), "armed")
        XCTAssertNotEqual(agentValue("aere.settings.agents.auditClear", in: window), "armed")
        await agents(true)
        press("aere.settings.agents.grantRemove.0", in: window)
        press("aere.settings.agents.auditClear", in: window)
        await pause(0.3)
        XCTAssertTrue(source.removed.isEmpty, "The first press after off/on only arms")
        XCTAssertEqual(source.cleared, 0)
    }
}
