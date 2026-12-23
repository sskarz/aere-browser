//
//  HelperModes.swift
//  aere
//
//  (M18 Phase 3) The helper's two front doors. `aere mcp`: after the hello, MCP lines are relayed unchanged both ways
//  (stdin → socket, socket → stdout; end of either ends both); stdout carries nothing but MCP frames. When Aere can't
//  be reached (or refuses), a tiny fallback MCP server answers so the agent can tell the user why. `aere <command>`:
//  one request with the argv (and a batch / run file's contents), one answer, the exit code Aere gave.
//

import AereAgentKit
import Darwin
import Foundation

nonisolated enum HelperText {
    static let unreachable = "Aere isn't reachable: open Aere and turn on Settings > Agents > Let coding agents use Aere."
    static let instructions = "Aere Browser for coding agents: browse through Aere's tools once Aere is running with "
        + "Settings > Agents on."
    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static let maxFileBytes = 4 * 1024 * 1024
    static let valueOptions: Set<String> = ["--tab", "--mode", "--amount", "--timeout", "--since", "--out"]

    static func fail(_ message: String, code: Int32) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(code)
    }
}

nonisolated enum HelperHello {
    /// `extra`: more hello keys (script mode's `"cardWaits": true`, 2026-12-18).
    static func send(_ fd: Int32, mode: String, argv: [String]? = nil, files: [String: String]? = nil,
                     extra: [String: Any] = [:]) -> Bool {
        var hello: [String: Any] = ["protocol": AereAgentKit.version, "mode": mode, "parent": HelperEnvironment.parentName()]
        hello.merge(extra) { _, new in new }
        if let token = HelperEnvironment.clientToken { hello["token"] = token }
        if let argv { hello["argv"] = argv }
        if let files { hello["files"] = files }
        return HelperSocket.writeLine(fd, ["hello": hello])
    }

    /// `nil` = ready; otherwise the app's error (code, message).
    static func answer(_ reader: HelperLineReader) -> (code: String, message: String)? {
        guard let line = reader.nextLine(),
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return ("unreachable", "Aere closed the connection.")
        }
        if object["ready"] as? Bool == true { return nil }
        let error = object["error"] as? [String: Any] ?? [:]
        var message = error["message"] as? String ?? "Aere refused the connection."
        if let next = error["nextStep"] as? String, !next.isEmpty { message += " " + next }
        return (error["code"] as? String ?? "error", message)
    }
}

// MARK: - aere mcp

nonisolated enum HelperMCP {
    static func run(socketPath: String) -> Never {
        guard let fd = HelperSocket.connectOrLaunch(socketPath) else { fallback(HelperText.unreachable) }
        guard HelperHello.send(fd, mode: "mcp") else { fallback(HelperText.unreachable) }
        let reader = HelperLineReader(fd: fd)
        if let refusal = HelperHello.answer(reader) {
            close(fd)
            fallback(refusal.code == "unreachable" ? HelperText.unreachable : refusal.message)
        }
        let early = reader.takeRemainder()
        if !early.isEmpty { _ = HelperSocket.write(STDOUT_FILENO, early) }
        Thread.detachNewThread {
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR { continue }
                guard count > 0, HelperSocket.write(STDOUT_FILENO, Data(chunk[0..<count])) else { exit(0) }
            }
        }
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            // End of input (#1663): tell Aere, half-close, and let the reader thread print the answers still coming; it
            // exits at the socket's end (Aere closes once the running calls are answered), or this thread gives up
            // after AERE_HELPER_DRAIN_TIMEOUT seconds (300). A write Aere refused (it closed the connection) leaves the
            // reader thread to print what Aere still sent and exit at the socket's end.
            guard count > 0 else {
                _ = HelperSocket.write(fd, Data("\n{\"aere\":\"endOfInput\"}\n".utf8))
                shutdown(fd, SHUT_WR)
                let drain = HelperEnvironment.values["AERE_HELPER_DRAIN_TIMEOUT"].flatMap(Double.init) ?? 300
                Thread.sleep(forTimeInterval: min(max(0, drain), 3600))
                exit(0)
            }
            guard HelperSocket.write(fd, Data(chunk[0..<count])) else {
                while true { sleep(60) }
            }
        }
    }

    /// A minimal MCP server that only says why Aere's tools aren't there. (Project tools) `tool`: the same for a project's
    /// tool that can't start, so a broken tool never stops a chat; `aereProblem` tells Aere's own "Check" that nothing
    /// else is behind it.
    static func fallback(_ reason: String, tool: String? = nil) -> Never {
        FileHandle.standardError.write(Data("aere: \(reason)\n".utf8))
        let reader = HelperLineReader(fd: STDIN_FILENO)
        while let line = reader.nextLine(limit: 8 * 1024 * 1024) {
            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                respond(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error."]])
                continue
            }
            guard let method = message["method"] as? String, let id = message["id"], !(id is NSNull) else { continue }
            switch method {
            case "initialize":
                let params = message["params"] as? [String: Any] ?? [:]
                let asked = params["protocolVersion"] as? String
                let version = asked.flatMap { HelperText.protocolVersions.contains($0) ? $0 : nil } ?? HelperText.protocolVersions[0]
                var result: [String: Any] = [
                    "protocolVersion": version,
                    "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": tool ?? "aere", "version": "helper"],
                    "instructions": tool == nil ? HelperText.instructions + " " + reason : reason,
                ]
                if tool != nil { result[ProjectToolLaunch.problemKey] = reason }
                respond(["jsonrpc": "2.0", "id": id, "result": result])
            case "ping":
                respond(["jsonrpc": "2.0", "id": id, "result": [:] as [String: Any]])
            case "tools/list":
                respond(["jsonrpc": "2.0", "id": id, "result": ["tools": [] as [Any]]])
            default:
                respond(["jsonrpc": "2.0", "id": id, "error": ["code": -32002, "message": reason]])
            }
        }
        exit(0)
    }

    private static func respond(_ object: [String: Any]) {
        _ = HelperSocket.writeLine(STDOUT_FILENO, object)
    }
}

// MARK: - aere <command>

nonisolated enum HelperCLI {
    static func run(argv: [String], socketPath: String) -> Never {
        // Positional arguments (skipping option values), to find a batch / run file and --out.
        var positional: [String] = []
        var out: String?
        var json = false
        var index = 0
        while index < argv.count {
            let arg = argv[index]
            if HelperText.valueOptions.contains(arg) {
                if arg == "--out", index + 1 < argv.count { out = argv[index + 1] }
                index += 2
                continue
            }
            if arg.hasPrefix("--out=") { out = String(arg.dropFirst(6)) }
            if arg == "--json" { json = true }
            if !arg.hasPrefix("--") { positional.append(arg) }
            index += 1
        }
        var files: [String: String] = [:]
        if let command = positional.first, ["batch", "run"].contains(command), positional.count > 1 {
            let name = positional[1]
            files[name] = readInput(name)
        }
        guard let fd = HelperSocket.connectOrLaunch(socketPath) else { HelperText.fail(HelperText.unreachable, code: 3) }
        guard HelperHello.send(fd, mode: "cli", argv: argv, files: files) else { HelperText.fail(HelperText.unreachable, code: 3) }
        let reader = HelperLineReader(fd: fd)
        if let refusal = HelperHello.answer(reader) {
            HelperText.fail(refusal.code == "unreachable" ? HelperText.unreachable : refusal.message,
                            code: refusal.code == "notAllowed" ? 2 : 3)
        }
        guard let line = reader.nextLine(),
              let answer = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            HelperText.fail("Aere closed the connection before answering.", code: 3)
        }
        close(fd)
        let output = answer["output"] as? String ?? ""
        let code = Int32(truncatingIfNeeded: (answer["exitCode"] as? Int) ?? 1)
        if !output.isEmpty {
            let handle = code == 0 ? FileHandle.standardOutput : FileHandle.standardError
            handle.write(Data((output.hasSuffix("\n") ? output : output + "\n").utf8))
        }
        if let base64 = answer["png"] as? String, let png = Data(base64Encoded: base64) {
            let path = out ?? defaultScreenshotPath()
            do {
                // (Security audit SEC-G6) A chosen path: a .png name, never through a link, never over another kind of file.
                if let out { try AgentScreenshotFile.write(png, toOutPath: out) } else { try png.write(to: URL(fileURLWithPath: path)) }
                let note = Data("Saved the screenshot to \(path).\n".utf8)
                (json ? FileHandle.standardError : FileHandle.standardOutput).write(note)
            } catch {
                HelperText.fail("Couldn't save the screenshot to \(path): \(error.localizedDescription)", code: 1)
            }
        }
        exit(code)
    }

    /// `-` = standard input; otherwise the file. At most 4 MiB of UTF-8.
    static func readInput(_ name: String) -> String {
        let data: Data
        if name == "-" {
            data = FileHandle.standardInput.readData(ofLength: HelperText.maxFileBytes + 1)
        } else {
            guard let handle = FileHandle(forReadingAtPath: name) else { HelperText.fail("Couldn't read \(name).", code: 64) }
            data = handle.readData(ofLength: HelperText.maxFileBytes + 1)
            try? handle.close()
        }
        guard data.count <= HelperText.maxFileBytes else { HelperText.fail("\(name) is larger than 4 MiB.", code: 64) }
        guard let text = String(data: data, encoding: .utf8) else { HelperText.fail("\(name) isn't UTF-8 text.", code: 64) }
        return text
    }

    static func defaultScreenshotPath() -> String {
        var number = 1
        while FileManager.default.fileExists(atPath: "aere-screenshot-\(number).png") { number += 1 }
        return "aere-screenshot-\(number).png"
    }
}
