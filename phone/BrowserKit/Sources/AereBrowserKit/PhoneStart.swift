//
//  PhoneStart.swift
//  AereBrowserKit
//
//  (New look, 2026-12-25) What somebody without a Mac picks in the first run: the color of their Space, and the sites that stand ready above
//  the thumb (docs/features/iphone-first-run.md).
//

import Foundation

public nonisolated struct PhoneStart: Equatable, Sendable {
    public nonisolated struct Site: Identifiable, Equatable, Sendable {
        public let name: String
        public let url: URL
        public var id: URL { url }
    }

    public nonisolated enum Paint: String, CaseIterable, Identifiable, Sendable {
        case coral, blue, green, yellow, violet
        public var id: Self { self }
        public var name: String { rawValue.capitalized }
        public var look: PhoneLook { PhoneLook(theme: "paper", color: color.encoded, icon: nil) }
        var color: SpaceColor {
            let rgb: UInt32 = switch self {
            case .coral: 0xE98A6B
            case .blue: 0x6E9FE3
            case .green: 0x7FBB8A
            case .yellow: 0xE6B94A
            case .violet: 0xA58BDD
            }
            return SpaceColor(stops: [SpaceColor.stop(rgb: rgb)])
        }
    }

    public var paint = Paint.coral
    /// What somebody gets who picks nothing: that alone doesn't make the Space theirs (`isUntouched`).
    static let plain = Paint.coral.color.encoded
    /// In the order they were picked.
    public private(set) var sites: [Site] = []

    public init() {}

    public mutating func pick(_ site: Site) {
        if let index = sites.firstIndex(of: site) { sites.remove(at: index) } else { sites.append(site) }
    }

    /// Sites many people open every day.
    public static let offered = [("YouTube", "https://www.youtube.com"), ("Gmail", "https://mail.google.com"), ("Reddit", "https://www.reddit.com"), ("Instagram", "https://www.instagram.com"),
                                 ("Wikipedia", "https://www.wikipedia.org"), ("X", "https://x.com"), ("GitHub", "https://github.com"), ("Spotify", "https://open.spotify.com")]
        .map { Site(name: $0.0, url: URL(string: $0.1)!) }
}

extension PhoneSidebar {
    /// The Space the person is in gets the color, and their profile the sites.
    public nonisolated mutating func begin(with start: PhoneStart) {
        guard let index = spaces.firstIndex(where: { $0.id == current }) else { return }
        spaces[index].color = start.paint.color.encoded
        for site in start.sites {
            favorite(open(site.url, title: site.name, behind: true))
        }
    }
}
