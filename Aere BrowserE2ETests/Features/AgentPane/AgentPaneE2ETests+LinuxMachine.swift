@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (Linux host) The Mac's side of a machine with Linux, which plays its part without SSH. Bug class: a person with a Linux machine
/// who is told to install an app there, a program that is put there without a press, a project there that can't be renamed or
/// removed. The program itself is tested on Linux (linux/Tests).
extension AgentPaneE2ETests {
    /// A machine with Linux, as the Mac hears it: Aere's program there, without a line of SSH.
    final class LinuxPipe: RemotePipe {
        /// What stays there between two connections.
        final class Machine {
            let identity = RemoteIdentity()
            var isInstalled = false
            var version = RemoteLinux.version
            var projects: [RemoteProject] = []
            var changes: [RemoteProjectChange] = []
            weak var pipe: LinuxPipe?
        }
        var onLine: ((Data) -> Void)?
        var onErrorText: ((String) -> Void)?
        var onEnd: ((Int32, String) -> Void)?
        private let there: Machine
        private var handshake: RemoteHostHandshake
        private var isIn = false
        private var number = 0

        init(_ there: Machine) {
            self.there = there
            handshake = RemoteHostHandshake(identity: there.identity, name: "workbox")
            there.pipe = self
        }
        func start() {
            guard !there.isInstalled else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.onEnd?(RemoteSSH.missingExitCode, "aere-none Linux x86_64\n") } }
        }
        func close() {}
        func send(_ line: Data) {
            guard there.isInstalled else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.isIn ? self.take(line) : self.greet(line) } }
        }
        private func greet(_ line: Data) {
            guard let greeting = RemoteWire.read(RemoteGreeting.self, from: line) else { return }
            switch handshake.receive(greeting) {
            case .send(let next): onLine?(RemoteWire.line(next))
            case .refuse(let why): onLine?(RemoteWire.line(RemoteGreeting.refused(why)))
            case .proved:
                isIn = true
                onLine?(RemoteWire.line(RemoteGreeting.welcome(app: there.version)))
                sayProjects()
            }
        }
        private func say(_ event: RemoteEvent) {
            number += 1
            onLine?(RemoteWire.line(RemoteNumbered(n: number, event: event)))
        }
        func sayProjects() {
            say(.projects(RemoteProjects(there.projects, opensPorts: true, agents: [.init(kind: "claude", name: "Claude Code"), .init(kind: "codex", name: "Codex")], linuxProgram: there.version)))
        }
        private func take(_ line: Data) {
            guard case .project(let id, let change)? = RemoteWire.read(RemoteRequest.self, from: line) else { return }
            there.changes.append(change)
            switch change {
            case .add("~/nothing", _, _): return say(.done(id: id, problem: "There is no folder ~/nothing on this machine."))
            case .add(let folder, _, _): there.projects.append(RemoteProject(id: UUID(), name: String(folder.split(separator: "/").last ?? "")))
            case .rename(let project, let name): there.projects = there.projects.map { old in var new = old; if old.id == project { new.name = name }; return new }
            case .remove(let project): there.projects.removeAll { $0.id == project }
            }
            say(.done(id: id, problem: nil))
            sayProjects()
        }
    }

    /// (Step 6) Someone with a Linux machine in their SSH settings: Aere sees that it isn't there, puts itself there after a
    /// press, and projects are made, renamed and removed from the sidebar.
    func testAereSetsItselfUpOnALinuxMachine() async throws {
        let (_, controller, window, _, _, _) = try await machinesRig()
        let there = LinuxPipe.Machine()
        RemoteMachines.pipeOverride = { _ in LinuxPipe(there) }
        var problem: String? = "The download didn\u{2019}t work. Check this Mac\u{2019}s internet connection and try again."
        RemoteLinuxInstaller.override = { machine in
            XCTAssertEqual(machine.address, "me@workbox")
            if problem == nil { there.isInstalled = true }
            return problem
        }
        addTeardownBlock { MainActor.assumeIsolated { RemoteLinuxInstaller.override = nil; RemoteSettings.testName = nil } }
        RemoteJoinGuide.show(in: window)
        let guide = try XCTUnwrap(RemoteJoinGuide.shown)
        func has(_ id: String) -> Bool { guide.view.window.flatMap { driver.findView(identifier: id, in: $0) } != nil }
        func press(_ id: String) throws {
            let sheet = try XCTUnwrap(guide.view.window)
            try XCTUnwrap(driver.findView(identifier: id, in: sheet) as? NSButton, id).performClick(nil)
        }
        guide.pick(.ssh)
        let field = try XCTUnwrap(guide.view.window.flatMap { driver.findView(identifier: "aere.guide.join.address", in: $0) } as? NSTextField)
        field.stringValue = "me@workbox"
        try press("aere.guide.join.connect")
        _ = await waitUntil(timeout: 5) { guide.page == .linux }
        XCTAssertEqual(guide.page, .linux, "it doesn't send the person to install an app there")
        XCTAssertFalse(there.isInstalled, "nothing is put there without a press")
        await paneSnapshot(try XCTUnwrap(guide.view.window), "machines-guide-linux")

        // It says why it didn't work, and the same button tries again.
        try press("aere.guide.join.install")
        _ = await waitUntil(timeout: 5) { has("aere.guide.join.problem") }
        XCTAssertEqual(guide.page, .linux)
        problem = nil
        try press("aere.guide.join.install")
        _ = await waitUntil(timeout: 5) { guide.page == .done }
        XCTAssertEqual(guide.page, .done, "and this Mac is let in with the same step")
        _ = await waitUntil(timeout: 5) { has("aere.guide.join.newProject") }
        guide.view.onClose?()
        let machine = try XCTUnwrap(RemoteMachines.shared.list.first)
        XCTAssertEqual(machine.name, "workbox")
        XCTAssertEqual(machine.isLinux, true)

        // The sidebar offers a project there; a refusal comes in that machine's words.
        window.layoutIfNeeded()
        let section = controller.rootView.sidebar.projectSection
        XCTAssertNotNil(driver.findView(identifier: "aere.agents.machine.0.newProject", in: window))
        controller.makeRemoteProject(folder: "~/nothing", agent: "codex", on: machine.id)
        _ = await waitUntil(timeout: 5) { window.attachedSheet.flatMap { self.driver.findView(identifier: "aere.remote.new.folder", in: $0) } != nil }
        let sheet = try XCTUnwrap(window.attachedSheet, "it asks again")
        XCTAssertEqual((driver.findView(identifier: "aere.remote.new.folder", in: sheet) as? NSTextField)?.stringValue, "~/nothing")
        window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        controller.makeRemoteProject(folder: " ~/code/site ", agent: "codex", on: machine.id)
        _ = await waitUntil(timeout: 5) { controller.isShowingRemoteProject }
        XCTAssertEqual(there.changes.last, .add(folder: "~/code/site", name: nil, agent: "codex"))
        let project = try XCTUnwrap(there.projects.first)
        XCTAssertEqual(controller.remote.open?.project, project.id, "the new one opens")

        // Rename and Remove are on right-click, as for a project of this Mac.
        let menu = try XCTUnwrap(section.remoteProjectMenu?(machine.id, project.id))
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.open, .rename, .delete]), [])
        RemoteSettings.testName = "Garden"
        let rename = try XCTUnwrap(menu.items.first { $0.identifier?.rawValue == "aere.menu.remote.rename" })
        menu.performActionForItem(at: menu.index(of: rename))
        _ = await waitUntil(timeout: 5) { RemoteMachines.shared.link(machine.id)?.project(project.id)?.name == "Garden" }
        XCTAssertEqual(there.changes.last, .rename(project: project.id, name: "Garden"))

        // Settings: an older program there is offered an update, and its agents aren't asked about this browser.
        XCTAssertTrue(RemoteSettingsView.status(machine).hasPrefix("Connected."))
        there.version = "0"
        there.pipe?.sayProjects()
        _ = await waitUntil(timeout: 5) { RemoteSettingsView.status(machine).contains("newer Aere") }
        XCTAssertTrue(RemoteSettingsView.status(machine).contains("Update Aere There"))
        XCTAssertNil(driver.findView(identifier: "aere.settings.machines.browser.0", in: window))
    }
}
