//
//  ArtifactDesignExport.swift
//  Aere Browser
//
//  A design as files for others (docs/features/designs.md): a picture of a frame or of each, one PDF with a page for each, and the pages
//  themselves with the dials as they stand. Drawn anew where nobody sees it (`ArtifactDrawing`), so the canvas's own marks are never in it.
//

import AereAgentKit
import AppKit
import PDFKit

@MainActor
enum ArtifactDesignExport {
    private static func read(_ id: UUID, _ version: Int) async throws -> ArtifactPayload {
        let storage = AereArtifacts.storage
        return try await Task.detached(priority: .userInitiated) { try ArtifactFiles.payload(of: id, version: version, entry: ArtifactDesign.file, storage: storage) }.value
    }

    /// `file` (one that isn't there: the first).
    static func picture(_ artifact: AereArtifact, _ version: AereArtifactVersion, of file: String?) async throws -> Data {
        let design = ArtifactDesign(reading: try await read(artifact.id, version.version).files[ArtifactDesign.file])
        guard let frame = design.frames.first(where: { $0.file == file }) ?? design.frames.first else { throw ArtifactRefusal("There is nothing on it yet.") }
        return try await draw(artifact, version, frame.file, design) { try await $0.png() }
    }

    private static func draw<T>(_ artifact: AereArtifact, _ version: AereArtifactVersion, _ file: String, _ design: ArtifactDesign,
                                _ body: (ArtifactDrawing) async throws -> T) async throws -> T {
        let drawing = ArtifactDrawing(artifact, version, file: file, design: design)
        defer { drawing.end() }
        try await drawing.stand()
        return try await body(drawing)
    }

    static func write(_ artifact: AereArtifact, _ version: AereArtifactVersion, as format: ArtifactExport.Format, frame file: String?, to url: URL) async throws {
        switch format {
        case .png:
            let png = try await picture(artifact, version, of: file)
            try await Task.detached(priority: .userInitiated) { try png.write(to: url, options: .atomic) }.value
        case .pdf:
            let payload = try await read(artifact.id, version.version)
            let design = ArtifactDesign(reading: payload.files[ArtifactDesign.file])
            let whole = PDFDocument()
            for frame in design.frames where payload.files[frame.file] != nil {
                let pdf = try await draw(artifact, version, frame.file, design) { try await $0.pdf() }
                guard let page = PDFDocument(data: pdf)?.page(at: 0) else { continue }
                whole.insert(page, at: whole.pageCount)
            }
            guard whole.pageCount > 0, let data = whole.dataRepresentation() else { throw ArtifactRefusal("There is nothing on it yet.") }
            try await Task.detached(priority: .userInitiated) { try data.write(to: url, options: .atomic) }.value
        case .frames:
            let payload = try await read(artifact.id, version.version)
            let design = ArtifactDesign(reading: payload.files[ArtifactDesign.file])
            var pictures: [String: Data] = [:]
            for frame in design.frames where payload.files[frame.file] != nil {
                let name = DownloadCenter.sanitizedFilename(frame.name)
                var free = name, number = 2
                while pictures["\(free).png"] != nil { (free, number) = ("\(name) \(number)", number + 1) }
                pictures["\(free).png"] = try await draw(artifact, version, frame.file, design) { try await $0.png() }
            }
            guard !pictures.isEmpty else { throw ArtifactRefusal("There is nothing on it yet.") }
            let made = ArtifactPayload(files: pictures, entry: "")
            try await Task.detached(priority: .userInitiated) { try ArtifactExport.writeFolder(made, to: url) }.value
        case .powerPoint:
            let payload = try await read(artifact.id, version.version)
            let design = ArtifactDesign(reading: payload.files[ArtifactDesign.file])
            var slides: [SlidesFile.Slide] = []
            for frame in design.frames where payload.files[frame.file] != nil {
                slides.append(try await draw(artifact, version, frame.file, design) { drawing in
                    // (First the words, which are then gone from the picture.)
                    let words = try await drawing.takeWords()
                    return SlidesFile.Slide(name: frame.name, picture: try await drawing.png(), words: words)
                })
            }
            guard !slides.isEmpty else { throw ArtifactRefusal("There are no slides yet.") }
            let (all, title) = (slides, artifact.title)
            try await Task.detached(priority: .userInitiated) { try SlidesFile.powerPoint(all, title: title, made: Date()).write(to: url, options: .atomic) }.value
        case .zip:
            let pages = try await pages(artifact, version)
            let name = DownloadCenter.sanitizedFilename(artifact.title)
            try await Task.detached(priority: .userInitiated) { try zip(pages, named: name, to: url) }.value
        default:
            let pages = try await pages(artifact, version)
            try await Task.detached(priority: .userInitiated) { try ArtifactExport.writeFolder(pages, to: url) }.value
        }
    }

    /// The pages with the dials as they stand, and what they show; design.json is only Aere's.
    private static func pages(_ artifact: AereArtifact, _ version: AereArtifactVersion) async throws -> ArtifactPayload {
        var payload = try await read(artifact.id, version.version)
        let design = ArtifactDesign(reading: payload.files.removeValue(forKey: ArtifactDesign.file))
        for (file, data) in payload.files where ArtifactDesign.isFile(file) { payload.files[file] = ArtifactSchemeHandler.inserting(design.dialledHTML, in: data) }
        return payload
    }

    /// (Beside `url` first, then into place. A folder read "for uploading" comes as a zip.)
    private nonisolated static func zip(_ payload: ArtifactPayload, named name: String, to url: URL) throws {
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temporary) }
        let folder = temporary.appendingPathComponent(name, isDirectory: true)
        try ArtifactExport.writeFolder(payload, to: folder)
        var problem: NSError?, failed: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &problem) { made in
            do { try Data(contentsOf: made).write(to: url, options: .atomic) } catch { failed = error }
        }
        if let error = problem ?? failed { throw error }
    }
}
