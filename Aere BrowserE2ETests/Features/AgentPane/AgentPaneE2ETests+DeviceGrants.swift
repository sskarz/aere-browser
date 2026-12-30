@testable import Aere_Browser
import AereAgentKit
import AppKit
import CoreVideo
import XCTest

/// (Screen and terminal) What a device may on this Mac besides its projects, from the question on this Mac's screen to the shell. Bug class: a
/// terminal that opens without the yes of the person here, goes on after they took it back, or a yes that something else than this Mac gave.
extension AgentPaneE2ETests {
    /// A phone's side of its streams.
    @MainActor
    private final class Reach {
        let phone: Phone
        private(set) lazy var desk = RemoteBytesDesk { [weak self] stream, message in self?.phone.ask(.stream(stream, message)) }
        private(set) var problem: RemoteBytesProblem?
        private(set) var isOver = false
        private(set) var text = ""
        private var reader = RemoteTerminalReader()

        init(_ phone: Phone) {
            self.phone = phone
            phone.onEvent = { [weak self] event in if case .stream(let stream, let message) = event { self?.desk.hear(message, on: stream) } }
        }
        /// The last that was said about what it may.
        var state: RemoteGrantState? { phone.events.lazy.compactMap { if case .grants(let state) = $0 { state } else { nil } }.last }
        var terminals: [RemoteTerminal] { phone.events.lazy.compactMap { if case .terminals(let list) = $0 { list } else { nil } }.last ?? [] }

        @discardableResult
        func openTerminal(_ id: UUID = UUID()) -> RemoteBytesEnd {
            (problem, isOver, text) = (nil, false, "")
            reader = RemoteTerminalReader()
            let end = desk.open(.terminal, RemoteTerminalOpening(terminal: id, size: .init(80, 24)))
            reader.onBytes = { [weak self] in self?.text += String(decoding: $0, as: UTF8.self) }
            reader.onLost = { [weak self] problem in
                self?.problem = problem
                self?.isOver = true
            }
            // (Its shell ended, which is said before the stream is over.)
            reader.onExit = { [weak self] _ in self?.isOver = true }
            reader.take(up: end)
            return end
        }
        func type(_ text: String) { reader.type(Data(text.utf8)) }
    }

    /// Without the guard's half second, and with nothing left behind.
    private func grantsRig() async throws -> (NSWindow, Reach) {
        let (_, _, window, _, _, _) = try await machinesRig()
        let delay = RemoteGrantCardView.answerGuardDelay
        RemoteGrantCardView.answerGuardDelay = 0
        addTeardownBlock { MainActor.assumeIsolated {
            RemoteGrantCardView.answerGuardDelay = delay
            MacTerminals.shared.closeAll()
        } }
        return (window, Reach(try await allowedPhone()))
    }

    private func press(_ id: String, _ window: NSWindow) throws {
        window.layoutIfNeeded()
        try XCTUnwrap(driver.findView(identifier: id, in: window) as? NSButton, id).performClick(nil)
    }

    func testATerminalOpensOnlyAfterAYesAtThisMac() async throws {
        let (window, reach) = try await grantsRig()
        let phone = reach.phone, device = phone.identity.id
        _ = await waitUntil(timeout: 5) { reach.state != nil }
        XCTAssertEqual(reach.state?.grants, RemoteGrants.none, "letting a phone in allows nothing of this")
        reach.openTerminal()
        _ = await waitUntil(timeout: 5) { reach.isOver }
        XCTAssertEqual(reach.problem, .notAllowed)
        XCTAssertTrue(MacTerminals.shared.list.isEmpty)

        // It asks, and the person here says no.
        RemoteHostGrants.coolDown = 60
        phone.ask(.askGrant(id: "1", .terminal))
        _ = await waitUntil(timeout: 5) { RemoteHostGrants.shared.shownCard != nil && reach.state?.asking == .terminal }
        XCTAssertEqual(reach.state?.asking, .terminal)
        await paneSnapshot(window, "machines-grant-card-light")
        try press("aere.remoteGrantCard.deny", window)
        _ = await waitUntil(timeout: 5) { reach.state?.saidNo == .terminal }
        XCTAssertEqual(reach.state?.saidNo, .terminal)
        phone.ask(.askGrant(id: "2", .terminal))
        _ = await waitUntil(timeout: 5) { phone.answer(to: "2") != nil }
        XCTAssertNotNil(phone.answer(to: "2") ?? nil, "it can't go on asking")
        XCTAssertNil(RemoteHostGrants.shared.shownCard)

        // A yes, given in Settings: the shell is the person's own.
        RemoteHostGrants.shared.set(.init(terminal: true), for: device)
        _ = await waitUntil(timeout: 5) { reach.state?.grants.terminal == true }
        reach.openTerminal()
        reach.type("echo $((6 * 7))-fern\n")
        _ = await waitUntil(timeout: 15) { reach.text.contains("42-fern") }
        XCTAssertTrue(reach.text.contains("42-fern"), reach.text)
        _ = await waitUntil(timeout: 5) { reach.terminals.count == 1 }
        XCTAssertEqual(reach.terminals.count, 1)

        // Taken back: the shell is over at once, there too.
        RemoteHostGrants.shared.set(.none, for: device)
        XCTAssertTrue(MacTerminals.shared.list.isEmpty)
        _ = await waitUntil(timeout: 5) { reach.isOver && reach.terminals.isEmpty }
        XCTAssertTrue(reach.isOver)
        XCTAssertTrue(reach.terminals.isEmpty)
        reach.openTerminal()
        _ = await waitUntil(timeout: 5) { reach.isOver }
        XCTAssertEqual(reach.problem, .notAllowed)
    }

    /// Another Mac's terminal, from this one's side: whoever sits here shows who they are, then the person there says yes, and what is typed here
    /// runs there. (Only the password is a stand-in: `RemoteUnlock.fake`.)
    func testAnotherMacsTerminalNeedsThePasswordHereAndAYesThere() async throws {
        let (_, controller, window, _, _, pipes) = try await machinesRig()
        let delay = RemoteGrantCardView.answerGuardDelay
        RemoteGrantCardView.answerGuardDelay = 0
        RemoteUnlock.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated {
            RemoteGrantCardView.answerGuardDelay = delay
            RemoteUnlock.resetForTests()
            MacTerminals.shared.closeAll()
        } }
        let (machine, link) = try await addMachine()
        _ = await waitUntil(timeout: 5) { link.grants?.offers(.terminal) == true }
        let there = MacTerminals.shared, password = RemoteUnlock.fake
        func panel() throws -> TerminalPanel { try XCTUnwrap(controller.remotePage.machinePanel) }
        func open() {
            controller.openMachineTerminal(machine.id)
            window.layoutIfNeeded()
        }
        /// What that Mac wrote, over every line there was.
        func wrote(_ text: String) -> Bool {
            let bytes = pipes.all.flatMap(\.heard).reduce(into: Data()) { if case .stream(_, .bytes(let some)) = $1 { $0 += some } }
            return String(decoding: bytes, as: UTF8.self).contains(text)
        }
        func isOpen() -> Bool {
            window.layoutIfNeeded()
            return controller.remotePage.machinePanel.flatMap { panel in panel.selected.flatMap { panel.screens[$0] } }?.reader.isOn == true
        }

        // Without the password nothing opens, and nobody there is asked.
        password.nextResult = .cancelled
        open()
        _ = await waitUntil(timeout: 5) { password.reasons.count == 1 && !controller.isShowingRemoteProject }
        XCTAssertEqual(password.reasons, ["open Mac mini here"])
        XCTAssertFalse(controller.isShowingRemoteProject, "the page goes again")
        _ = await waitUntil(timeout: 1) { RemoteHostGrants.shared.asking != nil }
        XCTAssertNil(RemoteHostGrants.shared.asking)
        XCTAssertTrue(there.list.isEmpty)

        // With it the person there is asked, and nothing runs before their yes.
        password.nextResult = .success
        open()
        _ = await waitUntil(timeout: 5) { RemoteHostGrants.shared.shownCard != nil }
        XCTAssertEqual(password.reasons.count, 2)
        XCTAssertTrue(there.list.isEmpty)
        try press("aere.remoteGrantCard.allow", window)
        _ = await waitUntil(timeout: 10) { there.list.count == 1 && isOpen() }
        XCTAssertEqual(there.list.count, 1)
        try panel().focus()
        XCTAssertTrue(controller.isTypingInTerminal)
        driver.typeKeys("expr 6000 + 214", in: window)
        driver.pressReturn(in: window)
        _ = await waitUntil(timeout: 15) { wrote("6214") }
        XCTAssertTrue(wrote("6214"), "typed here, run there")

        // The line breaks and comes back: the same one goes on.
        let first = try XCTUnwrap(there.list.first?.id)
        pipes.all.last?.end(255, "")
        _ = await waitUntil(timeout: 15) { pipes.all.count > 1 && link.isOn && isOpen() }
        XCTAssertEqual(there.list.map(\.id), [first])
        try panel().focus()
        driver.typeKeys("expr 7000 + 325", in: window)
        driver.pressReturn(in: window)
        _ = await waitUntil(timeout: 15) { wrote("7325") }
        XCTAssertTrue(wrote("7325"))

        // This Mac is locked: the page closes up and asks again, and the shell there goes on.
        controller.remotePage.closeUp()
        XCTAssertEqual(try panel().source.obstacle, .locked(name: "Mac mini"))
        XCTAssertTrue(try panel().screens.isEmpty)
        try press("aere.terminal.button", window)
        _ = await waitUntil(timeout: 10) { password.reasons.count == 3 && isOpen() }
        XCTAssertEqual(password.reasons.count, 3)
        XCTAssertEqual(there.list.map(\.id), [first])

        // ⌘W on one where something runs asks first, then ends it there.
        try panel().focus()
        driver.typeKeys("sleep 500", in: window)
        driver.pressReturn(in: window)
        _ = await waitUntil(timeout: 10) { link.terminals.first?.isBusy == true }
        XCTAssertTrue(controller.perform(.closeTab))
        XCTAssertEqual(there.list.count, 1, "not without an answer")
        let question = try XCTUnwrap(ItemDeleteConfirm.last)
        XCTAssertTrue(question.questionLabel.stringValue.hasPrefix("End sleep?"), question.questionLabel.stringValue)
        question.confirm()
        _ = await waitUntil(timeout: 5) { there.list.isEmpty }
        XCTAssertTrue(there.list.isEmpty)

        // Switched off there while one is open here: it is over at once, and the page says what it needs.
        try panel().openNew()
        _ = await waitUntil(timeout: 10) { there.list.count == 1 && isOpen() }
        let device = try XCTUnwrap(RemoteHost.shared.devices.first?.id)
        RemoteHostGrants.shared.set(.none, for: device)
        XCTAssertTrue(there.list.isEmpty)
        _ = await waitUntil(timeout: 5) { if case .asks? = try? panel().source.obstacle { true } else { false } }
        XCTAssertEqual(try panel().source.obstacle, .asks(name: "Mac mini", isAsked: false, saidNo: false))
        _ = await waitUntil(timeout: 1) { RemoteHostGrants.shared.asking != nil }
        XCTAssertNil(RemoteHostGrants.shared.asking, "only the person asks again")
    }

    /// Another Mac's screen, from this one's side: nothing is seen before the yes there, the line and pill are there while it is, using it is a yes of
    /// its own, and Stop there ends it. (The picture is a drawn one, and what a device would press is only listened to.)
    func testAnotherMacsScreenIsSeenThenUsedThenStopped() async throws {
        let (_, controller, window, _, _, _) = try await machinesRig()
        let delay = RemoteGrantCardView.answerGuardDelay
        RemoteGrantCardView.answerGuardDelay = 0
        RemoteUnlock.resetForTests()
        RemoteUnlock.fake.nextResult = .success
        ScreenCamera.drawn = { size in
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
            guard let made else { return nil }
            CVPixelBufferLockBaseAddress(made, [])
            for (plane, value) in [(0, Int32(180)), (1, Int32(128))] { memset(CVPixelBufferGetBaseAddressOfPlane(made, plane), value, CVPixelBufferGetBytesPerRowOfPlane(made, plane) * CVPixelBufferGetHeightOfPlane(made, plane)) }
            CVPixelBufferUnlockBaseAddress(made, [])
            return made
        }
        var acts: [RemoteHandAct] = []
        ScreenHands.onAct = { acts.append($0) }
        addTeardownBlock { MainActor.assumeIsolated {
            RemoteGrantCardView.answerGuardDelay = delay
            RemoteUnlock.resetForTests()
            // (While what is let go is still only listened to.)
            MacScreen.shared.shares.forEach { $0.leave() }
            ScreenCamera.drawn = nil
            ScreenHands.onAct = nil
        } }
        let (machine, link) = try await addMachine()
        _ = await waitUntil(timeout: 5) { link.grants?.offers(.screen) == true }
        let device = try XCTUnwrap(RemoteHost.shared.devices.first?.id), there = MacScreen.shared

        // Asked for, and not seen before the yes.
        controller.openMachineScreen(machine.id)
        window.layoutIfNeeded()
        _ = await waitUntil(timeout: 5) { RemoteHostGrants.shared.shownCard != nil }
        XCTAssertTrue(there.shares.isEmpty)
        try press("aere.remoteGrantCard.allow", window)
        let panel = try XCTUnwrap(controller.remotePage.screenPanel), sight = panel.sight
        _ = await waitUntil(timeout: 15) { sight.state == .live }
        XCTAssertEqual(sight.state, .live)
        XCTAssertEqual(RemoteHostGrants.shared.grants(of: device).screen, .look, "Allow is for looking")
        XCTAssertFalse(RemoteHostGrants.shared.grants(of: device).terminal, "and for nothing else")
        let share = try XCTUnwrap(there.shares.first)
        XCTAssertTrue(ScreenShareMarks.shared.shows(share), "nobody is watched without seeing it")

        // It may only look: what it does all the same comes to nothing.
        sight.does(.key(0, isDown: true))
        _ = await waitUntil(timeout: 1) { !acts.isEmpty }
        XCTAssertTrue(acts.isEmpty)
        XCTAssertFalse(there.isUsed)

        // Using it is another question.
        panel.toggleControl()
        _ = await waitUntil(timeout: 5) { RemoteHostGrants.shared.shownCard != nil }
        try press("aere.remoteGrantCard.allow", window)
        _ = await waitUntil(timeout: 5) { sight.control == .on && panel.isInUse }
        XCTAssertTrue(panel.isInUse)
        // (Whoever moves this Mac's own mouse goes first, for a second.)
        for _ in 0..<5 where !acts.contains(.key(0, isDown: true)) {
            sight.does(.key(0, isDown: true))
            _ = await waitUntil(timeout: 1.2) { acts.contains(.key(0, isDown: true)) }
        }
        XCTAssertTrue(acts.contains(.key(0, isDown: true)))
        XCTAssertFalse(ScreenHands.isPersonHere, "nor can it answer a question about devices now")

        // Stop there: over at once, what was down is up, and it can't come back by itself.
        there.stop(device)
        _ = await waitUntil(timeout: 5) { sight.state == .stopped }
        XCTAssertEqual(sight.state, .stopped)
        XCTAssertEqual(acts.last, .key(0, isDown: false))
        XCTAssertTrue(there.shares.isEmpty)
        sight.tryAgain()
        _ = await waitUntil(timeout: 1) { !there.shares.isEmpty }
        XCTAssertTrue(there.shares.isEmpty)
    }

    /// The card is answered with Allow, and the phone's next try gets in.
    func testAllowOnTheCardLetsItIn() async throws {
        let (window, reach) = try await grantsRig()
        reach.phone.ask(.askGrant(id: "1", .terminal))
        _ = await waitUntil(timeout: 5) { RemoteHostGrants.shared.shownCard != nil }
        try press("aere.remoteGrantCard.allow", window)
        _ = await waitUntil(timeout: 5) { reach.state?.grants.terminal == true }
        XCTAssertEqual(reach.state?.grants, RemoteGrants(terminal: true), "and nothing it didn't ask for")
        XCTAssertNil(reach.state?.asking)
        XCTAssertNil(RemoteHostGrants.shared.shownCard)
    }

    /// Presses that were meant for what was there before the card don't count.
    func testACardThatJustCameTakesNoPress() async throws {
        let (window, reach) = try await grantsRig()
        RemoteGrantCardView.answerGuardDelay = 30
        reach.phone.ask(.askGrant(id: "1", .terminal))
        _ = await waitUntil(timeout: 5) { RemoteHostGrants.shared.shownCard != nil }
        try press("aere.remoteGrantCard.allow", window)
        XCTAssertNotNil(RemoteHostGrants.shared.asking)
        XCTAssertEqual(RemoteHostGrants.shared.grants(of: reach.phone.identity.id), RemoteGrants.none)
    }

    /// The list of devices is a setting that any program of this user can write.
    func testAYesThatThisMacDidntGiveDoesntCount() async throws {
        let (_, reach) = try await grantsRig()
        let device = reach.phone.identity.id, host = RemoteHost.shared, grants = RemoteHostGrants.shared
        var forged = host.devices
        let place = try XCTUnwrap(forged.firstIndex { $0.id == device })
        forged[place].grants = RemoteGrants(terminal: true)
        forged[place].grantVoucher = "yes"
        host.setDevices(forged)
        XCTAssertEqual(grants.grants(of: device), RemoteGrants.none)

        // Nor does one it gave and took back, put there again.
        grants.set(.init(terminal: true), for: device)
        XCTAssertTrue(grants.grants(of: device).terminal)
        let before = host.devices
        grants.set(.none, for: device)
        host.setDevices(before)
        XCTAssertEqual(grants.grants(of: device), RemoteGrants.none, "an old yes stays over")
        reach.openTerminal()
        _ = await waitUntil(timeout: 5) { reach.isOver }
        XCTAssertEqual(reach.problem, .notAllowed)
    }

    /// What macOS still keeps back stands in Your Machines, with the way there, one after the other, and goes when it is allowed.
    func testSettingsSayWhatMacOSKeepsBack() async throws {
        let (window, reach) = try await grantsRig()
        let grants = RemoteHostGrants.shared, device = reach.phone.identity.id
        var opened: [String] = []
        RemoteGuideLinks.onOpen = { opened.append($0.absoluteString) }
        MacScreen.systemForTests = (false, false)
        addTeardownBlock { MainActor.assumeIsolated {
            RemoteGuideLinks.onOpen = nil
            MacScreen.systemForTests = nil
        } }
        let page = RemoteSettingsView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: 900))
        try XCTUnwrap(window.contentView).addSubview(page)
        addTeardownBlock { MainActor.assumeIsolated { page.removeFromSuperview() } }
        page.refresh()
        XCTAssertTrue(page.systemRow.isHidden, "nobody may see it")

        grants.set(.init(terminal: true), for: device)
        page.refresh()
        XCTAssertTrue(page.systemRow.isHidden, "a terminal needs nothing of macOS")

        grants.set(.init(screen: .control), for: device)
        page.refresh()
        XCTAssertFalse(page.systemRow.isHidden)
        try press("aere.settings.machines.system.open", window)
        XCTAssertTrue(opened.last?.hasSuffix("Privacy_ScreenCapture") == true, "\(opened)")

        MacScreen.systemForTests = (true, false)
        page.refresh()
        XCTAssertFalse(page.systemRow.isHidden)
        XCTAssertTrue(page.systemRow.notes.first?.stringValue.contains("Override System Protections") == true, "macOS' own button for the whole screen")
        try press("aere.settings.machines.system.open", window)
        XCTAssertTrue(opened.last?.hasSuffix("Privacy_Accessibility") == true, "\(opened)")

        grants.set(.init(screen: .look), for: device)
        page.refresh()
        XCTAssertTrue(page.systemRow.isHidden, "to look it needs no more")
        grants.set(.init(screen: .control), for: device)
        MacScreen.systemForTests = (true, true)
        page.refresh()
        XCTAssertTrue(page.systemRow.isHidden)
    }

    /// One device's yes is its own, and stays when another's changes; a device that was removed has none when it is back.
    func testAYesIsForOneDeviceUntilItIsRemoved() async throws {
        let (_, reach) = try await grantsRig()
        let other = try await allowedPhone(), grants = RemoteHostGrants.shared
        let first = reach.phone.identity.id, second = other.identity.id
        grants.set(.init(terminal: true), for: first)
        XCTAssertEqual(grants.grants(of: second), RemoteGrants.none)
        grants.set(.init(terminal: true), for: second)
        grants.set(.none, for: second)
        XCTAssertTrue(grants.grants(of: first).terminal)

        let old = try XCTUnwrap(RemoteHost.shared.devices.first { $0.id == first })
        RemoteHost.shared.remove(first)
        XCTAssertEqual(grants.grants(of: first), RemoteGrants.none)
        RemoteHost.shared.setDevices(RemoteHost.shared.devices + [old])
        XCTAssertEqual(grants.grants(of: first), RemoteGrants.none)
    }

    /// Allowed anew, as the same kind of device or as another: it begins without a terminal, and the one it had is over.
    func testAYesEndsWhenADeviceIsAllowedAnew() async throws {
        let (_, _) = try await grantsRig()
        let grants = RemoteHostGrants.shared, host = RemoteHost.shared
        let mac = Phone(), device = mac.identity.id
        mac.connect(as: .mac)
        _ = await waitUntil(timeout: 5) { mac.code != nil }
        XCTAssertNil(host.answer(allow: true, code: try XCTUnwrap(mac.code)))
        _ = await waitUntil(timeout: 5) { mac.isIn }

        func opens(_ reach: Reach) async throws -> [RemoteAllowedDevice] {
            grants.set(.init(terminal: true), for: device)
            _ = await waitUntil(timeout: 5) { reach.state?.grants.terminal == true }
            reach.openTerminal()
            _ = await waitUntil(timeout: 15) { MacTerminals.shared.list.count == 1 }
            XCTAssertEqual(MacTerminals.shared.list.count, 1)
            return host.devices
        }
        func isOver(_ before: [RemoteAllowedDevice], _ message: String) {
            XCTAssertTrue(MacTerminals.shared.list.isEmpty, message)
            XCTAssertEqual(grants.grants(of: device), RemoteGrants.none, message)
            let now = host.devices
            host.setDevices(before)
            XCTAssertEqual(grants.grants(of: device), RemoteGrants.none, "the old list, put back: \(message)")
            host.setDevices(now)
        }

        // The person here connected to it as well.
        let macReach = Reach(mac)
        var before = try await opens(macReach)
        let mine = await RemoteMac.identity(), identity = try XCTUnwrap(mine)
        XCTAssertTrue(host.allow(device, name: "Studio", by: identity))
        isOver(before, "the same Mac again")

        before = try await opens(macReach)
        let phone = Phone(mac.identity)
        phone.connect(as: .phone)
        _ = await waitUntil(timeout: 5) { phone.code != nil }
        XCTAssertNil(host.answer(allow: true, code: try XCTUnwrap(phone.code)))
        _ = await waitUntil(timeout: 5) { phone.isIn }
        XCTAssertTrue(host.isPhone(device))
        isOver(before, "a phone from now on")
    }
}
