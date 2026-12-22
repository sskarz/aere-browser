//
//  HelperProjectTool.swift
//  aere
//
//  (Project tools, 2026-12-22) `aere project-tool <id>`: one of the MCP servers the person added to a project. A chat's
//  agent starts this as it starts `aere mcp`, with the same chat key; Aere checks the chat, the project and who is asking,
//  and answers once with what to start (`ProjectToolLaunch`). Then this process
//    - becomes the program (`execve`: same process, same pipes; nothing of Aere's is between it and the agent), or
//    - relays to the web address (`ProjectToolWebBridge`).
//  The tool's keys go into the program's environment or the address's headers here, so the agent is never handed them:
//  what it was given, and may write to its own logs and history, is this helper's name and the tool's id.
//
//  A tool that can't start answers as an MCP server with no tools that says why: a chat never fails for it.
//

import AereAgentKit
import Darwin
import Foundation

nonisolated enum HelperProjectTool {
    static func run(id: String, socketPath: String) -> Never {
        guard let fd = HelperSocket.connectOrLaunch(socketPath),
              HelperHello.send(fd, mode: "tool", extra: ["tool": id]) else {
            HelperMCP.fallback("Aere isn't reachable, so this tool can't start.", tool: "project-tool")
        }
        let reader = HelperLineReader(fd: fd)
        if let refusal = HelperHello.answer(reader) {
            HelperMCP.fallback(refusal.message, tool: "project-tool")
        }
        let answer = reader.nextLine().flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        close(fd)
        let name = answer["name"] as? String ?? "This tool"
        guard let object = answer["launch"] as? [String: Any], let launch = ProjectToolLaunch(object: object) else {
            let error = answer["error"] as? [String: Any]
            HelperMCP.fallback(error?["message"] as? String ?? "Aere closed the connection before the tool could start.", tool: name)
        }
        switch launch {
        case .program(let command, let arguments, let environment, let searchPath):
            become(command, arguments, environment, searchPath: searchPath, name: name)
        case .web(let url, let headers):
            relay(to: url, headers: headers) { why in tell(why, tool: id, socketPath: socketPath) }
        }
    }

    // MARK: A program

    private static func become(_ command: String, _ arguments: [String], _ keys: [String: String], searchPath: String?, name: String) -> Never {
        guard let program = ProjectToolLaunch.program(command, searchPath: searchPath) else {
            HelperMCP.fallback("\(name) couldn't start: there is no program called \(command) on this Mac.", tool: name)
        }
        // The agent's environment (as for any MCP server it starts) with the person's PATH and the tool's keys; none of
        // Aere's own variables.
        var environment = HelperEnvironment.values.filter { !$0.key.hasPrefix("AERE_") }
        if let searchPath { environment["PATH"] = searchPath }
        environment.merge(keys) { _, key in key }
        // Always the home folder, as in Aere's own check: a program that looks around where it starts (`npx` reads the
        // folder's package.json and .npmrc) must not pick up what a project's files or its agent put there.
        _ = chdir(NSHomeDirectory())
        // Everything but the three standard descriptors closes with the exec.
        for fd in 3..<Int32(getdtablesize() > 4096 ? 4096 : getdtablesize()) { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        var argv: [UnsafeMutablePointer<CChar>?] = ([command] + arguments).map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0.key + "=" + $0.value) } + [nil]
        // (Foundation ignores or blocks a few signals; the program starts with the usual ones.)
        signal(SIGPIPE, SIG_DFL)
        var none = sigset_t()
        sigemptyset(&none)
        sigprocmask(SIG_SETMASK, &none, nil)
        execve(program, &argv, &envp)
        let why = String(cString: strerror(errno))
        HelperMCP.fallback("\(name) couldn't start: \(command) can't be run (\(why)).", tool: name)
    }

    // MARK: A web address

    /// Aere shows why on the tool's row and in the chat. (A check's one-time key is spent: Aere reads that answer itself.)
    private static func tell(_ why: String, tool id: String, socketPath: String) {
        guard case .success(let fd) = HelperSocket.connect(socketPath) else { return }
        if HelperHello.send(fd, mode: "tool", extra: ["tool": id, "problem": why]) { _ = HelperHello.answer(HelperLineReader(fd: fd)) }
        close(fd)
    }

    private static func relay(to url: URL, headers: [String: String], failed: @escaping @Sendable (String) -> Void) -> Never {
        let bridge = ProjectToolWebBridge(url: url, headers: headers, failed: failed) { line in
            // The agent closed its end: nobody is left to answer.
            guard HelperSocket.write(STDOUT_FILENO, line + Data([0x0A])) else { exit(0) }
        }
        let reader = HelperLineReader(fd: STDIN_FILENO)
        while let line = reader.nextLine() {
            if line.allSatisfy({ $0 == 0x20 || $0 == 0x0D || $0 == 0x09 }) { continue }
            bridge.send(line)
        }
        bridge.finish(waiting: 10)
        exit(0)
    }
}
