//
//  RemoteLinux.swift
//  AereAgentKit
//
//  (Linux host, 2026-12-23) A Linux machine as the home of projects (docs/features/linux-host.md). There is no app there: Aere
//  on the Mac puts one small program into the person's own folder, over the person's own `ssh`, and lets this Mac in while it
//  is at it. Nothing is installed for the whole machine and nothing needs an administrator.
//

import Foundation

nonisolated public enum RemoteLinux {
    /// The program's version (linux/). One more with every change that is given out; the Mac offers an update when that
    /// machine has another.
    public static let version = "1"

    /// Where it is there, as `sh` reads it.
    static let folder = "$HOME/.local/share/aere/bin"
    static let place = folder + "/aere"
    /// The first word of what the command there says when it finds no Aere; the system and the processor come after it.
    static let noneHere = "aere-none"

    /// "x86_64" on a machine with Linux. Nil: not Linux.
    static func processor(inErrorText text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            if words.count == 3, words[0] == noneHere, words[1] == "Linux" { return String(words[2].prefix(40)) }
        }
        return nil
    }

    /// Asks a machine what it is.
    public static func askArguments(for target: RemoteTarget) -> [String] { RemoteSSH.arguments(for: target, running: "uname -s -m") }

    /// The processor in the answer. Nil: not Linux. (A shell's start-up files may print more.)
    public static func processor(inAnswer text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            if words.count == 2, words[0] == "Linux", words[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) {
                return words[1] == "arm64" ? "aarch64" : String(words[1].prefix(40))
            }
        }
        return nil
    }

    // MARK: What is put there

    /// The programs that go with this Aere, by processor. It comes with the app, so what is downloaded can be checked.
    public struct Programs: Codable, Equatable, Sendable {
        public struct File: Codable, Equatable, Sendable {
            public var url: URL
            /// Of the file as it is downloaded (gzip).
            public var sha256: String
            public var bytes: Int

            public init(url: URL, sha256: String, bytes: Int) {
                self.url = url
                self.sha256 = sha256
                self.bytes = bytes
            }
        }
        public var version: String
        public var files: [String: File]

        public init(version: String, files: [String: File]) {
            self.version = version
            self.files = files
        }

        /// Nil: there is none for this processor, or the list is for another version of the program.
        public func file(for processor: String) -> File? {
            version == RemoteLinux.version ? files[processor] : nil
        }
    }

    /// Ends of the command below that aren't `ssh`'s own.
    public enum InstallProblem: Int32, Sendable {
        /// The folder can't be written, or the disk is full.
        case notWritten = 95
        /// The program doesn't run there (a very old Linux).
        case doesNotRun = 96
        /// It runs, and couldn't start its work; its own words are on the error output.
        case notStarted = 94
    }

    /// Reads the program (gzip) from its input, puts it in place in one step, and lets `device` in: whoever may write there
    /// over SSH may do that anyway. Nil: `device` isn't a key.
    public static func installArguments(for target: RemoteTarget, device: String, name: String) -> [String]? {
        guard Data(base64Encoded: device)?.count == 32 else { return nil }
        let plain = String(RemoteNames.cleaned(name).unicodeScalars.filter { !"'\"$`\\!".unicodeScalars.contains($0) })
        let script = "umask 077; d=\"\(folder)\"; t=\"$d/aere.new.$$\"; "
            + "mkdir -p \"$d\" && gzip -dc > \"$t\" && chmod 700 \"$t\" || { rm -f \"$t\"; exit \(InstallProblem.notWritten.rawValue); }; "
            + "\"$t\" version > /dev/null 2>&1 || { rm -f \"$t\"; exit \(InstallProblem.doesNotRun.rawValue); }; "
            + "mv -f \"$t\" \"$d/aere\" || exit \(InstallProblem.notWritten.rawValue); "
            // So that `aere` works in a terminal there; one that is something else stays.
            + "b=\"$HOME/.local/bin\"; if mkdir -p \"$b\" 2> /dev/null && { [ \"$(readlink \"$b/aere\")\" = \"$d/aere\" ] || { [ ! -L \"$b/aere\" ] && [ ! -e \"$b/aere\" ]; }; }; then ln -sf \"$d/aere\" \"$b/aere\"; fi; "
            + "\"$d/aere\" devices add \"\(device)\" \"\(plain.isEmpty ? "Mac" : plain)\" || exit \(InstallProblem.notStarted.rawValue)"
        return RemoteSSH.arguments(for: target, running: "/bin/sh -c '\(script)'")
    }
}
