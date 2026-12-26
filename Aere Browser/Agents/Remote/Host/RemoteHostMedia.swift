//
//  RemoteHostMedia.swift
//  Aere Browser
//
//  (Media in chats, 2026-12-25) Gives a phone the pictures, videos and sounds of a chat it looks at (docs/features/chat-media.md, "On
//  the iPhone"). Only what the chat itself names, found by the chat's own desk, so the same rules hold as on this Mac's screen: a picture
//  of a site the agent didn't read waits for a press here and there, and a press on either counts for both.
//

import AereAgentKit
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class RemoteHostMedia {
    static let shared = RemoteHostMedia()

    /// A chat whose agent doesn't run has no desk of its own. Kept while a phone looks at it.
    private var savedDesks: [UUID: AgentPaneMediaDesk] = [:]
    /// What a target of a chat is, once it was found in there.
    private var named: [UUID: [String: Named]] = [:]
    /// The answers whose pictures are all in there: each is read once.
    private var read: [UUID: [Int: Int]] = [:]
    private let pictures = NSCache<NSString, RemoteHostPicture>()

    private init() { pictures.totalCostLimit = 48 * 1024 * 1024 }

    private enum Named {
        /// Of an answer or a step.
        case item(AgentPaneMediaItem)
        /// Went with the person's message.
        case sent(AgentPaneMediaItem, URL, AgentMediaType)
    }

    func desk(of chat: UUID) -> AgentPaneMediaDesk? {
        switch RemoteHostChats.find(chat) {
        case .live(let chat): return chat.media
        case .asleep where RemoteHostProjects.copy(of: chat) == nil: return nil
        // (`.asleep`: its agent can't open it, and Aere's copy of what was said stands in.)
        case .saved, .asleep:
            if let desk = savedDesks[chat] { return desk }
            if savedDesks.count >= 8 {
                let watched = RemoteHost.shared.watchedOnPhones
                savedDesks = savedDesks.filter { watched.contains($0.key) }
            }
            let desk = AgentPaneMediaDesk.ofSaved(chat)
            savedDesks[chat] = desk
            return desk
        case nil: return nil
        }
    }

    // MARK: What a chat names

    /// Nil: nothing in the chat has this address, whoever asks for it.
    private func find(_ target: String, in chat: UUID) -> Named? {
        if let known = named[chat]?[target] { return known }
        let entries: [AgentPaneEntry] = switch RemoteHostChats.find(chat) {
        case .live(let chat): chat.entries
        case .saved(let record): ProjectChatStore.kinds(record.entries).enumerated().map { AgentPaneEntry(id: $0.offset, kind: $0.element.kind) }
        // (A copy has no steps' pictures and none that went with a message, only those the answers name.)
        case .asleep: (RemoteHostProjects.copy(of: chat) ?? []).filter { $0.kind == "agent" }.map { AgentPaneEntry(id: $0.id, kind: .agent(text: $0.text)) }
        case nil: []
        }
        makeRoom(for: chat)
        for entry in entries.reversed() {
            var found: [(String, Named)] = []
            switch entry.kind {
            case .agent(let text) where text.contains("!["):
                guard read[chat]?[entry.id] != text.hashValue else { continue }
                read[chat, default: [:]][entry.id] = text.hashValue
                found = Self.items(in: text).map { ($0.target, .item($0)) }
            case .activity(let activity):
                found = activity.tools.filter { !$0.media.isEmpty }.flatMap(Self.items(of:)).map { ($0.target, .item($0)) }
            case .user where target.hasPrefix(RemoteMediaName.sentScheme):
                found = entry.attachments.compactMap { file in
                    let target = Self.target(of: file)
                    return Self.type(of: file).map { (target, .sent(AgentPaneMediaItem(target: target, words: file.name), file.fileURL, $0)) }
                }
            default: break
            }
            guard !found.isEmpty else { continue }
            named[chat, default: [:]].merge(found) { old, _ in old }
            if let known = named[chat]?[target] { return known }
        }
        return nil
    }

    private func makeRoom(for chat: UUID) { if named.count >= 32, named[chat] == nil { (named, read) = ([:], [:]) } }

    /// The chat is being opened, so what it names isn't here yet.
    private static func isComing(_ chat: UUID) -> Bool {
        switch RemoteHostChats.find(chat) {
        case .asleep: RemoteHostProjects.copy(of: chat) == nil
        case .live(let chat): chat.phase == .starting
        case .saved, nil: false
        }
    }

    private static func items(in text: String) -> [AgentPaneMediaItem] {
        guard text.contains("![") else { return [] }
        return AgentPaneMediaText.pieces(AgentPaneMarkdownParser.parse(text)).flatMap { piece -> [AgentPaneMediaItem] in if case .media(let items) = piece { items } else { [] } }
    }

    /// A step's, as a phone is told of them: what Aere keeps for the chat by its name only.
    static func items(of call: AgentChatToolCall) -> [AgentPaneMediaItem] {
        let kept = AgentPaneMediaDesk.rootFolder.path + "/"
        return AgentPaneMediaDesk.items(of: call).map { item in
            guard item.target.hasPrefix(kept) else { return item }
            return AgentPaneMediaItem(target: AgentPaneMediaItem.keptScheme + (item.target as NSString).lastPathComponent, words: item.words)
        }
    }

    static func names(of call: AgentChatToolCall) -> [RemoteMediaName]? {
        let names = call.media.isEmpty ? [] : items(of: call).map { RemoteMediaName(target: $0.target, words: $0.words) }
        return names.isEmpty ? nil : names
    }

    static func names(of files: [AgentPaneAttachment]) -> [RemoteMediaName]? {
        let names = files.filter { type(of: $0) != nil }.map { RemoteMediaName(target: target(of: $0), words: $0.name) }
        return names.isEmpty ? nil : names
    }

    private static func target(of file: AgentPaneAttachment) -> String { RemoteMediaName.sentScheme + file.id.uuidString }
    private static func type(of file: AgentPaneAttachment) -> AgentMediaType? {
        file.isPastedText ? nil : AgentMediaType(mime: file.mimeType) ?? AgentMediaType(fileName: file.name)
    }

    /// How large the chat's pictures are, as far as this is known without looking for them.
    func sizes(in chat: RemoteChat) -> [String: [Double]]? {
        guard let desk = desk(of: chat.id) else { return nil }
        makeRoom(for: chat.id)
        var sizes: [String: [Double]] = [:]
        for entry in chat.entries {
            let items = entry.kind == "agent" ? Self.items(in: entry.text)
                : ((entry.media ?? []) + (entry.activity?.tools ?? []).flatMap { $0.media ?? [] }).map { AgentPaneMediaItem(target: $0.target, words: $0.words) }
            for item in items {
                // (Read already: a phone asks for each of them next.)
                if entry.kind == "agent" { named[chat.id, default: [:]][item.target] = .item(item) }
                if item.kind != .audio, let size = desk.knownSize(of: item) { sizes[item.target] = [size.width, size.height] }
            }
        }
        return sizes.isEmpty ? nil : sizes
    }

    // MARK: Answering

    func answer(_ ask: RemoteMediaAsk, in chat: UUID) async -> RemoteMedia {
        guard ask.target.utf8.count <= RemoteWire.maxTargetBytes else { return RemoteMedia(.missing) }
        var tries = 0
        while Self.isComing(chat), find(ask.target, in: chat) == nil {
            tries += 1
            // (The phone asks again when the chat is there.)
            guard tries < 60 else { return RemoteMedia(.asks) }
            try? await Task.sleep(for: .milliseconds(300))
        }
        guard let desk = desk(of: chat), let named = find(ask.target, in: chat) else { return RemoteMedia(.missing) }
        switch named {
        case .sent(let item, let file, let type): return await give(item, file, type, part: ask.part, from: desk)
        case .item(let item):
            if ask.press == .again { desk.lookAfresh(item) }
            var found = await desk.find(item)
            if found == .asks, ask.press == .show {
                guard await !desk.needsItsMac(item) else { return RemoteMedia(.there) }
                desk.allow(item)
                found = await desk.find(item)
            }
            switch found {
            case .file(let file, let type): return await give(item, file, type, part: ask.part, from: desk)
            case .web(let address, let type):
                var out = RemoteMedia(.web, type: type)
                // The phone plays it from there itself, as WebKit does here.
                guard ask.press == .show else { return out }
                guard await AgentPaneMediaGate.finding.run(atMost: 10, { AgentPaneMediaPlayer.mayAsk(address) }) == true else { return RemoteMedia(.link, type: type) }
                out.address = address.absoluteString
                return out
            default: return RemoteMedia(Self.state(of: found))
            }
        }
    }

    private static func state(of found: AgentPaneMediaFound) -> RemoteMedia.State {
        switch found {
        case .file: .here
        case .web: .web
        case .asks: .asks
        // (A file that is no picture, video or sound: only that Mac's Finder shows it.)
        case .link(let address): address.isFileURL ? .there : .link
        case .offline: .offline
        case .missing: .missing
        }
    }

    private func give(_ item: AgentPaneMediaItem, _ file: URL, _ type: AgentMediaType, part: RemoteMediaAsk.Part?, from desk: AgentPaneMediaDesk) async -> RemoteMedia {
        guard let stamp = await RemoteHostStamp.of(file) else { return RemoteMedia(.missing) }
        guard type.kind == .picture || stamp.bytes <= RemoteWire.maxFileBytes else { return RemoteMedia(.there, type: type) }
        var out = RemoteMedia(.here, type: type)
        (out.bytes, out.mark) = (stamp.bytes, stamp.mark)
        let wantsFile = part?.of == .whole && (type.kind != .picture || RemoteHostPicture.opensOnAPhone(type) && stamp.bytes <= AgentPaneMediaDesk.maxPictureBytes)
        if wantsFile { return await add(part, of: file, type, stamp, to: out) }
        if type.kind != .audio {
            let key = "\(file.path)|\(stamp.mark)|\(part?.of == .whole ? "large" : "small")" as NSString
            var made = pictures.object(forKey: key)
            if made == nil {
                guard let picture = await desk.picture(of: item, in: file, type) else {
                    // (WebM: there is no first picture before it is played.)
                    return type.kind == .video ? out : RemoteMedia(Self.state(of: desk.unshown(item)))
                }
                // Only what it is: nothing is made for that.
                guard part != nil else {
                    say(picture.size, moves: picture.moves, in: &out)
                    return out
                }
                let isLarge = part?.of == .whole
                made = await AgentPaneMediaGate.drawing.run(atMost: 30) {
                    let large = isLarge ? await AgentPanePicture.read(file, type, atMost: RemoteHostPicture.largeSide) : nil
                    return RemoteHostPicture(large ?? picture, mark: stamp.mark)
                } ?? nil
                guard let made else { return RemoteMedia(.offline) }
                pictures.setObject(made, forKey: key, cost: made.data.count)
            }
            if let made {
                say(made.size, moves: made.moves, in: &out)
                if let part { out.part = made.part(from: part.from) }
            }
        }
        return out
    }

    private func say(_ size: NSSize, moves: Bool, in out: inout RemoteMedia) {
        (out.width, out.height) = (size.width, size.height)
        if moves { out.moves = true }
    }

    private func add(_ part: RemoteMediaAsk.Part?, of file: URL, _ type: AgentMediaType, _ stamp: RemoteHostStamp, to out: RemoteMedia) async -> RemoteMedia {
        var out = out
        let from = max(0, min(part?.from ?? 0, stamp.bytes))
        guard let data = await stamp.read(file, from: from) else { return RemoteMedia(.missing) }
        out.part = .init(from: from, total: stamp.bytes, mark: stamp.mark, type: type, data: data)
        return out
    }

    func resetForTests() {
        savedDesks = [:]
        (named, read) = ([:], [:])
        pictures.removeAllObjects()
    }
}

/// Which version of a file it is.
nonisolated private struct RemoteHostStamp: Sendable {
    let bytes: Int
    let mark: String

    @concurrent static func of(_ file: URL) async -> RemoteHostStamp? {
        guard let about = try? FileManager.default.attributesOfItem(atPath: file.path), about[.type] as? FileAttributeType == .typeRegular,
              let bytes = (about[.size] as? NSNumber)?.intValue else { return nil }
        return RemoteHostStamp(bytes: bytes, mark: "\(Int(((about[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000))-\(bytes)")
    }

    @concurrent func read(_ file: URL, from: Int) async -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(from))) != nil else { return nil }
        let data = (try? handle.read(upToCount: RemoteWire.maxPartBytes)) ?? Data()
        // (It got shorter while it was read.)
        return data.isEmpty && from < bytes ? nil : data
    }
}

/// A picture as a phone gets it: a jpeg, or a png when one can see through it.
nonisolated final class RemoteHostPicture: @unchecked Sendable {
    let data: Data
    let type: AgentMediaType
    let size: NSSize
    let moves: Bool
    private let mark: String

    /// The longest side of one that is looked at alone, where its file is nothing for a phone.
    static let largeSide: CGFloat = 3000
    static let maxSeeThroughBytes = 1_500_000

    static func opensOnAPhone(_ type: AgentMediaType) -> Bool { [.png, .jpeg, .gif, .webp, .heic, .tiff].contains(type) }

    init?(_ picture: AgentPanePicture, mark: String) {
        var image = picture.image, type = AgentMediaType.jpeg
        var data = Self.isSeeThrough(image) ? nil : Self.write(image, as: .jpeg)
        if data == nil {
            type = .png
            data = Self.write(image, as: .png)
            while let made = data, made.count > Self.maxSeeThroughBytes, max(image.width, image.height) > 200, let smaller = Self.scaled(image, by: 0.6) {
                image = smaller
                data = Self.write(image, as: .png)
            }
        }
        guard let data else { return nil }
        (self.data, self.type, size, moves) = (data, type, picture.size, picture.moves)
        self.mark = mark + (max(picture.image.width, picture.image.height) > Int(AgentPanePicture.maxPixels) ? "l" : "s")
    }

    func part(from: Int) -> RemoteMedia.Part {
        let from = max(0, min(from, data.count))
        return .init(from: from, total: data.count, mark: mark, type: type, data: data.subdata(in: from..<min(data.count, from + RemoteWire.maxPartBytes)))
    }

    /// (Most screenshots could be seen through, and nowhere are.)
    static func isSeeThrough(_ image: CGImage) -> Bool {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return false }
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return true }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let alpha = context.data else { return true }
        return UnsafeRawBufferPointer(start: alpha, count: context.bytesPerRow * height).contains { $0 < 250 }
    }

    private static func write(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }

    private static func scaled(_ image: CGImage, by scale: CGFloat) -> CGImage? {
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
