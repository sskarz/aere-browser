@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

@MainActor
final class RemoteArtifactStoreUnitTests: AereUnitTestCase {
    private let machine = UUID()
    private let project = UUID()
    private let artifactID = UUID()

    override func tearDown() async throws {
        RemoteArtifactStore.resetForTests()
        try await super.tearDown()
    }

    private func makePNG() -> Data {
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.systemRed.setFill()
            rect.fill()
            return true
        }
        let tiff = image.tiffRepresentation ?? Data()
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) ?? Data()
    }

    func testShelfModelMapsRemoteItemsAndCachesThumbnails() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        let chatID = UUID()
        let changedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let item = RemoteArtifactItem(id: artifactID, number: 4, title: "Pricing page", kind: "page", version: 2,
                                      by: "t3", chat: chatID, changed: changedAt, picture: 7)
        store.itemsOverride = { [project] id in id == project ? [item] : [] }
        let png = makePNG()
        store.fetchOverride = { [artifactID] ask, _ in
            guard ask.artifact == artifactID, ask.part == nil else { return RemoteArtifact(.missing) }
            var reply = RemoteArtifact(.here)
            reply.title = "Pricing page"
            reply.kind = "page"
            reply.version = 2
            reply.file = "index.html"
            reply.view = ArtifactRules.viewFile
            reply.picture = png
            return reply
        }

        let model = store.shelfModel(for: project)
        XCTAssertEqual(model.items.count, 1)
        XCTAssertEqual(model.items.first?.handle, "a4")
        XCTAssertEqual(model.items.first?.kind, .page)
        XCTAssertEqual(model.items.first?.version, 2)
        XCTAssertEqual(model.items.first?.maker, "by t3")

        // First lookup triggers async thumbnail fetch; second returns cached image.
        let expectation = expectation(forNotification: RemoteArtifactStore.thumbnailsChanged, object: store)
        _ = store.picture(for: artifactID, in: project)
        await fulfillment(of: [expectation], timeout: 3)
        XCTAssertNotNil(store.picture(for: artifactID, in: project))
        XCTAssertEqual(store.shelfModel(for: project).items.first?.thumbnail, 7)
    }

    func testFetchDesignStateSynthesizesLegacyPageForOlderHosts() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        let html = Data("<meta name=\"viewport\" content=\"width=390\"><h1>Hello</h1>".utf8)
        store.fetchOverride = { ask, _ in
            guard let part = ask.part else { return RemoteArtifact(.missing) }
            if part.file == ArtifactRules.designFile {
                return RemoteArtifact(.missing) // Older host has no .aere-design.json for .page
            }
            if part.file == "index.html" {
                var reply = RemoteArtifact(.here)
                reply.stamp = "legacy-v1"
                reply.part = RemoteArtifact.Part(from: 0, total: html.count, type: "text/html", data: html)
                return reply
            }
            return RemoteArtifact(.missing)
        }

        let loaded = await store.fetchDesignState(artifactID, version: 1, kind: .page, entry: "index.html", in: project)
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.stamp, "legacy-v1")
        let design = ArtifactDesign(reading: Data((loaded?.state.design ?? "").utf8))
        XCTAssertEqual(design.frames.count, 1)
        XCTAssertEqual(design.frames.first?.file, "index.html")
        XCTAssertEqual(design.frames.first?.width, 390)
        XCTAssertEqual(loaded?.state.files["index.html"], String(decoding: html, as: UTF8.self))
    }

    func testFetchFileValidatesChunksAndCachesRepeatedReads() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        var calls = 0
        let body = Data("<h1>Cached</h1>".utf8)
        store.fetchOverride = { ask, _ in
            calls += 1
            guard ask.part != nil else { return RemoteArtifact(.missing) }
            var reply = RemoteArtifact(.here)
            reply.stamp = "s1"
            reply.part = RemoteArtifact.Part(from: 0, total: body.count, type: "text/html", data: body)
            return reply
        }

        let first = await store.fetchFile(artifactID, version: 1, file: "index.html", stamp: "s1", in: project)
        let second = await store.fetchFile(artifactID, version: 1, file: "index.html", stamp: "s1", in: project)
        XCTAssertEqual(first?.data, body)
        XCTAssertEqual(second?.data, body)
        XCTAssertEqual(calls, 1, "second read hits the in-memory cache")
    }

    func testRenameDeleteAndDesignChangeTracking() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        var seenEdits: [RemoteArtifactEdit] = []
        store.editOverride = { edit, _, _ in
            seenEdits.append(edit)
            return nil
        }
        store.fetchOverride = { [artifactID] ask, _ in
            guard ask.artifact == artifactID, ask.part == nil else { return RemoteArtifact(.missing) }
            var reply = RemoteArtifact(.here)
            reply.title = "Old"
            reply.kind = "design"
            reply.version = 1
            reply.file = ArtifactDesign.file
            reply.view = ArtifactRules.viewFile
            reply.stamp = "sha1"
            return reply
        }

        _ = await store.fetchInfo(artifactID, in: project)
        let renameErr = await store.rename(artifactID, to: "New Title", in: project)
        XCTAssertNil(renameErr)
        XCTAssertEqual(store.artifactModel(artifactID)?.title, "New Title")

        let change = ArtifactDesign.Change(design: Data("{}".utf8), files: ["page.html": Data("<p>1</p>".utf8)])
        let saveErr = await store.saveDesignChange(artifactID, change, steps: 1, base: Data("{}".utf8), known: "sha1", in: project)
        XCTAssertNil(saveErr)
        if case .design(.change(let sent))? = seenEdits.last {
            XCTAssertTrue(store.isOwnChange(sent.id), "own change id is tracked so echo won't reload canvas")
        } else {
            XCTFail("expected design change edit")
        }

        let deleteErr = await store.delete(artifactID, in: project)
        XCTAssertNil(deleteErr)
        XCTAssertTrue(store.isGone(artifactID))
        XCTAssertNil(store.artifactModel(artifactID))
    }

    func testRemoteArtifactAddressRoundTrip() throws {
        let url = ArtifactAddress.remoteURL(machine: machine, project: project, artifact: artifactID)
        let parsed = try XCTUnwrap(ArtifactAddress(url))
        XCTAssertEqual(parsed.place, .remote(machine: machine, project: project))
        XCTAssertEqual(parsed.item, .id(artifactID))
        XCTAssertNil(parsed.resolve(profileID: UUID()), "remote addresses never resolve in local AereArtifacts")
    }

    func testRemoteThreadListUsesRealShelfAndGrid() throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        let item1 = RemoteArtifactItem(id: UUID(), number: 1, title: "Hero mockup", kind: "design", version: 2,
                                       by: "t1", chat: UUID(), changed: Date(), picture: 0)
        let item2 = RemoteArtifactItem(id: UUID(), number: 2, title: "Pricing notes", kind: "doc", version: 1,
                                       by: "coordinator", chat: UUID(), changed: Date().addingTimeInterval(-60), picture: 0)
        let list = RemoteThreadList(frame: NSRect(x: 0, y: 0, width: 360, height: 600))
        list.bindArtifacts(store: store, project: project)
        list.showArtifacts([item1, item2])
        list.layoutSubtreeIfNeeded()

        XCTAssertEqual(list.shelf.titles, ["Hero mockup", "Pricing notes"])
        XCTAssertFalse(list.showsGrid)
        list.shelf.onAll?()
        list.layoutSubtreeIfNeeded()
        XCTAssertTrue(list.showsGrid)
        XCTAssertFalse(list.gridHeader.isHidden)
        XCTAssertFalse(list.gridFilterBar.isHidden)
        list.gridHeader.backButton.onPress?()
        XCTAssertFalse(list.showsGrid)
    }

    func testArtifactViewerShowsRemoteArtifactWithModeToggle() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        store.fetchOverride = { [artifactID] ask, _ in
            guard ask.artifact == artifactID, ask.part == nil else { return RemoteArtifact(.missing) }
            var reply = RemoteArtifact(.here)
            reply.title = "Landing page"
            reply.kind = "page"
            reply.version = 3
            reply.file = "index.html"
            reply.view = ArtifactRules.viewFile
            reply.stamp = "v3"
            reply.versions = [
                RemoteArtifactVersion(version: 3, by: "t2", note: "Tighter hero", made: Date(), view: ArtifactRules.viewFile, file: "index.html", stamp: "v3"),
            ]
            return reply
        }
        _ = await store.fetchInfo(artifactID, in: project)

        let viewer = ArtifactViewerView(place: .besideChat)
        viewer.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        viewer.showRemote(artifactID, in: project, store: store)
        viewer.layoutSubtreeIfNeeded()

        XCTAssertTrue(viewer.isRemote)
        XCTAssertEqual(viewer.artifact?.title, "Landing page")
        XCTAssertEqual(viewer.version, 3)
        XCTAssertTrue(viewer.isCanvas)
        XCTAssertFalse(viewer.modeToggle.isHidden)
        XCTAssertEqual(viewer.canvasMode, .interact)
        XCTAssertTrue(viewer.captionLabel.stringValue.contains("Mac mini"), viewer.captionLabel.stringValue)
        viewer.close()
    }

    func testRemoteArtifactStorePreservesDesignPages() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        let designJSON = Data(#"{"pages":["Mac","iPhone","Rust"],"frames":[{"id":"m","name":"Main","file":"mac.html","width":1280,"x":0,"y":0,"page":"Mac"},{"id":"p","name":"Phone","file":"phone.html","width":393,"x":0,"y":0,"page":"iPhone"}]}"#.utf8)
        let state = RemoteDesignState(["design.json": designJSON, "mac.html": Data("<h1>Mac</h1>".utf8), "phone.html": Data("<h1>iPhone</h1>".utf8)])
        let encoded = try JSONEncoder().encode(state)
        store.fetchOverride = { ask, _ in
            guard let part = ask.part, part.file == ArtifactRules.designFile else { return RemoteArtifact(.missing) }
            var reply = RemoteArtifact(.here)
            reply.stamp = "pages-v1"
            reply.part = RemoteArtifact.Part(from: 0, total: encoded.count, type: "application/json", data: encoded)
            return reply
        }

        let loaded = await store.fetchDesignState(artifactID, version: 1, kind: .design, entry: ArtifactDesign.file, in: project)
        let parsed = ArtifactDesign(reading: Data((loaded?.state.design ?? "").utf8))
        XCTAssertEqual(parsed.pages, ["Mac", "iPhone", "Rust"])
        XCTAssertEqual(parsed.frames(on: "Mac").map(\.file), ["mac.html"])
        XCTAssertEqual(parsed.frames(on: "iPhone").map(\.file), ["phone.html"])
    }
}
