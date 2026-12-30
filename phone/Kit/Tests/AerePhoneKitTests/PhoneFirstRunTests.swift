import AereAgentKit
import AereAlertKit
@testable import AerePhoneKit
import Foundation
import Observation
import XCTest

@MainActor @Observable
final class FakeFinder: PhoneLooking {
    var found: [PhoneFoundMac] = []
    var isRefused = false
    @ObservationIgnored var isOn = false
    @ObservationIgnored var looks = 0
    func start() { isOn = true }
    func stop() { isOn = false }
    func again() { looks += 1 }
}

@MainActor
private final class Stage {
    let mac = FakeDirectMac(), finder = FakeFinder()
    var offersAlerts = false, alertProblem: String?, readsAloud = false, alertsHang = false
    var kept: [String] = []
    lazy var macs = PhoneMacs(file: nil, world: mac.world())

    func world() -> PhoneFirstRunWorld {
        macs.wake()
        return PhoneFirstRunWorld(macs: macs, finder: finder, canOfferAlerts: { [self] _ in offersAlerts }, turnOnAlerts: { [self] _ in
            if alertsHang { try? await Task.sleep(for: .seconds(1)) }
            return alertProblem
        },
        hasTailscale: { [self] in mac.phoneHasTailscale }, waitsForPerson: { [self] in readsAloud }, keep: { [self] in kept.append($0) }, second: 0.02)
    }

    func run(_ part: PhoneFirstRun.Part = .whole, place: String? = nil) -> PhoneFirstRun {
        let run = PhoneFirstRun(part, place: place, world: world())
        run.active()
        return run
    }
}

private final class Pace: @unchecked Sendable {
    private let lock = NSLock()
    private var now = 0.02
    var value: Double { get { lock.withLock { now } } set { lock.withLock { now = newValue } } }
}

final class PhoneFirstRunTests: XCTestCase {
    @MainActor private func wait(_ what: String, line: UInt = #line, _ isSo: () -> Bool) async {
        let end = Date().addingTimeInterval(4)
        while !isSo() {
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
    @MainActor private func rest(_ milliseconds: Int = 60) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
    /// To the page that asks for the digits.
    @MainActor private func digits(_ stage: Stage, _ run: PhoneFirstRun, line: UInt = #line) async {
        stage.finder.found = [stage.mac.found]
        await wait("the Mac", line: line) { run.page == .mac }
        run.press()
        await wait("the digits", line: line) { run.page == .digits }
        await rest(20)
    }

    // MARK: From the start to the end

    @MainActor func testTheWholeWay() async {
        let stage = Stage()
        stage.offersAlerts = true
        let run = stage.run()
        XCTAssertEqual(run.page, .hello)
        XCTAssertFalse(stage.finder.isOn, "iOS isn't made to ask before the person wants a Mac")
        run.press()
        XCTAssertEqual(run.page, .find)
        XCTAssertTrue(stage.finder.isOn)
        await digits(stage, run)
        XCTAssertEqual(run.digits, stage.mac.code, "both show the same")
        XCTAssertTrue(stage.macs.links.isEmpty)
        run.press()
        await wait("its turn") { run.page == .wait }
        XCTAssertTrue(stage.macs.links.isEmpty, "not before that Mac said yes")
        stage.mac.answer(true)
        await wait("ready") { run.page == .ready }
        XCTAssertEqual(stage.macs.links.map(\.name), ["Mac mini"])
        await wait("alerts") { run.page == .alerts }
        XCTAssertFalse(stage.finder.isOn)
        run.press()
        await wait("the end") { run.end == .connected }
        XCTAssertEqual(stage.kept, ["hello", "mac", "alerts", "done"].flatMap { place in stage.kept.filter { $0 == place } }, "in order")
        XCTAssertEqual(stage.kept.last, "done")
    }

    @MainActor func testLookAroundFirst() async {
        let stage = Stage(), run = stage.run()
        run.pressOther()
        XCTAssertEqual(run.end, .lookAround)
        XCTAssertFalse(stage.finder.isOn)
    }

    // MARK: Finding

    @MainActor func testIOSDoesntLetItLook() async {
        let stage = Stage(), run = stage.run(.mac)
        run.inactive()
        stage.finder.isRefused = true
        await rest()
        XCTAssertEqual(run.page, .find, "iOS still asks")
        run.active()
        XCTAssertEqual(stage.finder.looks, 1)
        await wait("refused") { run.page == .trouble(.refused) }
        run.press()
        XCTAssertEqual(run.page, .trouble(.refused), "the button is for the Settings app")
        run.inactive()
        stage.finder.isRefused = false
        run.active()
        await wait("it goes on by itself") { run.page == .find }
    }

    @MainActor func testIOSSaysYesForAMomentFirst() async {
        let stage = Stage(), run = stage.run(.mac)
        stage.finder.isRefused = true
        await wait("refused") { run.page == .trouble(.refused) }
        stage.finder.isRefused = false
        await rest(4)
        stage.finder.isRefused = true
        await rest(100)
        XCTAssertEqual(run.page, .trouble(.refused), "nothing flickers")
    }

    @MainActor func testMacsComeAndGo() async {
        let stage = Stage(), run = stage.run(.mac), other = PhoneFoundMac(name: "MacBook Pro", kind: .macBook, sign: "00112233445566aa")
        stage.finder.found = [stage.mac.found]
        await wait("there it is") { run.page == .mac }
        XCTAssertEqual(run.kind, .macMini)
        stage.finder.found = [other, stage.mac.found]
        await rest()
        XCTAssertEqual(run.page, .mac, "nothing moves under the finger")
        run.pressOther()
        XCTAssertEqual(run.page, .several)
        stage.finder.found = [other]
        await rest()
        XCTAssertEqual(run.page, .several)
        XCTAssertEqual(run.macs, [other])
        stage.finder.found = []
        await wait("gone") { run.page == .find }
        stage.finder.found = [other]
        await wait("back") { run.page == .mac && run.chosen == other }
        stage.finder.found = []
        await wait("gone again") { run.page == .find }
    }

    @MainActor func testNotThisOneStaysAway() async {
        let stage = Stage(), run = stage.run(.mac)
        stage.finder.found = [stage.mac.found]
        await wait("there it is") { run.page == .mac }
        run.pressOther()
        XCTAssertEqual(run.page, .help)
        await rest()
        XCTAssertEqual(run.page, .help, "it isn't offered again at once")
        stage.finder.found = []
        await rest()
        stage.finder.found = [stage.mac.found]
        await wait("until it was away") { run.page == .mac }
    }

    @MainActor func testTwoMacsWithOneName() async {
        let stage = Stage(), run = stage.run(.mac), twin = PhoneFoundMac(name: "Mac mini", kind: .macMini, sign: "00112233445566aa")
        stage.finder.found = [twin, stage.mac.found]
        await wait("which") { run.page == .several }
        XCTAssertEqual(run.macs.count, 2)
        run.connect(stage.mac.found)
        await wait("the digits") { run.page == .digits }
        XCTAssertEqual(run.digits, stage.mac.code)
    }

    // MARK: Connecting

    @MainActor func testTheMacWasFaster() async {
        let stage = Stage(), run = stage.run(.mac)
        await digits(stage, run)
        stage.mac.answer(true)
        await rest()
        XCTAssertEqual(run.page, .digits, "the person here hasn't compared them yet")
        XCTAssertFalse(run.digits.isEmpty)
        XCTAssertTrue(stage.macs.links.isEmpty)
        run.press()
        await wait("ready") { run.page == .ready }
        XCTAssertEqual(stage.macs.links.count, 1)
        XCTAssertEqual(stage.macs.links.first?.mac.host, stage.mac.identity.id)
        await wait("where it is from now on") { stage.macs.links.first?.mac.direct == stage.mac.route }
    }

    @MainActor func testTheNumbersDiffer() async {
        let stage = Stage(), run = stage.run(.mac)
        await digits(stage, run)
        stage.mac.answer(true)
        await rest()
        run.pressOther()
        XCTAssertEqual(run.page, .trouble(.differs))
        await wait("that Mac forgets it") { stage.mac.allowed.isEmpty }
        XCTAssertTrue(stage.macs.links.isEmpty)
        await rest()
        XCTAssertEqual(run.page, .trouble(.differs))
        run.press()
        await wait("again") { run.page == .mac }
    }

    @MainActor func testAFastSecondPressSaysNoYes() async {
        let stage = Stage(), run = stage.run(.mac)
        stage.finder.found = [stage.mac.found]
        await wait("there it is") { run.page == .mac }
        run.press()
        for _ in 0..<2000 where run.page != .digits { await Task.yield(); try? await Task.sleep(for: .microseconds(200)) }
        run.press()
        XCTAssertEqual(run.link?.saidYes, false)
        XCTAssertEqual(run.page, .digits)
    }

    @MainActor func testNobodyPressesAllow() async {
        for said in [false, nil] as [Bool?] {
            let stage = Stage(), run = stage.run(.mac)
            await digits(stage, run)
            run.press()
            await wait("its turn") { run.page == .wait }
            if let said { stage.mac.answer(said) } else { stage.mac.giveUp() }
            await wait("nobody") { run.page == .trouble(.nobody) }
            XCTAssertTrue(stage.macs.links.isEmpty)
            run.press()
            await wait("new digits") { run.page == .digits }
            XCTAssertEqual(stage.mac.asked, 2)
            XCTAssertEqual(run.digits, stage.mac.code)
        }
    }

    @MainActor func testAskedTooOften() async {
        let stage = Stage(), run = stage.run(.mac)
        await digits(stage, run)
        for _ in 0..<4 {
            run.pressOther()
            run.press()
            await wait("there it is") { run.page == .mac }
            run.press()
            await wait("the digits") { run.page == .digits }
            await rest(20)
        }
        run.pressOther()
        run.press()
        await wait("there it is") { run.page == .mac }
        run.press()
        await wait("later") { run.page == .trouble(.other(PhoneTroubleText(.tryLater, name: "Mac mini"))) }
    }

    @MainActor func testCancelWhileTheMacIsQuiet() async {
        let stage = Stage(), run = stage.run(.mac)
        await digits(stage, run)
        run.press()
        await wait("its turn") { run.page == .wait }
        stage.mac.answer(false)
        await wait("nobody") { run.page == .trouble(.nobody) }
        run.press()
        XCTAssertTrue(run.isBusy)
        run.pressOther()
        XCTAssertFalse(run.isBusy)
        await rest(300)
        XCTAssertEqual(run.page, .mac, "nothing goes on after Cancel")
        XCTAssertEqual(stage.mac.asked, 1)
    }

    @MainActor func testDigitsDontWaitForGood() async {
        let stage = Stage()
        // (Time goes fast only once the digits are there: the try to connect has its own limit.)
        let second = Pace()
        var world = stage.mac.world()
        world.pace = { second.value }
        stage.macs = PhoneMacs(file: nil, world: world)
        let run = stage.run(.mac)
        await digits(stage, run)
        second.value = 0.001
        stage.mac.answer(true)
        await wait("over") { run.page == .trouble(.nobody) }
        await wait("that Mac forgets it") { stage.mac.allowed.isEmpty }
        XCTAssertTrue(stage.macs.links.isEmpty)
    }

    /// Before a Mac has proved its key the line takes only short ones.
    @MainActor func testALongListComesInAtOnce() async {
        let stage = Stage(), run = stage.run(.mac)
        stage.mac.projects = [RemoteProject(id: UUID(), name: "Site", icon: String(repeating: "x", count: 300_000), threads: [])]
        await digits(stage, run)
        run.press()
        stage.mac.answer(true)
        await wait("ready") { run.page == .ready }
        await wait("its projects") { stage.macs.links.first?.projects.count == 1 }
        XCTAssertEqual(stage.mac.asked, 1)
        XCTAssertNil(stage.macs.links.first?.trouble)
    }

    @MainActor func testAMacWithoutThisPhonesKeyIsOfferedAgain() async {
        let stage = Stage(), run = stage.run(.mac)
        // Connected over SSH by the version before, and it took this phone off its list.
        var old = PhoneMac(FakeMac().link)
        old.host = stage.mac.identity.id
        stage.macs = PhoneMacs(file: nil, world: stage.mac.world())
        run.close()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try? JSONEncoder().encode([old]).write(to: file)
        stage.macs = PhoneMacs(file: file, world: stage.mac.world())
        let again = stage.run(.mac)
        await wait("no key") { stage.macs.links.first?.trouble == .keyRefused }
        stage.finder.found = [stage.mac.found]
        await wait("offered") { again.page == .mac }
    }

    @MainActor func testCancelTakesTheQuestionAway() async {
        let stage = Stage(), run = stage.run(.mac)
        await digits(stage, run)
        run.press()
        XCTAssertTrue(stage.mac.isAsking)
        run.pressOther()
        XCTAssertTrue(stage.macs.links.isEmpty)
        await wait("the question goes there too") { !stage.mac.isAsking }
        stage.mac.answer(true)
        await rest()
        XCTAssertTrue(stage.macs.links.isEmpty, "a late yes changes nothing here")
    }

    @MainActor func testTheMacGoesAwayAndComesBack() async {
        let stage = Stage(), run = stage.run(.mac)
        await digits(stage, run)
        stage.mac.drop()
        await wait("dropped") { run.page == .trouble(.dropped) }
        await rest()
        XCTAssertEqual(run.page, .trouble(.dropped), "still in the list of the network: that says nothing")
        XCTAssertFalse(run.words.detail.contains("Tailscale"), "it was reached a moment ago")
        stage.finder.found = []
        await rest()
        stage.finder.found = [stage.mac.found]
        await wait("there again") { run.page == .mac }
    }

    @MainActor func testItCantBeReached() async {
        let stage = Stage(), run = stage.run(.mac)
        stage.mac.isReachable = false
        stage.finder.found = [stage.mac.found]
        await wait("there it is") { run.page == .mac }
        run.press()
        await wait("why") { run.page == .trouble(.apart(.offOnBoth)) }
        await rest()
        XCTAssertEqual(run.page, .trouble(.apart(.offOnBoth)), "it is in the list: nothing says that it is asleep")
        stage.mac.isReachable = true
        run.press()
        await wait("the digits") { run.page == .digits }
    }

    /// Sanskar's network (2026-12-24): Bonjour gets through, nothing else does, both are on Tailscale.
    @MainActor func testAWiFiThatKeepsDevicesApartWithTailscaleOnBoth() async {
        let stage = Stage(), run = stage.run(.mac)
        (stage.mac.isNear, stage.mac.phoneHasTailscale, stage.mac.numbers) = (false, true, ["100.64.0.2"])
        await digits(stage, run)
        XCTAssertEqual(stage.mac.places.map(\.route), [RemoteDirectRoute(addresses: ["100.64.0.2"], port: 47_371)], "at the first try")
        run.press()
        stage.mac.answer(true)
        await wait("ready") { run.page == .ready }
        // Tailscale goes off there: what it says of itself now has only its own network in it.
        let link = stage.macs.links[0]
        stage.mac.route = RemoteDirectRoute(addresses: ["mini.local", "10.0.0.7"], port: 47_372)
        stage.mac.drop()
        await wait("told") { link.isOn && link.mac.direct?.port == 47_372 }
        XCTAssertEqual(link.mac.direct?.addresses, ["mini.local", "10.0.0.7", "100.64.0.2"], "the way back stays")
    }

    @MainActor func testApartSaysWhereTailscaleIsMissing() async {
        for (numbers, here, page) in [([], false, PhoneFirstRun.Trouble.apart(.offOnBoth)), ([], true, .apart(.offThere)), (["100.64.0.2"], false, .apart(.offHere)), (nil, true, .apart(.older)),
                                      (nil, false, .apart(.offOnBoth))] as [([String]?, Bool, PhoneFirstRun.Trouble)] {
            let stage = Stage(), run = stage.run(.mac)
            (stage.mac.isNear, stage.mac.phoneHasTailscale, stage.mac.numbers) = (false, here, numbers)
            stage.finder.found = [stage.mac.found]
            await wait("there it is") { run.page == .mac }
            run.press()
            await wait("\(page)") { run.page == .trouble(page) }
            run.close()
        }
        let stage = Stage(), run = stage.run(.mac)
        (stage.mac.isReachable, stage.mac.phoneHasTailscale, stage.mac.numbers) = (false, true, ["100.64.0.2"])
        stage.finder.found = [stage.mac.found]
        await wait("there it is") { run.page == .mac }
        run.press()
        await wait("on on both") { run.page == .trouble(.apart(.onBoth)) }
    }

    @MainActor func testTailscaleComesOnThere() async {
        let stage = Stage(), run = stage.run(.mac)
        (stage.mac.isNear, stage.mac.phoneHasTailscale) = (false, true)
        stage.finder.found = [stage.mac.found]
        await wait("there it is") { run.page == .mac }
        run.press()
        await wait("off there") { run.page == .trouble(.apart(.offThere)) }
        stage.mac.numbers = ["100.64.0.2"]
        stage.finder.found = [stage.mac.found]
        await wait("it goes on") { run.page == .mac }
        run.press()
        await wait("the digits") { run.page == .digits }
    }

    @MainActor func testTailscaleComesOnHere() async {
        let stage = Stage(), run = stage.run(.mac)
        (stage.mac.isNear, stage.mac.numbers) = (false, ["100.64.0.2"])
        stage.finder.found = [stage.mac.found]
        await wait("there it is") { run.page == .mac }
        run.press()
        await wait("off here") { run.page == .trouble(.apart(.offHere)) }
        run.inactive()
        run.active()
        XCTAssertEqual(run.page, .trouble(.apart(.offHere)), "nothing changed")
        run.inactive()
        stage.mac.phoneHasTailscale = true
        run.active()
        await wait("back from the Tailscale app") { run.page == .mac }
        run.press()
        await wait("the digits") { run.page == .digits }
    }

    @MainActor func testItLeftTheNetwork() async {
        let stage = Stage(), run = stage.run(.mac)
        stage.mac.isReachable = false
        stage.finder.found = [stage.mac.found]
        await wait("there it is") { run.page == .mac }
        run.press()
        stage.finder.found = []
        await wait("gone") { run.page == .trouble(.gone) }
        stage.mac.isReachable = true
        stage.finder.found = [stage.mac.found]
        await wait("there again") { run.page == .mac }
    }

    @MainActor func testThePhoneIsOffline() async {
        let stage = Stage(), run = stage.run(.mac)
        stage.mac.isReachable = false
        stage.finder.found = [stage.mac.found]
        await wait("there it is") { run.page == .mac }
        stage.macs.networkChanged(isOffline: true)
        run.press()
        await wait("why") { if case .trouble(.other(let text)) = run.page { text.title.contains("offline") && text.detail.contains("try again") } else { false } }
    }

    // MARK: Its code

    /// On mobile data, or on a network that passes no Bonjour on.
    @MainActor func testTheCodeOfAMacThatIsntSeen() async {
        let stage = Stage(), run = stage.run(.mac)
        (stage.mac.isNear, stage.mac.phoneHasTailscale, stage.mac.numbers) = (false, true, ["100.64.0.2"])
        run.pressOther()
        run.press()
        XCTAssertEqual(run.page, .scan)
        run.read(stage.mac.invite)
        await wait("the digits") { run.page == .digits }
        XCTAssertEqual(run.name, "Mac mini")
        XCTAssertEqual(run.digits, stage.mac.code, "both people still compare them")
        await rest(20)
        run.press()
        XCTAssertTrue(stage.macs.links.isEmpty)
        stage.mac.answer(true)
        await wait("ready") { run.page == .ready }
    }

    @MainActor func testACodeThatSaysNothingOfTailscaleIsScannedAgain() async {
        let stage = Stage(), run = stage.run(.mac)
        (stage.mac.isNear, stage.mac.phoneHasTailscale) = (false, true)
        run.show(.scan)
        run.read(stage.mac.invite)
        await wait("off there") { run.page == .trouble(.apart(.offThere)) }
        run.press()
        XCTAssertEqual(run.page, .scan, "the old code can't lead there")
        stage.mac.numbers = ["100.64.0.2"]
        run.read(stage.mac.invite)
        await wait("the digits") { run.page == .digits }
    }

    /// Its code needs no looking, so it works for somebody who said No to iOS too.
    @MainActor func testTheCodeWithoutTheLocalNetwork() async {
        let stage = Stage(), run = stage.run(.mac)
        (stage.mac.isNear, stage.mac.phoneHasTailscale, stage.mac.numbers) = (false, true, ["100.64.0.2"])
        stage.finder.isRefused = true
        await wait("refused") { run.page == .trouble(.refused) }
        run.pressOther()
        await rest()
        XCTAssertEqual(run.page, .help, "they know")
        run.press()
        run.read(stage.mac.invite)
        await wait("the digits") { run.page == .digits }
        await rest(60)
        XCTAssertEqual(run.page, .digits, "the number stays")
        XCTAssertTrue(stage.mac.isAsking)
        run.pressOther()
        run.press()
        await wait("said again") { run.page == .trouble(.refused) }
    }

    @MainActor func testTheCodeOfAMacWhosePageWasClosed() async {
        let stage = Stage(), run = stage.run(.mac)
        stage.mac.isLooking = false
        run.show(.scan)
        run.read(stage.mac.invite)
        await wait("open it") { run.page == .trouble(.notOpen) }
        stage.mac.isLooking = true
        run.press()
        await wait("the digits") { run.page == .digits }
        run.pressOther()
    }

    @MainActor func testCancelAfterACodeDoesntSayThatItIsThere() async {
        let stage = Stage(), run = stage.run(.mac)
        run.show(.scan)
        run.read(stage.mac.invite)
        run.pressOther()
        XCTAssertEqual(run.page, .mac)
        XCTAssertFalse(run.words.title.contains("There it is"))
        XCTAssertEqual(run.words.button, "Connect")
    }

    @MainActor func testABrokenInvite() async {
        let stage = Stage(), run = stage.run(.mac)
        run.show(.scan)
        run.read(String(stage.mac.invite.dropLast(9)))
        guard case .trouble(.code) = run.page else { return XCTFail("\(run.page)") }
    }

    @MainActor func testItsPageWasClosed() async {
        let stage = Stage(), run = stage.run(.mac)
        stage.finder.found = [stage.mac.found]
        await wait("there it is") { run.page == .mac }
        stage.mac.isLooking = false
        stage.finder.found = []
        run.press()
        await wait("open it") { run.page == .find }
    }

    @MainActor func testTheAppWasAwayDuringTheDigits() async {
        let stage = Stage(), run = stage.run(.mac)
        await digits(stage, run)
        let old = run.digits
        run.inactive()
        stage.macs.sleep()
        await rest()
        XCTAssertEqual(run.page, .mac, "the old ones aren't there any more when it comes back")
        XCTAssertTrue(run.isBusy)
        stage.macs.wake()
        run.active()
        await wait("asked anew") { stage.mac.asked == 2 && run.page == .digits && run.digits == stage.mac.code }
        XCTAssertNotEqual(run.digits, old)
        XCTAssertEqual(run.link?.saidYes, false)
    }

    @MainActor func testPutAwayAfterTheMacSaidYesAndNotThePhone() async {
        let stage = Stage(), run = stage.run(.mac)
        await digits(stage, run)
        stage.mac.answer(true)
        await wait("it let the phone in") { run.link?.isOn == true && !stage.mac.allowed.isEmpty }
        run.inactive()
        stage.macs.sleep()
        await wait("off its list") { stage.mac.allowed.isEmpty }
        stage.macs.wake()
        run.active()
        await wait("asked anew") { stage.mac.asked == 2 && run.page == .digits && run.digits == stage.mac.code }
        await rest(20)
        run.press()
        stage.mac.answer(true)
        await wait("ready") { run.page == .ready }
    }

    @MainActor func testAMacThatKnowsThisPhoneStillShowsDigits() async {
        let stage = Stage(), keys = InMemoryPhoneKeys(), me = RemoteIdentity()
        _ = keys.save(me.secret, as: "identity")
        stage.macs = PhoneMacs(file: nil, world: stage.mac.world(keys))
        stage.mac.allowed = [me.id]
        let run = stage.run(.mac)
        await digits(stage, run)
        XCTAssertTrue(stage.macs.links.isEmpty, "installed anew: it could be any Mac")
        run.press()
        stage.mac.answer(true)
        await wait("ready") { run.page == .ready }
    }

    @MainActor func testAConnectedMacIsntOfferedUnlessItRemovedThisPhone() async {
        let stage = Stage(), run = stage.run(.mac)
        await digits(stage, run)
        run.press()
        stage.mac.answer(true)
        await wait("the end") { run.end != nil }
        let again = stage.run(.mac)
        stage.finder.found = [stage.mac.found]
        await rest()
        XCTAssertEqual(again.page, .find)
        XCTAssertTrue(again.macs.isEmpty)
        stage.mac.allowed = []
        stage.mac.say(.ended(.removed))
        await wait("offered again") { again.page == .mac }
        again.press()
        await wait("the digits") { again.page == .digits }
        again.close()
        XCTAssertEqual(stage.macs.links.count, 1)
    }

    @MainActor func testItComesBackByItself() async {
        let stage = Stage(), run = stage.run(.mac)
        await digits(stage, run)
        run.press()
        stage.mac.answer(true)
        await wait("the end") { run.end != nil }
        let link = stage.macs.links[0]
        stage.mac.drop()
        await wait("on again") { link.isOn && link.isFresh && stage.mac.asked == 1 }
        stage.mac.allowed = []
        stage.mac.isLooking = false
        stage.mac.drop()
        await wait("taken off its list") { link.trouble == .removed }
    }

    /// The last Mac was taken off, so the first run waits under that page; another one is connected on the page itself.
    @MainActor func testAMacConnectedOnAnotherPageEndsTheFirstRun() async {
        for place in ["hello", "mac"] {
            let stage = Stage(), first = stage.run(place: place), neighbor = PhoneFoundMac(name: "Studio", kind: .macStudio, sign: "00112233445566aa")
            stage.finder.found = [neighbor]
            if place == "mac" { await wait("the neighbor") { first.page == .mac } }
            XCTAssertFalse(first.isOvertaken, "none is connected yet")
            let run = stage.run(.mac)
            await wait("the neighbor there too") { run.page == .mac }
            run.pressOther()
            run.press()
            run.read(stage.mac.invite)
            await wait("the digits") { run.page == .digits }
            await rest(20)
            run.press()
            stage.mac.answer(true)
            await wait("ready") { run.page == .ready }
            XCTAssertTrue(first.isOvertaken, place)
            XCTAssertFalse(run.isOvertaken, "it shows that it's connected")
            await wait("the end") { run.end == .connected }
            first.close()
        }
    }

    @MainActor func testTheFirstRunsOwnMacDoesntEndIt() async {
        let stage = Stage(), run = stage.run(place: "mac")
        await digits(stage, run)
        run.press()
        XCTAssertFalse(run.isOvertaken)
        stage.mac.answer(true)
        await wait("ready") { run.page == .ready }
        XCTAssertFalse(run.isOvertaken)
        await wait("the end") { run.end == .connected }
        XCTAssertFalse(run.isOvertaken)
        run.close()
        let again = stage.run(place: "alerts")
        XCTAssertEqual(again.page, .ready)
        XCTAssertFalse(again.isOvertaken, "its last pages are still to come")
        again.close()
    }

    @MainActor func testBadCodes() async {
        let stage = Stage(), run = stage.run(.mac)
        run.pressOther()
        run.press()
        XCTAssertEqual(run.page, .scan)
        run.read("https://example.com")
        guard case .trouble(.code) = run.page else { return XCTFail("\(run.page)") }
        run.press()
        XCTAssertEqual(run.page, .scan)
    }

    @MainActor func testACodeGoesTheOtherWay() async {
        let stage = Stage(), mac = FakeMac()
        mac[\.keys] = [mac.setupKey.publicLine]
        mac[\.answer] = nil
        stage.macs = PhoneMacs(file: nil, world: mac.world())
        let run = stage.run(.mac)
        run.pressOther()
        run.press()
        run.read(mac.link.text)
        await wait("its turn") { run.page == .wait }
        XCTAssertEqual(run.digits, mac.code)
        XCTAssertEqual(run.name, "Mac mini")
        run.close()
        XCTAssertTrue(stage.macs.links.isEmpty)
    }

    // MARK: After it

    @MainActor func testAlertsThatDontWork() async {
        let stage = Stage()
        stage.offersAlerts = true
        stage.alertProblem = "iCloud isn't answering."
        let run = stage.run(.mac)
        await digits(stage, run)
        run.press()
        stage.mac.answer(true)
        await wait("alerts") { run.page == .alerts }
        run.press()
        await wait("why") { run.alertProblem != nil }
        XCTAssertEqual(run.page, .alerts)
        run.press()
        XCTAssertNotNil(run.end)
    }

    @MainActor func testAlertsThatTakeForeverCanBeLeft() async {
        let stage = Stage()
        stage.offersAlerts = true
        stage.alertsHang = true
        let run = stage.run(.mac)
        await digits(stage, run)
        run.press()
        stage.mac.answer(true)
        await wait("alerts") { run.page == .alerts }
        run.press()
        XCTAssertTrue(run.isBusy)
        run.pressOther()
        XCTAssertEqual(run.end, .connected)
    }

    @MainActor func testVoiceOverIsWaitedFor() async {
        let stage = Stage()
        stage.readsAloud = true
        let run = stage.run(.mac)
        await digits(stage, run)
        run.press()
        stage.mac.answer(true)
        await wait("ready") { run.page == .ready }
        await rest(120)
        XCTAssertEqual(run.page, .ready)
        XCTAssertTrue(run.hasContinue)
        run.press()
        await wait("the end") { run.end != nil }
    }

    @MainActor func testItComesBackToItsPage() async {
        for (place, page) in [("hello", PhoneFirstRun.Page.hello), ("mac", .find), ("alerts", .hello), ("?", .hello)] {
            let run = Stage().run(place: place)
            XCTAssertEqual(run.page, page, place)
            run.close()
        }
    }

    @MainActor func testNotNow() async {
        for part in [PhoneFirstRun.Part.whole, .mac] {
            let stage = Stage(), run = stage.run(part, place: "mac")
            run.pressOther()
            XCTAssertEqual(run.page, .help)
            run.pressOther()
            XCTAssertEqual(run.end, part == .whole ? nil : .left)
            XCTAssertEqual(run.page, part == .whole ? .hello : .done)
            XCTAssertFalse(stage.finder.isOn)
        }
    }

    @MainActor func testEveryPageSaysSomethingAndCanBeLeft() async {
        let text = PhoneTroubleText(.tryLater, name: "Mac mini")
        for page in [PhoneFirstRun.Page.hello, .find, .mac, .several, .digits, .wait, .alerts, .help, .scan] + [.refused, .nobody, .differs, .gone, .dropped, .notOpen, .apart(.offOnBoth), .apart(.offHere), .apart(.offThere), .apart(.onBoth), .apart(.older), .old, .other(text), .code(text)].map(PhoneFirstRun.Page.trouble) {
            let run = Stage().run()
            run.show(page)
            XCTAssertFalse(run.words.title.isEmpty, "\(page)")
            XCTAssertFalse(run.words.picture.isEmpty, "\(page)")
            XCTAssertFalse(run.words.title.hasSuffix("."), "\(page)")
            XCTAssertNotNil(run.words.other, "\(page)")
            for _ in 0..<4 where run.end == nil { run.pressOther() }
            XCTAssertNotNil(run.end, "\(page) leads out")
        }
    }
}
