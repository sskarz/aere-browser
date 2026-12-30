//
//  HelperAttach.swift
//  aere
//
//  (Your Machines, step 1, 2026-12-22) The two commands behind opening this Mac's projects on another one
//  (docs/features/your-machines.md). `aere attach` is what the other Mac's Aere runs here through `ssh`: it passes lines
//  between that connection and the running Aere, unread. It never starts Aere: a program that logs in over SSH can't open an
//  app on the person's screen. `aere devices allow` is the Allow card in Terminal, for a Mac nobody sits at.
//

import AereAgentKit
import Darwin
import Foundation

nonisolated enum HelperAttach {
    static func run(socketPath: String) -> Never {
        guard case .success(let fd) = HelperSocket.connect(socketPath), HelperHello.send(fd, mode: "attach") else { refuse(.notOpen) }
        let reader = HelperLineReader(fd: fd)
        if let refusal = HelperHello.answer(reader) {
            switch refusal.code {
            case "unreachable": refuse(.notOpen)
            case "busy": refuse(.tryLater)
            // This Aere doesn't know the mode: it is from before Your Machines.
            default: refuse(.hostIsOlder)
            }
        }
        let early = reader.takeRemainder()
        if !early.isEmpty { _ = HelperSocket.write(STDOUT_FILENO, early) }
        Thread.detachNewThread {
            pass(from: fd, to: STDOUT_FILENO)
            exit(0)
        }
        pass(from: STDIN_FILENO, to: fd)
        // The other Mac went away: nobody is left to answer to. (When Aere closed first, the other thread ends this.)
        shutdown(fd, SHUT_WR)
        Thread.sleep(forTimeInterval: 1)
        exit(0)
    }

    static func pass(from: Int32, to: Int32) {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { Darwin.read(from, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0, HelperSocket.write(to, Data(chunk[0..<count])) else { return }
        }
    }

    /// The other Mac reads why in the same form Aere itself would say it.
    private static func refuse(_ why: RemoteRefusal) -> Never {
        _ = HelperSocket.write(STDOUT_FILENO, RemoteWire.line(RemoteGreeting.refused(why)) + Data([0x0A]))
        exit(3)
    }
}

/// (Agents on other machines, 2026-12-29) `aere machine <id>`: what `ssh` reaches one of the person's other Macs through
/// (docs/features/agents-on-other-machines.md). Aere asks the person, opens the way and passes the bytes on; why it didn't is said in `ssh`'s
/// own place for that, where the agent reads it.
nonisolated enum HelperMachine {
    static func run(id: String, socketPath: String) -> Never {
        let fd: Int32
        switch HelperSocket.connect(socketPath) {
        case .success(let line): fd = line
        // An agent's sandbox. It hears which it is, or it asks the person to open Aere.
        case .failure(.other(EPERM)), .failure(.other(EACCES)): HelperText.fail("A sandbox around this command keeps it from reaching Aere. Ask for permission to run it outside the sandbox.", code: 3)
        case .failure: HelperText.fail("Aere isn't open on the Mac this command runs on.", code: 3)
        }
        guard HelperHello.send(fd, mode: "machine", argv: [id]) else { HelperText.fail("Aere closed the connection.", code: 3) }
        let reader = HelperLineReader(fd: fd)
        if let refusal = HelperHello.answer(reader) { HelperText.fail(refusal.message, code: refusal.code == "notAllowed" ? 2 : 3) }
        let early = reader.takeRemainder()
        if !early.isEmpty { _ = HelperSocket.write(STDOUT_FILENO, early) }
        Thread.detachNewThread {
            HelperAttach.pass(from: fd, to: STDOUT_FILENO)
            exit(0)
        }
        HelperAttach.pass(from: STDIN_FILENO, to: fd)
        // `ssh` is gone.
        shutdown(fd, SHUT_WR)
        Thread.sleep(forTimeInterval: 1)
        exit(0)
    }
}

nonisolated enum HelperDevices {
    static let usage = "usage: aere devices allow     lets the Mac that is asking right now open this Mac's projects"

    static func run(argv: [String], socketPath: String) -> Never {
        guard argv == ["allow"] else { HelperText.fail(usage, code: 64) }
        guard isatty(STDIN_FILENO) == 1 else {
            HelperText.fail("aere devices allow asks you a question: run it in a terminal (over SSH: ssh -t).", code: 2)
        }
        guard case .success(let fd) = HelperSocket.connect(socketPath), HelperHello.send(fd, mode: "devices") else {
            HelperText.fail("Aere isn't open on this Mac.", code: 3)
        }
        let reader = HelperLineReader(fd: fd)
        if let refusal = HelperHello.answer(reader) {
            HelperText.fail(refusal.message, code: refusal.code == "notAllowed" ? 2 : 3)
        }
        guard let line = reader.nextLine(), let asking = RemoteWire.read(RemoteDeviceQuestion.self, from: line) else {
            HelperText.fail("Aere closed the connection.", code: 3)
        }
        print("\(asking.name) wants to open this Mac's projects.")
        print("It shows the number \(asking.code) while it waits. Allow it only if yours does.")
        print("It can then read chats, send messages, answer questions from agents and open sites and servers that run here, until you remove it in Settings.")
        print("Type yes to allow: ", terminator: "")
        fflush(stdout)
        let isYes = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes"
        guard HelperSocket.write(fd, RemoteWire.line(RemoteDeviceAnswer(code: asking.code, allow: isYes)) + Data([0x0A])),
              let said = reader.nextLine(), let result = RemoteWire.read(RemoteDeviceResult.self, from: said) else {
            HelperText.fail("Aere closed the connection.", code: 3)
        }
        if let problem = result.problem { HelperText.fail(problem, code: 1) }
        print(isYes ? "Allowed. You can remove it in Settings, Your Machines." : "Not allowed.")
        exit(isYes ? 0 : 2)
    }
}
