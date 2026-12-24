//
//  RemoteLinuxUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Linux host) What the Mac has to know of a machine with Linux: noticing one without Aere, the command that puts Aere's
//  program there, and its cards, which the Mac reads as its own. The program itself is tested on Linux (linux/Tests).
//

@testable import AereAgentKit
@testable import Aere_Browser
import Foundation
import XCTest

final class RemoteLinuxUnitTests: XCTestCase {
    func testALinuxMachineWithoutAereIsNoticed() {
        func trouble(_ text: String) -> RemoteTrouble { RemoteTrouble(exitCode: RemoteSSH.missingExitCode, errorText: text, wasConnected: false) }
        XCTAssertEqual(trouble("Welcome!\naere-none Linux x86_64\n"), .aereMissingOnLinux(processor: "x86_64"))
        XCTAssertEqual(trouble("aere-none Darwin arm64\n"), .aereMissing)
        XCTAssertEqual(trouble("aere-none Linux\n"), .aereMissing)
        XCTAssertEqual(RemoteLinux.processor(inAnswer: "hello from .bashrc\nLinux aarch64\n"), "aarch64")
        XCTAssertEqual(RemoteLinux.processor(inAnswer: "Linux arm64\n"), "aarch64")
        XCTAssertNil(RemoteLinux.processor(inAnswer: "Darwin arm64\n"))
        XCTAssertNil(RemoteLinux.processor(inAnswer: "Linux ../../etc\n"))
        XCTAssertFalse(RemoteTrouble.aereMissingOnLinux(processor: "x86_64").triesAgain)
    }

    func testMachinesWithLinuxFromTailscaleOnlyWhereTheyAreOffered() {
        let status = Data("""
        {"Peer":{"a":{"HostName":"Mac mini","DNSName":"mini.t.ts.net.","OS":"macOS","Online":true},
                 "b":{"HostName":"workbox","DNSName":"workbox.t.ts.net.","OS":"linux","Online":true},
                 "c":{"HostName":"phone","DNSName":"phone.t.ts.net.","OS":"iOS","Online":true}}}
        """.utf8)
        XCTAssertEqual(RemoteSSH.tailscaleMachines(inStatus: status).map(\.name), ["Mac mini"])
        XCTAssertEqual(RemoteSSH.tailscaleMachines(inStatus: status, linux: true).map(\.name), ["Mac mini", "workbox"])
    }

    /// The command as `sh` runs it, in a home folder of the test's own.
    func testPuttingAereThere() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere linux \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let key = RemoteIdentity().id, target = try XCTUnwrap(RemoteTarget("box"))
        XCTAssertNil(RemoteLinux.installArguments(for: target, device: "x\"; rm -rf ~", name: "Mac"))
        let command = try XCTUnwrap(RemoteLinux.installArguments(for: target, device: key, name: "Sam's `x` $(y) \"Mac\"")?.last)

        func put(_ program: String) throws -> Int32 {
            let file = home.appendingPathComponent("program")
            try Data(program.utf8).write(to: file)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "gzip -c \"$HOME/program\" | \(command)"]
            process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
        let folder = home.appendingPathComponent(".local/share/aere/bin")
        XCTAssertEqual(try put("#!/bin/sh\nexit 1\n"), RemoteLinux.InstallProblem.doesNotRun.rawValue)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "nothing is left of it")
        XCTAssertEqual(try put("#!/bin/sh\n[ \"$1\" = version ] || exit 7\n"), RemoteLinux.InstallProblem.notStarted.rawValue)
        XCTAssertEqual(try put("#!/bin/sh\n[ \"$1\" = version ] || printf '%s\\n' \"$@\" > \"$HOME/said\"\n"), 0)
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("said"), encoding: .utf8), "devices\nadd\n\(key)\nSams x (y) Mac\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["aere"])
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: home.appendingPathComponent(".local/bin/aere").path), folder.path + "/aere")
    }

    func testAProgramForAnotherVersionIsNotOffered() throws {
        let file = RemoteLinux.Programs.File(url: try XCTUnwrap(URL(string: "https://example.com/a.gz")), sha256: "00", bytes: 1)
        XCTAssertEqual(RemoteLinux.Programs(version: RemoteLinux.version, files: ["x86_64": file]).file(for: "x86_64"), file)
        XCTAssertNil(RemoteLinux.Programs(version: RemoteLinux.version, files: ["x86_64": file]).file(for: "riscv64"))
        XCTAssertNil(RemoteLinux.Programs(version: "0", files: ["x86_64": file]).file(for: "x86_64"))
    }

    /// `RemoteHostCard` is spelled like the app's own card: each kind reads back as what it says.
    func testItsCardsAreTheMacsOwn() throws {
        let thread = UUID(), at = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let question = AgentChatQuestion(header: "Colour", text: "Which?", options: [.init(label: "Red", detail: "warm")], multiSelect: true, allowsOther: true)
        let pairs: [(RemoteHostCard.Kind, AgentPaneCard.Kind)] = [
            (.threadStarted(thread: thread, label: "t1", agent: "opencode", title: "Fix"), .threadStarted(thread: thread, label: "t1", agent: .opencode, title: "Fix")),
            (.asked(thread: thread, name: "t1 · Fix", text: "Go on"), .asked(thread: thread, name: "t1 · Fix", text: "Go on")),
            (.reportedBack(at: at), .reportedBack(at: at)),
            (.report(thread: thread, from: "t1 · Fix", text: "Done / \"ok\""), .report(thread: thread, from: "t1 · Fix", text: "Done / \"ok\"")),
            (.ended(thread: nil, from: "t1", text: "Last words", how: "Failed"), .ended(thread: nil, from: "t1", text: "Last words", how: "Failed")),
            (.permission(thread: thread, threadTitle: "Fix", requestID: "r", tool: "ls", toolKind: "execute", offersAlways: true, answer: nil),
             .permission(thread: thread, threadTitle: "Fix", requestID: "r", tool: "ls", toolKind: "execute", offersAlways: true, answer: nil)),
            (.question(thread: thread, threadTitle: "Fix", requestID: "r", question: question, answer: "Red"),
             .question(thread: thread, threadTitle: "Fix", requestID: "r", question: question, answer: "Red")),
            (.answered(agent: "Codex", answers: [.init(topic: "Colour", words: ["Red"], isSkipped: false)]),
             .answered(agent: "Codex", answers: [.init(topic: "Colour", words: ["Red"], isSkipped: false)])),
        ]
        for (written, meant) in pairs {
            let card = RemoteHostCard(written)
            let read = try JSONDecoder().decode(AgentPaneCard.self, from: Data(card.json.utf8))
            XCTAssertEqual(read.id, card.id)
            XCTAssertEqual(read.kind, meant)
        }
        // Every agent the program can start is one the app knows.
        for kind in ["claude", "codex", "antigravity", "opencode", "copilot"] { XCTAssertNotNil(AgentPaneAgentKind(rawValue: kind), kind) }
    }
}
