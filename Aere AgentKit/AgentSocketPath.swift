//
//  AgentSocketPath.swift
//  AereAgentKit
//
//  (M18 Phase 0) Where the app's agent socket lives, computed the same way by the app (the listener, Phase 3) and the
//  `aere` helper (the client). The preferred place is `<storage root>/Agents/aere.sock`, so Release, Dev, every test
//  slot and every `--ui-testing` session (storage root `/tmp/aere-uitest-<uuid>/`) get their own socket and a test can
//  never reach the real app's.
//
//  A Unix socket path must fit `sockaddr_un.sun_path`: 104 bytes on macOS including the terminating NUL, so at most
//  103 bytes of path. A long user name or storage root can exceed that ("/Users/<long name>/Library/Application
//  Support/Aere Browser Dev slot5/Agents/aere.sock"). Then the socket goes to the per-user temporary folder
//  (`confstr(_CS_DARWIN_USER_TEMP_DIR)`, e.g. `/var/folders/xx/…/T/`, mode 0700, owned by the user, never the shared
//  `/tmp`) as `aere-<16 hex>.sock`, where the hex is FNV-1a 64 of the preferred path: deterministic for both sides,
//  different for every storage root.
//

import Foundation

nonisolated public enum AgentSocketPath {
    /// The longest path `sockaddr_un.sun_path` holds on macOS (104 bytes including the NUL).
    public static let maxPathBytes = 103
    /// The socket's file name inside `<storage root>/Agents/`.
    public static let fileName = "aere.sock"
    /// The folder under the storage root.
    public static let folderName = "Agents"

    /// `<storage root>/Agents/aere.sock`, whatever its length.
    public static func preferred(storageRoot: URL) -> String {
        storageRoot.standardizedFileURL.appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false).path
    }

    /// The path to bind / connect to: `preferred` when it fits, else `fallback(for:)`.
    public static func resolve(storageRoot: URL) -> String {
        let path = preferred(storageRoot: storageRoot)
        return fits(path) ? path : fallback(for: path)
    }

    /// True when the path fits `sun_path`.
    public static func fits(_ path: String) -> Bool { path.utf8.count <= maxPathBytes }

    /// `<user temp dir>/aere-<FNV-1a 64 of preferred, 16 hex>.sock`.
    public static func fallback(for preferred: String) -> String {
        let name = "aere-\(hexDigest(preferred)).sock"
        let folder = userTemporaryDirectory()
        let candidate = (folder as NSString).appendingPathComponent(name)
        // The per-user folder is ~49 bytes; if it were ever too long, /private/tmp is the last resort (the bridge
        // checks the peer's code signature on every connection either way).
        return fits(candidate) ? candidate : ("/private/tmp" as NSString).appendingPathComponent(name)
    }

    /// FNV-1a 64-bit of the UTF-8 bytes, as 16 lower-case hex digits.
    public static func hexDigest(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    /// A Dev build's bundle suffix (`AereBundleSuffix`), which names its storage folder and so its socket: empty or
    /// `.slot<N>`-like (letters, digits, dots, hyphens; ≤ 32 characters). The app and the helper both check it.
    public static func isSafeSuffix(_ suffix: String) -> Bool {
        guard !suffix.isEmpty else { return true }
        guard suffix.count <= 32, suffix.hasPrefix("."), !suffix.contains("..") else { return false }
        return suffix.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
    }

    /// The per-user temporary folder (`/var/folders/…/T/`), the same for every process of the user (unlike `$TMPDIR`,
    /// which a parent process may change).
    public static func userTemporaryDirectory() -> String {
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        if length > 0 {
            var buffer = [CChar](repeating: 0, count: length)
            if confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, length) > 0 {
                let path = String(cString: buffer)
                if !path.isEmpty { return path }
            }
        }
        return NSTemporaryDirectory()
    }
}
