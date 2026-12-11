//
//  AgentChatFileSandbox.swift
//  AereAgentKit
//
//  (M18 Phase 5, acp-client) The `fs/read_text_file` / `fs/write_text_file` an ACP agent may ask the client for, only
//  inside the folder the user picked for the chat. Every path is made absolute, symlinks are resolved (for a file that
//  doesn't exist yet, its folder is resolved) and must end up inside the resolved root; sizes are capped.
//

import Foundation

nonisolated public struct AgentChatFileSandbox: Sendable {
    public static let maxReadBytes = 2 * 1024 * 1024
    public static let maxWriteBytes = 2 * 1024 * 1024

    public struct Refusal: Error, Sendable, Equatable { public var message: String }

    /// The folder, symlinks resolved.
    public let root: URL

    public init(folder: URL) {
        root = folder.resolvingSymlinksInPath().standardizedFileURL
    }

    /// `path` (absolute) resolved and checked. `mustExist` false allows a new file in an existing folder.
    func resolve(_ path: String, mustExist: Bool) throws -> URL {
        guard path.hasPrefix("/"), !path.contains("\0") else { throw Refusal(message: "The path must be absolute.") }
        let candidate = URL(fileURLWithPath: path).standardizedFileURL
        let resolved: URL
        if FileManager.default.fileExists(atPath: candidate.path) {
            resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        } else {
            guard !mustExist else { throw Refusal(message: "That file doesn't exist.") }
            // (#1723) A link that leads nowhere (yet) could be written through to wherever it points.
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: candidate.path)) != nil {
                throw Refusal(message: "That is a link to a file that doesn't exist.")
            }
            let parent = candidate.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            guard FileManager.default.fileExists(atPath: parent.path) else { throw Refusal(message: "That folder doesn't exist.") }
            resolved = parent.appendingPathComponent(candidate.lastPathComponent)
        }
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard resolved.path.hasPrefix(rootPath) else {
            throw Refusal(message: "That path is outside the project folder.")
        }
        return resolved
    }

    /// The file's text, optionally from a 1-based `line` for `limit` lines.
    public func read(path: String, line: Int?, limit: Int?) throws -> String {
        let url = try resolve(path, mustExist: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular else {
            throw Refusal(message: "That isn't a file.")
        }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard size <= Self.maxReadBytes else { throw Refusal(message: "That file is larger than 2 MB.") }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            throw Refusal(message: "That file isn't text.")
        }
        guard line != nil || limit != nil else { return text }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        // (#1715) `line` / `limit` come from the agent: Int.min - 1 or start + Int.max would trap the app.
        let start = min(max(1, line ?? 1) - 1, lines.count)
        guard start < lines.count else { return "" }
        let end = start + min(max(0, limit ?? Int.max), lines.count - start)
        return lines[start..<end].joined(separator: "\n")
    }

    public func write(path: String, content: String) throws {
        guard content.utf8.count <= Self.maxWriteBytes else { throw Refusal(message: "That text is larger than 2 MB.") }
        let url = try resolve(path, mustExist: false)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            throw Refusal(message: "That is a folder.")
        }
        do {
            try Data(content.utf8).write(to: url, options: .atomic)
        } catch {
            throw Refusal(message: "The file couldn't be written.")
        }
    }
}
