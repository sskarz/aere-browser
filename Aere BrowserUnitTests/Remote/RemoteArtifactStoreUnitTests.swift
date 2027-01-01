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

    private func makePNG(color: NSColor = .systemRed) -> Data {
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            color.setFill()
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
        XCTAssertEqual(viewer.versionButton.title, "3  Landing page")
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

    func testDisconnectedMissingAndReconnectRetryViewerStates() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        store.connectedOverride = false
        var fetchCalls = 0
        var shouldReturnMissing = false
        store.fetchOverride = { [artifactID] ask, _ in
            fetchCalls += 1
            if shouldReturnMissing { return RemoteArtifact(.missing) }
            guard ask.artifact == artifactID, ask.part == nil else { return RemoteArtifact(.missing) }
            var reply = RemoteArtifact(.here)
            reply.title = "Recovered board"
            reply.kind = "page"
            reply.version = 1
            reply.file = "index.html"
            reply.view = ArtifactRules.viewFile
            reply.stamp = "r1"
            return reply
        }

        // Non-prewarmed viewer while disconnected shows explicit disconnected state + retry button (never "Loading…").
        let viewer = ArtifactViewerView(place: .besideChat)
        viewer.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        viewer.showRemote(artifactID, in: project, store: store)
        try? await Task.sleep(for: .milliseconds(50))
        viewer.layoutSubtreeIfNeeded()
        XCTAssertEqual(viewer.message, "Mac mini isn’t connected.")
        XCTAssertFalse(viewer.messageRetryButton.isHidden)
        XCTAssertEqual(fetchCalls, 0)

        // Reconnecting automatically retries the pending artifact and clears the error.
        let recovered = expectation(forNotification: RemoteArtifactStore.changed, object: store) { note in
            store.remoteInfo(self.artifactID) != nil
        }
        store.connectedOverride = true
        store.handleConnectionChanged()
        await fulfillment(of: [recovered], timeout: 3)
        viewer.layoutSubtreeIfNeeded()
        XCTAssertNil(viewer.message)
        XCTAssertEqual(viewer.artifact?.title, "Recovered board")
        XCTAssertTrue(viewer.messageRetryButton.isHidden)

        // Missing response sets explicit unavailable state with retry button.
        shouldReturnMissing = true
        _ = await store.fetchInfo(artifactID, in: project, force: true)
        viewer.layoutSubtreeIfNeeded()
        XCTAssertTrue(store.isMissing(artifactID))
        XCTAssertEqual(viewer.message, "This artifact isn’t available on Mac mini.")
        XCTAssertFalse(viewer.messageRetryButton.isHidden)

        // User retry after host restores artifact succeeds.
        shouldReturnMissing = false
        _ = await store.retry(artifactID, in: project)
        viewer.layoutSubtreeIfNeeded()
        XCTAssertFalse(store.isMissing(artifactID))
        XCTAssertNil(viewer.message)
        viewer.close()
    }

    func testThumbnailCacheStripsMetadataAndEvictsOnHostGone() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        let png = makePNG()
        let fileData = Data("<p>cached</p>".utf8)
        var fileFetches = 0
        var isDeletedOnHost = false
        store.fetchOverride = { [artifactID] ask, _ in
            if isDeletedOnHost { return RemoteArtifact(.gone) }
            if ask.part != nil {
                fileFetches += 1
                var reply = RemoteArtifact(.here)
                reply.stamp = "s1"
                reply.part = RemoteArtifact.Part(from: 0, total: fileData.count, type: "text/html", data: fileData)
                return reply
            }
            var reply = RemoteArtifact(.here)
            reply.title = "With thumb"
            reply.kind = "page"
            reply.version = 1
            reply.file = "index.html"
            reply.view = ArtifactRules.viewFile
            reply.stamp = "s1"
            reply.picture = png
            return reply
        }

        _ = await store.fetchInfo(artifactID, in: project)
        XCTAssertNil(store.metadata[artifactID]?.picture, "raw picture bytes must be stripped from persistent metadata")
        XCTAssertEqual(store.thumbnailData(for: artifactID), png)
        _ = await store.fetchFile(artifactID, version: 1, file: "index.html", stamp: "s1", in: project)
        XCTAssertEqual(fileFetches, 1)

        // Host-initiated deletion evicts thumbnail, metadata, and cached files.
        isDeletedOnHost = true
        _ = await store.fetchInfo(artifactID, in: project, force: true)
        XCTAssertTrue(store.isGone(artifactID))
        XCTAssertNil(store.thumbnailData(for: artifactID))
        XCTAssertNil(store.metadata[artifactID])
        isDeletedOnHost = false
        _ = await store.fetchFile(artifactID, version: 1, file: "index.html", stamp: "s1", in: project)
        XCTAssertEqual(fileFetches, 2, "cached file entries must be evicted on host-initiated deletion")
    }

    func testOlderHostLegacyCanvasWrapperWithBaseUriNoneIsUpgraded() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Older Mac")
        let legacyView = Data("""
        <!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self' 'unsafe-inline' https://cdn.jsdelivr.net; base-uri 'none'"></head><body></body></html>
        """.utf8)
        let designJSON = Data(#"{"frames":[{"id":"m","name":"Main","file":"screens/main.html","width":1280,"x":0,"y":0}]}"#.utf8)
        let nestedHTML = Data(#"<link rel="stylesheet" href="app.css"><p>Nested</p>"#.utf8)
        let stateData = try JSONEncoder().encode(RemoteDesignState(["design.json": designJSON, "screens/main.html": nestedHTML]))
        store.fetchOverride = { ask, _ in
            guard let part = ask.part else { return RemoteArtifact(.missing) }
            var reply = RemoteArtifact(.here)
            reply.stamp = "old-v1"
            if part.file == ArtifactRules.designFile {
                reply.part = RemoteArtifact.Part(from: 0, total: stateData.count, type: "application/json", data: stateData)
                return reply
            }
            if part.file == ArtifactRender.viewFile {
                reply.part = RemoteArtifact.Part(from: 0, total: legacyView.count, type: "text/html", data: legacyView)
                return reply
            }
            return RemoteArtifact(.missing)
        }

        // Preferred path synthesizes a trusted local canvas wrapper from typed design state.
        let resolved = await RemoteArtifactSchemeHandler.resolveCanvasHTML(artifactID: artifactID, version: 1, kind: .design, entry: ArtifactDesign.file, place: project, store: store)
        let html = String(decoding: try XCTUnwrap(resolved), as: UTF8.self)
        let origin = "\(ArtifactRules.scheme)://\(ArtifactRules.host(artifactID, version: 1))"
        XCTAssertTrue(html.contains("base-uri 'self' \(origin)"), html)
        XCTAssertFalse(html.contains("base-uri 'none'"), html)
        XCTAssertFalse(html.contains("cdn.jsdelivr.net"), html)
        XCTAssertTrue(html.contains("screens/main.html") || html.contains(#"screens\/main.html"#), html)

        // Fallback path (no typed design state available) still upgrades the legacy wrapper meta CSP.
        store.fetchOverride = { ask, _ in
            guard let part = ask.part, part.file == ArtifactRender.viewFile else { return RemoteArtifact(.missing) }
            var reply = RemoteArtifact(.here)
            reply.stamp = "old-v1"
            reply.part = RemoteArtifact.Part(from: 0, total: legacyView.count, type: "text/html", data: legacyView)
            return reply
        }
        let fallback = await RemoteArtifactSchemeHandler.resolveCanvasHTML(artifactID: artifactID, version: 1, kind: .design, entry: ArtifactDesign.file, place: project, store: store)
        let fallbackHTML = String(decoding: try XCTUnwrap(fallback), as: UTF8.self)
        XCTAssertTrue(fallbackHTML.contains("base-uri 'self' \(origin)"), fallbackHTML)
        XCTAssertFalse(fallbackHTML.contains("base-uri 'none'"), fallbackHTML)
        XCTAssertFalse(fallbackHTML.contains("cdn.jsdelivr.net"), fallbackHTML)
    }

    func testFileCacheEvictionDelegateCleansUpKeyIndex() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        let body = Data("<h1>Evict me</h1>".utf8)
        store.fetchOverride = { ask, _ in
            guard ask.part != nil else { return RemoteArtifact(.missing) }
            var reply = RemoteArtifact(.here)
            reply.stamp = "ev1"
            reply.part = RemoteArtifact.Part(from: 0, total: body.count, type: "text/html", data: body)
            return reply
        }
        _ = await store.fetchFile(artifactID, version: 1, file: "index.html", stamp: "ev1", in: project)
        XCTAssertEqual(store.fileCacheKeyCount(for: artifactID), 1)
        store.removeAllCachedFilesForTests()
        let cleaned = await waitUntil(timeout: 3) { store.fileCacheKeyCount(for: self.artifactID) == 0 }
        XCTAssertTrue(cleaned, "NSCacheDelegate eviction must clear stale file-cache keys")
    }

    func testLateHereResponseDoesNotOverwriteNewerDeletionOrClearNewerInFlight() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        let png = makePNG()
        var pending: [CheckedContinuation<RemoteArtifact, Never>?] = []
        var requestCount = 0

        store.fetchOverride = { _, _ in
            requestCount += 1
            return await withCheckedContinuation { continuation in
                pending.append(continuation)
            }
        }

        func resume(_ index: Int, with reply: RemoteArtifact) {
            guard pending.indices.contains(index), let continuation = pending[index] else {
                return XCTFail("Continuation \(index) missing or already resumed")
            }
            pending[index] = nil
            continuation.resume(returning: reply)
        }

        func resumeAllPending() {
            for index in pending.indices {
                if let continuation = pending[index] {
                    pending[index] = nil
                    continuation.resume(returning: RemoteArtifact(.later))
                }
            }
        }

        // Start refresh #1 (will return stale .here later) and refresh #2 (will report .gone first).
        let first = Task { await store.fetchInfo(artifactID, in: project, force: true) }
        let waitedFirst = await waitUntil(timeout: 2) { pending.count == 1 }
        guard waitedFirst else {
            resumeAllPending()
            return XCTFail("Timed out waiting for refresh #1")
        }
        XCTAssertTrue(store.isInfoInFlight(artifactID))

        let second = Task { await store.fetchInfo(artifactID, in: project, force: true) }
        let waitedSecond = await waitUntil(timeout: 2) { pending.count == 2 }
        guard waitedSecond else {
            resumeAllPending()
            return XCTFail("Timed out waiting for refresh #2")
        }
        XCTAssertTrue(store.isInfoInFlight(artifactID))

        // Deliver newer deletion (#2) first.
        resume(1, with: RemoteArtifact(.gone))
        let secondReply = await second.value
        XCTAssertNil(secondReply)
        XCTAssertTrue(store.isGone(artifactID))
        XCTAssertNil(store.metadata[artifactID])
        XCTAssertNil(store.thumbnailData(for: artifactID))
        XCTAssertFalse(store.isInfoInFlight(artifactID))

        // Start refresh #3 so we also verify stale #1 cannot clear #3's in-flight marker.
        let third = Task { await store.fetchInfo(artifactID, in: project, force: true) }
        let waitedThird = await waitUntil(timeout: 2) { pending.count == 3 }
        guard waitedThird else {
            resumeAllPending()
            return XCTFail("Timed out waiting for refresh #3")
        }
        XCTAssertTrue(store.isInfoInFlight(artifactID))

        // Deliver stale .here (#1) after newer deletion (#2). Both gone state and cache must survive,
        // and #3 must remain marked in-flight.
        var stale = RemoteArtifact(.here)
        stale.title = "Stale title"
        stale.kind = "page"
        stale.version = 1
        stale.picture = png
        resume(0, with: stale)
        let firstReply = await first.value
        XCTAssertNil(firstReply)
        XCTAssertTrue(store.isGone(artifactID))
        XCTAssertNil(store.metadata[artifactID])
        XCTAssertNil(store.thumbnailData(for: artifactID))
        XCTAssertNil(store.artifactModel(artifactID))
        XCTAssertTrue(store.isInfoInFlight(artifactID), "stale completion must not clear a newer refresh's in-flight marker")

        // Confirm out-of-order .here versions also keep the newer response.
        var v2 = RemoteArtifact(.here)
        v2.title = "Newer v2"
        v2.kind = "page"
        v2.version = 2
        resume(2, with: v2)
        let thirdReply = await third.value
        XCTAssertEqual(thirdReply?.title, "Newer v2")
        XCTAssertEqual(store.metadata[artifactID]?.version, 2)
        XCTAssertFalse(store.isInfoInFlight(artifactID))
        XCTAssertEqual(requestCount, 3)

        // Start v1 refresh, start v3 refresh, finish v3 then v1 -> v3 survives.
        let older = Task { await store.fetchInfo(artifactID, in: project, force: true) }
        let waitedOlder = await waitUntil(timeout: 2) { pending.count == 4 }
        guard waitedOlder else {
            resumeAllPending()
            return XCTFail("Timed out waiting for older refresh")
        }
        let newer = Task { await store.fetchInfo(artifactID, in: project, force: true) }
        let waitedNewer = await waitUntil(timeout: 2) { pending.count == 5 }
        guard waitedNewer else {
            resumeAllPending()
            return XCTFail("Timed out waiting for newer refresh")
        }
        var v3 = RemoteArtifact(.here)
        v3.title = "Newest v3"
        v3.kind = "page"
        v3.version = 3
        resume(4, with: v3)
        _ = await newer.value
        resume(3, with: stale)
        _ = await older.value
        XCTAssertEqual(store.metadata[artifactID]?.title, "Newest v3")
        XCTAssertEqual(store.metadata[artifactID]?.version, 3)
    }

    func testRemoteArtifactCardRowDoesNotFalselyReportDeletedBeforeInventorySync() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        let newID = UUID()
        var fetchCalls = 0
        var hostState: RemoteArtifact.State = .here
        var hostTitle = "Thread Links, Tasks & Overflow Menu"
        store.itemsOverride = { _ in [] } // Not synced into remote inventory snapshot yet.
        store.fetchOverride = { ask, _ in
            guard ask.artifact == newID, ask.part == nil else { return RemoteArtifact(.missing) }
            fetchCalls += 1
            guard hostState == .here else { return RemoteArtifact(hostState) }
            var reply = RemoteArtifact(.here)
            reply.title = hostTitle
            reply.kind = "design"
            reply.version = 3
            reply.file = ArtifactDesign.file
            reply.view = ArtifactRules.viewFile
            return reply
        }

        var wire = RemoteEntry(id: 10, kind: "card", text: "Artifact")
        wire.card = #"{"id":"\#(UUID().uuidString)","kind":{"artifact":{"_0":{"artifact":"\#(newID.uuidString)","by":"t3","handle":"a10","isFromThread":false,"isStorageFull":false,"kind":"design","note":"","state":"saved","title":"\#(hostTitle)","version":3}}}}"#
        let entry = RemoteIn.entry(wire)
        if case .card(let card) = entry.kind, case .artifact(let artifact) = card.kind {
            XCTAssertEqual(artifact.isRemote, true)
        } else {
            return XCTFail("Expected decoded remote artifact card")
        }

        // Even though `newID` is absent from local `AereArtifacts` AND absent from remote inventory, it must NOT say "was deleted".
        let row = ArtifactCardRow(entry: entry)
        XCTAssertEqual(row.look, "saved")
        XCTAssertFalse(row.texts.joined(separator: " ").contains("was deleted"))

        let refreshed = expectation(forNotification: RemoteArtifactStore.changed, object: store) { note in
            (note.userInfo?["artifact"] as? UUID) == newID
        }
        row.remoteProjectOverride = project
        row.remoteStoreOverride = store
        XCTAssertEqual(row.look, "saved")
        XCTAssertFalse(row.texts.joined(separator: " ").contains("was deleted"))

        await fulfillment(of: [refreshed], timeout: 3)
        XCTAssertEqual(fetchCalls, 1)
        XCTAssertEqual(row.look, "saved")
        XCTAssertFalse(row.texts.joined(separator: " ").contains("was deleted"))

        // Only explicit host `.gone` switches the remote card to "was deleted".
        hostState = .gone
        hostTitle = "Thread Links, Tasks & Overflow Menu"
        let deleted = expectation(forNotification: RemoteArtifactStore.changed, object: store) { note in
            (note.userInfo?["artifact"] as? UUID) == newID && store.isGone(newID)
        }
        _ = await store.fetchInfo(newID, in: project, force: true)
        await fulfillment(of: [deleted], timeout: 3)
        XCTAssertEqual(row.look, "deleted")
        XCTAssertTrue(row.texts.contains("a10 · Thread Links, Tasks & Overflow Menu was deleted"))
    }

    func testStaleInventorySnapshotDoesNotEvictFreshlyFetchedArtifact() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        var snapshot: [RemoteArtifactItem] = []
        store.itemsOverride = { [project] id in id == project ? snapshot : [] }
        store.fetchOverride = { [artifactID] ask, _ in
            guard ask.artifact == artifactID, ask.part == nil else { return RemoteArtifact(.missing) }
            var reply = RemoteArtifact(.here)
            reply.title = "Fresh a10"
            reply.kind = "design"
            reply.version = 3
            reply.file = ArtifactDesign.file
            reply.view = ArtifactRules.viewFile
            return reply
        }

        // Fetch `.here` before the lagging project inventory lists `artifactID`.
        _ = await store.fetchInfo(artifactID, in: project)
        XCTAssertNotNil(store.remoteInfo(artifactID))
        XCTAssertFalse(store.isGone(artifactID))

        // Stale snapshot without `artifactID` must NOT evict it or mark it gone.
        store.handleProjectChangedForTests(project)
        XCTAssertNotNil(store.remoteInfo(artifactID))
        XCTAssertFalse(store.isGone(artifactID))

        // Once the artifact HAS been seen in an inventory snapshot and is later removed, its cache is evicted
        // (while `isGone` still waits for explicit host `.gone`).
        snapshot = [RemoteArtifactItem(id: artifactID, number: 10, title: "Fresh a10", kind: "design", version: 3, by: "t3", chat: UUID(), changed: Date(), picture: 0)]
        store.handleProjectChangedForTests(project)
        snapshot = []
        store.handleProjectChangedForTests(project)
        XCTAssertNil(store.remoteInfo(artifactID))
        XCTAssertFalse(store.isGone(artifactID))
    }

    func testThumbnailFetchPublishingGoneUpdatesCardRowAndEvictionRevalidates() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        let id = UUID()
        var currentItems = [RemoteArtifactItem(id: id, number: 10, title: "Board", kind: "design", version: 1, by: "t3", chat: UUID(), changed: Date(), picture: 5)]
        var fetchCalls = 0
        store.itemsOverride = { [project] target in target == project ? currentItems : [] }
        store.fetchOverride = { ask, _ in
            guard ask.artifact == id, ask.part == nil else { return RemoteArtifact(.missing) }
            fetchCalls += 1
            return RemoteArtifact(.gone)
        }

        var wire = RemoteEntry(id: 10, kind: "card", text: "Artifact")
        wire.card = #"{"id":"\#(UUID().uuidString)","kind":{"artifact":{"_0":{"artifact":"\#(id.uuidString)","by":"t3","handle":"a10","isFromThread":false,"isStorageFull":false,"kind":"design","note":"","state":"saved","title":"Board","version":1}}}}"#
        let row = ArtifactCardRow(entry: RemoteIn.entry(wire))
        let deleted = expectation(forNotification: RemoteArtifactStore.changed, object: store) { note in
            (note.userInfo?["artifact"] as? UUID) == id && store.isGone(id)
        }
        row.remoteProjectOverride = project
        row.remoteStoreOverride = store
        await fulfillment(of: [deleted], timeout: 3)
        XCTAssertEqual(row.look, "deleted")
        XCTAssertEqual(fetchCalls, 1)

        // Reuse row for a brand-new artifact without metadata: old title must not bleed through, and two rows
        // scheduled for the same missing artifact must deduplicate to a single fetch.
        let id2 = UUID()
        currentItems = []
        fetchCalls = 0
        store.fetchOverride = { ask, _ in
            guard ask.artifact == id2, ask.part == nil else { return RemoteArtifact(.missing) }
            fetchCalls += 1
            var reply = RemoteArtifact(.here)
            reply.title = "Fresh Board"
            reply.kind = "design"
            reply.version = 1
            reply.file = ArtifactDesign.file
            reply.view = ArtifactRules.viewFile
            return reply
        }
        var wire2 = RemoteEntry(id: 11, kind: "card", text: "Artifact")
        wire2.card = #"{"id":"\#(UUID().uuidString)","kind":{"artifact":{"_0":{"artifact":"\#(id2.uuidString)","by":"t3","handle":"a11","isFromThread":false,"isStorageFull":false,"kind":"design","note":"","state":"saved","title":"Second Card","version":1}}}}"#
        let entry2 = RemoteIn.entry(wire2)
        let loaded = expectation(forNotification: RemoteArtifactStore.changed, object: store) { note in
            (note.userInfo?["artifact"] as? UUID) == id2 && store.remoteInfo(id2)?.title == "Fresh Board"
        }
        let row2 = ArtifactCardRow(entry: entry2)
        row.update(entry2)
        row2.remoteProjectOverride = project
        row2.remoteStoreOverride = store
        await fulfillment(of: [loaded], timeout: 3)
        XCTAssertEqual(fetchCalls, 1, "concurrently scheduled rows must deduplicate via store.isInfoInFlight")
        XCTAssertEqual(row.look, "saved")
        XCTAssertTrue(row.texts.contains("Fresh Board"))
        XCTAssertFalse(row.texts.joined(separator: " ").contains("Board was deleted"))

        // After appearing in inventory and being evicted, the row automatically revalidates without waiting for another event.
        currentItems = [RemoteArtifactItem(id: id2, number: 11, title: "Fresh Board", kind: "design", version: 1, by: "t3", chat: UUID(), changed: Date(), picture: 0)]
        store.handleProjectChangedForTests(project)
        currentItems = []
        let revalidated = expectation(forNotification: RemoteArtifactStore.changed, object: store) { note in
            (note.userInfo?["artifact"] as? UUID) == id2 && store.remoteInfo(id2)?.title == "Fresh Board"
        }
        store.handleProjectChangedForTests(project)
        XCTAssertNil(store.remoteInfo(id2), "evicted immediately when removed from inventory after prior presence")
        await fulfillment(of: [revalidated], timeout: 3)
        XCTAssertEqual(fetchCalls, 2)
    }

    func testInventoryRemovalDuringInFlightFetchEvictsAndDropsLateHereReply() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        let id = UUID()
        var snapshot = [RemoteArtifactItem(id: id, number: 12, title: "Tracked", kind: "design", version: 1, by: "t3", chat: UUID(), changed: Date(), picture: 0)]
        var pending: CheckedContinuation<RemoteArtifact, Never>?
        store.itemsOverride = { [project] target in target == project ? snapshot : [] }
        store.fetchOverride = { _, _ in
            await withCheckedContinuation { continuation in pending = continuation }
        }

        // Seed prior inventory presence.
        store.handleProjectChangedForTests(project)

        // Start an in-flight fetch (marks `places[id] = project`).
        let inFlight = Task { await store.fetchInfo(id, in: project, force: true) }
        let started = await waitUntil(timeout: 2) { pending != nil }
        guard started else { return XCTFail("Timed out waiting for in-flight fetch") }
        XCTAssertTrue(store.isInfoInFlight(id))

        // Inventory removal arrives while fetch is still in flight: evicts immediately & bumps generation.
        snapshot = []
        store.handleProjectChangedForTests(project)
        XCTAssertFalse(store.isInfoInFlight(id))
        XCTAssertNil(store.remoteInfo(id))

        // Late `.here` response arrives after removal -> must be dropped, never resurrecting stale metadata.
        var late = RemoteArtifact(.here)
        late.title = "Stale Tracked"
        late.kind = "design"
        late.version = 1
        pending?.resume(returning: late)
        let result = await inFlight.value
        XCTAssertNil(result)
        XCTAssertNil(store.remoteInfo(id), "late .here reply after authoritative inventory removal must be dropped")
        XCTAssertFalse(store.isGone(id), "inventory removal alone does not mark .gone without explicit host confirmation")
    }

    func testInitialSnapshotRemovalDuringInFlightMetadataFetchEvictsAndDropsLateReply() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        let id = UUID()
        // Inventory already contains `id` with NO prior `handleProjectChanged` notification.
        var snapshot = [RemoteArtifactItem(id: id, number: 13, title: "Initial", kind: "design", version: 1, by: "t3", chat: UUID(), changed: Date(), picture: 0)]
        var pending: CheckedContinuation<RemoteArtifact, Never>?
        store.itemsOverride = { [project] target in target == project ? snapshot : [] }
        store.fetchOverride = { _, _ in
            await withCheckedContinuation { continuation in pending = continuation }
        }

        let inFlight = Task { await store.fetchInfo(id, in: project, force: true) }
        let started = await waitUntil(timeout: 2) { pending != nil }
        guard started else { return XCTFail("Timed out waiting for in-flight fetch") }

        // The very first project notification removes `id`.
        snapshot = []
        store.handleProjectChangedForTests(project)
        XCTAssertFalse(store.isInfoInFlight(id))

        var late = RemoteArtifact(.here)
        late.title = "Stale Initial"
        late.kind = "design"
        late.version = 1
        pending?.resume(returning: late)
        let result = await inFlight.value
        XCTAssertNil(result)
        XCTAssertNil(store.remoteInfo(id), "initial-snapshot removal during fetch must drop late .here reply")
    }

    func testThumbnailCacheEvictsOnZeroOrChangedStampAndRejectsStaleFetch() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        let red = makePNG(color: .systemRed)
        let blue = makePNG(color: .systemBlue)
        let chatID = UUID()
        var currentItems = [
            RemoteArtifactItem(id: artifactID, number: 13, title: "Design", kind: "design", version: 1,
                               by: "coordinator", chat: chatID, changed: Date(), picture: 7),
        ]
        store.itemsOverride = { [project] id in id == project ? currentItems : [] }
        var fetchCalls = 0
        var pendingThumb: CheckedContinuation<RemoteArtifact, Never>?
        var nextPicture: Data? = red
        var holdFetch = false

        store.fetchOverride = { [artifactID] ask, _ in
            guard ask.artifact == artifactID, ask.part == nil else { return RemoteArtifact(.missing) }
            fetchCalls += 1
            if holdFetch {
                return await withCheckedContinuation { pendingThumb = $0 }
            }
            var reply = RemoteArtifact(.here)
            reply.title = "Design"
            reply.kind = "design"
            reply.version = currentItems.first?.version ?? 1
            reply.picture = nextPicture
            return reply
        }

        // Load v1 thumbnail for stamp 7.
        let loadedV1 = expectation(forNotification: RemoteArtifactStore.thumbnailsChanged, object: store)
        XCTAssertNil(store.picture(for: artifactID, in: project))
        await fulfillment(of: [loadedV1], timeout: 3)
        XCTAssertEqual(store.thumbnailData(for: artifactID), red)
        XCTAssertNotNil(store.picture(for: artifactID, in: project))
        XCTAssertEqual(fetchCalls, 1)

        // Host clears thumbnail (picture == 0): cached v1 image is evicted immediately and shelf exposes 0.
        currentItems[0].version = 2
        currentItems[0].picture = 0
        XCTAssertEqual(store.shelfModel(for: project).items.first?.thumbnail, 0)
        XCTAssertNil(store.picture(for: artifactID, in: project))
        XCTAssertNil(store.thumbnailData(for: artifactID))
        XCTAssertEqual(fetchCalls, 1, "picture == 0 must not trigger a thumbnail fetch")

        // Stamp changes directly from 7 to 99: stale v1 is evicted immediately and v2 is fetched.
        store.setThumbnail(red, for: artifactID, stamp: 7)
        currentItems[0].picture = 99
        nextPicture = blue
        let loadedV2 = expectation(forNotification: RemoteArtifactStore.thumbnailsChanged, object: store)
        XCTAssertNil(store.picture(for: artifactID, in: project), "stale stamp 7 image must never show for stamp 99")
        await fulfillment(of: [loadedV2], timeout: 3)
        XCTAssertEqual(store.thumbnailData(for: artifactID), blue)

        // Stamp changes while fetch is in flight: stale bytes must not be cached under the newer stamp.
        holdFetch = true
        currentItems[0].picture = 123
        XCTAssertNil(store.picture(for: artifactID, in: project))
        let waitedHold = await waitUntil(timeout: 2) { pendingThumb != nil }
        XCTAssertTrue(waitedHold)
        currentItems[0].picture = 0
        var lateReply = RemoteArtifact(.here)
        lateReply.title = "Design"
        lateReply.kind = "design"
        lateReply.version = 2
        lateReply.picture = red
        let resumedLate = pendingThumb
        pendingThumb = nil
        resumedLate?.resume(returning: lateReply)
        let drainedLate = await waitUntil(timeout: 2) { !store.isThumbnailInFlight(self.artifactID) }
        XCTAssertTrue(drainedLate)
        XCTAssertNil(store.thumbnailData(for: artifactID), "late reply must not populate cache when stamp reset to 0")

        // Non-zero stamp returning picture == nil stops spinning on repeated redraws until stamp changes.
        holdFetch = false
        nextPicture = nil
        currentItems[0].picture = 55
        let beforeNilFetch = fetchCalls
        XCTAssertNil(store.picture(for: artifactID, in: project))
        let fetchedNil = await waitUntil(timeout: 2) { fetchCalls == beforeNilFetch + 1 && !store.isThumbnailInFlight(self.artifactID) }
        XCTAssertTrue(fetchedNil)
        store.handleProjectChangedForTests(self.project) // same stamp 55 should remain suppressed
        XCTAssertNil(store.picture(for: artifactID, in: project))
        XCTAssertEqual(fetchCalls, beforeNilFetch + 1, "same stamp returning nil must not spin-fetch on every redraw")
    }

    func testThumbnailStampChangeRetiresHeldRequestAndGuardsOverlaps() async throws {
        let store = RemoteArtifactStore(machine: machine, machineName: "Mac mini")
        let red = makePNG(color: .systemRed)
        let blue = makePNG(color: .systemBlue)
        let chatID = UUID()
        var currentItems = [
            RemoteArtifactItem(id: artifactID, number: 14, title: "Design", kind: "design", version: 1,
                               by: "t3", chat: chatID, changed: Date(), picture: 10),
        ]
        store.itemsOverride = { [project] id in id == project ? currentItems : [] }
        var pending: [CheckedContinuation<RemoteArtifact, Never>?] = []
        store.fetchOverride = { _, _ in
            await withCheckedContinuation { pending.append($0) }
        }

        // 1. Hold request A (stamp 10), update inventory to B (stamp 20) with NO later host event.
        //    B must be fetched automatically and late A must be ignored.
        XCTAssertNil(store.picture(for: artifactID, in: project))
        let startedA = await waitUntil(timeout: 2) { pending.count == 1 }
        XCTAssertTrue(startedA)

        currentItems[0].version = 2
        currentItems[0].picture = 20
        store.handleProjectChangedForTests(project)
        let startedB = await waitUntil(timeout: 2) { pending.count == 2 }
        XCTAssertTrue(startedB, "changing stamp A->B while A is held must retire A and fetch B immediately")

        var replyB = RemoteArtifact(.here)
        replyB.title = "Design v2"
        replyB.kind = "design"
        replyB.version = 2
        replyB.picture = blue
        let loadedB = expectation(forNotification: RemoteArtifactStore.thumbnailsChanged, object: store)
        pending[1]?.resume(returning: replyB)
        pending[1] = nil
        await fulfillment(of: [loadedB], timeout: 3)
        XCTAssertEqual(store.thumbnailData(for: artifactID), blue)
        XCTAssertEqual(store.remoteInfo(artifactID)?.title, "Design v2")

        var replyA = RemoteArtifact(.here)
        replyA.title = "Stale Design v1"
        replyA.kind = "design"
        replyA.version = 1
        replyA.picture = red
        pending[0]?.resume(returning: replyA)
        pending[0] = nil
        let settled = await waitUntil(timeout: 2) { !store.isInfoInFlight(self.artifactID) && !store.isThumbnailInFlight(self.artifactID) }
        XCTAssertTrue(settled)
        XCTAssertEqual(store.thumbnailData(for: artifactID), blue, "late A must not evict B")
        XCTAssertEqual(store.remoteInfo(artifactID)?.title, "Design v2", "late A must not overwrite B metadata")

        // 2. Overlapping fetchInfo(stamp 20) and picture(stamp 30): B finishes first, late A finishes second.
        let infoA = Task { await store.fetchInfo(artifactID, in: project, force: true) }
        let startedInfoA = await waitUntil(timeout: 2) { pending.count == 3 }
        XCTAssertTrue(startedInfoA)

        currentItems[0].version = 3
        currentItems[0].picture = 30
        XCTAssertNil(store.picture(for: artifactID, in: project))
        let startedPicB = await waitUntil(timeout: 2) { pending.count == 4 }
        XCTAssertTrue(startedPicB)

        var reply30 = RemoteArtifact(.here)
        reply30.title = "Design v3"
        reply30.kind = "design"
        reply30.version = 3
        reply30.picture = red
        let loaded30 = expectation(forNotification: RemoteArtifactStore.thumbnailsChanged, object: store)
        pending[3]?.resume(returning: reply30)
        pending[3] = nil
        await fulfillment(of: [loaded30], timeout: 3)

        pending[2]?.resume(returning: replyB)
        pending[2] = nil
        let infoAResult = await infoA.value
        XCTAssertNil(infoAResult, "superseded fetchInfo must return nil")
        XCTAssertEqual(store.thumbnailData(for: artifactID), red)
        XCTAssertEqual(store.remoteInfo(artifactID)?.title, "Design v3")

        // 3. Request started with no inventory entry finishes after stamp 77 appears: neither bytes nor metadata may be installed.
        let noEntryID = UUID()
        var dynamicItems: [RemoteArtifactItem] = []
        store.itemsOverride = { [project] id in id == project ? dynamicItems : [] }
        let unknownFetch = Task { await store.fetchInfo(noEntryID, in: project, force: true) }
        let startedUnknown = await waitUntil(timeout: 2) { pending.count == 5 }
        XCTAssertTrue(startedUnknown)
        dynamicItems = [RemoteArtifactItem(id: noEntryID, number: 15, title: "Late Entry", kind: "design", version: 1, by: "t3", chat: chatID, changed: Date(), picture: 77)]
        var unknownReply = RemoteArtifact(.here)
        unknownReply.title = "Late Entry"
        unknownReply.kind = "design"
        unknownReply.version = 1
        unknownReply.picture = blue
        pending[4]?.resume(returning: unknownReply)
        pending[4] = nil
        let unknownResult = await unknownFetch.value
        XCTAssertNil(unknownResult, "no-entry reply superseded by a newly known stamp must return nil")
        XCTAssertNil(store.remoteInfo(noEntryID), "no-entry reply must not install stale metadata after a stamp appears")
        XCTAssertNil(store.thumbnailData(for: noEntryID), "bytes fetched with no inventory entry must not bind to a newly known stamp")

        // 4. Same-stamp overlap: a lazy thumbnail fetch returning .later must NOT cancel a valid same-stamp fetchInfo.
        let sameID = UUID()
        dynamicItems = [RemoteArtifactItem(id: sameID, number: 17, title: "Same Stamp", kind: "design", version: 1, by: "t3", chat: chatID, changed: Date(), picture: 42)]
        let sameInfo = Task { await store.fetchInfo(sameID, in: project, force: true) }
        let startedSameInfo = await waitUntil(timeout: 2) { pending.count == 6 }
        XCTAssertTrue(startedSameInfo)
        XCTAssertNil(store.picture(for: sameID, in: project))
        let startedSameThumb = await waitUntil(timeout: 2) { pending.count == 7 }
        XCTAssertTrue(startedSameThumb)
        pending[6]?.resume(returning: RemoteArtifact(.later))
        pending[6] = nil
        var sameReply = RemoteArtifact(.here)
        sameReply.title = "Same Stamp Loaded"
        sameReply.kind = "design"
        sameReply.version = 1
        sameReply.picture = blue
        pending[5]?.resume(returning: sameReply)
        pending[5] = nil
        let sameInfoResult = await sameInfo.value
        XCTAssertEqual(sameInfoResult?.title, "Same Stamp Loaded", "same-stamp thumbnail fetch must not cancel a valid metadata refresh")
        XCTAssertEqual(store.remoteInfo(sameID)?.title, "Same Stamp Loaded")
        XCTAssertEqual(store.thumbnailData(for: sameID), blue)

        // 5. Undecodable non-nil bytes suppress repeat fetches for the same stamp.
        let badID = UUID()
        dynamicItems = [RemoteArtifactItem(id: badID, number: 16, title: "Bad PNG", kind: "design", version: 1, by: "t3", chat: chatID, changed: Date(), picture: 88)]
        var badCalls = 0
        store.fetchOverride = { _, _ in
            badCalls += 1
            var reply = RemoteArtifact(.here)
            reply.title = "Bad PNG"
            reply.kind = "design"
            reply.version = 1
            reply.picture = Data("not-a-valid-png".utf8)
            return reply
        }
        XCTAssertNil(store.picture(for: badID, in: project))
        let badFetched = await waitUntil(timeout: 2) { badCalls == 1 && !store.isThumbnailInFlight(badID) }
        XCTAssertTrue(badFetched)
        XCTAssertNil(store.picture(for: badID, in: project))
        XCTAssertEqual(badCalls, 1, "undecodable non-nil bytes must suppress repeat fetches for the same stamp")
    }
}
