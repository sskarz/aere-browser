//
//  PhoneDemoKinds.swift
//  AerePhoneKit
//
//  (Media in chats, 2026-12-25) For trying the app out (`-demo YES -page media`, Debug builds): a chat of the pretend Mac with a picture,
//  video or sound in every state there is, slow ones, broken ones and ones that change. A message in it gets an answer that is written
//  while one watches.
//

#if DEBUG
import AereAgentKit
import Foundation

enum PhoneDemoKinds {
    static let chat = UUID()
    /// The agent writes this file again with every answer.
    static let chart = "out/chart.png"

    private static func entry(_ id: Int, _ kind: String, _ text: String) -> RemoteEntry { RemoteEntry(id: id, kind: kind, text: text) }

    static func talk() -> RemoteChat {
        var sent = entry(1, "user", "What is on these?")
        sent.files = ["tall.png", "notes.txt", "clear.png"]
        sent.media = [.init(target: "aere-file:tall", words: "tall.png"), .init(target: "aere-file:clear", words: "clear.png")]
        var step = entry(2, "activity", "Took a screenshot"), tool = RemoteTool(id: "shot", title: "Take a screenshot", kind: "other", status: "completed")
        tool.media = [.init(target: "aere-media:step.png", words: "screen.png"), .init(target: "https://asks.example/k.png", words: "The same as in the answer")]
        step.activity = RemoteActivity(tools: [tool])
        let old = (3..<12).map { entry($0, $0 % 2 == 1 ? "user" : "agent", $0 % 2 == 1 ? "And number \($0)?" : "Number \($0) comes late and without its size:\n\n![Late \($0)](https://late.example/\($0).png)\n\nWhat stands below must not move.") }
        let kinds = entry(12, "agent", """
            One alone:

            ![The bridge](aere-media:bridge.png)

            Tall, wide, and one to see through:

            ![Tall](aere-media:tall.png) ![Wide](aere-media:wide.png) ![Clear](aere-media:clear.png)

            One that moves, and one that is written again:

            ![A ball](aere-media:ball.gif) ![The chart](\(chart))

            Three that wait for a press, two of one website:

            ![A keyboard with a name so long that it can never fit beside its website](https://asks.example/k.png) ![Another](https://asks.example/2.png) ![Elsewhere](https://pictures.a-very-long-name-of-a-website.example/3.png)

            What can go wrong:

            ![Out of reach](https://offline.example/a.png) ![Not there](https://gone.example/a.png) ![gone.png](/tmp/gone.png) ![Only there](~/Documents/plan.png) ![A page](https://page.example/) ![Can\u{2019}t be drawn](aere-media:broken.jpg) ![Never answers](https://never.example/a.png)

            A picture that is a link: [![Watch](aere-media:wide.png)](https://example.com/)
            """)
        let sounds = entry(13, "agent", """
            Sounds and videos:

            ![A tone](aere-media:tone.wav) ![A second one](aere-media:tone2.wav) ![On a website](https://web.example/song.mp3)

            ![A film nothing plays](aere-media:broken.mp4) ![A film on a website](https://web.example/film.mp4)

            | Kind | Picture |
            |---|---|
            | In a table | ![small](aere-media:bridge.png) |
            """)
        var chat = RemoteChat(id: chat, project: RemoteWire.noProject, revision: 1, state: RemoteChatState(title: "Every kind", agent: "claude", agentName: "Claude Code", status: "ready"),
                              entries: [sent, step] + old + [kinds, sounds])
        chat.sizes = ["aere-media:bridge.png": [640, 420], "aere-media:tall.png": [300, 1500], "aere-media:wide.png": [1800, 120], "aere-media:clear.png": [400, 400]]
        return chat
    }

    /// Nil: no answer ever comes. `count`: how often it was pressed, and how many answers were written.
    static func answer(_ ask: RemoteMediaAsk, pressed: Set<String>, tries: Int, answers: Int) -> (RemoteMedia, after: Double)? {
        let target = ask.target, host = URL(string: target)?.host() ?? "", isOpen = pressed.contains { URL(string: $0)?.host() == host }
        let name = target.split(whereSeparator: { ":/".contains($0) }).last.map { String($0.prefix { $0 != "." }) } ?? ""
        func file(_ data: Data, _ type: AgentMediaType, _ size: (Double, Double)? = nil, moves: Bool = false, mark: String = "1") -> RemoteMedia {
            var media = RemoteMedia(.here, type: type)
            (media.width, media.height, media.bytes, media.mark) = (size?.0, size?.1, data.count, mark)
            if moves { media.moves = true }
            if let part = ask.part, part.from <= data.count {
                media.part = .init(from: part.from, total: data.count, mark: mark, type: type, data: Data(data.dropFirst(part.from).prefix(RemoteWire.maxPartBytes)))
            }
            return media
        }
        func picture(_ name: String, mark: String = "1") -> RemoteMedia {
            switch name {
            case "tall": file(data(tall), .png, (300, 1500))
            case "wide": file(data(wide), .png, (1800, 120))
            case "clear": file(data(clear), .png, (400, 400))
            case "ball": file(data(ball), .gif, (240, 160), moves: true)
            case "garden": file(PhoneDemoPictures.gardenFile(), .png, (480, 480), mark: mark)
            default: file(PhoneDemoPictures.bridgeFile(), .png, (640, 420), mark: mark)
            }
        }
        switch host {
        case "never.example": return nil
        case "late.example": return (picture(name == "4" || name == "8" ? "garden" : "bridge"), 1.5 + Double(name.count))
        case "asks.example", "pictures.a-very-long-name-of-a-website.example": return isOpen ? (picture(name == "k" ? "garden" : "bridge"), ask.press == nil ? 0.1 : 1.5) : (RemoteMedia(.asks), 0.1)
        case "offline.example": return tries > 1 ? (picture("garden"), 0.8) : (RemoteMedia(.offline), 0.8)
        case "gone.example": return (RemoteMedia(.missing), 0.4)
        case "page.example": return (RemoteMedia(.link), 0.4)
        case "web.example":
            var media = RemoteMedia(.web, type: name == "song" ? .mp3 : .mp4)
            if ask.press == .show { media.address = target }
            return (media, ask.press == nil ? 0.1 : 2)
        default: break
        }
        switch target {
        case "/tmp/gone.png": return (RemoteMedia(.missing), 0.1)
        case "~/Documents/plan.png": return ask.press == nil ? (RemoteMedia(.asks), 0.1) : (RemoteMedia(.there), 0.3)
        case chart: return (picture(answers % 2 == 0 ? "garden" : "bridge", mark: "\(answers)"), 0.3)
        case "aere-media:broken.jpg": return (file(Data(repeating: 7, count: 900), .jpeg, (300, 200)), 0.1)
        case "aere-media:broken.mp4": return (file(Data(repeating: 7, count: 600_000), .mp4), 0.4)
        case "aere-media:tone.wav": return (file(low, .wav), ask.part?.of == .whole ? 0.7 : 0.1)
        case "aere-media:tone2.wav": return (file(high, .wav), 0.1)
        default: return (picture(name), 0.1)
        }
    }

    /// What it writes, as it grows. Each time it names the chart again.
    static func words(_ answers: Int) -> [String] {
        let all = "Here is the chart as it is now:\n\n![The chart](\(chart)) and ![one more](https://late.example/new\(answers).png) in the same line.\n\nThat was all."
        return [12, 40, 52, 70, 90, 118, 128, all.count].map { String(all.prefix($0)) }
    }

    /// A long answer, word by word.
    static let long: [String] = {
        let part = "The ink line is drawn by the system now, so it stays smooth while an answer comes in. That took **three** changes:\n\n- the pen stays at the right end\n- the paper slides away below it\n- the old ink fades at the left\n\n```swift\nfeed.configure(geometry: geometry, ink: ink)\nfeed.start()\n```\n\nI looked at it in light and in dark, and with less motion it stands still.\n\n"
        return String(repeating: part, count: 5).components(separatedBy: " ")
    }()

    private static let low = tone(440), high = tone(660)

    /// Twenty seconds.
    private static func tone(_ pitch: Double) -> Data {
        func number(_ value: UInt32, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        let rate = 16_000, count = rate * 20
        let samples = (0..<count).map { UInt8(clamping: 128 + Int(40 * sin(2 * .pi * pitch * Double($0) / Double(rate)))) }
        return Data(Array("RIFF".utf8) + number(UInt32(36 + count), 4) + Array("WAVEfmt ".utf8) + number(16, 4) + number(1, 2) + number(1, 2) + number(UInt32(rate), 4)
            + number(UInt32(rate), 4) + number(1, 2) + number(8, 2) + Array("data".utf8) + number(UInt32(count), 4)) + Data(samples)
    }

    private static func data(_ text: String) -> Data { Data(base64Encoded: text, options: .ignoreUnknownCharacters) ?? Data() }

    private static let tall = """
        iVBORw0KGgoAAAANSUhEUgAAASwAAAXcAQMAAACibiE8AAAABlBMVEXw4sgmIx9eebJGAAABEklEQVR4nO3XMRLCIABEUWJllyvn2HZ6A7Ews+zwfv0GKNkxtETne9I1xuO3o/7Pju89b7kUwzAMwz
        AMw9Zkk5/7K/U2aYdsZwzDMAzDMAzrYLazlMt2xjAMwzAMw7AOZjtLuWxnDMMwDMMwDOtgtrOUy3bGMAzDMAzDsA5mO0u5bGcMwzAMwzAM62C2s5TLdsYwDMMwDMOwDmY7S7lsZwzDMAzDMAzrYLaz
        lMt2xjAMwzAMw7AOZjtLuWxnDMMwDMMwDOtgtrOUy3bGMAzDMAzDsA5mO0u5bGcMwzAMwzAM62C2s5TLdsYwDMMwDMOwDmY7S7lsZwzDMAzDMAzrYLazlMt2xjAMwzAMw7AOZjtv2QfqqdAPZg3kag
        AAAABJRU5ErkJggg==
        """

    private static let wide = """
        iVBORw0KGgoAAAANSUhEUgAABwgAAAB4AQMAAADc2DSKAAAABlBMVEXS4dcmIx9bxytiAAACDElEQVR4nO3YsY0cQQxE0bqCDHmaAGRcKBPahXahbAgbgCDJYEsBaPXRhSbpsN+4B/A+VpqZmZmZmZ
        mZOWS89vuJtCS9fZa/1zqLlqQvRd21zmL9OT/LP9b3o2hJ+ro+f9Q6j/q29vNE/jk6544l6ar32/p2Fi1Jv9b3Z62zaCnp3zNAS9LP9f1R6yw2uTR3vQMCBKClpAABaGl7cfAMChCAPS5NUIAAtJQU
        IAD//tdXRIAAtJQUIAB7XJqgAAFoKSlAAFr7iwNnUoAA7HFprnomBAhAKypAAFpRAQLQigoQgD0uzV3PhAABaEUFCEBre3HMzzQvssWlSQoQgFZUgAB0VoAAtKICBGCLS5MUIACtqAAB6P3FgTMqQA
        C2uDRXvSICBKCzAgSgswIEoLMCBGCLS3PXKyJAADorQAB6e3HMzzSvssOliQoQgM4KEIDOChCAzgoQgB0uTVSAAHRWgAD09uLAmRUgADtcmqseGQEC0FkBAtBZAQLQWQECsMOlueuRESAAnRUgAL27
        OOZnmpfZ4NJkBQhAZwUIQGcFCMJHPTICBGCDS5MVIACdFSAAvbs4cO4uDp4NLs1VOyRAADorQAD6fe31+Tw6K0AANrg0d+2QAAHorAAB6I/aIQEyP9P8AxtcmrWvWrsD5P9TftYOCRCAu4sDp/yoHR
        IgAFP+L3OcmZmZmZmZkX4DI/p89brLRlwAAAAASUVORK5CYII=
        """

    private static let clear = """
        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
        Lrlxx+YC9JAAAAAASUVORK5CYII=
        """

    private static let ball = """
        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
        """
}
#endif
