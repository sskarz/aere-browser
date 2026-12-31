//
//  ArtifactFiles.swift
//  Aere Browser
//
//  (Agent experience PR C) An artifact's bytes on disk: `<storage>/Artifacts/<artifact-id>/v<version>/<files>`
//  (folders 0700, files 0600). A version is written to a temporary folder first and renamed into place, so it is either
//  whole or absent; a version's folder is never changed after it is written, only replaced as a whole (a sitting at a design). Everything here runs off the main thread.
//
//  It also checks what an agent hands over: `content` text, or a `path` that must stay inside the calling chat's own
//  folders (symlinks resolved), within the limits in `ArtifactLimits`.
//

import AereAgentKit
import CryptoKit
import Darwin
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

/// What an artifact is (the `kind` argument and column).
nonisolated enum ArtifactKind: String, CaseIterable, Sendable, Codable {
    case page, design, slides, doc, diagram, image

    /// "Page", "Design", "Slides", "Doc", "Diagram", "Image".
    var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// Drawn and changed on the canvas, a page for each frame or slide (`ArtifactDesign`).
    var isDesign: Bool { self == .design || self == .slides }
    /// Opens on the unified pan/zoom canvas: designs, slides, and legacy single-file pages.
    var usesCanvas: Bool { isDesign || self == .page }
    /// The person changes it right where it is shown (`ArtifactCanvas`): a design or page on its canvas, a doc by typing in it.
    var isTypedIn: Bool { usesCanvas || self == .doc }
}

/// (Agent experience PR C) The limits; each refusal names the one it hit.
nonisolated enum ArtifactLimits {
    /// UTF-8 bytes (the tools' schema gives it as a character count, which is never more).
    static let contentCharacters = 2_000_000
    static let versionBytes = 25 * 1_024 * 1_024
    static let filesPerVersion = 200
    static let fileBytes = 20 * 1_024 * 1_024
    static let svgBytes = 2 * 1_024 * 1_024
    static let versionsKept = 50
    static let perProject = 500
    /// Artifacts one chat may make in a minute (a runaway agent; the person's own copies don't count).
    static let createsPerMinute = 20
    static let versionsPerMinute = 10
    /// Saves into the version an agent is at (`AereArtifacts.updateNow`, `into`).
    static let joinsPerMinute = 60
    static let profileBytes: Int64 = 2 * 1_024 * 1_024 * 1_024
    static let titleCharacters = 80
    static let summaryCharacters = 200
    static let noteCharacters = 140
    static let readCharacters = 60_000
    static let imageSide: CGFloat = 2_048
    static let maxEdits = 50
    static let statusCharacters = 100
}

/// Purely factual save-time diagnostics computed statically (<5 ms, no WebKit).
nonisolated struct ArtifactDiagnostics: Equatable, Sendable {
    var droppedKeys: [String] = []
    var overlaps: [ArtifactDesign.FrameOverlap] = []
    var brokenLinks: [String] = []
    var unreferencedHTML: [String] = []
    var missingColorScheme = false
}

/// A slice of text returned by paginated `read_artifact` using 0-based character offsets.
nonisolated struct ArtifactTextSlice: Equatable, Sendable {
    var text: String
    var offset: Int
    var end: Int
    var total: Int
    var isTruncated: Bool { end < total }
    var isComplete: Bool { offset == 0 && end == total }
}

/// The files of one version, ready to write: relative path → bytes.
nonisolated struct ArtifactPayload: Sendable {
    var files: [String: Data]
    /// The kind's entry file ("index.html", "doc.md", "diagram.mmd", "diagram.svg", "image.png").
    var entry: String
    /// A design's pages that nobody gave a width: the agent is told how wide they are.
    var widthless: [String] = []
    /// Save-time factual diagnostics (dropped keys, overlaps, broken links, unreferenced HTML, color-scheme hint).
    var diagnostics = ArtifactDiagnostics()

    var bytes: Int { files.values.reduce(0) { $0 + $1.count } }

    /// sha256 of the files, sorted by path (path, a 0 byte, the bytes): equal hash = the same content.
    var sha256: String {
        var hasher = SHA256()
        for path in files.keys.sorted() {
            hasher.update(data: Data(path.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: files[path] ?? Data())
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated struct ArtifactRefusal: Error, Sendable {
    var text: String
    init(_ text: String) { self.text = text }
}

nonisolated enum ArtifactFiles {
    /// (Tests) The folder artifacts go in, instead of `<storage>/Artifacts`.
    nonisolated(unsafe) static var rootOverride: URL?

    static func root(storage: URL) -> URL {
        rootOverride ?? storage.appendingPathComponent("Artifacts", isDirectory: true)
    }

    static func folder(_ artifactID: UUID, version: Int, storage: URL) -> URL {
        root(storage: storage).appendingPathComponent(artifactID.uuidString.lowercased(), isDirectory: true)
            .appendingPathComponent("v\(version)", isDirectory: true)
    }

    // MARK: Building a payload

    private static let skipped: Set<String> = [".git", "node_modules"]

    /// The payload for `content` text of `kind`.
    static func payload(content: String, kind: ArtifactKind) throws -> ArtifactPayload {
        guard content.utf8.count <= ArtifactLimits.contentCharacters else {  // bytes, as the limit says: "é" is 2
            throw ArtifactRefusal("content is longer than the 2 MB limit; save it to a file and pass path instead.")
        }
        let data = Data(content.utf8)
        switch kind {
        case .page:
            let files = ["index.html": data]
            return ArtifactPayload(files: files, entry: "index.html", diagnostics: htmlDiagnostics(files: files))
        case .design, .slides:
            guard content.drop(while: \.isWhitespace).first == "<" else {
                throw ArtifactRefusal(kind == .slides ? "The content of slides is one slide's HTML page. For several pass path: a folder with a page for each and a design.json."
                    : "A design's content is one frame's HTML page. For several frames pass path: a folder with the pages and a design.json.")
            }
            return try onePage(data, kind: kind)
        case .doc: return ArtifactPayload(files: ["doc.md": data], entry: "doc.md")
        case .diagram:
            if looksLikeSVG(content) {
                guard data.count <= ArtifactLimits.svgBytes else { throw ArtifactRefusal("An SVG diagram can be at most 2 MB.") }
                return ArtifactPayload(files: ["diagram.svg": data], entry: "diagram.svg")
            }
            return ArtifactPayload(files: ["diagram.mmd": data], entry: "diagram.mmd")
        case .image: throw ArtifactRefusal("An image needs path (a PNG, JPEG, WebP or GIF file), not content.")
        }
    }

    static func looksLikeSVG(_ text: String) -> Bool {
        let head = text.prefix(512).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return head.hasPrefix("<svg") || (head.hasPrefix("<?xml") && head.contains("<svg"))
    }

    /// The payload for a file or folder at `path` (absolute, or relative to `base`), which must resolve inside one of
    /// `roots` (symlinks followed). A folder is copied recursively, skipping `.git`, `node_modules` and dot files.
    static func payload(path raw: String, kind: ArtifactKind, base: URL?, roots: [URL]) throws -> ArtifactPayload {
        let expanded = (raw as NSString).expandingTildeInPath
        let given: URL
        if expanded.hasPrefix("/") {
            given = URL(fileURLWithPath: expanded)
        } else if let base {
            given = base.appendingPathComponent(expanded)
        } else {
            throw ArtifactRefusal("path must be absolute (this chat has no working folder).")
        }
        let resolved = given.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedRoots = roots.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        guard resolvedRoots.contains(where: { isInside(resolved, $0) }) else {
            let shown = roots.first.map { " (\($0.path))" } ?? ""
            throw ArtifactRefusal("path is outside your working folder\(shown).")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory) else {
            throw ArtifactRefusal("Nothing at \(raw).")
        }
        if isDirectory.boolValue {
            return try folderPayload(resolved, kind: kind, roots: resolvedRoots)
        }
        return try filePayload(resolved, kind: kind, roots: resolvedRoots)
    }

    static func isInside(_ url: URL, _ root: URL) -> Bool {
        let path = url.path
        let rootPath = root.path.hasSuffix("/") ? String(root.path.dropLast()) : root.path
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }

    private static func regularFileSize(_ url: URL) throws -> Int {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true else { throw ArtifactRefusal("\(url.lastPathComponent) isn't a regular file.") }
        return values.fileSize ?? 0
    }

    /// The bytes of the file at `url` (its links already followed). (Security) The agent's own programs may swap the
    /// file or a folder above it at any moment, so the checks are made on the file that was opened, not on its name: a
    /// regular file (opening never waits for a pipe), inside one of `roots` where it really is, and at most `limit` bytes.
    static func read(_ url: URL, limit: Int, roots: [URL]) throws -> Data {
        let name = url.lastPathComponent
        let file = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else {
            throw ArtifactRefusal(errno == ELOOP ? "\(name) changed while Aere read it. Try again." : "Aere couldn't read \(name): \(String(cString: strerror(errno))).")
        }
        defer { close(file) }
        var facts = stat()
        guard fstat(file, &facts) == 0, facts.st_mode & S_IFMT == S_IFREG else { throw ArtifactRefusal("\(name) isn't a regular file.") }
        // A second name for a file from elsewhere (a hard link) is a regular file inside the folder too.
        guard facts.st_nlink <= 1 else {
            throw ArtifactRefusal("\(name) isn't a plain file: it is a hard link, so it may belong to another folder. Make a copy of it and use that.")
        }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(file, F_GETPATH, &buffer) != -1 else { throw ArtifactRefusal("Aere couldn't read \(name).") }
        let place = URL(fileURLWithPath: String(cString: buffer))
        guard roots.contains(where: { isInside(place, realPlace($0)) }) else { throw ArtifactRefusal("\(name) is outside your working folder.") }
        let tooBig = ArtifactRefusal("\(name) is over the limit for one file (20 MB, SVG 2 MB).")
        guard facts.st_size <= limit else { throw tooBig }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: false)
        var data = Data()
        while data.count <= limit, let more = try handle.read(upToCount: min(1 << 20, limit + 1 - data.count)), !more.isEmpty { data.append(more) }
        guard data.count <= limit else { throw tooBig }  // it grew meanwhile
        return data
    }

    /// `folder` as the system names it ("/private/tmp", which `resolvingSymlinksInPath` calls "/tmp").
    private static func realPlace(_ folder: URL) -> URL {
        guard let real = realpath(folder.path, nil) else { return folder }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real))
    }

    private static func filePayload(_ url: URL, kind: ArtifactKind, roots: [URL]) throws -> ArtifactPayload {
        let size = try regularFileSize(url)
        let ext = url.pathExtension.lowercased()
        let limit = ext == "svg" ? ArtifactLimits.svgBytes : ArtifactLimits.fileBytes
        guard size <= limit else { throw ArtifactRefusal("\(url.lastPathComponent) is over the \(ext == "svg" ? "2" : "20") MB limit for one file.") }
        let data = try read(url, limit: limit, roots: roots)
        switch kind {
        case .page:
            guard ["html", "htm"].contains(ext) else { throw ArtifactRefusal("A page needs an .html file, or a folder with index.html.") }
            let files = ["index.html": data]
            return ArtifactPayload(files: files, entry: "index.html", diagnostics: htmlDiagnostics(files: files))
        case .design, .slides:
            guard ["html", "htm"].contains(ext) else {
                throw ArtifactRefusal(kind == .slides ? "Slides need an .html file (one slide), or a folder with a page for each and a design.json."
                    : "A design needs an .html file (one frame), or a folder with the pages and a design.json.")
            }
            return try onePage(data, kind: kind)
        case .doc:
            guard ["md", "markdown", "txt"].contains(ext) else { throw ArtifactRefusal("A doc needs a Markdown (.md) file, or a folder with doc.md.") }
            return ArtifactPayload(files: ["doc.md": data], entry: "doc.md")
        case .diagram:
            if ext == "svg" { return ArtifactPayload(files: ["diagram.svg": data], entry: "diagram.svg") }
            guard ["mmd", "mermaid"].contains(ext) else { throw ArtifactRefusal("A diagram needs a Mermaid (.mmd) or .svg file.") }
            return ArtifactPayload(files: ["diagram.mmd": data], entry: "diagram.mmd")
        case .image:
            guard let found = imageType(data) else { throw ArtifactRefusal("An image must be a PNG, JPEG, WebP or GIF file.") }
            let name = "image.\(found)"
            return ArtifactPayload(files: [name: data], entry: name)
        }
    }

    /// A design as it is stored: its design.json as the canvas writes it (what can't be drawn left out), every frame with its page. Pages an agent
    /// gave without a design.json are its frames, side by side; slides are in the order of their names (2 before 10). `isSlides` is the artifact's
    /// kind, whatever design.json says. `missing`: a frame may wait for its page (the agent draws them one by one).
    static func settled(design files: [String: Data], isSlides: Bool = false, missing: Bool = false) throws -> ArtifactPayload {
        var files = files
        let droppedKeys = ArtifactDesign.droppedKeys(in: files[ArtifactDesign.file])
        var design = ArtifactDesign(handedOver: files)
        let widthless = isSlides || missing ? [] : ArtifactDesign.widthless(files)
        if design.isSlides != isSlides {
            design.isSlides = isSlides
            design = ArtifactDesign(reading: design.data)
        }
        if files[ArtifactDesign.file] == nil { design.add(pages: files) }
        guard !design.frames.isEmpty else {
            throw ArtifactRefusal(files[ArtifactDesign.file] == nil ? "No page in that folder: \(isSlides ? "slides need one .html file for each slide" : "a design needs one .html file for each frame")."
                : isSlides ? "design.json has no slides Aere can read. It needs {\"frames\": [{\"name\": \"Start\", \"file\": \"start.html\"}]}, in their order."
                : "design.json has no frames Aere can read. It needs {\"frames\": [{\"name\": \"Page\", \"file\": \"page.html\", \"width\": 1280, \"x\": 0, \"y\": 0}]}.")
        }
        if !missing, let gone = design.frames.first(where: { files[$0.file] == nil }) { throw ArtifactRefusal("design.json names \(gone.file), which isn't in the folder.") }
        let referenced = Set(design.frames.map(\.file))
        let unreferencedHTML = files.keys.filter { ArtifactDesign.isFile($0) && !referenced.contains($0) }.sorted()
        files[ArtifactDesign.file] = design.data
        let diag = ArtifactDiagnostics(
            droppedKeys: droppedKeys,
            overlaps: design.overlappingFrames(),
            brokenLinks: brokenLinks(in: files),
            unreferencedHTML: unreferencedHTML,
            missingColorScheme: missingColorScheme(in: files, design: design)
        )
        return ArtifactPayload(files: files, entry: ArtifactDesign.file, widthless: widthless, diagnostics: diag)
    }

    /// Non-throwing save-time diagnostics for an existing design/slide draft (used by exact `based_on` forks).
    static func designDiagnostics(files: [String: Data], isSlides: Bool) -> ArtifactDiagnostics {
        let droppedKeys = ArtifactDesign.droppedKeys(in: files[ArtifactDesign.file])
        var design = ArtifactDesign(handedOver: files)
        if design.isSlides != isSlides {
            design.isSlides = isSlides
            design = ArtifactDesign(reading: design.data)
        }
        let referenced = Set(design.frames.map(\.file))
        let unreferencedHTML = files.keys.filter { ArtifactDesign.isFile($0) && !referenced.contains($0) }.sorted()
        return ArtifactDiagnostics(
            droppedKeys: droppedKeys,
            overlaps: design.overlappingFrames(),
            brokenLinks: brokenLinks(in: files),
            unreferencedHTML: unreferencedHTML,
            missingColorScheme: missingColorScheme(in: files, design: design)
        )
    }

    /// Static HTML diagnostics for non-design `page` payloads.
    static func htmlDiagnostics(files: [String: Data], design: ArtifactDesign? = nil) -> ArtifactDiagnostics {
        ArtifactDiagnostics(
            brokenLinks: brokenLinks(in: files),
            missingColorScheme: missingColorScheme(in: files, design: design)
        )
    }

    /// Broken intra-design `href`/`data-goes-to` targets across all HTML files in `files`.
    static func brokenLinks(in files: [String: Data]) -> [String] {
        var found: [String] = []
        for file in files.keys.filter({ ArtifactDesign.isFile($0) }).sorted() {
            for target in ArtifactDrawing.brokenLinkTargets(files, in: file) {
                let entry = "\(file) -> \(target)"
                if !found.contains(entry) { found.append(entry) }
                if found.count >= 20 { return found }
            }
        }
        return found
    }

    /// True when HTML/CSS files define hardcoded colors without any detected `prefers-color-scheme`,
    /// `color-scheme: light dark`, theme/appearance attribute, notebook kit CSS, or theme/mode dial.
    static func missingColorScheme(in files: [String: Data], design: ArtifactDesign? = nil) -> Bool {
        if let design, design.dials.contains(where: { dial in
            let hay = (dial.id + " " + dial.name).lowercased()
            return ["theme", "appearance", "mode", "dark", "light", "scheme"].contains { hay.contains($0) }
        }) { return false }

        var hasHardcodedColor = false
        for (path, data) in files {
            let low = path.lowercased()
            let isHTML = low.hasSuffix(".html") || low.hasSuffix(".htm")
            let isCSS = low.hasSuffix(".css")
            let isJS = low.hasSuffix(".js")
            guard isHTML || isCSS || isJS else { continue }
            let text = String(decoding: data.prefix(200_000), as: UTF8.self).lowercased()
            if text.contains("prefers-color-scheme")
                || text.contains("aere-artifact://kit/notebook.css")
                || text.contains("data-theme")
                || text.contains("data-appearance")
                || text.contains("data-mode")
                || text.contains("data-scheme")
                || text.contains("data-color-scheme")
                || text.range(of: #"color-scheme\s*:\s*(?:light\s+dark|dark\s+light)"#, options: .regularExpression) != nil {
                return false
            }
            if !hasHardcodedColor {
                if isCSS {
                    hasHardcodedColor = containsCSSColor(text)
                } else if isHTML {
                    hasHardcodedColor = htmlHasCSSColor(text)
                }
            }
        }
        return hasHardcodedColor
    }

    /// One-pass scan of `<style>...</style>` blocks and inline `style="..."` attributes (no backtracking).
    private static func htmlHasCSSColor(_ lowerHTML: String) -> Bool {
        var cursor = lowerHTML.startIndex
        while let openTag = lowerHTML.range(of: "<style", range: cursor..<lowerHTML.endIndex),
              let contentStart = lowerHTML.range(of: ">", range: openTag.upperBound..<lowerHTML.endIndex) {
            guard let closeTag = lowerHTML.range(of: "</style", range: contentStart.upperBound..<lowerHTML.endIndex) else { break }
            if containsCSSColor(String(lowerHTML[contentStart.upperBound..<closeTag.lowerBound])) { return true }
            cursor = closeTag.upperBound
        }
        cursor = lowerHTML.startIndex
        while let attr = lowerHTML.range(of: "style=", range: cursor..<lowerHTML.endIndex) {
            let after = attr.upperBound
            guard after < lowerHTML.endIndex else { break }
            let quote = lowerHTML[after]
            guard quote == "\"" || quote == "'" else { cursor = after; continue }
            let valueStart = lowerHTML.index(after: after)
            guard let valueEnd = lowerHTML[valueStart...].firstIndex(of: quote) else { break }
            if containsCSSColor(String(lowerHTML[valueStart..<valueEnd])) { return true }
            cursor = lowerHTML.index(after: valueEnd)
        }
        return false
    }

    private static func containsCSSColor(_ text: String) -> Bool {
        text.range(of: #"(?:#(?:[0-9a-f]{8}|[0-9a-f]{6}|[0-9a-f]{4}|[0-9a-f]{3})(?![0-9a-z_-])|\b(?:rgba?|hsla?|oklch|oklab)\s*\()"#, options: .regularExpression) != nil
    }

    /// Hex SHA-256 digest of `data` (used to tie paginated read coverage to exact file bytes).
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Slices `body` by 0-based character `offset` and `limit` (clamped to `1...ArtifactLimits.readCharacters`).
    static func slice(_ body: String, offset rawOffset: Int? = nil, limit rawLimit: Int? = nil) -> ArtifactTextSlice {
        let total = body.count
        let offset = max(0, min(rawOffset ?? 0, total))
        let limit = max(1, min(rawLimit ?? ArtifactLimits.readCharacters, ArtifactLimits.readCharacters))
        let start = body.index(body.startIndex, offsetBy: offset)
        let count = min(limit, total - offset)
        let endIndex = body.index(start, offsetBy: count)
        let end = offset + count
        var chunk = String(body[start..<endIndex])
        if end < total {
            chunk += "\n… chars \(offset)..\(end) of \(total); pass offset: \(end) for more"
        } else if offset > 0 {
            chunk += "\n… chars \(offset)..\(end) of \(total) (end)"
        }
        return ArtifactTextSlice(text: chunk, offset: offset, end: end, total: total)
    }

    /// Builds a payload by copying a base version and optionally overlaying files from `path` (folder or single file) or `content`.
    static func overlayPayload(baseID: UUID, baseVersion: Int, baseEntry: String, kind: ArtifactKind,
                               content: String?, path rawPath: String?, workingBase: URL?, roots: [URL],
                               storage: URL) throws -> ArtifactPayload {
        let base = try payload(of: baseID, version: baseVersion, entry: baseEntry, storage: storage)
        if content == nil && rawPath == nil {
            let diag = kind.isDesign ? designDiagnostics(files: base.files, isSlides: kind == .slides)
                : kind == .page ? htmlDiagnostics(files: base.files) : ArtifactDiagnostics()
            return ArtifactPayload(files: base.files, entry: base.entry, diagnostics: diag)
        }
        var merged = base.files
        if let content {
            guard content.utf8.count <= ArtifactLimits.contentCharacters else {
                throw ArtifactRefusal("content is longer than the 2 MB limit; save it to a file and pass path instead.")
            }
            let data = Data(content.utf8)
            switch kind {
            case .page:
                merged["index.html"] = data
            case .doc:
                merged["doc.md"] = data
            case .diagram:
                let target = looksLikeSVG(content) ? "diagram.svg" : "diagram.mmd"
                if target == "diagram.svg" {
                    guard data.count <= ArtifactLimits.svgBytes else { throw ArtifactRefusal("An SVG diagram can be at most 2 MB.") }
                }
                merged.removeValue(forKey: target == "diagram.svg" ? "diagram.mmd" : "diagram.svg")
                merged[target] = data
                return ArtifactPayload(files: merged, entry: target)
            case .design, .slides:
                guard content.drop(while: \.isWhitespace).first == "<" else {
                    throw ArtifactRefusal(kind == .slides ? "The content of slides is one slide's HTML page. For several pass path: a folder with changed files."
                        : "A design's content is one frame's HTML page. For several frames pass path: a folder with changed files.")
                }
                let baseDesign = ArtifactDesign(handedOver: base.files)
                guard baseDesign.frames.count == 1, let only = baseDesign.frames.first?.file else {
                    throw ArtifactRefusal("Base design has \(baseDesign.frames.count) \(kind == .slides ? "slides" : "frames"). Pass path (a folder of changed files), or omit content/path and use edit_artifact/update_artifact with file.")
                }
                merged[only] = data
            case .image:
                throw ArtifactRefusal("An image needs path (a PNG, JPEG, WebP or GIF file), not content.")
            }
        } else if let rawPath {
            let (resolved, resolvedRoots) = try resolvePath(rawPath, base: workingBase, roots: roots)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory) else {
                throw ArtifactRefusal("Nothing at \(rawPath).")
            }
            if isDirectory.boolValue {
                if kind == .diagram || kind == .image {
                    throw ArtifactRefusal("A \(kind.rawValue) is one file: pass its path, not a folder.")
                }
                let overlay = try readFolderFiles(resolved, roots: resolvedRoots)
                for (rel, data) in overlay { merged[rel] = data }
            } else {
                let size = try regularFileSize(resolved)
                let ext = resolved.pathExtension.lowercased()
                let limit = ext == "svg" ? ArtifactLimits.svgBytes : ArtifactLimits.fileBytes
                guard size <= limit else { throw ArtifactRefusal("\(resolved.lastPathComponent) is over the \(ext == "svg" ? "2" : "20") MB limit for one file.") }
                let data = try read(resolved, limit: limit, roots: resolvedRoots)
                let fileName = resolved.lastPathComponent
                switch kind {
                case .image:
                    guard let found = imageType(data) else { throw ArtifactRefusal("An image must be a PNG, JPEG, WebP or GIF file.") }
                    for key in merged.keys where key.hasPrefix("image.") { merged.removeValue(forKey: key) }
                    let target = "image.\(found)"
                    merged[target] = data
                    return ArtifactPayload(files: merged, entry: target)
                case .diagram:
                    let target: String
                    if ext == "svg" { target = "diagram.svg" }
                    else if ["mmd", "mermaid"].contains(ext) { target = "diagram.mmd" }
                    else { throw ArtifactRefusal("A diagram needs a Mermaid (.mmd) or .svg file.") }
                    merged.removeValue(forKey: target == "diagram.svg" ? "diagram.mmd" : "diagram.svg")
                    merged[target] = data
                    return ArtifactPayload(files: merged, entry: target)
                case .doc:
                    guard ["md", "markdown", "txt"].contains(ext) else { throw ArtifactRefusal("A doc needs a Markdown (.md) file, or a folder with doc.md.") }
                    merged[merged[fileName] != nil ? fileName : "doc.md"] = data
                case .page:
                    guard ["html", "htm"].contains(ext) else { throw ArtifactRefusal("A page needs an .html file, or a folder with index.html.") }
                    merged[merged[fileName] != nil ? fileName : "index.html"] = data
                case .design, .slides:
                    if fileName == ArtifactDesign.file {
                        merged[ArtifactDesign.file] = data
                    } else if ["html", "htm"].contains(ext) {
                        let baseDesign = ArtifactDesign(handedOver: base.files)
                        if merged[fileName] != nil {
                            merged[fileName] = data
                        } else if baseDesign.frames.count == 1, let only = baseDesign.frames.first?.file {
                            merged[only] = data
                        } else {
                            merged[fileName] = data
                        }
                    } else {
                        throw ArtifactRefusal(kind == .slides ? "Slides overlay needs an .html file, design.json, or a folder."
                            : "A design overlay needs an .html file, design.json, or a folder.")
                    }
                }
            }
        }
        if kind.isDesign {
            return try settled(design: merged, isSlides: kind == .slides)
        }
        let diag = kind == .page ? htmlDiagnostics(files: merged) : ArtifactDiagnostics()
        return ArtifactPayload(files: merged, entry: base.entry, diagnostics: diag)
    }

    private static func resolvePath(_ raw: String, base: URL?, roots: [URL]) throws -> (URL, [URL]) {
        let expanded = (raw as NSString).expandingTildeInPath
        let given: URL
        if expanded.hasPrefix("/") {
            given = URL(fileURLWithPath: expanded)
        } else if let base {
            given = base.appendingPathComponent(expanded)
        } else {
            throw ArtifactRefusal("path must be absolute (this chat has no working folder).")
        }
        let resolved = given.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedRoots = roots.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        guard resolvedRoots.contains(where: { isInside(resolved, $0) }) else {
            let shown = roots.first.map { " (\($0.path))" } ?? ""
            throw ArtifactRefusal("path is outside your working folder\(shown).")
        }
        return (resolved, resolvedRoots)
    }

    /// A design with one frame, or slides with one.
    private static func onePage(_ page: Data, kind: ArtifactKind) throws -> ArtifactPayload {
        let files = ArtifactDesign.files(page: page, isSlides: kind == .slides)
        var payload = try settled(design: files, isSlides: kind == .slides)
        if kind == .design { payload.widthless = ArtifactDesign.widthless(files.filter { $0.key != ArtifactDesign.file }) }
        return payload
    }

    /// The image's real type from its first bytes (not its name): png, jpg, webp or gif.
    static func imageType(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if bytes.starts(with: Array("GIF8".utf8)) { return "gif" }
        if bytes.count >= 12, bytes.starts(with: Array("RIFF".utf8)), Array(bytes[8..<12]) == Array("WEBP".utf8) { return "webp" }
        return nil
    }

    private static func folderPayload(_ folder: URL, kind: ArtifactKind, roots: [URL]) throws -> ArtifactPayload {
        let entry: String
        switch kind {
        case .page: entry = "index.html"
        case .design, .slides: entry = ArtifactDesign.file
        case .doc: entry = "doc.md"
        case .diagram, .image: throw ArtifactRefusal("A \(kind.rawValue) is one file: pass its path, not a folder.")
        }
        let files = try readFolderFiles(folder, roots: roots)
        guard kind.isDesign || files[entry] != nil else { throw ArtifactRefusal("No \(entry) in that folder.") }
        if kind.isDesign { return try settled(design: files, isSlides: kind == .slides) }
        let diag = kind == .page ? htmlDiagnostics(files: files) : ArtifactDiagnostics()
        return ArtifactPayload(files: files, entry: entry, diagnostics: diag)
    }

    private static func readFolderFiles(_ folder: URL, roots: [URL]) throws -> [String: Data] {
        var enumerationError: Error?
        guard let walker = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw ArtifactRefusal("Couldn't read that folder.")
        }
        // First pass: count and size everything, so an oversized folder is refused before anything is read.
        var found: [(relative: String, url: URL)] = []
        var total = 0
        for case let url as URL in walker {
            let name = url.lastPathComponent
            if name.hasPrefix(".") || skipped.contains(name) {
                walker.skipDescendants()
                continue
            }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
            if values.isDirectory == true { continue }
            var target = url
            if values.isSymbolicLink == true {
                // A link inside the folder may only lead to a file inside an allowed root.
                target = url.resolvingSymlinksInPath()
                guard roots.contains(where: { isInside(target, $0) }) else {
                    throw ArtifactRefusal("\(name) links outside your working folder.")
                }
            }
            let size = try regularFileSize(target)
            let limit = url.pathExtension.lowercased() == "svg" ? ArtifactLimits.svgBytes : ArtifactLimits.fileBytes
            guard size <= limit else { throw ArtifactRefusal("\(name) is over the limit for one file (20 MB, SVG 2 MB).") }
            total += size
            let relative = String(url.standardizedFileURL.path.dropFirst(folder.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            found.append((relative, target))
            guard found.count <= ArtifactLimits.filesPerVersion else {
                throw ArtifactRefusal("That folder has more than \(ArtifactLimits.filesPerVersion) files, the limit for one version.")
            }
            guard total <= ArtifactLimits.versionBytes else {
                throw ArtifactRefusal("That folder is over 25 MB, the limit for one version.")
            }
        }
        if let enumerationError {
            throw ArtifactRefusal("Couldn't read inside that folder: \(enumerationError.localizedDescription)")
        }
        var files: [String: Data] = [:]
        var left = ArtifactLimits.versionBytes
        for item in found {
            let limit = item.relative.lowercased().hasSuffix(".svg") ? ArtifactLimits.svgBytes : ArtifactLimits.fileBytes
            let data = try read(item.url, limit: limit, roots: roots)
            left -= data.count
            guard left >= 0 else { throw ArtifactRefusal("That folder is over 25 MB, the limit for one version.") }
            files[item.relative] = data
        }
        return files
    }

    /// Checks the whole payload against the per-version limits.
    static func check(_ payload: ArtifactPayload) throws {
        guard payload.files.count <= ArtifactLimits.filesPerVersion else {
            throw ArtifactRefusal("More than \(ArtifactLimits.filesPerVersion) files, the limit for one version.")
        }
        guard payload.bytes <= ArtifactLimits.versionBytes else { throw ArtifactRefusal("Over 25 MB, the limit for one version.") }
        for (path, data) in payload.files {
            guard isSafeRelative(path) else {
                throw ArtifactRefusal("\(String(path.unicodeScalars.map { isUnseen($0) ? "?" : Character($0) })) isn't a name Aere can store.")
            }
            let limit = path.lowercased().hasSuffix(".svg") ? ArtifactLimits.svgBytes : ArtifactLimits.fileBytes
            guard data.count <= limit else { throw ArtifactRefusal("\(path) is over the limit for one file (20 MB, SVG 2 MB).") }
        }
    }

    /// Line breaks and other characters that don't show: in a file's name they could pass for Aere's own words.
    private static func isUnseen(_ scalar: Unicode.Scalar) -> Bool { ArtifactRules.isUnseen(scalar) }

    /// A relative path with no `..`, no leading `/`, no empty or dot-only parts, and no line breaks or the like.
    static func isSafeRelative(_ path: String) -> Bool {
        ArtifactRules.isSafeRelative(path)
    }

    // MARK: Disk

    /// Writes `payload` as version `version` of `artifactID`: into a temporary folder, then renamed into place.
    static func write(_ payload: ArtifactPayload, artifactID: UUID, version: Int, storage: URL) throws {
        let manager = FileManager.default
        let base = root(storage: storage)
        let destination = folder(artifactID, version: version, storage: storage)
        let name = ".incoming-\(UUID().uuidString.lowercased())"
        let temporary = base.appendingPathComponent(name, isDirectory: true)
        // (2026-12-16) Marked as being written before the folder exists, so the launch sweep never takes it.
        writing.withLock { _ = $0.insert(name) }
        defer { writing.withLock { _ = $0.remove(name) } }
        let owner: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try manager.createDirectory(at: base, withIntermediateDirectories: true, attributes: owner)
        try manager.createDirectory(at: temporary, withIntermediateDirectories: true, attributes: owner)
        do {
            for (path, data) in payload.files {
                let file = temporary.appendingPathComponent(path)
                try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: owner)
                guard manager.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                    throw ArtifactRefusal("Aere couldn't save \(path).")
                }
            }
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: owner)
            // There already: a version that never got its row, or one written again (`AereArtifacts.updateNow`, `into`). The two change places in
            // one step, so a view that reads it meanwhile finds the one or the other, whole.
            if manager.fileExists(atPath: destination.path) {
                guard renamex_np(temporary.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                    throw ArtifactRefusal("Aere couldn't save it: \(String(cString: strerror(errno))).")
                }
                try? manager.removeItem(at: temporary)
            } else {
                try manager.moveItem(at: temporary, to: destination)
            }
        } catch {
            try? manager.removeItem(at: temporary)
            throw error
        }
    }

    /// (Tests) The text of `file` in a version (nil: not there or not text). Aere itself reads with `data`.
    static func text(_ artifactID: UUID, version: Int, file: String, storage: URL) -> String? {
        guard isSafeRelative(file) else { return nil }
        let url = folder(artifactID, version: version, storage: storage).appendingPathComponent(file)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func data(_ artifactID: UUID, version: Int, file: String, storage: URL) -> Data? {
        guard isSafeRelative(file) else { return nil }
        let url = folder(artifactID, version: version, storage: storage).appendingPathComponent(file)
        // (Security) Only a regular file inside the version's folder: never a link out of it.
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        return try? Data(contentsOf: url)
    }

    /// The version's files with their sizes, sorted by path.
    static func list(_ artifactID: UUID, version: Int, storage: URL) -> [(path: String, bytes: Int)] {
        let folder = folder(artifactID, version: version, storage: storage)
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return [] }
        var result: [(String, Int)] = []
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else { continue }
            result.append((String(url.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count + 1)), values.fileSize ?? 0))
        }
        return result.sorted { $0.0 < $1.0 }
    }

    /// The whole payload of a version (to copy it forward as a new one, or to edit it).
    static func payload(of artifactID: UUID, version: Int, entry: String, storage: URL) throws -> ArtifactPayload {
        var files: [String: Data] = [:]
        for item in list(artifactID, version: version, storage: storage) {
            guard let data = data(artifactID, version: version, file: item.path, storage: storage) else {
                throw ArtifactRefusal("\(item.path) of that version couldn't be read.")  // never a copy with a file missing
            }
            files[item.path] = data
        }
        guard files[entry] != nil else { throw ArtifactRefusal("That version's files are missing.") }
        return ArtifactPayload(files: files, entry: entry)
    }

    /// A design's design.json and pages (without its pictures: those are asked for one by one).
    static func design(of artifactID: UUID, version: Int, storage: URL) -> [String: Data] {
        var files: [String: Data] = [:]
        for item in list(artifactID, version: version, storage: storage) where item.path == ArtifactDesign.file || ArtifactDesign.isFile(item.path) {
            files[item.path] = data(artifactID, version: version, file: item.path, storage: storage)
        }
        return files
    }

    static func removeVersion(_ artifactID: UUID, version: Int, storage: URL) {
        try? FileManager.default.removeItem(at: folder(artifactID, version: version, storage: storage))
    }

    static func remove(_ artifactID: UUID, storage: URL) {
        try? FileManager.default.removeItem(at: root(storage: storage).appendingPathComponent(artifactID.uuidString.lowercased(), isDirectory: true))
    }

    /// The temporary folders this process is writing now (their names; tests mark one by hand).
    static let writing = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    /// How old a temporary folder must be before the sweep takes it: a save in another process (a second copy of Aere
    /// on the same storage) is never that slow.
    static let leftoverAge: TimeInterval = 10 * 60

    /// Temporary folders a crash left behind (at launch; one younger than `leftoverAge` waits for a later launch). (2026-12-16) Never one being written now: the sweep runs in
    /// the background as the store opens, and an artifact saved right then lost its folder mid-write ("Aere couldn't
    /// save index.html"). It skips this process's own saves, and any folder changed in the last `leftoverAge`.
    static func sweepIncoming(storage: URL, now: Date = Date()) {
        let manager = FileManager.default
        let base = root(storage: storage)
        guard let names = try? manager.contentsOfDirectory(atPath: base.path) else { return }
        for name in names where name.hasPrefix(".incoming-") {
            if writing.withLock({ $0.contains(name) }) { continue }
            let url = base.appendingPathComponent(name)
            // (Review) An age that can't be read keeps the folder: the next launch tries again.
            guard let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  now.timeIntervalSince(changed) >= leftoverAge else { continue }
            try? manager.removeItem(at: url)
        }
    }

    // MARK: Images

    /// The image as PNG, at most `ArtifactLimits.imageSide` on its long side (for read_artifact).
    static func scaledPNG(_ data: Data, maxSide: CGFloat = ArtifactLimits.imageSide) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: Int(maxSide),
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
