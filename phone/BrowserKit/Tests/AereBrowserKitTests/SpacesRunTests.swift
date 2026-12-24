@testable import AereBrowserKit
import Foundation
import XCTest

@MainActor
private final class Cloud {
    var answer = PhoneSync.Look.nothing
    var looks = 0, isSlow = false, canBringIn = true, brought = 0, isStuck = false
    var kept: [String] = [], own: String?, keptOwn: Bool?

    func run(_ part: PhoneSpacesRun.Part = .whole, place: String? = nil) -> PhoneSpacesRun {
        let run = PhoneSpacesRun(part, place: place, world: .init(look: { [self] in
            looks += 1
            while isSlow, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
            return answer
        }, own: { [self] in own }, bringIn: { [self] in
            brought += 1
            keptOwn = $0
            while isStuck { try? await Task.sleep(for: .milliseconds(2)) }
            return canBringIn
        }, keep: { [self] in kept.append($0) }, second: 0.02))
        run.active()
        return run
    }
}

final class SpacesRunTests: XCTestCase {
    @MainActor private func wait(_ what: String, line: UInt = #line, _ isSo: () -> Bool) async {
        let end = Date().addingTimeInterval(4)
        while !isSo() {
            guard Date() < end else { return XCTFail("never: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
    @MainActor private func rest(_ milliseconds: Int = 60) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    @MainActor private func isFound(_ run: PhoneSpacesRun) -> Bool { if case .found = run.spaces { true } else { false } }

    /// What the pretend iCloud has.
    @MainActor private func three() async -> PhoneSync.Look {
        // It asks its browser what the phone has: that has to be there still.
        let browser = PhoneBrowser.demo()
        defer { withExtendedLifetime(browser) {} }
        return await browser.sync.look()
    }

    @MainActor func testTheWholeWay() async {
        let cloud = Cloud()
        cloud.answer = await three()
        let run = cloud.run()
        XCTAssertEqual(run.page, .hello)
        await wait("looked meanwhile") { self.isFound(run) }
        run.press()
        XCTAssertEqual(run.page, .spaces)
        XCTAssertEqual(run.words.other, "Not Now")
        run.press()
        run.press()
        await wait("the end") { run.page == .done }
        XCTAssertTrue(run.broughtIn)
        XCTAssertFalse(run.isDeclined)
        XCTAssertEqual(cloud.brought, 1, "pressed twice")
        XCTAssertEqual(cloud.kept, ["hello", "spaces", "done"])
    }

    @MainActor func testWithoutAMacItIsOnePage() async {
        let cloud = Cloud(), run = cloud.run()
        run.press()
        await wait("nothing") { run.spaces == .nothing }
        XCTAssertEqual(run.words.button, "Start Browsing")
        run.press()
        XCTAssertEqual(run.page, .done)
        XCTAssertFalse(run.broughtIn)
        let looks = cloud.looks
        await rest(200)
        XCTAssertEqual(cloud.looks, looks, "it doesn't go on asking")
    }

    @MainActor func testNotNow() async {
        let cloud = Cloud()
        cloud.answer = await three()
        let run = cloud.run()
        run.press()
        await wait("found") { self.isFound(run) }
        run.pressOther()
        XCTAssertEqual(run.page, .done)
        XCTAssertFalse(run.broughtIn)
        XCTAssertTrue(run.isDeclined)
        XCTAssertEqual(cloud.brought, 0)
    }

    @MainActor func testNobodyIsKeptWhileICloudHangs() async {
        let cloud = Cloud()
        cloud.answer = await three()
        cloud.isStuck = true
        let run = cloud.run()
        run.press()
        await wait("found") { self.isFound(run) }
        run.press()
        run.pressOther()
        XCTAssertEqual(run.page, .spaces, "Not Now after Bring Them In would mean both")
        await wait("a way on") { run.takesLong }
        XCTAssertEqual(run.words.other, "Go On")
        run.pressOther()
        XCTAssertEqual(run.page, .done)
        XCTAssertFalse(run.isDeclined, "they are still coming")
        cloud.isStuck = false
        await rest()
        XCTAssertEqual(run.page, .done)
    }

    @MainActor func testAPressMeantForTheButtonBefore() async {
        let cloud = Cloud(), run = cloud.run()
        run.press()
        await wait("nothing") { run.spaces == .nothing }
        cloud.answer = await three()
        while !isFound(run) { await Task.yield() }
        run.press()
        XCTAssertFalse(run.isBusy, "Start Browsing isn't Bring Them In")
        await rest()
        run.press()
        XCTAssertTrue(run.isBusy)
    }

    @MainActor func testWhoSeesIt() {
        func start(_ place: String? = nil, isOn: Bool = false, isEmpty: Bool = true, wasAsked: Bool = false, isBroken: Bool = false) -> PhoneSpacesRun.Start {
            PhoneSpacesRun.start(place: place, isOn: isOn, isEmpty: isEmpty, wasAsked: wasAsked, isBroken: isBroken)
        }
        XCTAssertEqual(start(), .at(nil))
        XCTAssertEqual(start("spaces"), .at("spaces"))
        XCTAssertEqual(start("spaces", wasAsked: true), .at("spaces"))
        XCTAssertEqual(start("done"), .never)
        XCTAssertEqual(start(isEmpty: false), .never)
        XCTAssertEqual(start(isOn: true), .never)
        XCTAssertEqual(start(wasAsked: true), .never)
        XCTAssertEqual(start("hello", isEmpty: false), .never, "their tabs are there again")
        XCTAssertEqual(start("spaces", isOn: true), .never, "closed while they came in")
        XCTAssertEqual(start(isBroken: true), .notNow)
        XCTAssertEqual(start("hello", isBroken: true), .notNow)
    }

    @MainActor func testSpacesThatComeWhileThePageIsOpen() async {
        let cloud = Cloud(), run = cloud.run()
        run.press()
        await wait("nothing") { run.spaces == .nothing }
        cloud.answer = .trouble(.offline)
        await wait("offline") { run.spaces == .trouble(.offline) }
        cloud.answer = await three()
        await wait("the page changes by itself") { self.isFound(run) }
        let looks = cloud.looks
        await rest(200)
        XCTAssertEqual(cloud.looks, looks, "what was found isn't asked for again and again")
    }

    @MainActor func testASlowCloudHoldsNobodyUp() async {
        let cloud = Cloud()
        cloud.isSlow = true
        let run = cloud.run()
        run.press()
        XCTAssertEqual(run.spaces, .looking)
        XCTAssertNotNil(run.words.other)
        await wait("can go on") { run.spaces == .nothing }
        cloud.answer = await three()
        cloud.isSlow = false
        await wait("and it still comes") { self.isFound(run) }
    }

    @MainActor func testSpacesThatChangedMeanwhile() async {
        let cloud = Cloud()
        cloud.answer = await three()
        cloud.canBringIn = false
        let run = cloud.run()
        run.press()
        await wait("found") { self.isFound(run) }
        cloud.answer = .trouble(.signedOut)
        run.press()
        await wait("what is there now") { run.spaces == .trouble(.signedOut) }
        XCTAssertEqual(run.page, .spaces)
        XCTAssertFalse(run.isBusy)
        XCTAssertFalse(run.broughtIn)
    }

    @MainActor func testLaterFromSettings() async {
        let cloud = Cloud()
        cloud.answer = await three()
        let run = cloud.run(.spaces)
        XCTAssertEqual(run.page, .spaces)
        await wait("found") { self.isFound(run) }
        run.press()
        await wait("the end") { run.page == .done && run.broughtIn }
        XCTAssertTrue(cloud.kept.isEmpty, "it says nothing about the first run")
    }

    @MainActor func testWhatOnlyThePhoneHas() async {
        for keeps in [true, false] {
            let cloud = Cloud()
            cloud.answer = await three()
            cloud.own = "2 pinned tabs"
            let run = cloud.run(.spaces)
            XCTAssertNil(run.ownWords, "not before there is something to join")
            await wait("found") { self.isFound(run) }
            XCTAssertEqual(run.ownWords, "Your Macs get 2 pinned tabs from this iPhone.")
            if !keeps {
                run.keepsOwn = false
                XCTAssertEqual(run.ownWords, "This iPhone loses 2 pinned tabs. Open tabs stay.")
            }
            run.press()
            await wait("the end") { run.page == .done }
            XCTAssertEqual(cloud.keptOwn, keeps)
        }
    }

    /// Another account, say: a No to something else isn't one to this.
    @MainActor func testAnOldAnswerDoesntCountForNewSpaces() async {
        let cloud = Cloud()
        cloud.answer = await three()
        cloud.own = "2 pinned tabs"
        cloud.canBringIn = false
        let run = cloud.run(.spaces)
        await wait("found") { self.isFound(run) }
        run.keepsOwn = false
        cloud.own = "1 folder"
        run.press()
        await wait("shown anew") { !run.isBusy && self.isFound(run) }
        XCTAssertTrue(run.keepsOwn)
        XCTAssertEqual(run.ownWords, "Your Macs get 1 folder from this iPhone.")
    }

    @MainActor func testWithNothingOfItsOwnThereIsNoQuestion() async {
        let cloud = Cloud()
        cloud.answer = await three()
        let run = cloud.run(.spaces)
        await wait("found") { self.isFound(run) }
        XCTAssertNil(run.ownWords)
        run.press()
        await wait("the end") { run.page == .done }
        XCTAssertEqual(cloud.keptOwn, true)
    }

    @MainActor func testItComesBackToItsPage() {
        XCTAssertEqual(Cloud().run(place: "spaces").page, .spaces)
        XCTAssertEqual(Cloud().run(place: "?").page, .hello)
    }

    @MainActor func testEveryAnswerHasWordsAndAWayOn() async {
        let troubles: [PhoneSync.Trouble] = [.offline, .storageFull, .signedOut, .notAllowed, .otherAccount, .cannotKeep, .failed("iCloud isn't answering.")]
        for answer in [.nothing, await three()] + troubles.map(PhoneSync.Look.trouble) {
            let cloud = Cloud()
            cloud.answer = answer
            let run = cloud.run(place: "spaces")
            await wait("an answer") { run.spaces != .looking }
            XCTAssertFalse(run.words.title.isEmpty || run.words.detail.isEmpty || run.words.picture.isEmpty)
            XCTAssertFalse(run.words.title.hasSuffix("."))
            XCTAssertNotNil(run.words.button)
            run.press()
            await wait("the end") { run.page == .done }
        }
    }
}
