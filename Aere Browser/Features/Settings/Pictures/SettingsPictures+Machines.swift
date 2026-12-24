//
//  SettingsPictures+Machines.swift
//  Aere Browser
//
//  (Your Machines, simpler, 2026-12-23) Two Macs find each other, show the same number, and then each lists the other's projects.
//

import AppKit

extension PictureKit {
    func yourMachines() -> PictureLayer {
        /// A project's row in a sidebar.
        func project(_ x: CGFloat, _ y: CGFloat, _ color: AereTheme.Swatch, _ width: CGFloat) -> [PictureLayer] {
            [box(x + 9, y, 10, 10, .outlined(color, 1.2), 3), rule(x + 23, y + 3, width, 4, .ink)]
        }
        /// The other Mac's projects slide in, one after the other.
        func arrives(_ at: Double) -> [PictureMoment] { [.init(0, at, .at(-7, 0, opacity: 0)), .init(at + 7, 100, .home)] }
        func mac(_ x: CGFloat, _ name: String, own: AereTheme.Swatch, other: AereTheme.Swatch) -> [PictureLayer] {
            window(x, 20, 134, 122, side: 60, color: own) {
                project(x, 41, .settingsCard, 24)
                project(x, 57, .settingsCard, 17)
                group(arrives(62)) { project(x, 86, other, 23) }
                group(arrives(67)) { project(x, 102, other, 16) }
                rule(x + 68, 36, 38, 6)
                rules(x + 68, 52, [56, 49, 54], gap: 11, 3.6)
                box(x + 68, 90, 56, 40, .area, 4)
                text(x + 67, 164, name, align: .center)
            }
        }
        func number(_ x: CGFloat) -> PictureLayer {
            group(still: .gone, [.init(0, 24, .at(0, 5, opacity: 0)), .init(30, 50, .home), .init(56, 100, .gone)]) {
                card(x, 65, 84, 30, 7, lift: 2.5)
                text(x + 42, 85, "482 913", .big, align: .center)
            }
        }
        return scene {
            mac(4, "MacBook Pro", own: .pictureCoral, other: .pictureMoss)
            mac(178, "Mac mini", own: .pictureMoss, other: .pictureCoral)
            drawing("M141 80C147 75 169 75 175 80", [.init(0, 8, .drawn(0)), .init(20, 100, .home)])
            number(29)
            number(203)
            group([.init(0, 52, .scaled(0.3, opacity: 0)), .init(58, .scaled(1.15)), .init(62, 100, .home)]) {
                dot(158, 78, 13, .outlined(.pictureMoss, 1.6))
                pen("M152 78.5L156.5 83 164.5 74", .pen(.ink, 2.6))
            }
        }
    }
}
