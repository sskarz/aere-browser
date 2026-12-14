@testable import Aere_Browser
import Foundation

/// Fake coding-agent CLIs and fake login shells in a temp folder with its own HOME, copied from the E2E tier's
/// `Harness/AgentSettingsFixtures.swift` (where the settings tests still use it). Nothing reads the real PATH, the real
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
