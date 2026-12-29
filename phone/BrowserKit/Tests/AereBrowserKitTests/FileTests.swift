import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AereBrowserKit

@MainActor struct FileTests {
    private let root = URL.temporaryDirectory.appending(path: "aere-files-\(UUID().uuidString)", directoryHint: .isDirectory), home = UUID()
    private func files() -> PhoneFiles { PhoneFiles(folder: root.appending(path: "Arrived", directoryHint: .isDirectory), coming: root.appending(path: "coming", directoryHint: .isDirectory)) }
    private let ask = URLRequest(url: URL(string: "https://site.example/big.zip")!)
    private func data(_ text: String) -> Data { Data(text.utf8) }
    private func add(_ text: String, to url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) { try data("").write(to: url) }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: data(text))
        try handle.close()
    }

    @Test func aFileArrives() async throws {
        let files = files()
        let (id, url) = try #require(files.begin("big.zip", .init(length: 10), from: ask, website: home, isPrivate: false))
        try data("0123456789").write(to: url)
        files.came(id, 5, of: 10)
        #expect(files[id]?.share == 0.5 && files.url(of: id) == nil && url.lastPathComponent != "big.zip", "nothing half is under its name")
        let here = try #require(await files.finished(id))
        #expect(here.lastPathComponent == "big.zip" && files.url(of: id) == here && files.unseen.map(\.id) == [id])
        files.seen(id)
        #expect(files.unseen.isEmpty)
        let again = self.files()
        #expect(again.files.map(\.name) == ["big.zip"] && again.url(of: id) != nil && again.unseen.isEmpty)
        again.remove([id])
        #expect(!FileManager.default.fileExists(atPath: here.path) && self.files().files.isEmpty)
    }

    @Test func itGoesOnWhereItStopped() async throws {
        let files = files()
        let (id, url) = try #require(files.begin("big.zip", .init(length: 10, version: "\"a\""), from: ask, website: home, isPrivate: false))
        try data("01234").write(to: url)
        files.came(id, 5, of: 10)
        files.stopped(id, .byPerson)
        #expect(files[id]?.state == .paused && files.cut.isEmpty)
        let rest = try #require(await files.goOn(id))
        #expect(rest.value(forHTTPHeaderField: "Range") == "bytes=5-" && rest.value(forHTTPHeaderField: "If-Range") == "\"a\"")
        guard case .write(let second) = files.answered(id, .init(status: 206, length: 5, range: "bytes 5-9/10")) else { return #expect(Bool(false)) }
        #expect(second != url)
        try data("567").write(to: second)
        files.came(id, 3, of: 5)
        #expect(files[id]?.share == 0.8)
        // Once more in the middle of the rest.
        files.stopped(id, .cut)
        #expect(files.cut.map(\.id) == [id])
        #expect(await files.goOn(id)?.value(forHTTPHeaderField: "Range") == "bytes=8-")
        guard case .write(let third) = files.answered(id, .init(status: 206, range: "bytes 8-9/10")) else { return #expect(Bool(false)) }
        try data("89").write(to: third)
        let here = try #require(await files.finished(id))
        #expect(try Data(contentsOf: here) == data("0123456789") && files[id]?.size == 10)
    }

    /// A file with "01234" of ten here, that goes on.
    private func half(_ files: PhoneFiles, kind: String? = nil) async throws -> (id: UUID, url: URL) {
        let (id, url) = try #require(files.begin("big.zip", .init(length: 10, version: "\"a\"", kind: kind), from: ask, website: home, isPrivate: false))
        try data("01234").write(to: url)
        files.stopped(id, .cut)
        _ = await files.goOn(id)
        return (id, url)
    }

    @Test func anotherVersionIsntGluedOn() async throws {
        let files = files()
        let (id, _) = try await half(files)
        #expect(files.answered(id, .init(status: 206, range: "bytes 5-11/12", version: "\"b\"")) == .again)
        files.stopped(id, .byPerson)
        #expect(await files.goOn(id)?.value(forHTTPHeaderField: "Range") == nil)
        let other = try await half(files).id
        #expect(files.answered(other, .init(status: 206, range: "bytes 5-11/12")) == .again, "or one of another length")
    }

    @Test func aSiteThatGivesPieces() async throws {
        let files = files()
        let (id, _) = try await half(files)
        guard case .write(let rest) = files.answered(id, .init(status: 206, range: "bytes 5-7/10")) else { return #expect(Bool(false)) }
        try data("567").write(to: rest)
        #expect(await files.finished(id) == nil && files.cut.map(\.id) == [id] && files[id]?.size == 10)
        #expect(await files.goOn(id)?.value(forHTTPHeaderField: "Range") == "bytes=8-")
    }

    @Test func aSignInPageIsntTheFile() async throws {
        let files = files()
        let (id, url) = try await half(files, kind: "application/zip")
        #expect(files.answered(id, .init(status: 200, kind: "text/html")) == .stop)
        #expect(try Data(contentsOf: url) == data("01234"))
        let page = try await half(files, kind: "text/html").id
        #expect(files.answered(page, .init(status: 200, kind: "text/html")) != .stop)
    }

    @Test func whatIsHereSaysNotWhereItIsFrom() async throws {
        let files = files()
        let (id, url) = try #require(files.begin("a.zip", .init(), from: ask, website: home, isPrivate: false))
        try data("x").write(to: url)
        _ = await files.finished(id)
        #expect(try !String(contentsOf: root.appending(path: "Arrived/files.json"), encoding: .utf8).contains("site.example"))
    }

    @Test func pressedQuickly() async throws {
        let files = files()
        let (id, url) = try #require(files.begin("big.zip", .init(length: 10, version: "\"a\""), from: ask, website: home, isPrivate: false))
        try data("01234").write(to: url)
        files.stopped(id, .byPerson)
        _ = await files.goOn(id)
        guard case .write(let rest) = files.answered(id, .init(status: 206, range: "bytes 5-9/10")) else { return #expect(Bool(false)) }
        try data("567").write(to: rest)
        files.stopped(id, .byPerson)
        async let first = files.goOn(id)
        await Task.yield()
        files.stopped(id, .byPerson)
        async let second = files.goOn(id), third = files.goOn(id)
        let all = await [first, second, third].compactMap(\.self)
        #expect(all.map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=8-"], "only one goes on")
        #expect(try Data(contentsOf: url) == data("01234567") && files[id]?.state == .coming)
    }

    @Test func itsProfileIsGone() async throws {
        let files = files()
        let (id, url) = try #require(files.begin("a.zip", .init(), from: ask, website: home, isPrivate: false))
        try data("x").write(to: url)
        files.stopped(id, .cut)
        files.leaveBehind(id)
        #expect(await files.goOn(id) == nil && files.cut.isEmpty && files[id]?.state == .failed)
    }

    @Test func aSiteThatGivesAllOfItAgain() async throws {
        let files = files()
        let (id, url) = try #require(files.begin("big.zip", .init(length: 4, version: "\"a\""), from: ask, website: home, isPrivate: false))
        try data("old").write(to: url)
        files.stopped(id, .cut)
        _ = await files.goOn(id)
        #expect(files.answered(id, .init(status: 200, length: 3, version: "\"b\"")) == .write(url))
        #expect(!FileManager.default.fileExists(atPath: url.path) && files[id]?.got == 0 && files[id]?.size == 3)
        try data("new").write(to: url)
        let here = try #require(await files.finished(id))
        #expect(try Data(contentsOf: here) == data("new"))
    }

    @Test func withoutAVersionItStartsOver() async throws {
        let files = files()
        let (id, url) = try #require(files.begin("a.bin", .init(), from: ask, website: home, isPrivate: false))
        try data("half").write(to: url)
        files.stopped(id, .byPerson)
        let request = try #require(await files.goOn(id))
        #expect(request.value(forHTTPHeaderField: "Range") == nil && request.url == ask.url)
    }

    @Test func anAnswerThatIsntTheFile() async throws {
        let files = files()
        let (id, url) = try #require(files.begin("big.zip", .init(length: 10, version: "\"a\""), from: ask, website: home, isPrivate: false))
        try data("01234").write(to: url)
        files.stopped(id, .byPerson)
        _ = await files.goOn(id)
        #expect(files.answered(id, .init(status: 404)) == .stop)
        files.stopped(id, .failed)
        #expect(files[id]?.state == .failed && FileManager.default.fileExists(atPath: url.path), "what was there stays")
        #expect(await files.goOn(id)?.value(forHTTPHeaderField: "Range") == "bytes=5-", "and can be tried again")
        // A range that starts somewhere else would leave a hole.
        #expect(files.answered(id, .init(status: 206, range: "bytes 4-9/10")) == .stop)
        // All of it was there, and only the end was missed.
        try add("56789", to: url)
        files.stopped(id, .cut)
        _ = await files.goOn(id)
        #expect(files.answered(id, .init(status: 416, range: "bytes */10")) == .isWhole)
        #expect(await files.finished(id) != nil)
    }

    @Test func aFormsFileCantBeAskedForAgain() throws {
        let files = files()
        var form = ask
        form.httpMethod = "POST"
        let (id, _) = try #require(files.begin("bill.pdf", .init(), from: form, website: home, isPrivate: false))
        files.stopped(id, .cut)
        #expect(files[id]?.state == .failed && files[id]?.canGoOn == false && files.cut.isEmpty)
        let (made, _) = try #require(files.begin("made.txt", .init(), from: URLRequest(url: URL(string: "blob:https://site.example/1")!), website: home, isPrivate: false))
        #expect(files[made]?.canGoOn == false)
    }

    @Test func theAppEndsInTheMiddle() async throws {
        var files = files()
        let (id, url) = try #require(files.begin("big.zip", .init(length: 10, version: "\"a\""), from: ask, website: home, isPrivate: false))
        try data("01234").write(to: url)
        files = self.files()
        #expect(files.cut.map(\.id) == [id] && files[id]?.share == 0.5)
        _ = await files.goOn(id)
        guard case .write(let rest) = files.answered(id, .init(status: 206, range: "bytes 5-9/10")) else { return #expect(Bool(false)) }
        try data("567").write(to: rest)
        // It had begun to put the two together.
        try add("56", to: url)
        files = self.files()
        #expect(await files.goOn(id)?.value(forHTTPHeaderField: "Range") == "bytes=8-")
        #expect(try Data(contentsOf: url) == data("01234567"))
    }

    @Test func privateOnesLeaveNothing() async throws {
        let files = files()
        let (id, url) = try #require(files.begin("secret.pdf", .init(version: "\"a\""), from: ask, website: home, isPrivate: true))
        try data("x").write(to: url)
        let here = try #require(await files.finished(id))
        #expect(files.files.isEmpty && files.unseen.map(\.id) == [id] && files.url(of: id) == here)
        let list = root.appending(path: "Arrived/files.json")
        #expect((try? String(contentsOf: list, encoding: .utf8))?.contains("secret") != true)
        files.seen(id)
        #expect(files.unseen.isEmpty && FileManager.default.fileExists(atPath: here.path))
        files.closed(id)
        #expect(!FileManager.default.fileExists(atPath: here.path) && files[id] == nil)
        // The app ended before it was seen.
        let (_, other) = try #require(files.begin("other.pdf", .init(), from: ask, website: home, isPrivate: true))
        try data("x").write(to: other)
        #expect(self.files().files.isEmpty && !FileManager.default.fileExists(atPath: other.path))
    }

    @Test func deletedWhileItComes() async throws {
        let files = files()
        let (id, url) = try #require(files.begin("a.zip", .init(), from: ask, website: home, isPrivate: false))
        try data("x").write(to: url)
        files.remove([id])
        files.came(id, 1, of: 1)
        files.stopped(id, .cut)
        #expect(await files.finished(id) == nil && files.files.isEmpty && self.files().files.isEmpty)
    }

    @Test func filesFromBeforeTheListAndAfterADamagedOne() throws {
        let old = root.appending(path: "Arrived/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try data("x").write(to: old.appending(path: "old.pdf"))
        #expect(files().unseen.map(\.name) == ["old.pdf"])
        try data("no list").write(to: root.appending(path: "Arrived/files.json"))
        let files = files()
        #expect(files.files.map(\.name) == ["old.pdf"] && files.unseen.isEmpty, "they don't all come up again")
    }

    @Test func theNewestFew() throws {
        let files = files()
        let (slow, _) = try #require(files.begin("slow.zip", .init(length: 10), from: ask, website: home, isPrivate: false))
        for number in 1...7 { _ = files.add(data("a"), named: "\(number).txt", website: home, isPrivate: false) }
        _ = files.begin("secret.zip", .init(length: 10), from: ask, website: home, isPrivate: true)
        #expect(files.newest(3).map(\.name) == ["7.txt", "6.txt", "slow.zip"], "one on its way stays in sight, where it stands in the list")
        files.stopped(slow, .byPerson)
        #expect(files.newest(3).map(\.name) == ["7.txt", "6.txt", "slow.zip"])
        let other = files.add(data("a"), named: "8.txt", website: home, isPrivate: false)
        #expect(files.newest(3).map(\.name) == ["8.txt", "7.txt", "slow.zip"])
        files.remove(Set([slow, other].compactMap(\.self)))
        #expect(files.newest(3).map(\.name) == ["7.txt", "6.txt", "5.txt"])
        #expect(files.newest().count == 5 && files.newest(20).count == 7, "private ones are in no list")
    }

    @Test func names() {
        #expect(PhoneFiles.name("../../etc/passwd") == "etc passwd")
        #expect(PhoneFiles.name(".part") == "part" && PhoneFiles.name(" .. ") == "File" && PhoneFiles.name("a\u{202E}fdp.exe") == "afdp.exe")
        let long = PhoneFiles.name(String(repeating: "é", count: 300) + ".pdf")
        #expect(long.hasSuffix(".pdf") && long.utf8.count <= 200)
        #expect(files().add(data("x"), named: "Page.pdf", website: home, isPrivate: false) != nil)
    }

    @Test func whatASiteSays() throws {
        let url = ask.url!
        func answer(_ headers: [String: String]) throws -> PhoneFileAnswer { PhoneFileAnswer(try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers))) }
        #expect(try answer(["ETag": "\"a\"", "Last-Modified": "Mon"]).version == "\"a\"")
        #expect(try answer(["ETag": "W/\"a\"", "Last-Modified": "Mon"]).version == "Mon")
        #expect(try answer(["ETag": "\"a\"", "Content-Encoding": "gzip", "Content-Length": "9"]) == .init())
    }
}
