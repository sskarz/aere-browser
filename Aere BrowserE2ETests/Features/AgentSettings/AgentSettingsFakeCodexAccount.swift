import AereAgentKit
@testable import Aere_Browser
import Foundation
import XCTest

/// (2026-12-13) The "ChatGPT plan" line runs Codex's own sign-in. Tests point it at the fake `codex app-server`
/// (`AgentPaneFakeACPAgent.py --codex --account-file F`), which keeps its account in a scratch file between runs and
/// answers `account/login/start` with an address on its own little loopback server.
extension AgentSettingsE2ETests {
    /// The query the fake Codex puts on its sign-in address (Aere must open it unchanged).
    static let fakeCodexAuthQuery = "response_type=code&client_id=app_fakeCodexClient&redirect_uri=http%3A%2F%2Flocalhost%3A1455%2Fauth%2Fcallback"
        + "&scope=openid+profile+email+offline_access&code_challenge=fakeChallenge-123_abc&code_challenge_method=S256"
        + "&id_token_add_organizations=true&codex_cli_simplified_flow=true&state=fakeState-XYZ_789&originator=codex_cli_rs"

    /// Sends Codex's account calls to the fake. `login` "browser" = opening the address signs in; "fail" = it is
    /// declined. Returns the account file (pass it back to keep the same account with another `login`).
    @discardableResult
    func useFakeCodexAccount(login: String = "browser", signedIn: Bool = false, accountFile: URL? = nil) throws -> URL {
        let script = try XCTUnwrap(Bundle(for: AgentSettingsE2ETests.self).url(forResource: "AgentPaneFakeACPAgent", withExtension: "py"),
                                   "the fake agent script is bundled into the E2E target")
        let file: URL
        if let accountFile {
            file = accountFile
        } else {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-fake-codex-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
            file = folder.appendingPathComponent("account.json")
        }
        if signedIn {
            let account = #"{"account": {"type": "chatgpt", "email": "fixture@example.test", "planType": "plus"}}"#
            try Data(account.utf8).write(to: file)
        }
        let folder = file.deletingLastPathComponent()
        let launch = AgentChatLaunch(protocolKind: .codexAppServer, executable: URL(fileURLWithPath: "/usr/bin/python3"),
                                     arguments: [script.path, "--codex", "--account-file", file.path, "--login", login],
                                     environment: ["PATH": "/usr/bin:/bin", "HOME": folder.path, "LANG": "en_US.UTF-8"],
                                     workingDirectory: folder)
        AgentCredentials.shared.codexLaunch = { launch }
        return file
    }

    /// The account the fake Codex keeps (nil = signed out).
    func fakeCodexAccount(_ file: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["account"] as? [String: Any]
    }
}
