//
//  PhoneDemoPictures.swift
//  AerePhoneKit
//
//  (Media in chats, 2026-12-25) The two drawings in the chats of the Mac that isn't there (`PhoneDemo`), as png files.
//

import AereAgentKit
import Foundation

enum PhoneDemoPictures {
    static let bridge = "aere-media:bridge.png", garden = "https://porto.example/garden.png"

    /// `isPressed`: the garden is on a website the agent didn't read, so it waits for the person.
    static func answer(_ ask: RemoteMediaAsk, isPressed: Bool) -> RemoteMedia {
        guard let picture = [bridge: (bridgeData, 640.0, 420.0), garden: (gardenData, 480.0, 480.0)][ask.target], let data = Data(base64Encoded: picture.0, options: .ignoreUnknownCharacters) else { return RemoteMedia(.missing) }
        guard ask.target == bridge || isPressed else { return RemoteMedia(.asks) }
        var media = RemoteMedia(.here, type: .png)
        (media.width, media.height, media.bytes) = (picture.1, picture.2, data.count)
        if ask.part?.from == 0 { media.part = .init(from: 0, total: data.count, mark: "1", type: ask.part?.of == .small ? .jpeg : .png, data: data) }
        return media
    }

    static func bridgeFile() -> Data { Data(base64Encoded: bridgeData, options: .ignoreUnknownCharacters) ?? Data() }
    static func gardenFile() -> Data { Data(base64Encoded: gardenData, options: .ignoreUnknownCharacters) ?? Data() }

    private static let bridgeData = """
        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
        """

    private static let gardenData = """
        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
        """
}
