@testable import Aere_Browser
import AppKit
import Foundation

/// (M18 Phase 4, settings-ui) Fake coding-agent CLIs, fake login shells and fake `AgentConnecting` / grants sources for
/// `AgentSettingsE2ETests`. Everything lives in a temp folder with its own HOME; nothing reads the real PATH, the real
/// shell, `~/.claude` & co. or the network.
@MainActor
final class AgentFakeCLIs {
    let root: URL
    let bin: URL
    let home: URL
    private let manager = FileManager.default

    init() throws {
        root = manager.temporaryDirectory.appendingPathComponent("aere-agent-fixture-\(UUID().uuidString)")
        bin = root.appendingPathComponent("bin")
        home = root.appendingPathComponent("home")
        try manager.createDirectory(at: bin, withIntermediateDirectories: true)
        try manager.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func cleanup() { try? manager.removeItem(at: root) }

    @discardableResult
    private func writeScript(_ name: String, in folder: URL, _ body: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// A program on the fake PATH that prints `version` for `--version`.
    @discardableResult
    func install(_ name: String, version: String = "1.2.3", in folder: URL? = nil) throws -> URL {
        try writeScript(name, in: folder ?? bin, "echo '\(name) \(version)'")
    }

    /// A program whose `--version` never answers (killed by the detector after its timeout).
    @discardableResult
    func installHanging(_ name: String) throws -> URL {
        try writeScript(name, in: bin, "exec /bin/sleep 20")
    }

    /// A program with an arbitrary script body (QA: escape codes, huge output, a recorded pid, …).
    @discardableResult
    func installScript(_ name: String, body: String, in folder: URL? = nil) throws -> URL {
        try writeScript(name, in: folder ?? bin, body)
    }

    /// A program whose `--version` writes its pid to `<root>/<name>.pid`, then hangs (`exec`, so the pid stays its own).
    @discardableResult
    func installPidHanging(_ name: String) throws -> URL {
        try writeScript(name, in: bin, "echo $$ > '\(root.appendingPathComponent("\(name).pid").path)'\nexec /bin/sleep 20")
    }

    func recordedPID(_ name: String) -> Int32? {
        (try? String(contentsOf: root.appendingPathComponent("\(name).pid"), encoding: .utf8))
            .flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// A fake login shell that counts its runs in `<root>/shell-runs.txt` (one line per run), waits `delay` seconds, then
    /// prints `path` after `banner` bytes of rc-file noise.
    func countingShell(path: String, delay: Double = 0.3, bannerBytes: Int = 0) throws -> URL {
        let runs = root.appendingPathComponent("shell-runs.txt").path
        let banner = bannerBytes > 0 ? "head -c \(bannerBytes) /dev/zero | tr '\\0' 'x'; echo\n" : ""
        // Answers like a real shell: the environment list for the login-environment script (after its marker), the
        // bare PATH line otherwise; so one check is one run, as on a Mac whose rc files work.
        let marker = AgentDetector.environmentMarker
        let answer = "case \"$*\" in *\(marker)*) printf '\\n%s\\n' '\(marker)'; printf 'PATH=%s\\0' '\(path)' ;; "
            + "*) printf '%s\\n' '\(path)' ;; esac"
        return try writeScript("counting-shell", in: root, "echo run >> '\(runs)'\n/bin/sleep \(delay)\n\(banner)\(answer)")
    }

    var shellRunCount: Int {
        ((try? String(contentsOf: root.appendingPathComponent("shell-runs.txt"), encoding: .utf8)) ?? "")
            .split(separator: "\n").count
    }

    /// A file called `name` that is not executable (must not count as found).
    func installNotExecutable(_ name: String) throws {
        let url = bin.appendingPathComponent(name)
        try "#!/bin/sh\necho no\n".write(to: url, atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
    }

    /// A fake login shell: prints a line of noise (as an rc file might), then `path`. Records its arguments.
    func shell(path: String) throws -> URL {
        let args = root.appendingPathComponent("shell-args.txt").path
        return try writeScript("fake-login-shell", in: root, "echo \"$@\" > '\(args)'\necho 'welcome from the rc file'\nprintf '%s\\n' '\(path)'")
    }

    var recordedShellArguments: String? {
        try? String(contentsOf: root.appendingPathComponent("shell-args.txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func failingShell(status: Int = 3) throws -> URL { try writeScript("failing-shell", in: root, "exit \(status)") }
    func hangingShell() throws -> URL { try writeScript("hanging-shell", in: root, "exec /bin/sleep 20") }

    /// `shellTimeout` defaults to 10 s: a fake shell that is meant to finish (exit 3, print a PATH) is a freshly written
    /// script, and its first exec (macOS checks a new executable before it runs) took over the old 2 s under full-suite
    /// load, so `testDetectorSurvivesFailingMissingAndHangingShells` read "took too long" instead of "status 3" (#1554).
    /// Same for `versionTimeout` (3 s). Tests about the timeouts themselves pass short ones explicitly.
    func environment(shell: URL?, versionTimeout: TimeInterval = 3, shellTimeout: TimeInterval = 10,
                     fallback: [String] = []) -> AgentDetector.Environment {
        AgentDetector.Environment(shell: shell?.path, home: home.path, shellTimeout: shellTimeout, versionTimeout: versionTimeout,
                                  checksVersions: true, fallbackDirectories: fallback)
    }
}

/// A scripted `AgentConnecting`.
@MainActor
final class FakeAgentConnector: AgentConnecting {
    var statuses: [AgentConnectTargetStatus] = AgentConnectTarget.allCases.map {
        AgentConnectTargetStatus(target: $0, isInstalled: $0 == .claudeCode || $0 == .codex, isConnected: $0 == .codex)
    }
    var previewError: Error?
    var applyError: Error?
    var skillError: Error?
    var alreadyConnected = false
    var applyDelay: UInt64 = 0
    var previewDelay: UInt64 = 0
    private(set) var targetsCalls = 0
    private(set) var previewed: [AgentConnectTarget] = []
    private(set) var applied: [AgentConnectPreview] = []
    private(set) var skills: [AgentConnectTarget] = []

    struct Failure: LocalizedError { var errorDescription: String? }

    func targets() async -> [AgentConnectTargetStatus] { targetsCalls += 1; return statuses }

    func preview(_ target: AgentConnectTarget) async throws -> AgentConnectPreview {
        previewed.append(target)
        if previewDelay > 0 { try? await Task.sleep(nanoseconds: previewDelay) }
        if let previewError { throw previewError }
        if alreadyConnected {
            statuses = statuses.map {
                $0.target == target ? AgentConnectTargetStatus(target: $0.target, isInstalled: true, isConnected: true) : $0
            }
        }
        return AgentConnectPreview(target: target, filePath: target == .codex ? "/tmp/fake-home/.codex/config.toml" : nil,
                                   command: target == .claudeCode ? ["claude", "mcp", "add", "aere"] : nil,
                                   changeText: "[mcp_servers.aere]\ncommand = \"aere\"", isAlreadyConnected: alreadyConnected)
    }

    func apply(_ preview: AgentConnectPreview) async throws {
        applied.append(preview)
        if applyDelay > 0 { try? await Task.sleep(nanoseconds: applyDelay) }
        if let applyError { throw applyError }
        // Like the real connector: the next `targets()` reads the agent as connected.
        statuses = statuses.map {
            $0.target == preview.target ? AgentConnectTargetStatus(target: $0.target, isInstalled: true, isConnected: true) : $0
        }
    }

    func installSkill(for target: AgentConnectTarget) async throws -> String {
        skills.append(target)
        if let skillError { throw skillError }
        return "/tmp/fake-home/skills/\(target.rawValue)/SKILL.md"
    }

    var disconnectError: Error?
    private(set) var disconnects: [AgentConnectTarget] = []

    func disconnect(_ target: AgentConnectTarget) async throws -> String? {
        disconnects.append(target)
        if let disconnectError { throw disconnectError }
        skills.removeAll { $0 == target }
        skillsPresent.remove(target)
        statuses = statuses.map {
            $0.target == target ? AgentConnectTargetStatus(target: $0.target, isInstalled: true, isConnected: false) : $0
        }
        return nil
    }

    /// Agents whose skill is already there (an installed one counts too).
    var skillsPresent: Set<AgentConnectTarget> = []

    func hasSkill(for target: AgentConnectTarget) async -> Bool {
        skillsPresent.contains(target) || skills.contains(target)
    }
}

/// A scripted grant editor and audit log (set on `AgentServices.shared.grantEditor` and `.audit`).
@MainActor
final class FakeGrantsSource: AgentGrantEditing, AgentAuditReading {
    var stored: [AgentStoredGrant]
    var audit: [AgentAuditEntry]
    /// Set: `setStoredGrant` throws it (a refused edit).
    var setError: AgentError?
    private(set) var grantCalls = 0
    private(set) var auditCalls = 0
    private(set) var updates: [(String, AgentGrantLevel, Date?)] = []
    private(set) var added: [(String, AgentGrantLevel)] = []
    private(set) var removed: [String] = []
    private(set) var cleared = 0
    private(set) var clearedSince: [Date?] = []
    private(set) var exports = 0

    init(grants: [AgentStoredGrant] = [], audit: [AgentAuditEntry] = []) {
        stored = grants
        self.audit = audit
    }

    /// Installs this fake in both Core slots.
    func install() {
        AgentServices.shared.grantEditor = self
        AgentServices.shared.audit = self
    }

    func storedGrants(profileID: UUID?) async -> [AgentStoredGrant] {
        grantCalls += 1
        return stored.filter { profileID == nil || $0.profileID == profileID }
    }

    func setStoredGrant(_ grant: AgentStoredGrant) async throws {
        if let setError { throw setError }
        if let index = stored.firstIndex(where: { $0.origin == grant.origin && $0.profileID == grant.profileID }) {
            updates.append((grant.origin, grant.level, grant.expiresAt))
            stored[index] = grant
        } else {
            added.append((grant.origin, grant.level))
            stored.append(grant)
        }
    }

    func removeStoredGrant(origin: String, profileID: UUID) async {
        removed.append(origin)
        stored.removeAll { $0.origin == origin && $0.profileID == profileID }
    }

    func auditEntries(profileID: UUID?, before: Date?, limit: Int) async -> [AgentAuditEntry] {
        auditCalls += 1
        return Array(audit.filter { before == nil || $0.at < before! }.sorted { $0.at > $1.at }.prefix(limit))
    }

    func exportAudit(profileID: UUID?) async -> Data {
        exports += 1
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        var data = Data()
        for entry in audit.sorted(by: { $0.at < $1.at }) {
            if let line = try? encoder.encode(entry) { data.append(line); data.append(0x0A) }
        }
        return data
    }

    func clearAudit(since: Date?) async {
        cleared += 1
        clearedSince.append(since)
        audit = since.map { date in audit.filter { $0.at < date } } ?? []
    }
}

/// (Settings redesign 2026-12-11; Agents redesign PR 1) The ChatGPT line of the Codex row and "Your own keys" stacked in
/// one view, so the credentials UI tests drive both as the page shows them (Agents on).
@MainActor
final class AccountsBothPartsView: NSView {
    let signIns: AgentAccountsSectionView
    let keys: AgentKeysSectionView

    override init(frame frameRect: NSRect) {
        signIns = AgentAccountsSectionView(frame: .zero)
        keys = AgentKeysSectionView()
        super.init(frame: frameRect)
        keys.setAgentsOn(true)
        [signIns, keys].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    var onNeedsRelayout: (() -> Void)? {
        get { signIns.onNeedsRelayout }
        set { signIns.onNeedsRelayout = newValue; keys.onNeedsRelayout = newValue }
    }

    func refresh() { signIns.refresh(); keys.reload() }

    func height(forWidth width: CGFloat) -> CGFloat {
        signIns.height(forWidth: width) + 24 + keys.height(forWidth: width)
    }

    override func layout() {
        super.layout()
        let top = signIns.height(forWidth: bounds.width)
        signIns.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        keys.frame = NSRect(x: 0, y: top + 24, width: bounds.width, height: keys.height(forWidth: bounds.width))
    }
}
