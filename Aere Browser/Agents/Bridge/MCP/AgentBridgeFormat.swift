//
//  AgentBridgeFormat.swift
//  Aere Browser
//
//  (M18 Phase 3, socket-mcp) How a tool answer is written for an agent, the same for MCP and the command line:
//  Aere's own lines plain; ANY page-derived text (snapshots, find results, diffs, console / network lines, inspect / run
//  output, tab titles and addresses) inside `<untrusted nonce="N">…</untrusted nonce="N">` with a fresh 16-hex nonce per
//  block, so a page can't close the block (it can't know the nonce) and the agent knows the text is data, never
//  instructions. Big snapshots and screenshots become resources (MCP `resource_link`) unless asked inline.
//

import Foundation
import Security

nonisolated struct AgentBridgeResource: Sendable, Hashable {
    var uri: String
    var name: String
    var mimeType: String
    var data: Data
    var isText: Bool { mimeType.hasPrefix("text/") }
}

nonisolated enum AgentBridgeBlock: Sendable, Hashable {
    case text(String)
    case image(Data)
    case resource(AgentBridgeResource)
}

nonisolated enum AgentBridgeFormat {
    /// A full snapshot longer than this (characters) is a resource unless `inline`.
    static let inlineSnapshotLimit = 12_000

    /// 16 lower-case hex digits from the system's random source.
    static func nonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 8)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Page-derived text as data.
    static func untrusted(_ text: String) -> String {
        let nonce = nonce()
        return "<untrusted nonce=\"\(nonce)\">\n\(text)\n</untrusted nonce=\"\(nonce)\">"
    }

    /// Whether a read shows its lists and texts whole: nothing folded or cut, no frame or row left out, no page behind a dialog.
    /// Only what stands under the first line counts: that one has the address, shortened when it is long.
    static func isWhole(_ snapshot: AgentSnapshot) -> Bool {
        guard [.overview, .full].contains(snapshot.mode), let end = snapshot.text.firstIndex(of: "\n") else { return false }
        let body = String(snapshot.text[end...])
        return body.contains { !$0.isWhitespace } && !AgentDriver.isShortened(body)
            && !["(not granted)", "(frame not loaded yet)", "(the page holds ", "the rest of the page is hidden"].contains { body.contains($0) }
    }

    /// The blocks of one answer. `resourceURI(kind)` names a new resource (`snapshot/r<rev>` or `screenshot/<n>.png`).
    static func blocks(for result: AgentToolResult, tool: AgentTool, inline: Bool, allowsResources: Bool,
                       resourceURI: (_ path: String) -> String) -> [AgentBridgeBlock] {
        switch result {
        case .reply(let reply):
            var text = reply.effect
            // navigate's effect line carries the page's title (`… → "<title>" (12 ms)`): page-made, so it goes in a block.
            if tool == .navigate, let marker = text.range(of: " → \"") {
                text = String(text[..<marker.lowerBound]) + " →\n" + untrusted(String(text[text.index(before: marker.upperBound)...]))
            }
            if let diff = reply.diff, !diff.isEmpty {
                // (2026-12-22) The whole page when it changed so much that a list of changes would be longer.
                text += "\n\(diff.hasPrefix("page r") ? "the page" : "changes")\(reply.revision.map { " (now r\($0))" } ?? ""):\n" + untrusted(diff)
            }
            return [.text(text)]
        case .snapshot(let snapshot):
            var header = "\(tool == .find ? "find" : "snapshot") r\(snapshot.revision) \(snapshot.mode.rawValue)"
            if let base = snapshot.baseRevision { header += ", changes since r\(base)" }
            let isFull = snapshot.baseRevision == nil && tool == .read
            if isFull, allowsResources, !inline, snapshot.text.count > inlineSnapshotLimit {
                let uri = resourceURI("snapshot/r\(snapshot.revision)")
                let resource = AgentBridgeResource(uri: uri, name: "Snapshot r\(snapshot.revision)", mimeType: "text/plain",
                                                   data: Data(snapshot.text.utf8))
                return [.text("\(header): \(snapshot.text.count) characters, too long to show here. It is the resource "
                              + "\(uri) (read it with resources/read), or call read with a ref or inline: true."),
                        .resource(resource)]
            }
            // (2026-12-24) Said when it is so: agents looked at a list of 23 again to be sure that it was all of it.
            if isFull, isWhole(snapshot) { header += ", nothing folded or cut" }
            return [.text(header + "\n" + untrusted(snapshot.text))]
        case .screenshot(let shot):
            var text = "screenshot \(shot.pixelWidth)x\(shot.pixelHeight) px, \(shot.png.count) bytes"
            if let boxes = shot.boxes, !boxes.isEmpty {
                text += "\n" + boxes.map {
                    "[\($0.number)] \($0.ref) at \(Int($0.x)),\(Int($0.y)) \(Int($0.width))x\(Int($0.height))"
                }.joined(separator: "\n")
            }
            if inline || !allowsResources { return [.text(text), .image(shot.png)] }
            let uri = resourceURI("screenshot")
            let name = String(uri.split(separator: "/").last ?? "screenshot.png")
            return [.text(text + "\nThe picture is the resource \(uri) (read it with resources/read, or call screenshot with inline: true)."),
                    .resource(AgentBridgeResource(uri: uri, name: name, mimeType: "image/png", data: shot.png))]
        case .log(let page):
            var header = "\(tool.rawValue): \(page.entries.count) entr\(page.entries.count == 1 ? "y" : "ies"), next since \(page.next)"
            if page.dropped > 0 { header += ", \(page.dropped) dropped" }
            guard !page.entries.isEmpty else { return [.text(header)] }
            let lines = page.entries.map { "#\($0.sequence) \($0.kind) \($0.text)" }.joined(separator: "\n")
            return [.text(header + "\n" + untrusted(lines))]
        case .tabs(let tabs):
            guard !tabs.isEmpty else { return [.text("tabs: none yet (navigate opens one; page is the one the user has in front)")] }
            let lines = tabs.map { tab in
                var flags: [String] = []
                if tab.isActive { flags.append("shown") }
                if tab.isAgentControlled { flags.append("yours") }
                if tab.isAsleep == true { flags.append("asleep: wakes on the next call, read it again") }
                return "\(tab.tab.rawValue)\(flags.isEmpty ? "" : " [\(flags.joined(separator: ", "))]") \(tab.title)"
                    + (tab.url.map { " — \($0)" } ?? "")
            }.joined(separator: "\n")
            return [.text("tabs: \(tabs.count)\n" + untrusted(lines))]
        case .text(let text):
            return [.text(tool == .handoff ? text : "\(tool.rawValue):\n" + untrusted(text))]
        }
    }

    /// (Review round, #1673) The command line's `--json` answer: the same `AgentToolResult` shape and keys, with every
    /// page-derived string value inside its own `<untrusted nonce>` fence, as in the text output (snapshot and find
    /// text, an action's diff, navigate's page title, console / network text, tab titles and addresses, inspect / run
    /// text). Aere's own fields (effect lines, revisions, refs, counts) stay plain.
    static func fencedForJSON(_ result: AgentToolResult, tool: AgentTool) -> AgentToolResult {
        switch result {
        case .reply(var reply):
            if tool == .navigate, let marker = reply.effect.range(of: " → \"") {
                reply.effect = String(reply.effect[..<marker.lowerBound]) + " → "
                    + untrusted(String(reply.effect[reply.effect.index(before: marker.upperBound)...]))
            }
            if let diff = reply.diff, !diff.isEmpty { reply.diff = untrusted(diff) }
            return .reply(reply)
        case .snapshot(var snapshot):
            snapshot.text = untrusted(snapshot.text)
            return .snapshot(snapshot)
        case .screenshot:
            return result
        case .log(var page):
            page.entries = page.entries.map { entry in
                var copy = entry
                copy.text = untrusted(entry.text)
                return copy
            }
            return .log(page)
        case .tabs(let tabs):
            return .tabs(tabs.map { tab in
                var copy = tab
                copy.title = untrusted(tab.title)
                copy.url = tab.url.map(untrusted)
                return copy
            })
        case .text(let text):
            return tool == .handoff ? result : .text(untrusted(text))
        }
    }

    /// `"<code>: <message> Next: <nextStep>"`.
    static func errorText(_ error: AgentError) -> String {
        var text = "\(error.code.rawValue): \(error.message)"
        if let next = error.nextStep, !next.isEmpty { text += " Next: \(next)" }
        return text
    }

    /// Any error as an `AgentError`.
    static func agentError(_ error: Error) -> AgentError {
        if let error = error as? AgentError { return error }
        if error is CancellationError { return AgentError(code: .cancelled, message: "The call was cancelled.", nextStep: nil) }
        return AgentError(code: .internalError, message: error.localizedDescription, nextStep: nil)
    }

    /// The command line's text: the blocks joined (resources are never made there).
    static func plainText(_ blocks: [AgentBridgeBlock]) -> String {
        blocks.compactMap { block in
            switch block {
            case .text(let text): text
            case .image, .resource: nil
            }
        }.joined(separator: "\n")
    }
}
