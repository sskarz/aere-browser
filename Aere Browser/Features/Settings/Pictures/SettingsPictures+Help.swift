//
//  SettingsPictures+Help.swift
//  Aere Browser
//
//  (Settings redesign) The pictures about on-device AI and agents. Drawn after docs/design/settings-redesign/mockup/demos.py.
//

import AppKit

extension PictureKit {
    // MARK: Finding

    func findTabs() -> PictureLayer {
        scene {
            bar(30)
            magnifier(48, 47)
            typed(66, 52, "that flight to tokyo", 8, 38)
            list(72, 66, 42)
            result(78, "SFO to Haneda, Nov 4", "Open tab", at: 46, chosen: true)
            result(104, "Narita train times", "History", at: 50)
        }
    }

    func searchByMeaning() -> PictureLayer {
        let fades = [PictureMoment(0, 38, .home), PictureMoment(48, 100, .opacity(0.22))]
        return scene {
            shadow(34, 18, 260, 154, 10)
            box(30, 13, 260, 154, .card, 10)
            text(44, 34, "History", .heading)
            box(110, 21, 168, 20, .field, 7)
            typed(120, 35, "noodle soup", 10, 32)
            for (index, title) in ["Train times to Oakland", "Easy ramen at home", "Phone bill, October", "Desk lamp reviews"].enumerated() {
                let y = CGFloat(index) * 24, isMatch = index == 1
                group(still: isMatch ? .home : .opacity(0.25), isMatch ? [] : fades) {
                    dot(52, 58 + y, 4.5, .line)
                    text(66, 62 + y, title)
                }
            }
            drawing("M66 90c30 3 70-2 104 1", [.init(0, 46, .drawn(0)), .init(58, 100, .home)])
        }
    }

    // MARK: Tidying

    func groupTabs() -> PictureLayer {
        let rows: [(y: CGFloat, target: CGFloat, icon: TabIcon, line: CGFloat)] = [(58, 117, .square, 60), (76, 59, .round, 48), (94, 133, .square, 66), (112, 75, .round, 52)]
        func folder(_ y: CGFloat, _ name: String, _ at: Double) -> PictureLayer {
            group(appears(at)) {
                pen("M36 \(y)h6l2 2h8v8H36z")
                text(57, y + 9, name, .tab)
            }
        }
        return scene {
            window(side: 128) {
                text(32, 40, "Today", .heading)
                pen("M132 33h12M132 37h9M132 41h6")
                for row in rows {
                    let home = PicturePose.at(10, row.target - row.y)
                    group(still: home, [.init(0, 30, .home), .init(48, 100, home)]) { tab(32, row.y, 108, icon: row.icon, line: row.line) }
                }
                folder(48, "Japan trip", 44)
                folder(106, "Kitchen", 46)
                rule(170, 36, 70, 8)
                rules(170, 56, [104, 96, 108, 80])
                box(170, 104, 108, 46, .area, 5)
                pointer([.init(0, 8, .at(200, 120)), .init(20, .at(136, 36)), .init(24, .at(136, 36, scale: 0.8)), .init(28, 60, .at(136, 36)), .init(72, 100, .at(190, 130))])
            }
        }
    }

    func tabTitles() -> PictureLayer {
        func shortened(_ y: CGFloat, _ long: String, _ short: String, _ at: Double) -> [PictureLayer] {
            [
                box(32, y, 158, 17, .chosen, 5), dot(41, y + 8.5, 3, .thin),
                group(still: .gone, [.init(0, at, .home), .init(at + 5, 100, .gone)]) { text(50, y + 12.5, long, .tab) },
                group([.init(0, at + 4, .at(0, 5, opacity: 0)), .init(at + 10, 100, .home)]) { text(50, y + 12.5, short, .tab) },
                drawing("M50 \(y + 9)c36-3 80 2 112-1", still: .gone, [.init(0, at - 14, .drawn(0)), .init(at, .home), .init(at + 5, 100, .gone)]),
            ]
        }
        return scene {
            window(side: 172) {
                text(32, 40, "Today", .heading)
                shortened(48, "Best Running Shoes 2026…", "Running shoes", 28)
                shortened(72, "Buy Tickets Online - City…", "Museum tickets", 42)
                shortened(96, "How To Fix A Dripping…", "Fix a dripping tap", 56)
                rule(212, 36, 50, 8)
                rules(212, 56, [66, 60, 68, 50])
                box(212, 104, 68, 46, .area, 5)
            }
        }
    }

    func nameDownloads() -> PictureLayer {
        scene {
            shadow(34, 59, 260, 74, 12)
            box(30, 54, 260, 74, .card, 12)
            pen("M50 70h20l10 10v32H50z", .card)
            pen("M70 70v10h10")
            rules(56, 90, [18, 18, 12], gap: 7, 3)
            group(still: .gone, [.init(0, 46, .home), .init(52, 100, .gone)]) { text(98, 87, "scan_0042 (3).pdf", .big) }
            drawing("M98 84c40-3 60 2 106-1", still: .gone, [.init(0, 32, .drawn(0)), .init(44, 46, .home), .init(52, 100, .gone)])
            group([.init(0, 50, .at(0, 6, opacity: 0)), .init(58, 100, .home)]) { text(98, 87, "March rent receipt.pdf", .big) }
            box(98, 100, 150, 6, .area, 3)
            group(pivot: CGPoint(x: 98, y: 103), [.init(0, .wide(0)), .init(26, 100, .home)], ease: .linear) { box(98, 100, 150, 6, .ink, 3) }
            group([.init(0, 26, .scaled(0.3, opacity: 0)), .init(32, 100, .home)]) { check(270, 91) }
        }
    }

    func suggestSpace() -> PictureLayer {
        scene {
            window(side: 84) {
                tab(30, 38, 72, line: 30)
                tab(30, 56, 72, icon: .square, line: 36)
                group([.init(0, 58, .home), .init(72, 100, .at(-14, 76, scale: 0.2, opacity: 0))]) { tab(30, 74, 72, chosen: true, line: 42) }
                space(38, 156, 5, .pictureCoral)
                group([.init(0, 68, .home), .init(74, .scaled(1.6)), .init(82, 100, .home)]) { space(54, 156, 5, .pictureBlue) }
                space(70, 156, 5, .pictureMoss)
                rule(126, 36, 80, 8)
                rules(126, 56, [140, 130, 144, 100])
                group([.init(0, 20, .at(0, 10, opacity: 0)), .init(28, 56, .home), .init(62, 100, .gone)]) {
                    card(128, 92, 148, 46, 9)
                    text(138, 109, "This looks like Work.")
                    button(138, 116, 48, 16, "Move", filled: true)
                    text(200, 127.5, "Not now", .small)
                }
                pointer([.init(0, 30, .at(240, 150)), .init(46, .at(166, 124)), .init(50, .at(166, 124, scale: 0.8)), .init(54, 100, .at(166, 124))])
            }
        }
    }

    // MARK: Reading

    func askPage() -> PictureLayer {
        scene {
            window(side: 20) {
                rule(60, 34, 70, 8)
                rules(60, 56, [110, 100, 112, 90])
                rules(60, 118, [108, 112, 60])
                group([.init(0, 54, .gone), .init(62, 100, .home)]) { box(56, 100, 104, 12, .highlight, 3) }
                rule(60, 104, 96)
                box(174, 30, 112, 24, .card, 8)
                typed(182, 45.5, "How long to bake?", 10, 40, .tab)
                group(drops(50)) {
                    card(174, 62, 112, 56, 8)
                    text(184, 81, "45 minutes", .big)
                    text(184, 97, "at 180 °C, then", .small)
                    text(184, 109, "rest for 10.", .small)
                }
            }
        }
    }

    func summary() -> PictureLayer {
        scene {
            window(side: 20) {
                rule(60, 30, 80, 8)
                rules(60, 48, [106, 98, 108, 92, 104, 100, 106, 88, 102, 60], gap: 10.6)
                group(pivot: CGPoint(x: 180, y: 89), [.init(0, 36, .at(30, 0, opacity: 0)), .init(46, 100, .home)]) {
                    card(180, 34, 100, 106, 8)
                    text(190, 52, "In short", .heading)
                    for index in 0..<3 {
                        let y = CGFloat(index) * 22
                        group(drops(46 + Double(index) * 8)) {
                            dot(193, 68 + y, 2, .red)
                            rules(200, 64 + y, [70, 50], gap: 8)
                        }
                    }
                }
                group(pivot: CGPoint(x: 114, y: 46), still: .gone, [
                    .init(0, 20, .tall(0, opacity: 0)), .init(24, .tall(0.1)), .init(42, .home), .init(50, 100, .gone),
                ]) { box(60, 46, 108, 106, .highlight, 4) }
            }
            key(96, 152, "⌥", down: 16)
            key(124, 152, "⌘", down: 16)
            key(152, 152, "S", down: 17)
        }
    }

    // MARK: Cue

    /// Cue looks over a card about the tab the line goes round; asleep while its tips are off.
    func cueTips(isAsleep: Bool) -> PictureLayer {
        func face(_ x: CGFloat, _ y: CGFloat) -> [PictureLayer] {
            var parts = [box(x, y, 60, 42, PictureLook(fill: .settingsCard, line: .ink, width: 2.4), 6), pen("M\(x + 3) \(y + 9)h54", .redMark)]
            for eye in [x + 21, x + 39] {
                parts += isAsleep ? [pen("M\(eye - 4.5) \(y + 21)q4.5 5 9 0", .line)]
                    : [oval(eye, y + 21, 4, 5, .ink), dot(eye - 1.6, y + 20, 1.5, .filled(.settingsCard))]
            }
            return parts
        }
        guard !isAsleep else {
            return scene {
                window(side: 70) {
                    tab(30, 40, 58, chosen: true)
                    tab(30, 58, 58)
                    rule(116, 38, 80, 8)
                    rules(116, 58, [150, 100, 90])
                }
                group(still: .turned(-5), [.init(0, .turned(-5)), .init(50, .turned(-2)), .init(100, .turned(-5))], ease: .sway) { face(160, 104) }
                for index in 0..<3 {
                    let at = Double(14 + index * 16)
                    group(still: .home, [.init(0, at, .at(-4, 8, opacity: 0)), .init(at + 12, 84, .home), .init(96, 100, .at(4, -6, opacity: 0))]) {
                        text(226 + CGFloat(index) * 13, 104 - CGFloat(index) * 13, "z", size: 12 + CGFloat(index) * 3)
                    }
                }
            }
        }
        return scene {
            window(side: 70) {
                tab(30, 40, 58, chosen: true)
                tab(30, 58, 58, icon: .square)
                tab(30, 76, 58)
                rule(116, 32, 60, 7)
            }
            group([.init(0, 30, .at(0, 30, opacity: 0)), .init(38, 88, .home), .init(94, 100, .at(0, 30, opacity: 0))]) { face(204, 46) }
            group([.init(0, 22, .at(0, -8, turn: -2, opacity: 0)), .init(32, 88, .home), .init(94, 100, .at(0, 8, opacity: 0))]) {
                card(136, 74, 142, 78, 8)
                rules(148, 104, [108, 84], gap: 10)
                button(148, 124, 54, 18, "Try It", filled: true)
            }
            drawing("M92 66q-2-12-32-12t-34 12 34 12 34-12q-1-7-10-10c26 0 24 34 52 34q40-1.5 80 0t62 0", [
                .init(0, 6, .drawn(0)), .init(30, 86, .home), .init(92, 100, .drawn(1, opacity: 0)),
            ])
            pointer([.init(0, 48, .at(250, 170)), .init(62, .at(182, 134)), .init(66, .at(182, 134, scale: 0.8)), .init(70, 100, .at(184, 138))])
        }
    }

    func voiceControl() -> PictureLayer {
        let wave = "q4-3 8 0t8 0 8 0 8 0 8 0 8 0"
        return scene {
            group(still: .turned(-3), [.init(0, .turned(-3)), .init(50, .turned(3)), .init(100, .turned(-3))], ease: .sway) {
                box(34, 60, 72, 52, PictureLook(fill: .settingsCard, line: .ink, width: 3), 9)
                pen("M37 73h66", .redMark)
                for x: CGFloat in [60, 80] {
                    oval(x, 85, 4, 5, .ink)
                    dot(x + 1.3, 83, 1.5, .filled(.settingsCard))
                }
                for line in 0..<2 {
                    let from = Double(20 + line * 12)
                    drawing("M46 \(97 + line * 7)\(wave)", look: .pen(.ink, 1.8, opacity: 0.55), [.init(0, from, .drawn(0)), .init(from + 14, 100, .home)])
                }
            }
            group([.init(0, 58, .scaled(2, opacity: 0)), .init(64, 100, .home)]) { check(102, 110) }
            group(drops(22)) {
                box(28, 24, 84, 24, .card, 11)
                pen("M62 47l5 7 5-7", .card)
                text(70, 40, "“new tab”", align: .center)
            }
            group([.init(0, 10, .home), .init(14, 54, .at(0, 3)), .init(58, 100, .home)]) {
                key(40, 132, "⌃", 28)
                key(74, 132, "⌥", 28)
            }
            window(146, 30, 152, 126, side: 52) {
                tab(151, 50, 42)
                tab(151, 68, 42, icon: .square)
                group([.init(0, 60, .at(-10, 0, opacity: 0)), .init(68, 100, .home)]) { tab(151, 86, 42, chosen: true) }
                rule(210, 50, 50, 7)
                rules(210, 68, [72, 64, 74, 50])
            }
        }
    }

    // MARK: Agents

    func agentTab() -> PictureLayer {
        scene {
            window {
                tab(30, 38)
                tab(30, 56, icon: .square)
                group(appears(8)) {
                    box(30, 78, 54, 15, .chosen, 5)
                    box(34, 82, 8, 8, .red, 2)
                    rule(47, 83.7, 28, 3.6, .filled(.ink, opacity: 0.62))
                }
                group([.init(0, 56, .gone), .init(62, 100, .home)]) {
                    rule(106, 34, 84, 8)
                    for index in 0..<3 {
                        let x = 106 + CGFloat(index) * 57
                        box(x, 52, 50, 44, .area, 5)
                        rules(x, 102, [44, 30], gap: 8)
                    }
                }
                group(still: .gone, [.init(0, 18, .scaled(0.9, opacity: 0)), .init(24, 50, .home), .init(55, 100, .gone)]) {
                    card(114, 48, 148, 68, 9)
                    text(126, 67, "Visit kettles.com?")
                    text(126, 81, "Your agent is asking.", .small)
                    button(142, 90, 52, 17, "Not now")
                    button(200, 90, 50, 17, "Allow", filled: true)
                }
                pointer([.init(0, 26, .at(250, 150)), .init(42, .at(228, 98)), .init(46, .at(228, 98, scale: 0.8)), .init(50, 58, .at(228, 98)), .init(66, 100, .at(262, 156))])
                nib(still: .at(200, 80), [.init(0, 60, .at(110, 140, opacity: 0)), .init(66, 76, .at(120, 80)), .init(86, .at(182, 74)), .init(94, 100, .at(238, 80))])
                drawing("M163 118c14 3 28 2 40 0", [.init(0, 84, .drawn(0)), .init(92, 100, .home)])
            }
        }
    }

    func agentMonitor() -> PictureLayer {
        let working = [PictureMoment(0, 60, .home), PictureMoment(62, 100, .gone)], paused = [PictureMoment(0, 60, .gone), PictureMoment(62, 100, .home)]
        return scene {
            window(14, 22, 190, 140, side: 50) {
                tab(18, 44, 42, chosen: true)
                tab(18, 62, 42, icon: .square)
                rule(78, 42, 60, 7)
                rules(78, 60, [108, 96, 110, 80, 104, 60])
            }
            shadow(170, 34, 136, 100, 10)
            box(166, 29, 136, 100, .card, 10)
            group([.init(0, 60, .home), .init(64, 100, .opacity(0.25))]) { dot(179, 42, 4, .red) }
            text(188, 46, "Comparing kettles", size: 9.5)
            dot(289, 42, 6, .redLine)
            box(287, 40, 4, 4, .ink, 1)
            box(176, 54, 116, 67, .area, 5)
            nib(still: .at(230, 66), [.init(0, .at(186, 60)), .init(24, .at(262, 64)), .init(44, .at(206, 74)), .init(62, 100, .at(240, 68))])
            group(still: .gone, working) {
                box(189, 95, 90, 21, .card, 8)
                pen("M199 101v9m4-9v9")
                button(212, 97, 64, 17, "Take over", filled: true)
            }
            group(paused) {
                box(204, 95, 60, 21, .card, 8)
                button(206, 97, 56, 17, "Resume", filled: true)
            }
            pointer([.init(0, 30, .at(280, 160)), .init(54, .at(201, 106)), .init(58, .at(201, 106, scale: 0.8)), .init(62, 100, .at(201, 106))])
        }
    }
}
