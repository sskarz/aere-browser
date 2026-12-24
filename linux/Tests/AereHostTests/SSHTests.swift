//
//  SSHTests.swift
//
//  (Linux host, 2026-12-23) The commands the Mac runs, through a real `sshd` of the test's own on this machine: finding no
//  Aere, putting it there, and connecting. Without OpenSSH's server here there is nothing to run it against.
//

import AereAgentKit
import Foundation
import XCTest

final class SSHTests: XCTestCase {
    private var machine: Machine!
    private var target: RemoteTarget!

    override func setUpWithError() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"), "no OpenSSH server on this machine")
        machine = try Machine()
        machine.environment["AERE_HOME"] = nil
        let home = machine.home.path, port = Int.random(in: 20_000..<30_000)
        for key in ["host", "me"] { XCTAssertEqual(machine.run(["-q", "-t", "ed25519", "-N", "", "-f", "\(home)/\(key)"], program: "/usr/bin/ssh-keygen").status, 0) }
        let path = machine.environment["PATH"]!
        try """
            Port \(port)
            ListenAddress 127.0.0.1
            HostKey \(home)/host
            AuthorizedKeysFile \(home)/me.pub
            StrictModes no
            UsePAM no
            PidFile \(home)/sshd.pid
            SetEnv HOME=\(home) PATH=\(path) SHELL=/bin/sh
            """.write(toFile: home + "/sshd_config", atomically: true, encoding: .utf8)
        try """
            Host box
              HostName 127.0.0.1
              Port \(port)
              IdentityFile \(home)/me
              IdentitiesOnly yes
              UserKnownHostsFile \(home)/known
              StrictHostKeyChecking no
            """.write(toFile: home + "/ssh_config", atomically: true, encoding: .utf8)
        try? FileManager.default.createDirectory(atPath: "/run/sshd", withIntermediateDirectories: true)
        // It goes to the background itself. (With -D it closes the file Foundation's Process watches it by, which then waits
        // for its end and for no other's.)
        XCTAssertEqual(machine.run(["-f", home + "/sshd_config", "-E", home + "/sshd.log"], program: "/usr/sbin/sshd").status, 0)
        target = RemoteTarget("box")
        for _ in 0..<50 where ssh(["box", "true"]).status != 0 { usleep(100_000) }
    }

    override func tearDown() {
        guard let machine else { return }
        _ = machine.run(["stop", "--now"], program: machine.home.path + "/.local/share/aere/bin/aere")
        let pid = try? String(contentsOfFile: machine.home.path + "/sshd.pid", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        if let pid = pid.flatMap({ pid_t($0) }) { kill(pid, SIGTERM) }
        machine.end()
    }

    /// As the Mac's Aere runs it, with the test's own configuration in front.
    private func ssh(_ arguments: [String], input: URL? = nil) -> (status: Int32, text: String, errors: String) {
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: RemoteSSH.program)
        process.arguments = ["-F", machine.home.path + "/ssh_config"] + arguments
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = input.flatMap { try? FileHandle(forReadingFrom: $0) } ?? FileHandle.nullDevice
        try! process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let problem = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, text, problem)
    }

    func testTheMacPutsAereThereAndConnects() throws {
        let attach = try XCTUnwrap(RemoteSSH.arguments(for: target))
        let nothing = ssh(attach)
        guard case .aereMissingOnLinux(let processor) = RemoteTrouble(exitCode: nothing.status, errorText: nothing.errors, wasConnected: false) else {
            return XCTFail("\(nothing)")
        }
        XCTAssertTrue(["x86_64", "aarch64"].contains(processor))

        let identity = RemoteIdentity()
        let install = try XCTUnwrap(RemoteLinux.installArguments(for: target, device: identity.id, name: "Sam's \"$(touch /tmp/x)\" Laptop"))
        // Half a download changes nothing.
        let home = machine.home.path, packed = home + "/aere.gz", folder = home + "/.local/share/aere/bin"
        XCTAssertEqual(machine.run(["-c", "gzip -1 -c '\(Machine.program)' > '\(packed)'; head -c 100000 '\(packed)' > '\(packed).half'; echo no | gzip -c > '\(packed).no'"], program: "/bin/sh").status, 0)
        XCTAssertEqual(ssh(install, input: URL(fileURLWithPath: packed + ".half")).status, RemoteLinux.InstallProblem.notWritten.rawValue)
        XCTAssertEqual(ssh(install, input: URL(fileURLWithPath: packed + ".no")).status, RemoteLinux.InstallProblem.doesNotRun.rawValue)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder), [])
        let done = ssh(install, input: URL(fileURLWithPath: packed))
        XCTAssertEqual(done.status, 0, done.errors)
        XCTAssertEqual(done.text, "Added Sams (touch /tmp/x) Laptop.\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder), ["aere"])
        XCTAssertEqual(machine.run(["version"], program: home + "/.local/bin/aere").text, RemoteLinux.version)

        // In at once, and an agent answers.
        // (A shell in between, for the same reason as `sshd` above.)
        let mac = try Mac(machine, identity: identity, command: ["/bin/sh", "-c", "\"$@\"; exit $?", "sh", RemoteSSH.program, "-F", home + "/ssh_config"] + attach)
        guard case .welcome = mac.greet() else { return XCTFail("not let in") }
        XCTAssertTrue(mac.until { mac.projects?.agents?.isEmpty == false })
        XCTAssertEqual(mac.projects?.linuxProgram, RemoteLinux.version)
        XCTAssertNil(mac.press { .project(id: $0, .add(folder: "~", name: "Home", agent: "opencode")) })
        mac.until { mac.first != nil }
        let project = try XCTUnwrap(mac.first).id
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: nil, text: "say through ssh") })
        mac.until { mac.first?.coordinator != nil }
        let chat = try XCTUnwrap(mac.first?.coordinator).id
        _ = mac.watch(chat)
        XCTAssertTrue(mac.until { mac.texts(chat) == ["through ssh"] })
        // An update is put over the one that runs.
        XCTAssertEqual(ssh(install, input: URL(fileURLWithPath: packed)).status, 0)
        XCTAssertNil(mac.press { .send(id: $0, project: project, chat: chat, text: "tool names") })
        XCTAssertTrue(mac.until { mac.texts(chat).last?.hasPrefix("list_threads") == true })
        mac.close()
        // The line is gone, the program stays.
        XCTAssertTrue(machine.run(["status"], program: folder + "/aere").text.hasPrefix("Aere is running"))
    }
}
