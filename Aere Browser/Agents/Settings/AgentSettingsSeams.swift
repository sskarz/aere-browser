//
//  AgentSettingsSeams.swift
//  Aere Browser
//
//  (M18 Phase 4, settings-ui) What Settings ▸ Agents needs besides the shared Core: its test hooks and the typed-origin
//  rules. The folder grants and the audit log are `AgentServices.shared.grantEditor` / `.audit` (nil = "isn't available
//  in this build"); the console switch is `AereSettings.agentsConsoleCapture`; the onboarding row is an
//  `OnboardingExtraRow` registered by `AgentSettingsFeature.install()`.
//
//  `AgentSettingsHooks` holds the test hooks; each is reset in `AgentSettingsHooks.resetForTests()`.
//

import AppKit
import Darwin
import Foundation

@MainActor
enum AgentSettingsHooks {
    /// Test: the environment detection runs in (shell, HOME, PATH, timeouts). Nil → the real one; under the XCTest host a
    /// test that forgets to set it gets an empty one (no login shell is ever started by accident).
    static var detectorEnvironment: AgentDetector.Environment?
    /// Test: answers "Export…" with a destination (the data is written there) instead of a save panel.
    static var exportDestination: ((_ suggestedName: String) -> URL?)?
    /// Test: runs instead of `AereAppController.shared.showSettings()` when onboarding opens Settings ▸ Agents.
    static var openAgentsSettings: (() -> Void)?
    /// Test: answers "Add Upload Folder…" (Active sessions) instead of an open panel; nil from it = cancelled.
    static var chooseUploadFolder: ((AgentSessionID) -> URL?)?
    /// How long a guarded card ignores its buttons after it appeared.
    static var answerDelay: TimeInterval = 0.5

    static var resolvedDetectorEnvironment: AgentDetector.Environment {
        if let detectorEnvironment { return detectorEnvironment }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || AereLaunchOptions.current.isNonIntrusiveTesting {
            return AgentDetector.Environment(shell: "/nonexistent-shell", home: NSTemporaryDirectory(), shellTimeout: 1,
                                             versionTimeout: 1, checksVersions: false, fallbackDirectories: [])
        }
        return .current()
    }

    static func resetForTests() {
        detectorEnvironment = nil
        exportDestination = nil
        openAgentsSettings = nil
        chooseUploadFolder = nil
        answerDelay = 0.5
        AgentsSettingsPageView.resetMeasuredHeight()
        AgentsConnectSection.resetAutoChatSetupForTests()
        AgentConnectFlow.resetForTests()
    }
}

/// Typed origins: `scheme://host[:port]`, nothing else (no user name or password, a real port, a well-formed host;
/// an internationalised name becomes its punycode form, an IPv6 address keeps its brackets).
nonisolated enum AgentSettingsOrigin {
    static func normalize(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 300, !text.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let components = URLComponents(string: text), let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http", components.user == nil, components.password == nil,
              let url = URL(string: text), var host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if let port = components.port, !(1...65_535).contains(port) { return nil }
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.contains(":") {
            var address = in6_addr()
            guard inet_pton(AF_INET6, host, &address) == 1, host.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == ":" || $0 == ".") })
            else { return nil }
            host = "[\(host)]"
        } else {
            if host.hasSuffix(".") { host.removeLast() }
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            guard host.count <= 253, !labels.isEmpty, labels.allSatisfy({ label in
                (1...63).contains(label.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
                    && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            }) else { return nil }
        }
        var port = components.port
        if (scheme == "https" && port == 443) || (scheme == "http" && port == 80) { port = nil }
        return "\(scheme)://\(host)" + (port.map { ":\($0)" } ?? "")
    }
}
