//
//  RemoteDesign.swift
//  AereAgentKit
//
//  A design (docs/features/designs.md) on a phone: its canvas is the Mac's own page, and what the person does on it goes to that Mac, which
//  saves it as if it was done there. Only where `RemoteProjects.changesDesigns` is said.
//

import Foundation

/// What is picked on the canvas, and where a comment is: as `it.described` in canvas.js tells it.
nonisolated public struct RemoteDesignPart: Codable, Equatable, Sendable {
    /// "Button on Checkout".
    public var name: String
    /// The frame's id.
    public var frame: String?
    public var frameName: String?
    public var file: String?
    public var kind: String?
    public var words: String?
    public var selector: String?
    /// Of a comment: where in the part, and where in its frame, 0…1 across and down.
    public var at: [Double]?
    public var on: [Double]?

    public init(name: String, frame: String? = nil, frameName: String? = nil, file: String? = nil, kind: String? = nil, words: String? = nil, selector: String? = nil,
                at: [Double]? = nil, on: [Double]? = nil) {
        (self.name, self.frame, self.frameName, self.file, self.kind, self.words, self.selector, self.at, self.on) = (name, frame, frameName, file, kind, words, selector, at, on)
    }
}

/// What the page a doc is typed in says to the app: a design's canvas says more.
nonisolated public enum RemoteDocMessages {
    public static let known: Set<String> = ["ready", "design", "changed", "free", "picked", "ask", "escape", "undo"]

    public static func only(_ message: [String: Any]) -> [String: Any] { message.filter { known.contains($0.key) } }
}

nonisolated public enum RemoteDesignEdit: Codable, Equatable, Sendable {
    public struct Change: Codable, Equatable, Sendable {
        /// Made up by the phone: where the newest version is this one's alone, `RemoteArtifact.change` says so.
        public var id: UUID
        /// The whole design.json, and the frames' pages that changed. `gone`: files that went.
        public var design: String
        public var files: [String: String]
        public var gone: [String]
        /// How many things were changed. An undo takes one off.
        public var steps: Int
        /// The design.json it was made on, and `RemoteArtifact.stamp` of the version the canvas showed.
        public var base: String?
        public var on: String

        public init(id: UUID = UUID(), design: String, files: [String: String] = [:], gone: [String] = [], steps: Int = 1, base: String? = nil, on: String = "") {
            (self.id, self.design, self.files, self.gone, self.steps, self.base, self.on) = (id, design, files, gone, steps, base, on)
        }

        /// More would be a line longer than `RemoteWire.maxLineBytes`, which ends the connection.
        public static let maxBytes = 5 * 1024 * 1024
        public var bytes: Int { files.reduce(design.utf8.count + (base?.utf8.count ?? 0)) { $0 + $1.value.utf8.count } }

        /// This one, and then `next`.
        public func then(_ next: Change) -> Change {
            var both = next
            both.files = files.filter { !next.gone.contains($0.key) }.merging(next.files) { $1 }
            both.gone = gone.filter { next.files[$0] == nil } + next.gone.filter { !gone.contains($0) }
            both.steps += steps
            (both.base, both.on) = (base, on)
            return both
        }

        /// The same, sent anew: it may have come there the first time.
        public var again: Change {
            var again = self
            (again.id, again.on) = (UUID(), "")
            return again
        }
    }

    case change(Change)
    /// The person's words on it, to the chat it is from. `about`: what is picked.
    case say(String, about: RemoteDesignPart?)
    /// A comment, sent at once. Its answer comes with `RemoteArtifact.comments`.
    case comment(String, RemoteDesignPart)
    /// Again: the first time nobody answered.
    case sendComment(UUID)
    case resolveComment(UUID)
    /// A coding thread gets its frames (their files) and builds them, in the design's own project with `agent` (`RemoteAgent.kind`; nil: the
    /// project's own for threads). Outside projects its chat does.
    case build(frames: [String], version: Int, agent: String?)
}

/// A comment on a design as the canvas takes it (`it.comments` in canvas.js).
nonisolated public struct RemoteDesignComment: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var number: Int
    /// "open", "sent" or "answered".
    public var state: String
    public var text: String
    public var frame: String
    public var selector: String?
    public var at: [Double]
    public var on: [Double]
    public var answer: String?
    public var by: String?
    public var problem: String?

    public init(id: UUID, number: Int, state: String, text: String, frame: String, selector: String? = nil, at: [Double] = [0.5, 0.5], on: [Double] = [0.5, 0.5],
                answer: String? = nil, by: String? = nil, problem: String? = nil) {
        (self.id, self.number, self.state, self.text, self.frame, self.selector) = (id, number, state, text, frame, selector)
        (self.at, self.on, self.answer, self.by, self.problem) = (at, on, answer, by, problem)
    }
}

/// What the canvas shows, as `aereCanvas.load` takes it.
nonisolated public struct RemoteDesignState: Codable, Equatable, Sendable {
    public var files: [String: String]
    public var design: String
    /// A doc's page (`design` is its Markdown).
    public var html: String?

    public init(doc: String, html: String) { (files, design, self.html) = ([:], doc, html) }

    public init(_ files: [String: Data]) {
        self.files = files.filter { ArtifactDesign.isFile($0.key) }.mapValues { String(decoding: $0, as: UTF8.self) }
        design = String(decoding: files[ArtifactDesign.file] ?? Data(), as: UTF8.self)
    }
}
