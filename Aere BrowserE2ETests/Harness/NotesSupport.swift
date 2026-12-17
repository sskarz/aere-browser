@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// Fast seeding of a large Library collection (tests-consolidation, notes stream).
///
/// Why this exists: `Workspace.newEasel` / `newNote` re-number and re-save EVERY sibling of the new row (the Today
/// list of its Space), so seeding n rows into one Space writes n²/2 rows to the store and the store's queue drains
/// them at teardown (1,000 Easels + 1,000 Notes: ~2 M row writes, ~31 s of teardown). The Library lists every Space
/// of the profile, so spreading the same items over many Spaces gives the Library exactly the same Easels / Notes
/// to list while each Today list stays short. Captures are written the way `CaptureStore.save` does (picture + JSON
/// sidecar, same names, same record) but without its per-save prune pass, which re-reads the whole folder (n² reads).
@MainActor
extension AereE2ETestCase {
    /// `count` Easels, `count` Notes and `count` captures in `browser`'s profile, `perSpace` Easels / Notes per
    /// Space. Easels are "<easelPrefix> <i>", Notes "Note <i>\nsome body text for <i>", captures "Capture <i>".
    func seedLibraryCollection(count: Int, perSpace: Int = 50, easelPrefix: String, in browser: BrowserWindowController) throws {
        let workspace = browser.workspace
        let home = browser.currentSpace
        var spaces = [home]
        for made in 0..<count {
            if made > 0, made % perSpace == 0 {
                spaces.append(try workspace.createSpace(name: "Seed \(spaces.count)", theme: home.theme, profileID: home.profileID))
            }
            let target = spaces[made / perSpace]
            let easel = workspace.newEasel(in: target)
            try workspace.renameEasel(easel.id, to: "\(easelPrefix) \(made)")
            if let note = workspace.newNote(in: target) {
                workspace.updateNote(note.id, document: NoteDocument.fromPlainText("Note \(made)\nsome body text for \(made)"))
            }
        }

        let captures = try XCTUnwrap(workspace.captures)
        captures.setLimits(maxCount: count + 1_000, maxBytes: 500_000_000)  // the real caps keep 200; this lists 1,000
        captures.drain()
        let pixel = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = pixel.representation(using: .png, properties: [:])!
        let folder = captures.folder(profileID: home.profileID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let start = Date()
        for index in 0..<count {
            let id = UUID()
            // One second apart so "newest first" is a strict order, like real captures.
            let record = CaptureRecord(id: id, profileID: home.profileID, sourceURL: nil, title: "Capture \(index)",
                                       date: start.addingTimeInterval(TimeInterval(index)), pixelWidth: 8, pixelHeight: 8,
                                       kind: .region, byteCount: png.count)
            try png.write(to: captures.fileURL(profileID: home.profileID, id: id))
            try encoder.encode(record).write(to: folder.appendingPathComponent("\(id.uuidString).json"))
        }
    }
}

extension Workspace {
    /// Deletes a note or a Sketchbook with its Undo time over at once.
    func deleteForGood(_ id: UUID) {
        guard let item = items[id], delete(id) != nil else { return }
        deletions.begin(id, kind: item.kind, profileID: item.profileID, in: nil)
        deletions.finish(id)
    }
}

@MainActor
extension Workspace {
    /// Delete on everything put away in the profile, and the time of its Undo over (also of what was deleted before).
    func deleteEverythingPutAway(in profileID: UUID) async {
        for kind in [SidebarItemKind.tab, .note, .easel] {
            let ids = await store?.archivedIDs(profileID: profileID, kind: kind.rawValue) ?? []
            if kind == .tab { deletions.beginTabsPutAway(ids, in: nil) }
            for id in ids {
                deletions.begin(id, kind: kind, profileID: profileID, in: nil)
                deletions.finish(id)
            }
        }
    }
}
