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
    private static let unreachable = "Aere isn't reachable, so this tool can't start."

    static func run(id: String, socketPath: String) -> Never {
        // Aere takes 16 connections at once, and an agent may start all of a project's tools together: these last only as
        // long as the answer, so one that finds no room waits for it.
        let deadline = Date().addingTimeInterval(10)
        var opened: (fd: Int32, reader: HelperLineReader)?
        while opened == nil {
            guard let fd = HelperSocket.connectOrLaunch(socketPath) else { HelperMCP.fallback(unreachable, tool: "project-tool") }
            // (A refusal may come, and the connection close, before the hello is written: the answer says which it was.)
            let isSent = HelperHello.send(fd, mode: "tool", extra: ["tool": id])
            let reader = HelperLineReader(fd: fd)
            guard let refusal = HelperHello.answer(reader) else {
                opened = (fd, reader)
                break
            }
            close(fd)
            guard refusal.code == "busy", Date() < deadline else {
                HelperMCP.fallback(isSent || refusal.code != "unreachable" ? refusal.message : unreachable, tool: "project-tool")
            }
            usleep(200_000)
        }
        guard let (fd, reader) = opened else { HelperMCP.fallback(unreachable, tool: "project-tool") }
        let answer = reader.nextLine().flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        close(fd)
        let name = answer["name"] as? String ?? "This tool"
        guard let object = answer["launch"] as? [String: Any], let launch = ProjectToolLaunch(object: object) else {
            let error = answer["error"] as? [String: Any]
            HelperMCP.fallback(error?["message"] as? String ?? "Aere closed the connection before the tool could start.", tool: name)
        }
        switch launch {
        case .program(let command, let arguments, let environment, let searchPath, let folder):
            become(command, arguments, environment, searchPath: searchPath, folder: folder, name: name)
        case .web(let url, let headers, let signIn):
            relay(to: url, headers: headers, renew: signIn.map { SignIn(stamp: $0, tool: id, socketPath: socketPath) }) { problem in
                tell(problem, tool: id, socketPath: socketPath)
            }
        }
    }

    // MARK: A program

    private static func become(_ command: String, _ arguments: [String], _ keys: [String: String], searchPath: String?, folder: String?,
                               name: String) -> Never {
        guard let program = ProjectToolLaunch.program(command, searchPath: searchPath) else {
            HelperMCP.fallback("\(name) couldn't start: there is no program called \(command) on this Mac.", tool: name)
        }
        // The agent's environment (as for any MCP server it starts) with the person's PATH and the tool's keys; none of
        // Aere's own variables, nor the keys of the person's that Aere gave the agent: the tool's card names what it gets.
        let saved = Set((HelperEnvironment.values["AERE_SAVED_KEYS"] ?? "").split(separator: ",").map(String.init))
        var environment = HelperEnvironment.values.filter { !$0.key.hasPrefix("AERE_") && !saved.contains($0.key) }
        if let searchPath { environment["PATH"] = searchPath }
        environment.merge(keys) { _, key in key }
        // Never the agent's folder, as in Aere's own check: a program that looks around where it starts (`npx` reads the
        // folder's package.json and .npmrc) must not pick up what a project's files or its agent put there. The home folder,
        // or for a plugin's program the plugin's own (a read-only copy).
        if folder.map({ chdir($0) }) != 0 { _ = chdir(NSHomeDirectory()) }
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

    /// The person's sign-in, of which this process only ever has the token of the moment.
    private final class SignIn: @unchecked Sendable {
        private let lock = NSLock()
        private var stamp: String
        private let tool: String
        private let socketPath: String

        init(stamp: String, tool: String, socketPath: String) {
            self.stamp = stamp
            self.tool = tool
            self.socketPath = socketPath
        }

        /// This one was refused: the next. (A check's one-time key is spent, so it gets none: Aere does that check again itself.)
        func next() -> ProjectToolWebBridge.Renewal {
            lock.lock()
            defer { lock.unlock() }
            guard let answer = ask(["tool": tool, "refused": stamp], socketPath: socketPath) else {
                return .later("Aere isn't reachable, so your sign-in couldn't be renewed. Try again in a little while.")
            }
            if let object = answer["launch"] as? [String: Any], case .web(_, let headers, let fresh?)? = ProjectToolLaunch(object: object) {
                stamp = fresh
                return .headers(headers)
            }
            let error = answer["error"] as? [String: Any], code = error?["code"] as? String
            if code == ProjectToolLaunch.signInOverCode || code == "notAllowed" { return .over }
            return .later(error?["message"] as? String ?? "Your sign-in couldn't be renewed just now. Try again in a little while.")
        }
    }

    /// Asks Aere something about a tool that runs. Nil: it isn't there, or didn't answer.
    private static func ask(_ question: [String: Any], socketPath: String) -> [String: Any]? {
        let deadline = Date().addingTimeInterval(5)
        while case .success(let fd) = HelperSocket.connect(socketPath) {
            defer { close(fd) }
            let reader = HelperLineReader(fd: fd)
            // (As at the start: what it says counts, also when the hello couldn't be written.)
            _ = HelperHello.send(fd, mode: "tool", extra: question)
            guard let refusal = HelperHello.answer(reader) else {
                return reader.nextLine().flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            }
            guard refusal.code == "busy", Date() < deadline else {
                return refusal.code == "unreachable" ? nil : ["error": ["code": refusal.code, "message": refusal.message]]
            }
            usleep(200_000)
        }
        return nil
    }

    /// Aere shows why on the tool's row and in the chat. (A check's one-time key is spent: Aere reads that answer itself.)
    private static func tell(_ problem: ProjectToolWebBridge.Problem, tool id: String, socketPath: String) {
        var extra: [String: Any] = ["tool": id, "problem": problem.why, "isOpen": problem.isOpen]
        if let signIn = problem.signIn { extra["signIn"] = signIn.object }
        _ = ask(extra, socketPath: socketPath)
    }

    private static func relay(to url: URL, headers: [String: String], renew signIn: SignIn?,
                              failed: @escaping @Sendable (ProjectToolWebBridge.Problem) -> Void) -> Never {
        let bridge = ProjectToolWebBridge(url: url, headers: headers, renew: signIn.map { signIn in { signIn.next() } }, failed: failed) { line in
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
