//
//  RemoteArtifact.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-25) What an agent made, a page, doc, diagram or image, on its way to a phone that opens it (docs/features/artifacts.md,
//  "On the iPhone"). A chat's card only names it. The phone asks what it is, and then for each file its view loads, in parts, as for a
//  chat's pictures (RemoteMedia.swift). That Mac gives the files as its own view gets them, and both views are held to `ArtifactRules`.
//

import Foundation

nonisolated public struct RemoteArtifactAsk: Codable, Equatable, Sendable {
    public struct Part: Codable, Equatable, Sendable {
        public var version: Int
        /// As its page names it, or one of Aere's own (`ArtifactRules`).
        public var file: String
        /// The first byte that is wanted.
        public var from: Int
        public init(version: Int, file: String, from: Int = 0) {
            self.version = version
            self.file = file
            self.from = from
        }
    }
    public var artifact: UUID
    /// Nil: what it is.
    public var part: Part?

    public init(_ artifact: UUID, part: Part? = nil) {
        self.artifact = artifact
        self.part = part
    }
}

nonisolated public struct RemoteArtifact: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case here
        /// The person deleted it. It may come back: there is an Undo.
        case gone
        /// This chat or project has no such artifact, or that has no such file.
        case missing
        /// The chat is only being opened there: ask again.
        case later
    }

    public struct Part: Codable, Equatable, Sendable {
        public var from: Int
        /// Of the whole file.
        public var total: Int
        /// "text/html"
        public var type: String
        public var data: Data
        public init(from: Int, total: Int, type: String, data: Data) {
            self.from = from
            self.total = total
            self.type = type
            self.data = data
        }
    }

    public var state: State
    public var title: String?
    /// "page", "doc", "diagram", "image" or "design".
    public var kind: String?
    /// The newest.
    public var version: Int?
    /// The file that shows it: its own page, or the one Aere writes for the other kinds.
    public var view: String?
    /// The agent's own file ("doc.md").
    public var file: String?
    /// That one is all there is to it.
    public var isAlone: Bool?
    /// A small one of it, once that Mac has drawn it.
    public var picture: Data?
    public var part: Part?
    /// Those that are kept, the newest first. Nil: an Aere from before `RemoteProjects.listsArtifacts`.
    public var versions: [RemoteArtifactVersion]?
    /// Of what is in the newest version, or with a part, in the one it is of. (Changes of one sitting on a design are one version, which is
    /// written again.) Nil: an Aere from before `RemoteProjects.changesDesigns`, where a version never changes.
    public var stamp: String?
    /// (A design) The change of a phone's that made the newest version what it is, and nothing else did.
    public var change: UUID?
    /// (A design) Those that aren't resolved.
    public var comments: [RemoteDesignComment]?
    /// (A design) Its agent is drawing it: a frame without its page isn't broken.
    public var isWorking: Bool?
    /// A doc whose page can be typed in (`ArtifactRules.docFile`). Nil also from an Aere that only shows docs.
    public var isTypedIn: Bool?
    /// Whether the person pinned this artifact as a living foundation. Nil from older hosts.
    public var pinned: Bool?
    /// Project spec coverage summary for this version, present only when a spec exists for its kind. Nil from older hosts.
    public var coverage: RemoteArtifactCoverage?

    public var isPinned: Bool { pinned == true }

    public init(_ state: State) { self.state = state }
}

/// Coverage summary for an artifact against its project's optional Artifact Spec.
nonisolated public struct RemoteArtifactCoverage: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        /// "surfaces", "modes", "states", or "sections".
        public var group: String
        public var name: String
        public var matched: Bool

        public init(group: String, name: String, matched: Bool) {
            self.group = group
            self.name = name
            self.matched = matched
        }
    }

    public var kind: String
    public var matched: Int
    public var total: Int
    public var items: [Item]
    /// Version number this coverage was computed for. Nil from older hosts.
    public var version: Int?
    /// Content stamp (SHA-256) of the version this coverage was computed for. Nil from older hosts.
    public var stamp: String?

    public var isComplete: Bool { total == 0 || matched >= total }
    public var missing: [Item] { items.filter { !$0.matched } }
    public var pillText: String { "\(matched)/\(total)" }

    /// True when this coverage corresponds to the requested `version` (and `stamp` when both sides supply one).
    public func matches(version requestedVersion: Int, stamp requestedStamp: String? = nil, latestVersion: Int? = nil) -> Bool {
        if let version {
            guard version == requestedVersion else { return false }
            if let stamp, let requestedStamp, !stamp.isEmpty, !requestedStamp.isEmpty {
                return stamp == requestedStamp
            }
            return true
        }
        return latestVersion.map { $0 == requestedVersion } ?? false
    }

    public init(kind: String, matched: Int, total: Int, items: [Item], version: Int? = nil, stamp: String? = nil) {
        self.kind = kind
        self.matched = matched
        self.total = total
        self.items = items
        self.version = version
        self.stamp = stamp
    }
}

nonisolated public struct RemoteArtifactVersion: Codable, Equatable, Sendable, Identifiable {
    public var version: Int
    /// "t3", "coordinator", "chat" or "you".
    public var by: String
    /// What is new in it. "": the agent didn't say.
    public var note: String
    public var made: Date
    /// As in `RemoteArtifact`.
    public var view: String
    public var file: String
    /// As in `RemoteArtifact`.
    public var stamp: String?
    public var id: Int { version }

    public init(version: Int, by: String, note: String = "", made: Date, view: String, file: String, stamp: String? = nil) {
        self.stamp = stamp
        self.version = version
        self.by = by
        self.note = note
        self.made = made
        self.view = view
        self.file = file
    }
}

nonisolated public enum RemoteArtifactEdit: Codable, Equatable, Sendable {
    case rename(String)
    /// For good, with its versions.
    case delete
    /// Copied forward as a new version.
    case makeLatest(version: Int)
    /// Another one with its newest version, known by this id: asked twice, there is still one. Only where `RemoteProjects.setsUpProjects` is said.
    case duplicate(as: UUID)
    /// What the person does on a design's canvas. Only where `RemoteProjects.changesDesigns` is said.
    case design(RemoteDesignEdit)
    /// Pins or unpins an artifact as a living foundation. Only where `RemoteProjects.pinsArtifacts` is said.
    case pin(Bool)
}

/// One of a list (`RemoteEvent.artifacts`).
nonisolated public struct RemoteArtifactItem: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    /// "a4" is 4.
    public var number: Int
    public var title: String
    /// "page", "doc", "diagram" or "image".
    public var kind: String
    /// The newest.
    public var version: Int
    /// "t3", "coordinator" or "chat", also one that was deleted since.
    public var by: String
    /// The chat that made it. It may not be there any more.
    public var chat: UUID
    public var changed: Date
    /// Another one whenever its small picture is. 0: there is none yet.
    public var picture: Int
    /// Whether the person pinned this artifact. Nil from older hosts.
    public var pinned: Bool?
    /// Owning profile (scopes standalone `RemoteWire.noProject` handles). Nil from older hosts.
    public var profileID: UUID?

    public var isPinned: Bool { pinned == true }

    public init(id: UUID, number: Int, title: String, kind: String, version: Int = 1, by: String, chat: UUID, changed: Date, picture: Int = 0, pinned: Bool? = nil, profileID: UUID? = nil) {
        self.id = id
        self.number = number
        self.title = title
        self.kind = kind
        self.version = version
        self.by = by
        self.chat = chat
        self.changed = changed
        self.picture = picture
        self.pinned = pinned
        self.profileID = profileID
    }
}

/// The quiet top-left chrome shared by the Mac viewer and the iPhone/Duo canvas (`a26`).
nonisolated public enum ArtifactCanvasChrome {
    /// "3  Three ways": the version beside the artifact's title, in one dropdown.
    public static func versionTitle(version: Int, title: String) -> String { "\(version)  \(title)" }
}

/// What agents make is untrusted. These rules hold for every view of it, on the Mac and on a phone: only its own files and a few libraries, and
/// nothing of what is in it goes anywhere.
nonisolated public enum ArtifactRules {
    public static let scheme = "aere-artifact"
    /// The host of Aere's own stylesheet for pages (`aere-artifact://kit/notebook.css`).
    public static let kit = "kit"
    public static let kitFile = "notebook.css"
    /// Aere's rendered entry page (the unified canvas for designs/slides/pages, or wrapper for docs/diagrams/images).
    public static let viewFile = ".aere-view.html"
    /// A phone asks for that one by this name. Agents can't store files that begin with a dot.
    public static let kitName = ".aere-kit.css"
    public static let mermaidFile = ".aere-mermaid.js"
    /// Of a design: the canvas that shows it, and what is in it (`RemoteDesignState`).
    public static let canvasFile = ".aere-canvas.js", canvasStyleFile = ".aere-canvas.css", designFile = ".aere-design.json"
    /// The script of the page a doc is typed in.
    public static let docFile = ".aere-doc.js"
    /// (To a phone) A design as "pdf", "png" (its first frame) or "zip", slides as "pptx" too, made there.
    public static func exportFile(_ format: String) -> String { ".aere-export.\(format)" }
    public static func format(ofExport file: String) -> String? { file.hasPrefix(".aere-export.") ? String(file.dropFirst(13)) : nil }
    /// The kinds that are drawn and changed on the canvas (`ArtifactDesign`).
    public static func isDesign(_ kind: String?) -> Bool { kind == "design" || kind == slides }
    /// The kinds that open on the unified pan/zoom canvas (designs, slides, and legacy single-file pages).
    public static func usesCanvas(_ kind: String?) -> Bool { isDesign(kind) || kind == "page" }
    public static let slides = "slides"
    /// The sites a page may load libraries and fonts from.
    public static let libraries = ["cdn.jsdelivr.net", "unpkg.com", "cdnjs.cloudflare.com", "fonts.googleapis.com", "fonts.gstatic.com"]

    public static let csp = "default-src 'none'; "
        + "script-src 'self' 'unsafe-inline' https://cdn.jsdelivr.net https://unpkg.com https://cdnjs.cloudflare.com; "
        + "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com https://cdn.jsdelivr.net aere-artifact://kit; "
        + "font-src 'self' data: https://fonts.gstatic.com; img-src 'self' data: blob:; media-src 'self' data: blob:; "
        + "connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'"

    /// For the unified canvas host page and its opaque-origin `srcdoc` interactive boards:
    /// allows only this artifact version's own origin (plus inline styles/scripts and `data:`/`blob:`)
    /// with NO external CDNs or network requests.
    public static func canvasCSP(artifact: UUID, version: Int) -> String {
        let origin = "\(scheme)://\(host(artifact, version: version))"
        return "default-src 'none'; "
            + "script-src 'self' \(origin) 'unsafe-inline'; "
            + "style-src 'self' \(origin) 'unsafe-inline' aere-artifact://kit; "
            + "font-src 'self' \(origin) data:; "
            + "img-src 'self' \(origin) data: blob:; "
            + "media-src 'self' \(origin) data: blob:; "
            + "connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'self' \(origin)"
    }

    /// Upgrades a canvas `.aere-view.html` wrapper received from an older host whose `<meta>` CSP
    /// carries `base-uri 'none'` or CDN sources so nested board `<base>` assets work cross-version.
    /// Only inspects the document head (before `<script` / `<body`), leaving `#aere-state` untouched.
    public static func upgradingCanvasHTML(_ data: Data, artifact: UUID, version: Int) -> Data {
        let html = String(decoding: data, as: UTF8.self)
        let replacement = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(canvasCSP(artifact: artifact, version: version))\">"
        let lower = html.lowercased()
        let headEnd = [lower.range(of: "</head>")?.lowerBound, lower.range(of: "<script")?.lowerBound, lower.range(of: "<body")?.lowerBound]
            .compactMap { $0 }.min() ?? html.endIndex
        let head = html[..<headEnd]
        if let meta = head.range(of: #"<meta\b[^>]*http-equiv\s*=\s*["']?content-security-policy["']?[^>]*>"#, options: [.regularExpression, .caseInsensitive]) {
            var updated = html
            updated.replaceSubrange(meta, with: replacement)
            return Data(updated.utf8)
        }
        if let doctype = head.range(of: #"^\s*(?:<!--[\s\S]*?-->\s*)*<!doctype[^>]*>"#, options: [.regularExpression, .caseInsensitive]) {
            var updated = html
            updated.insert(contentsOf: replacement, at: doctype.upperBound)
            return Data(updated.utf8)
        }
        return Data((replacement + html).utf8)
    }

    /// For a doc, diagram or picture, whose page is all Aere's: no script stands in the page, and nothing comes from anywhere else.
    public static let ownCSP = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline' aere-artifact://kit; font-src 'self' data:; "
        + "img-src 'self' data: blob:; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'"

    /// The same sites for WebKit's content rules, which hold also where the CSP has no say.
    public static let siteRules: String = {
        let blocked = ["^https?:", "^wss?:"].map { #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"block"}}"# }
        let open = libraries.map { #"{"trigger":{"url-filter":"^https://\#($0.replacingOccurrences(of: ".", with: #"\\."#))/"},"action":{"type":"ignore-previous-rules"}}"# }
        return "[" + (blocked + open).joined(separator: ",") + "]"
    }()

    /// Runs before a page's own scripts, in every frame: the CSP says nothing about these.
    public static let script = "for (const n of ['RTCPeerConnection','webkitRTCPeerConnection','WebTransport']) { try { delete window[n] } catch {} }"

    /// The host of one version, "3f2c…-v4": each is an origin of its own.
    public static func host(_ artifact: UUID, version: Int) -> String { "\(artifact.uuidString.lowercased())-v\(version)" }

    public static func url(_ artifact: UUID, version: Int, file: String) -> URL? {
        URL(string: "\(scheme)://\(host(artifact, version: version))/\(file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file)")
    }

    /// Goes with every file.
    public static func headers(type: String, bytes: Int) -> [String: String] {
        ["Content-Type": type + (type.hasPrefix("text/") || type == "image/svg+xml" ? "; charset=utf-8" : ""),
         "Content-Length": String(bytes),
         "Content-Security-Policy": csp,
         "X-Content-Type-Options": "nosniff",
         "X-DNS-Prefetch-Control": "off",
         "Permissions-Policy": "camera=(), microphone=(), geolocation=(), display-capture=()",
         "Cache-Control": "no-store"]
    }

    /// A relative path with no `..`, no leading `/`, no empty or dot-only parts, and no line breaks or the like.
    public static func isSafeRelative(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.unicodeScalars.contains(where: isUnseen) else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part != "." && part != ".."
        }
    }

    public static func isUnseen(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar)
    }

    /// The links that may leave the view, once the person said so.
    public static func opensOutside(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https": url.host?.isEmpty == false
        case "mailto": true
        default: false
        }
    }
}
