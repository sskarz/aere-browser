//
//  TopTabsLayout.swift
//  Aere Browser
//
//  (Tabs on top) Where everything stands in the two lines across the top, worked out from numbers alone.
//  First line, the same in every Space: window buttons, Spaces, navigation, Favorites, the address, tools.
//  Second line, the Space's tabs: Agents, what is pinned, a thin line, Today with the newest at the right.
//

import CoreGraphics
import Foundation

nonisolated enum TopTabs {
    /// The band inside the Space's frame, down to the page card's top edge.
    static let bandHeight: CGFloat = 73
    /// The first line's middle, the tabs' top and height (in the band).
    static let toolsMidY: CGFloat = 16
    static let tabsY: CGFloat = 40
    static let tabHeight: CGFloat = 33
    /// How far a tab reaches over the page card's edge, so that the open one runs into the page.
    static let join: CGFloat = 2.5
    /// Room under the tabs while the band floats over the page.
    static let floatingFoot: CGFloat = 9
    static let inset: CGFloat = 12

    static let pillHeight: CGFloat = 32
    static let pillWidest: CGFloat = 560
    static let pillNarrowest: CGFloat = 150
    static let favoriteStep: CGFloat = 32
    static let dotWidth: CGFloat = 28

    static let tabWidest: CGFloat = 196
    static let tabNarrowest: CGFloat = 84
    static let openTabWidth: CGFloat = 160
    /// Folder names show while each of Today's tabs keeps this much.
    static let roomyTab: CGFloat = 128
    static let gap: CGFloat = 3
    /// A name is typed over in its tab from this width on; otherwise in a card.
    static let roomToType: CGFloat = 120
    static let iconWidth: CGFloat = 34
    static let folderIconWidth: CGFloat = 38
    static let folderWidest: CGFloat = 138
    /// A tab of a closed folder that is open on the page stands beside the folder.
    static let memberWidth: CGFloat = 140
    static let memberNarrow: CGFloat = 104
    static let agentsWidth: CGFloat = 84
    /// Pinned things take no more than this share of the line; the rest scrolls.
    static let pinnedShare: CGFloat = 0.4

    static let agentsColumnWidth: CGFloat = 240
    /// Narrower windows show the Space they are in, Back, the address, the agent and the menu.
    static let narrowWindow: CGFloat = 900
    /// How far the tabs move when another Space comes in: a sidebar's width. The whole window's would be a race.
    static let slideWidth: CGFloat = 252

    // MARK: First line

    struct FirstLineInput {
        var width: CGFloat
        /// Where the header (window buttons, navigation) ends.
        var headerMaxX: CGFloat
        var favorites: Int
        /// The tools at the right end, from the right edge inwards.
        var tools: [CGFloat]
    }

    struct FirstLine: Equatable {
        var tools: [CGRect] = []
        var favorites: CGRect = .zero
        var favoritesShown = 0
        var pill: CGRect = .zero
    }

    static func firstLine(_ input: FirstLineInput) -> FirstLine {
        var line = FirstLine()
        var right = input.width - inset
        for width in input.tools {
            right -= width
            line.tools.append(CGRect(x: right, y: toolsMidY - 14, width: max(0, width), height: 28))
            if width > 0 { right -= 2 }
        }
        right -= 6
        var left = input.headerMaxX + 8
        // The address keeps a useful width; Favorites take what is left of the room before its middle.
        let room = right - left - pillNarrowest * 1.6 - 8
        line.favoritesShown = input.width < narrowWindow ? 0 : min(input.favorites, max(0, Int(room / favoriteStep)))
        if line.favoritesShown > 0 {
            let width = CGFloat(line.favoritesShown) * favoriteStep
            line.favorites = CGRect(x: left, y: toolsMidY - 15, width: width, height: 30)
            left += width + 8
        }
        let width = max(0, min(pillWidest, right - left))
        // In the window's middle where that is free.
        let x = min(max(left, (input.width - width) / 2), max(left, right - width))
        line.pill = CGRect(x: x.rounded(), y: toolsMidY - pillHeight / 2, width: width.rounded(.down), height: pillHeight)
        return line
    }

    // MARK: Second line

    enum Piece: Equatable {
        /// A tab in Today, or a chat or Learn Aere standing there.
        case tab(isOpen: Bool)
        case icon
        /// `name`: how wide its name is drawn (its count included).
        case folder(name: CGFloat)
        /// An open tab of a closed folder.
        case member
    }

    struct TabsInput {
        /// From the line's start to the last tool's place.
        var room: CGFloat
        var pinned: [Piece]
        /// Left to right: the newest last.
        var today: [Piece]
        /// While tabs are being closed one after the other nothing gets wider, and folder names stay as they are.
        var held: Held? = nil
    }

    struct Held: Equatable {
        var tab: CGFloat
        var named: Bool
    }

    struct Tabs: Equatable {
        var pinned: [CGRect] = []
        /// As wide as the pinned part may be; more scrolls inside it.
        var pinnedShown: CGFloat = 0
        var pinnedLength: CGFloat = 0
        var today: [CGRect] = []
        var todayShown: CGFloat = 0
        var todayLength: CGFloat = 0
        var tab: CGFloat = tabWidest
        var named = true
        /// More tabs than fit: they scroll, and a button with their number stands behind them.
        var overflows = false
    }

    /// One of Today's rows, for the order they stand in.
    struct Place {
        /// Of a folder, and right beside it.
        var isPeek = false
        /// Its Split View.
        var group: UUID?
    }

    /// Today's list has the newest on top; the line has it at the right end. What belongs together keeps its order: a folder and
    /// what stands beside it, the panes of a split. Returns the list's places from left to right.
    static func leftToRight(_ rows: [Place]) -> [Int] {
        var runs: [[Int]] = []
        for (index, row) in rows.enumerated() {
            let goesOn = index > 0 && (row.isPeek || row.group != nil && row.group == rows[index - 1].group)
            if goesOn { runs[runs.count - 1].append(index) } else { runs.append([index]) }
        }
        return runs.reversed().flatMap { $0 }
    }

    static let countWidth: CGFloat = 38
    /// The thin line between what is pinned and Today, with its air.
    static let seam: CGFloat = 10

    static func tabs(_ input: TabsInput) -> Tabs {
        let loose = input.today.filter { if case .tab = $0 { true } else { false } }.count
        func length(_ widths: [CGFloat]) -> CGFloat { widths.reduce(0, +) + gap * CGFloat(max(0, widths.count - 1)) }
        func fixed(_ pieces: [Piece], named: Bool, member: CGFloat) -> [CGFloat] {
            pieces.map { piece in
                switch piece {
                case .tab: 0
                case .icon: iconWidth
                case .folder(let name): named ? min(folderWidest, 50 + name) : folderIconWidth
                case .member: member
                }
            }
        }
        func solve(named: Bool) -> Tabs {
            var result = Tabs(named: named)
            var member = memberWidth
            var pinned = fixed(input.pinned, named: named, member: member)
            if input.room < narrowWindow - 200 {
                member = memberNarrow
                pinned = fixed(input.pinned, named: named, member: member)
            }
            result.pinnedLength = length(pinned)
            result.pinnedShown = min(result.pinnedLength, (input.room * pinnedShare).rounded(.down))
            var x: CGFloat = 0
            result.pinned = pinned.map { width in
                defer { x += width + gap }
                return CGRect(x: x, y: 0, width: width, height: tabHeight)
            }
            let before = result.pinnedShown > 0 ? result.pinnedShown + seam : 0
            let others = fixed(input.today, named: named, member: member)
            let fixedLength = length(others)
            var room = max(0, input.room - before)
            result.overflows = fixedLength + CGFloat(loose) * tabNarrowest > room
            if result.overflows { room = max(0, room - countWidth - gap) }
            let fair = loose > 0 ? ((room - fixedLength) / CGFloat(loose)).rounded(.down) : tabWidest
            result.tab = result.overflows ? tabNarrowest : min(tabWidest, fair)
            if let held = input.held { result.tab = min(result.tab, held.tab) }
            x = 0
            result.today = zip(input.today, others).map { piece, other in
                let width: CGFloat = if case .tab(let isOpen) = piece { isOpen && result.overflows ? openTabWidth : result.tab } else { other }
                defer { x += width + gap }
                return CGRect(x: x, y: 0, width: width, height: tabHeight)
            }
            result.todayLength = max(0, x - gap)
            result.todayShown = min(result.todayLength, room)
            return result
        }
        if let held = input.held { return solve(named: held.named) }
        let named = solve(named: true)
        return loose == 0 && !named.overflows || (!named.overflows && named.tab >= roomyTab) ? named : solve(named: false)
    }
}
