//
//  RemoteFolderLookUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Your Machines, simpler, 2026-12-23) Another machine's folders, as the person sees them here. Linked into linux/Tests too.
//

@testable import AereAgentKit
import Foundation
import XCTest

final class RemoteFolderLookUnitTests: XCTestCase {
    private var home = ""

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("aere-folders-\(UUID().uuidString)").path
        for folder in ["code/app/.git", "code/site 10", "code/site 9", ".ssh", "Library", "Tool.app/Contents", "empty"] {
            try FileManager.default.createDirectory(atPath: home + "/" + folder, withIntermediateDirectories: true)
        }
        try Data().write(to: URL(fileURLWithPath: home + "/notes.txt"))
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: home) }

    func testWhereToBegin() {
        let start = RemoteFolderLook.list(nil, home: home, recent: [home + "/code/app", home + "/gone", home + "/code/app"])
        XCTAssertEqual(start.folders.map(\.name), ["code", "empty"], "no files, nothing hidden, no apps, no Library")
        XCTAssertEqual(start.recent, [.init(path: home + "/code/app", name: "app", isGit: true)])
        XCTAssertEqual(start.path, home)
    }

    func testInsideAFolderAndBack() {
        for path in ["~/code", "code", home + "/code", "~/code/../code/"] {
            let code = RemoteFolderLook.list(path, home: home)
            XCTAssertEqual(code.folders.map(\.name), ["app", "site 9", "site 10"], path)
            XCTAssertEqual(code.folders.map(\.isGit), [true, nil, nil])
            XCTAssertEqual(code.parent, home)
            XCTAssertNil(code.recent)
        }
        XCTAssertEqual(RemoteFolderLook.list("~/empty", home: home).folders, [])
        XCTAssertNil(RemoteFolderLook.list("/", home: home).parent)
        XCTAssertFalse(RemoteFolderLook.list("/", home: home).folders.contains { $0.path.hasPrefix("//") })
        XCTAssertNotNil(RemoteFolderLook.list("~/gone", home: home).problem)
        XCTAssertNotNil(RemoteFolderLook.list("~/notes.txt", home: home).problem)
    }

    func testANewFolder() {
        XCTAssertNil(RemoteFolderLook.make("~/code/new", home: home))
        XCTAssertTrue(RemoteFolderLook.isFolder(home + "/code/new"))
        for path in ["~/code/new", "~/gone/new", "~/code/.git", "/", "~"] { XCTAssertNotNil(RemoteFolderLook.make(path, home: home), path) }
        XCTAssertEqual(RemoteFolderLook.short(home + "/code", home: home), "~/code")
        XCTAssertEqual(RemoteFolderLook.short("/opt", home: home), "/opt")
    }

    func testManyFoldersAreCut() throws {
        for number in 0...RemoteFolders.maxFolders { try FileManager.default.createDirectory(atPath: home + "/empty/\(number)", withIntermediateDirectories: true) }
        let list = RemoteFolderLook.list("empty", home: home)
        XCTAssertEqual(list.folders.count, RemoteFolders.maxFolders)
        XCTAssertEqual(list.isCut, true)
        XCTAssertLessThan(RemoteWire.line(RemoteEvent.folders(id: "1", list)).count, RemoteWire.maxChatBytes)
    }
}
