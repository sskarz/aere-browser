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
            [box(x + 8, y, 9, 9, .outlined(color, 1.2), 3), rule(x + 21, y + 2.7, width, 3.8, .ink)]
        }
        /// The other Mac's projects slide in, one after the other.
        func arrives(_ at: Double) -> [PictureMoment] { [.init(0, at, .at(-7, 0, opacity: 0)), .init(at + 7, 100, .home)] }
        func mac(_ x: CGFloat, _ name: String, own: AereTheme.Swatch, other: AereTheme.Swatch) -> [PictureLayer] {
            window(x, 34, 122, 94, side: 54, color: own) {
                project(x, 52, .settingsCard, 21)
                project(x, 65, .settingsCard, 15)
                group(arrives(62)) { project(x, 88, other, 20) }
                group(arrives(67)) { project(x, 101, other, 14) }
                rule(x + 62, 48, 34, 6)
                rules(x + 62, 62, [50, 44, 48], gap: 9, 3.4)
                box(x + 62, 92, 50, 26, .area, 4)
                text(x + 61, 152, name, align: .center)
            }
        }
        func number(_ x: CGFloat) -> PictureLayer {
            group(still: .gone, [.init(0, 24, .at(0, 5, opacity: 0)), .init(30, 50, .home), .init(56, 100, .gone)]) {
                card(x, 66, 78, 26, 7, lift: 2.5)
                text(x + 39, 84, "482 913", .big, align: .center)
            }
        }
        return scene {
            mac(8, "MacBook Pro", own: .pictureCoral, other: .pictureMoss)
            mac(186, "Mac mini", own: .pictureMoss, other: .pictureCoral)
            drawing("M134 74C142 68 174 68 182 74", [.init(0, 8, .drawn(0)), .init(20, 100, .home)])
            number(30)
            number(208)
            group([.init(0, 52, .scaled(0.3, opacity: 0)), .init(58, .scaled(1.15)), .init(62, 100, .home)]) {
                dot(158, 70, 13, .outlined(.pictureMoss, 1.6))
                pen("M152 70.5L156.5 75 164.5 66", .pen(.ink, 2.6))
            }
        }
    }
}
