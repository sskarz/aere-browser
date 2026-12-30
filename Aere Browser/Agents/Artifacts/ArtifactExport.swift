//
//  ArtifactExport.swift
//  Aere Browser
//
//  (Agent experience PR C) Share ▾ in the artifact viewer: Copy, Save as… (what the kind allows) and Show in Finder.
//  Files are read from the stored version; a PDF or picture is made from the sandboxed view showing it. The save panel is
//  the engine's (`presentSavePanel`), so tests answer it and never see one.
//

import AppKit
import UniformTypeIdentifiers
import WebKit

@MainActor
enum ArtifactExport {
    enum Format: String, CaseIterable {
        /// The version's own file(s), in the artifact's own format.
        case html, folder, markdown, mermaid, svg, image, zip
        /// Made from the view.
        case pdf, png
        /// A design's: a picture of each.
        case frames
        /// Slides'.
        case powerPoint

        var title: String {
            switch self {
            case .html: "HTML"
            case .folder: "HTML Folder"
            case .markdown: "Markdown"
            case .mermaid: "Mermaid"
            case .svg: "SVG"
            case .image: "Original Image"
            case .pdf: "PDF"
            case .png: "PNG"
            case .zip: "ZIP"
            case .frames: "PNG, All Frames"
            case .powerPoint: "PowerPoint"
            }
        }

        func title(_ kind: ArtifactKind) -> String { self == .frames && kind == .slides ? "PNG, All Slides" : title }

        var needsView: Bool { self == .pdf || self == .png }
    }

    /// Where "Show in Finder" went (tests; nothing opens under them).
    private(set) static var lastRevealed: URL?

    private static var isTesting: Bool { AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting }

    static func formats(_ artifact: AereArtifact, version: AereArtifactVersion, fileCount: Int) -> [Format] {
        let ext = (version.entry as NSString).pathExtension.lowercased()
        switch artifact.kind {
        case .slides: return [.powerPoint, .pdf, .png, .frames, .folder, .zip]
        case .design: return [.png, .frames, .pdf, .folder, .zip]
        case .page: return [fileCount > 1 ? .folder : .html, .pdf, .png]
        case .doc: return [fileCount > 1 ? .folder : .markdown, .pdf, .png]
        case .diagram: return [ext == "svg" ? .svg : .mermaid, .pdf, .png]
        case .image: return ext == "png" ? [.png] : [.image, .png]
        }
    }

    static func fileExtension(_ format: Format, entry: String) -> String {
        switch format {
        case .html: "html"
        case .markdown: "md"
        case .folder, .frames: ""
        case .zip: "zip"
        case .powerPoint: "pptx"
        case .mermaid, .svg, .image: (entry as NSString).pathExtension.lowercased()
        case .pdf: "pdf"
        case .png: "png"
        }
    }

    // MARK: Copy

    /// What Copy puts on the clipboard, for the menu ("Copy Markdown").
    static func copyTitle(_ artifact: AereArtifact, entry: String) -> String {
        switch artifact.kind {
        case .page: "Copy HTML"
        case .design, .slides: "Copy Picture"
        case .doc: "Copy Markdown"
        case .diagram: entry.lowercased().hasSuffix(".svg") ? "Copy SVG" : "Copy Mermaid"
        case .image: "Copy Image"
        }
    }

    /// Copies the version's text (an image: the picture), read off the main thread. Returns whether there was something
    /// to copy; if the person copied something else meanwhile, theirs stays.
    @discardableResult
    static func copy(_ artifact: AereArtifact, version: AereArtifactVersion, frame: String? = nil) async -> Bool {
        let board = URLCopier.pasteboard
        let before = board.changeCount
        if artifact.kind.isDesign {
            guard let png = try? await ArtifactDesignExport.picture(artifact, version, of: frame) else { return false }
            guard board.changeCount == before else { return true }
            board.clearContents()
            return board.setData(png, forType: .png)
        }
        let (id, number, entry, storage) = (artifact.id, version.version, version.entry, AereArtifacts.storage)
        let isImage = artifact.kind == .image
        let read = await Task.detached(priority: .userInitiated) { () -> (text: String?, tiff: Data?) in
            guard let data = ArtifactFiles.data(id, version: number, file: entry, storage: storage) else { return (nil, nil) }
            return isImage ? (nil, NSBitmapImageRep(data: data)?.tiffRepresentation) : (String(data: data, encoding: .utf8), nil)
        }.value
        guard read.text != nil || read.tiff != nil else { return false }
        guard board.changeCount == before else { return true }
        board.clearContents()
        if let text = read.text { return board.setString(text, forType: .string) }
        return board.setData(read.tiff, forType: .tiff)
    }

    // MARK: Show in Finder

    static func reveal(_ artifact: AereArtifact, version: AereArtifactVersion) {
        let url = ArtifactFiles.folder(artifact.id, version: version.version, storage: AereArtifacts.storage)
            .appendingPathComponent(version.entry)
        lastRevealed = url
        if !isTesting { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    // MARK: Save as…

    enum Outcome: Equatable {
        case saved(URL)
        case cancelled
        case failed(String)
    }

    /// Asks where, then writes. `webView`: the view showing that version (needed for a PDF or PNG of it).
    /// `frame`: the one a design's picture is of.
    static func save(_ artifact: AereArtifact, version: AereArtifactVersion, as format: Format, frame: (file: String, name: String)? = nil, webView: WKWebView?,
                     window: NSWindow?, done: @escaping (Outcome) -> Void) {
        let ext = fileExtension(format, entry: version.entry)
        let name: String
        if ext.isEmpty {
            name = DownloadCenter.sanitizedFilename(artifact.title)
        } else {
            let title = format == .png ? frame.map { "\(artifact.title) \($0.name)" } ?? artifact.title : artifact.title
            name = PageOutput.suggestedFilename(title: title, url: nil, pathExtension: ext)
        }
        let types = ext.isEmpty ? [] : [UTType(filenameExtension: ext)].compactMap { $0 }
        let request = SavePanelRequest(purpose: .artifact, suggestedFilename: name, allowedContentTypes: types, directory: nil,
                                       title: "Save as \(format.title(artifact.kind))")
        AereAppController.shared.engine.presentSavePanel(request, for: window) { url in
            guard let url else { return done(.cancelled) }
            Task { @MainActor in
                do {
                    try await write(artifact, version: version, as: format, frame: frame?.file, webView: webView, to: url)
                    done(.saved(url))
                } catch let refusal as ArtifactRefusal {
                    done(.failed(refusal.text))
                } catch {
                    done(.failed(error.localizedDescription))
                }
            }
        }
    }

    static func write(_ artifact: AereArtifact, version: AereArtifactVersion, as format: Format, frame: String? = nil, webView: WKWebView?,
                      to url: URL) async throws {
        if artifact.kind.isDesign { return try await ArtifactDesignExport.write(artifact, version, as: format, frame: frame, to: url) }
        let storage = AereArtifacts.storage
        let id = artifact.id, number = version.version, entry = version.entry
        if format == .folder {
            return try await Task.detached(priority: .userInitiated) {
                try writeFolder(ArtifactFiles.payload(of: id, version: number, entry: entry, storage: storage), to: url)
            }.value
        }
        let data: Data
        if format == .pdf || (format == .png && artifact.kind != .image) {
            guard let webView else { throw ArtifactRefusal("Wait until the artifact shows, then try again.") }
            let pdf = try await inLight(webView, artifact.kind) { try await WebKitTab.createPDF(webView, rect: nil) }
            data = format == .pdf ? pdf : try await Task.detached(priority: .userInitiated) { try picture(ofPDF: pdf) }.value
        } else {
            // Off the main thread: the file can be 20 MB, on a slow disk.
            let read = await Task.detached(priority: .userInitiated) { ArtifactFiles.data(id, version: number, file: entry, storage: storage) }.value
            guard let file = read else { throw ArtifactRefusal("That version’s file is missing.") }
            if format == .png, !entry.lowercased().hasSuffix(".png") {
                let png = await Task.detached(priority: .userInitiated) { NSBitmapImageRep(data: file)?.representation(using: .png, properties: [:]) }.value
                guard let png else { throw ArtifactRefusal("The image couldn’t be read.") }
                data = png
            } else {
                data = file
            }
        }
        try await Task.detached(priority: .userInitiated) { try data.write(to: url, options: .atomic) }.value
    }

    /// (Play-test) A doc or diagram goes on paper in ink on white: the view is light while `body` runs. A page stays as
    /// the person sees it.
    private static func inLight<T>(_ webView: WKWebView, _ kind: ArtifactKind, _ body: () async throws -> T) async throws -> T {
        // (What is marked in a doc has a bar over it.)
        if kind == .doc { _ = try? await webView.callAsyncJavaScript("window.aereCanvas?.dropPick(); await new Promise((done) => setTimeout(done, 80))", contentWorld: .page) }
        let isDark = webView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        guard isDark, kind == .doc || kind == .diagram else { return try await body() }
        let before = webView.appearance
        _ = try? await webView.evaluateJavaScript("delete document.documentElement.dataset.aereReady", in: nil, contentWorld: ArtifactPageWatcher.world)
        webView.appearance = NSAppearance(named: .aqua)
        defer { webView.appearance = before }
        // Its Mermaid drawings are made again for the new colors; 3 s at most.
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(50))
            let ready = try? await webView.evaluateJavaScript("document.documentElement.dataset.aereReady ?? ''", in: nil, contentWorld: ArtifactPageWatcher.world)
            if ready as? String == "1" { break }
        }
        return try await body()
    }

    /// Writes the files beside `url` first, then moves them into place. (Security) Never over something already there,
    /// even when the panel asked about replacing it: the suggested name is the artifact's title, which an agent picks, and
    /// replacing a folder deletes it for good.
    nonisolated static func writeFolder(_ payload: ArtifactPayload, to url: URL) throws {
        let fm = FileManager.default
        try refuseExisting(url)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: temporary) }
        for (path, data) in payload.files where ArtifactFiles.isSafeRelative(path) {
            let file = temporary.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        try refuseExisting(url)
        // (A move never replaces: something that appeared there meanwhile stays.)
        try fm.moveItem(at: temporary, to: url)
    }

    private nonisolated static func refuseExisting(_ url: URL) throws {
        var isFolder: ObjCBool = false
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path, isDirectory: &isFolder) || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil else { return }
        throw ArtifactRefusal(isFolder.boolValue
            ? "There’s already a folder named “\(url.lastPathComponent)” there, and Aere won’t replace it. Pick another name."
            : "There’s already something named “\(url.lastPathComponent)” there, and Aere won’t replace it. Pick another name.")
    }

    /// WebKit's one tall PDF page as a 2x PNG (a very long page is scaled down to 16,000 pixels).
    nonisolated static func picture(ofPDF pdf: Data) throws -> Data {
        guard let provider = CGDataProvider(data: pdf as CFData), let document = CGPDFDocument(provider), let page = document.page(at: 1) else {
            throw ArtifactRefusal("The picture couldn’t be made.")
        }
        let box = page.getBoxRect(.mediaBox)
        let scale = min(2, 16_000 / max(box.width, box.height, 1))
        let width = Int((box.width * scale).rounded(.up)), height = Int((box.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ArtifactRefusal("The picture couldn’t be made.")
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.drawPDFPage(page)
        guard let image = ctx.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ArtifactRefusal("The picture couldn’t be made.")
        }
        return png
    }
}
