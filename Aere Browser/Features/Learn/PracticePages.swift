//
//  PracticePages.swift
//  Aere Browser
//
//  (Learn Aere) The made-up tabs of the practice Space. Their addresses end in .example (reserved: nobody can own one) and
//  their pages are written here, so practising asks the network for nothing.
//

import AppKit
import Foundation

/// A made-up page.
struct PracticePage: Equatable {
    var host: String
    var title: String
    var heading: String
    var text: String
    /// Its colour and what is drawn on it, as SVG.
    var color: String
    var drawing: String

    var url: URL { URL(string: "https://\(host).example/")! }

    static let kyoto = PracticePage(
        host: "slowtravel", title: "Kyoto in autumn", heading: "Kyoto in autumn",
        text: "The maples turn from the hills down. Come in the last week of November, walk early, and leave the famous temples for a rainy day.",
        color: "#ec9576",
        drawing: "<circle cx='300' cy='70' r='34' fill='#f6e08f' stroke='#23211d' stroke-width='3'/><path d='M0 230 Q90 130 190 200 T400 170 V270 H0Z' fill='#9dc7a4' stroke='#23211d' stroke-width='3'/><path d='M120 232V150M80 150h80M88 170h64M104 150v82M136 150v82' fill='none' stroke='#23211d' stroke-width='6' stroke-linecap='round'/>")
    static let flights = PracticePage(
        host: "farefinder", title: "Flights to Osaka", heading: "Flights to Osaka",
        text: "Tuesday mornings are quietest. Eleven hours, one meal, and a window seat on the left for the mountains.",
        color: "#8db2e8",
        drawing: "<path d='M40 190 L330 70 L270 200 L205 160 L165 215 L160 150Z' fill='#fffdf7' stroke='#23211d' stroke-width='4' stroke-linejoin='round'/><path d='M160 150 L330 70' stroke='#23211d' stroke-width='3'/>")
    static let miso = PracticePage(
        host: "homecooking", title: "Miso soup, properly", heading: "Miso soup, properly",
        text: "Never let it boil once the miso is in. Everything else is up to you.",
        color: "#f6e08f",
        drawing: "<path d='M90 130h220q0 90-110 90T90 130Z' fill='#d0523f' stroke='#23211d' stroke-width='4'/><path d='M150 105q-14-22 0-40M200 105q-14-22 0-40M250 105q-14-22 0-40' fill='none' stroke='#23211d' stroke-width='4' stroke-linecap='round'/>")
    static let ryokan = PracticePage(
        host: "oldinns", title: "An inn with a garden", heading: "An inn with a garden",
        text: "Eight rooms, a bath of cedar, and breakfast at seven.", color: "#9dc7a4",
        drawing: "<path d='M60 130 L200 60 L340 130Z' fill='#8db2e8' stroke='#23211d' stroke-width='4'/><path d='M90 130h220v95H90Z' fill='#fffdf7' stroke='#23211d' stroke-width='4'/><path d='M200 130v95M90 178h220' stroke='#23211d' stroke-width='3'/>")
    static let trains = PracticePage(
        host: "railtimes", title: "Trains to Kyoto", heading: "Trains to Kyoto",
        text: "Every quarter of an hour. Sit on the right for the sea.", color: "#8db2e8",
        drawing: "<path d='M20 200V120q0-30 40-30h200q80 0 120 110Z' fill='#fffdf7' stroke='#23211d' stroke-width='4'/><path d='M20 200h370M60 115h40v30H60ZM130 115h40v30h-40ZM200 115h40v30h-40Z' fill='none' stroke='#23211d' stroke-width='4'/>")
    static let ramen = PracticePage(
        host: "bowlandspoon", title: "Ramen at home", heading: "Ramen at home",
        text: "The stock takes a day. The rest takes ten minutes.", color: "#ec9576",
        drawing: "<path d='M80 120h240q0 105-120 105T80 120Z' fill='#fffdf7' stroke='#23211d' stroke-width='4'/><path d='M230 118 L330 40M250 118 L350 52' stroke='#23211d' stroke-width='5' stroke-linecap='round'/>")
    static let lamp = PracticePage(
        host: "goodlight", title: "Desk lamps, compared", heading: "Desk lamps, compared",
        text: "Warm light in the evening, and a switch you can find in the dark.", color: "#f6e08f",
        drawing: "<path d='M120 225h110M175 225 L140 130 L240 70' fill='none' stroke='#23211d' stroke-width='6' stroke-linecap='round'/><path d='M215 40 L300 90 L250 130Z' fill='#d0523f' stroke='#23211d' stroke-width='4'/>")
    static let keyboard = PracticePage(
        host: "quietkeys", title: "A quieter keyboard", heading: "A quieter keyboard",
        text: "Your neighbours will thank you.", color: "#9dc7a4",
        drawing: "<rect x='60' y='90' width='280' height='110' rx='14' fill='#fffdf7' stroke='#23211d' stroke-width='4'/><path d='M90 120h28M136 120h28M182 120h28M228 120h28M274 120h28M90 148h28M136 148h28M182 148h28M228 148h28M274 148h28M130 176h140' stroke='#23211d' stroke-width='10' stroke-linecap='round'/>")

    /// The tabs of the first two moves, top first, and the ones that pile up for the third.
    static let first: [PracticePage] = [kyoto, flights, miso]
    static let pile: [PracticePage] = [ryokan, trains, ramen, lamp, keyboard]
    static let all = first + pile
    /// What Group Tabs makes of them, as the on-device model would name it.
    static let groups: [(name: String, pages: [PracticePage])] = [
        ("Japan Trip", [kyoto, flights, ryokan, trains]), ("Dinner", [miso, ramen]), ("Desk", [lamp, keyboard]),
    ]

    static func page(at url: URL?) -> PracticePage? { url.flatMap { url in all.first { $0.url.host() == url.host() } } }

    /// The page at `url` for a tab of a practice window; nil for any other tab.
    @MainActor
    static func html(for url: URL, profileID: UUID) -> String? {
        guard profiles.contains(profileID) else { return nil }
        return page(at: url)?.html
    }

    @MainActor
    static func isPractice(_ url: URL, profileID: UUID) -> Bool { profiles.contains(profileID) && page(at: url) != nil }

    /// The page's icon in the sidebar: a dot of its colour. Drawn here, as nothing of a practice page is fetched.
    @MainActor
    static func icon(for url: URL?, profileID: UUID) -> NSImage? {
        guard !profiles.isEmpty, profiles.contains(profileID), let page = page(at: url) else { return nil }
        if let icon = icons[page.host] { return icon }
        let hex = Int(page.color.dropFirst(), radix: 16) ?? 0
        let color = NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        let icon = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { _ in
            let dot = NSBezierPath(ovalIn: NSRect(x: 2.5, y: 2.5, width: 27, height: 27))
            color.setFill()
            dot.fill()
            NSColor(srgbRed: 0.137, green: 0.129, blue: 0.114, alpha: 1).setStroke()
            dot.lineWidth = 3
            dot.stroke()
            return true
        }
        icons[page.host] = icon
        return icon
    }

    @MainActor private static var icons: [String: NSImage] = [:]

    /// The throwaway profiles of the practice windows open now.
    @MainActor static var profiles: Set<UUID> = []

    var html: String {
        """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>\(title)</title>
        <style>
        :root{color-scheme:light dark;--paper:#fffdf7;--ink:#23211d;--soft:#6b675e}
        @media (prefers-color-scheme:dark){:root{--paper:#232220;--ink:#efece4;--soft:#aba69a}}
        *{box-sizing:border-box;margin:0}body{background:var(--paper);color:var(--ink);font:17px/1.55 ui-rounded,system-ui,sans-serif}
        header{display:flex;align-items:center;gap:10px;padding:16px 28px;border-bottom:1.5px solid color-mix(in srgb,var(--ink) 16%,transparent);font-weight:700;font-size:15px}
        header i{width:18px;height:18px;border-radius:50%;background:\(color);border:2px solid var(--ink)}
        main{max-width:760px;margin:0 auto;padding:44px 28px 60px;display:grid;gap:26px}
        h1{font:italic 700 clamp(30px,6vw,52px)/1.08 ui-serif,Georgia,serif;text-wrap:balance}p{max-width:34em;color:var(--soft)}
        figure{border:2.5px solid var(--ink);border-radius:18px;overflow:hidden;background:\(color)}svg{display:block;width:100%;height:auto}
        </style></head><body><header><i></i>\(host).example</header>
        <main><h1>\(heading)</h1><p>\(text)</p>
        <figure><svg viewBox="0 0 400 270" preserveAspectRatio="xMidYMid slice" role="img" aria-label="A drawing">\(drawing)</svg></figure></main></body></html>
        """
    }
}

// MARK: - Sorting them

extension PracticePage {
    /// Group Tabs in the practice window: the threads show as with the on-device model, but the groups are written down here,
    /// so nothing waits for the model and the answer is the same every time.
    static func sort(_ tabs: [TidyTab], onProgress: @MainActor (TidyProgress) -> Void) async throws -> TidyTabsPlanner.Outcome {
        let pace = AereLaunchOptions.current.isXCTestHost ? 0.05 : 1
        func ids(_ pages: [PracticePage]) -> [String] {
            tabs.filter { tab in pages.contains { $0.url.host() == tab.host } }.map(\.id)
        }
        let found = groups.map { TidyGroup(name: $0.name, ids: ids($0.pages)) }.filter { $0.ids.count >= 2 }
        try await Task.sleep(for: .seconds(0.4 * pace))
        onProgress(.related(found.map(\.ids)))
        for count in found.indices {
            try await Task.sleep(for: .seconds(0.5 * pace))
            onProgress(.named(Array(found.prefix(count + 1))))
        }
        try await Task.sleep(for: .seconds(0.4 * pace))
        let grouped = Set(found.flatMap(\.ids))
        return .init(plan: TidyPlan(groups: found, ungrouped: tabs.map(\.id).filter { !grouped.contains($0) }), calls: 0, batches: 0,
                     usedMergePass: false)
    }
}
