@testable import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation
import XCTest

/// What each agent on a Mac has for all of its chats, seen and changed from the phone.
final class PhonePluginsTests: XCTestCase {
    @MainActor private func wait(_ what: String, line: UInt = #line, _ isSo: () -> Bool) async {
        let end = Date().addingTimeInterval(8)
        while !isSo() { guard Date() < end else { return XCTFail("never: \(what)", line: line) }; try? await Task.sleep(for: .milliseconds(5)) }
    }

    private static let look = RemotePlugins(agent: "claude", items: [.init(id: "plugin/a", group: .plugin, name: "A", picture: .init(.letter, key: "k"), isOn: true, newer: "2", removal: .init()),
                                                                     .init(id: "skill/b", group: .skill, name: "B", picture: .init(.skill), isOn: true)])

    @MainActor private func connected(_ mac: FakeMac) async -> PhoneLink {
        let keys = InMemoryPhoneKeys(), me = RemoteIdentity(), key = RemoteSSHKey(), known = PhoneMac(mac.link)
        _ = keys.save(me.secret, as: "identity")
        _ = keys.save(key.secret, as: known.keyName)
        mac[\.keys] = [key.publicLine]
        mac[\.allowed] = [me.id]
        mac[\.agents] = [RemoteAgent(kind: "claude", name: "Claude Code"), RemoteAgent(kind: "codex", name: "Codex")]
        let link = PhoneLink(known, world: mac.world(keys))
        link.wake()
        await wait("on") { link.isFresh }
        return link
    }

    private func asked(_ mac: FakeMac) -> [String?] { mac.requests.compactMap { if case .plugins(let agent) = $0 { .some(agent) } else { nil } } }

    /// Only while its page is open, the page on screen counts, and it is asked for again after a drop.
    @MainActor func testAnAgentsPageIsFollowedWhileItIsOpen() async {
        let mac = FakeMac()
        mac[\.plugins] = ["claude": Self.look, "codex": RemotePlugins(agent: "codex", problem: "Not there.")]
        let link = await connected(mac)
        XCTAssertEqual(link.pluginAgents?.map(\.kind), ["claude", "codex"])
        XCTAssertNil(link.plugins(of: "claude"))
        let first = Task { await link.followPlugins(of: "claude") }
        await wait("said") { link.plugins(of: "claude") == Self.look }
        mac.send(.kitPicture(key: "k", Data([1]), isWhole: true))
        await wait("its picture") { link.kitPictures["k"] == PhoneKitPicture(data: Data([1]), isWhole: true) }
        // The next page comes before the one before it is gone.
        let second = Task { await link.followPlugins(of: "codex") }
        await wait("the other") { link.plugins(of: "codex")?.problem == "Not there." }
        first.cancel()
        await first.value
        XCTAssertEqual(asked(mac), ["claude", "codex"])
        mac.drop()
        await wait("again") { asked(mac) == ["claude", "codex", "codex"] }
        second.cancel()
        await second.value
        await wait("no more") { asked(mac).last == .some(nil) }
        link.sleep()
    }

    @MainActor func testASwitchMovesAtOnceAndGoesBackWhenItCouldNot() async {
        let mac = FakeMac()
        mac[\.plugins] = ["claude": Self.look]
        let link = await connected(mac), page = Task { await link.followPlugins(of: "claude") }
        await wait("said") { link.plugins(of: "claude") != nil }
        func isOn() -> Bool? { link.plugins(of: "claude")?.items.first { $0.id == "skill/b" }?.isOn }
        mac[\.isMute] = true
        let press = Task { await link.turnPlugin(false, "skill/b", of: "claude") }
        await wait("at once") { isOn() == false }
        XCTAssertTrue(mac.requests.contains { if case .changePlugin(_, "claude", "skill/b", .turn(false)) = $0 { true } else { false } } || !press.isCancelled)
        // It says so itself, then that it is done.
        var now = Self.look
        now.items[1].isOn = false
        await wait("heard") { mac.requests.contains { if case .changePlugin(_, "claude", "skill/b", .turn(false)) = $0 { true } else { false } } }
        mac.send(.plugins(now))
        for case .changePlugin(let id, _, _, _) in mac.requests { mac.send(.done(id: id, problem: nil)) }
        let problem = await press.value
        XCTAssertNil(problem)
        XCTAssertEqual(isOn(), false)
        mac[\.isMute] = false
        mac[\.refusal] = "Its settings can\u{2019}t be read."
        let refused = await link.turnPlugin(true, "skill/b", of: "claude")
        XCTAssertEqual(refused, "Its settings can\u{2019}t be read.")
        XCTAssertEqual(isOn(), false)
        page.cancel()
        link.sleep()
    }

    /// A new version that does more by itself waits for the person.
    @MainActor func testAnUpdateThatDoesMoreIsAskedAboutFirst() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("on") { link.isFresh }
        let page = Task { await link.followPlugins(of: "claude") }
        await wait("said") { link.plugins(of: "claude") != nil }
        func item(_ id: String) -> RemotePlugins.Item? { link.plugins(of: "claude")?.items.first { $0.id == id } }
        let version = try XCTUnwrap(item("plugin/superpowers")?.newer)
        guard case .asks(let words) = await link.updatePlugin("plugin/superpowers", of: "claude", to: version) else { return XCTFail("it wasn't asked") }
        XCTAssertFalse(words.isEmpty)
        XCTAssertEqual(item("plugin/superpowers")?.newer, version, "nothing was done yet")
        let done = await link.updatePlugin("plugin/superpowers", of: "claude", to: version, knows: words), other = await link.updatePlugin("plugin/context7", of: "claude", to: "1.4.1")
        XCTAssertEqual([done, other], [.done, .done])
        XCTAssertNil(item("plugin/superpowers")?.newer)
        let gone = await link.removePlugin("skill/release-notes", of: "claude")
        XCTAssertNil(gone)
        XCTAssertNil(item("skill/release-notes"))
        page.cancel()
        macs.sleep()
    }

    /// Off in one project, and as before everywhere else.
    @MainActor func testWhatAnAgentBringsIsTurnedOffInOneProject() async throws {
        let macs = PhoneDemo.macs(), link = macs.links[0]
        macs.wake()
        await wait("on") { link.isFresh }
        let project = link.projects[0].id, other = link.projects[1].id
        func item(_ id: String, in project: UUID) async -> RemoteProjectSettings.AgentItem? { await link.settings(of: project)?.agentItems?.first { $0.id == id } }
        let before = await item("plugin/superpowers", in: project)
        XCTAssertEqual(before?.agents, ["claude", "codex"])
        XCTAssertEqual(before?.isOn, true)
        let problem = await link.turn(agentItem: "plugin/superpowers", false, in: project)
        XCTAssertNil(problem)
        let after = await item("plugin/superpowers", in: project), elsewhere = await item("plugin/superpowers", in: other)
        XCTAssertEqual(after?.isOn, false)
        XCTAssertEqual(elsewhere?.isOn, true)
        // One that only an agent without such a switch has.
        let always = await item("skill/maps", in: project)
        XCTAssertNotNil(always)
        XCTAssertNil(always?.isOn)
        // Two pages show the same settings: they stay until both are gone.
        link.beginSettings(of: project)
        link.beginSettings(of: project)
        link.endSettings(of: project)
        XCTAssertNotNil(link.setups[project])
        link.endSettings(of: project)
        XCTAssertNil(link.setups[project])
        macs.sleep()
    }

    /// Another project is asked about while one is open (the answer to a press on a page that is gone): that Mac is pointed back at
    /// the open one, and what it says of it then counts.
    @MainActor func testTheOpenProjectIsHeardOfAgain() async {
        let mac = FakeMac(), open = UUID(), closed = UUID()
        let link = await connected(mac)
        mac.send(.projects(RemoteProjects([open, closed].map { RemoteProject(id: $0, name: "Site", threads: []) }, capabilities: [.changesProjects, .setsUpProjects])))
        await wait("its projects") { link.setsUpProjects }
        let new = RemoteProjectSettings(instructions: "New.", most: 4_000, models: [])
        mac[\.settings] = new
        link.beginSettings(of: open)
        XCTAssertNil(link.setups[open])
        _ = await link.settings(of: closed)
        await wait("the open one") { link.setups[open] == new }
        XCTAssertNil(link.setups[closed])
        link.endSettings(of: open)
        link.sleep()
    }
}
