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
            /// It doesn't know this Mac: both show digits until `letIn`.
            var asks = false
            var agents: [RemoteAgent] = [.init(kind: "claude", name: "Claude Code"), .init(kind: "codex", name: "Codex")]
            /// What it finds when it is asked to look again.
            var installedSince: [RemoteAgent] = []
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
            case .proved(_, _, _, let code):
                guard !there.asks else { onLine?(RemoteWire.line(RemoteGreeting.waiting(code: code))); return }
                letIn()
            }
        }
        func letIn() {
            isIn = true
            onLine?(RemoteWire.line(RemoteGreeting.welcome(app: there.version)))
            sayProjects()
        }
        private func say(_ event: RemoteEvent) {
            number += 1
            onLine?(RemoteWire.line(RemoteNumbered(n: number, event: event)))
        }
        func sayProjects() {
            say(.projects(RemoteProjects(there.projects, capabilities: [.opensPorts], agents: there.agents, linuxProgram: there.version)))
        }
        private func take(_ line: Data) {
            guard case .project(let id, let change)? = RemoteWire.read(RemoteRequest.self, from: line) else { return }
            there.changes.append(change)
            switch change {
            case .add("~/nothing", _, _, _, _): return say(.done(id: id, problem: "There is no folder ~/nothing on this machine."))
            case .add(let folder, let name, _, _, _): there.projects.append(RemoteProject(id: UUID(), name: name ?? String(folder.split(separator: "/").last ?? "")))
            case .rename(let project, let name): there.projects = there.projects.map { old in var new = old; if old.id == project { new.name = name }; return new }
            case .remove(let project): there.projects.removeAll { $0.id == project }
            case .makeFolder, .mute, .archive, .unarchive, .icon, .newCoordinator, .folder, .part, .disallow, .instruct, .model, .modelEffort, .resetModels, .agentItem, .agentsMay, .agentChange: break
            case .lookForAgents:
                there.agents += there.installedSince
                sayProjects()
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
        // (Otherwise the guide lists the real Tailscale machines of this Mac.)
        RemoteChecks.override = RemoteChecks(login: .on, staysAwake: true, agent: nil, tailscale: .missing)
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

        // The sidebar offers a project there, and no chat outside one; a refusal comes in that machine's words.
        window.layoutIfNeeded()
        let section = controller.rootView.sidebar.projectSection
        XCTAssertNotNil(driver.findView(identifier: "aere.agents.machine.0.plus", in: window))
        XCTAssertEqual(controller.machinePlusMenu(machine.id).items.map(\.title), ["New Project\u{2026}"])
        func make(_ folder: String) async -> String? {
            await withCheckedContinuation { continuation in
                controller.makeRemoteProject(ProjectSheetResult(name: "Site", icon: .stamp(.leaf, .moss), folders: [], coordinator: .codex, machine: machine.id, remoteFolder: folder)) {
                    continuation.resume(returning: $0)
                }
            }
        }
        let refused = await make("~/nothing")
        XCTAssertEqual(refused, "There is no folder ~/nothing on this machine.")
        XCTAssertFalse(controller.isShowingRemoteProject)
        let made = await make("~/code/site")
        XCTAssertNil(made)
        _ = await waitUntil(timeout: 5) { controller.isShowingRemoteProject }
        XCTAssertEqual(there.changes.last, .add(folder: "~/code/site", name: "Site", agent: "codex", icon: RemoteOut.icon(.stamp(.leaf, .moss))))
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
        let settings = RemoteSettingsView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: 700))
        XCTAssertEqual(settings.machineRows.map(\.name), ["workbox"])
        XCTAssertNil(settings.menu(machine.id, at: nil)?.items.first { $0.identifier?.rawValue == "aere.menu.machine.browser" })
    }

    /// (Review) A Linux machine that another Mac set up, and that has no agent yet. It can't say what it is before it let this Mac
    /// in: "press Allow there" would send the person to a screen that isn't there. And an agent they install meanwhile is found.
    func testASecondMacIsToldWhatToTypeOnALinuxMachine() async throws {
        let (_, controller, window, _, _, _) = try await machinesRig()
        let there = LinuxPipe.Machine()
        there.isInstalled = true
        there.asks = true
        there.agents = []
        RemoteMachines.pipeOverride = { _ in LinuxPipe(there) }
        RemoteChecks.override = RemoteChecks(login: .on, staysAwake: true, agent: nil, tailscale: .missing)
        RemoteLinuxInstaller.runsLinuxOverride = { $0.address == "me@workbox" }
        addTeardownBlock { MainActor.assumeIsolated { RemoteLinuxInstaller.runsLinuxOverride = nil } }
        RemoteJoinGuide.show(in: window)
        let guide = try XCTUnwrap(RemoteJoinGuide.shown)
        let sheet = try XCTUnwrap(guide.view.window)
        try XCTUnwrap(driver.findView(identifier: "aere.guide.join.address", in: sheet) as? NSTextField).stringValue = "me@workbox"
        try XCTUnwrap(driver.findView(identifier: "aere.guide.join.connect", in: sheet) as? NSButton).performClick(nil)
        func says(_ words: String) -> Bool { Self.texts(in: guide.view).contains { $0.contains(words) } }
        _ = await waitUntil(timeout: 5) { says("aere devices allow") }
        XCTAssertTrue(says("aere devices allow"))
        XCTAssertFalse(says("Press Allow there"))

        there.pipe?.letIn()
        _ = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.guide.join.lookAgain", in: sheet) != nil }
        XCTAssertNil(driver.findView(identifier: "aere.guide.join.newProject", in: sheet), "without an agent there is nothing to make one with")
        there.installedSince = [.init(kind: "codex", name: "Codex")]
        try XCTUnwrap(driver.findView(identifier: "aere.guide.join.lookAgain", in: sheet) as? NSButton).performClick(nil)
        _ = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.guide.join.newProject", in: sheet) != nil }
        XCTAssertNotNil(driver.findView(identifier: "aere.guide.join.newProject", in: sheet))
        guide.view.onClose?()

        // The same from the sidebar, for someone who closed the guide at that point.
        there.agents = []
        there.pipe?.sayProjects()
        let id = try XCTUnwrap(RemoteMachines.shared.list.first).id
        _ = await waitUntil(timeout: 5) { RemoteMachines.shared.link(id)?.agents == [] }
        RemotePlaces.lookForAgents(on: id)
        _ = await waitUntil(timeout: 5) { RemoteMachines.shared.link(id)?.agents?.isEmpty == false }
        XCTAssertNil(RemotePlaces.place(try XCTUnwrap(RemoteMachines.shared.machine(id))).problem, "it looked again and found one")
        XCTAssertTrue(RemotePlaces.place(try XCTUnwrap(RemoteMachines.shared.machine(id))).needsFolder)
    }

    /// (Review) Closing the guide while the program is on its way ends that.
    func testClosingTheGuideStopsPuttingAereThere() async throws {
        let (_, _, window, _, _, _) = try await machinesRig()
        let there = LinuxPipe.Machine()
        RemoteMachines.pipeOverride = { _ in LinuxPipe(there) }
        RemoteChecks.override = RemoteChecks(login: .on, staysAwake: true, agent: nil, tailscale: .missing)
        var began = false, wasEnded = false
        RemoteLinuxInstaller.override = { _ in
            began = true
            do { try await Task.sleep(for: .seconds(20)) } catch { wasEnded = true }
            return nil
        }
        addTeardownBlock { MainActor.assumeIsolated { RemoteLinuxInstaller.override = nil } }
        RemoteJoinGuide.show(in: window)
        let guide = try XCTUnwrap(RemoteJoinGuide.shown)
        let sheet = try XCTUnwrap(guide.view.window)
        try XCTUnwrap(driver.findView(identifier: "aere.guide.join.address", in: sheet) as? NSTextField).stringValue = "me@workbox"
        try XCTUnwrap(driver.findView(identifier: "aere.guide.join.connect", in: sheet) as? NSButton).performClick(nil)
        _ = await waitUntil(timeout: 5) { guide.page == .linux }
        try XCTUnwrap(driver.findView(identifier: "aere.guide.join.install", in: sheet) as? NSButton).performClick(nil)
        _ = await waitUntil(timeout: 5) { began }
        guide.view.onClose?()
        _ = await waitUntil(timeout: 5) { wasEnded }
        XCTAssertTrue(wasEnded)
        XCTAssertEqual(RemoteMachines.shared.list, [])
    }

    private static func texts(in view: NSView) -> [String] {
        ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap { texts(in: $0) }
    }
}
