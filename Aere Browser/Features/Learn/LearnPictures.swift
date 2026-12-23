//
//  LearnPictures.swift
//  Aere Browser
//
//  (Learn Aere) The moving pictures of the moves that no setting has: drawn with the kit of the settings' pictures
//  (SettingsPictureKit.swift), after docs/design/teaching/mockup/minis.py. Numbers are places in the 320 × 190 picture and
//  percents of the loop.
//

import AppKit

extension PictureKit {
    /// The picture of a move: its setting's, or its own.
    static func picture(_ move: AereMove, dark: Bool, scale: CGFloat) -> PictureLayer {
        if let tutorial = move.tutorial { return picture(tutorial, dark: dark, scale: scale) }
        return PictureKit(dark: dark, length: 6, scale: scale).draw(move)
    }

    private func draw(_ move: AereMove) -> PictureLayer {
        switch move {
        case .goAnywhere: goAnywhere()
        case .split: sideBySide()
        case .capture: takeAPicture()
        case .hide: justThePage()
        case .pin: keepATab()
        case .reopen: getATabBack()
        case .recent: recentTabs()
        case .spaces: changeSpace()
        case .paint: paintASpace()
        case .fold: aQuickLook()
        case .reader: justTheWords()
        case .translate: translatePage()
        case .sketchbook: sketchbook()
        case .note: note()
        case .library: library()
        case .paperPlane: paperPlane()
        case .extensions: extensionStore()
        case .project: project()
        default: scene { window { tab(30, 38, 54, chosen: true) } }
        }
    }

    // MARK: Shared parts

    private static let pencil = PictureLook.filled(.ink, opacity: 0.62)

    /// A heading and a few lines under it.
    private func words(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, heading: CGFloat? = nil, _ widths: [CGFloat]) -> [PictureLayer] {
        [rule(x, y, heading ?? w / 2, 8)] + rules(x, y + 20, widths)
    }

    /// The keys of a shortcut side by side, pressed one just after the other.
    private func keys(_ labels: [String], _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, at: Double) -> [PictureLayer] {
        labels.enumerated().flatMap { key(x + CGFloat($0) * (w + 5), y, $1, w, down: at + ($0 == labels.count - 1 ? 2 : 0)) }
    }

    private func dashed(_ data: String, _ look: PictureLook) -> PictureLayer {
        let line = pen(data, look)
        line.lineDashPattern = [5, 5]
        return line
    }

    /// A page beside a sidebar of 96.
    private func widePage() -> [PictureLayer] { words(138, 36, 80, heading: 80, [130, 120, 134, 100]) + [box(138, 104, 134, 46, .area, 5)] }

    // MARK: Start here

    private func goAnywhere() -> PictureLayer {
        scene {
            keys(["⌘", "T"], 129, 20, 28, at: 6)
            group(drops(12)) {
                bar(56)
                magnifier(48, 72)
                typed(66, 78, "kyoto", 22, 38)
            }
            list(98, 66, 38)
            result(104, "Kyoto in autumn", "Open tab", at: 42, chosen: true)
            result(130, "kyoto weather", "Search", at: 46)
        }
    }

    private func sideBySide() -> PictureLayer {
        scene {
            window {
                group(pivot: CGPoint(x: 104, y: 34), still: .wide(0.46), [.init(0, 60, .home), .init(70, 100, .wide(0.46))]) {
                    words(104, 34, 164, [164, 151, 164, 121])
                    box(104, 92, 164, 58, .area, 5)
                }
                group(still: .gone, [.init(0, 38, .gone), .init(44, 58, .home), .init(64, 100, .gone)]) {
                    box(190, 22, 94, 140, .area, 5)
                    dashed("M194 26h86v132h-86z", .redLine)
                }
                group([.init(0, 60, .at(24, 0, opacity: 0)), .init(70, 100, .home)]) {
                    pen("M189 20v144")
                    words(200, 34, 78, [78, 72, 78, 58])
                    box(200, 92, 78, 58, .filled(.pictureBlue), 5)
                }
                tab(30, 38, 54, chosen: true)
                tab(30, 74, 54, icon: .square, line: 22)
                group([.init(0, 20, .home), .init(50, .at(176, 30, turn: -3)), .init(58, .at(176, 30, turn: -3)),
                       .init(62, .at(176, 30, scale: 0.8, opacity: 0)), .init(63, 68, .gone), .init(74, 100, .home)], ease: .hand) {
                    tab(30, 56, 54, chosen: true, icon: .square)
                }
                pointer([.init(0, 8, .at(150, 150)), .init(18, .at(62, 62)), .init(21, .at(62, 62, scale: 0.8)), .init(50, 58, .at(238, 92, scale: 0.8)),
                         .init(62, .at(238, 92)), .init(78, 100, .at(250, 150))])
            }
        }
    }

    private func takeAPicture() -> PictureLayer {
        scene {
            window(side: 20) {
                rule(60, 32, 90, 8)
                box(60, 50, 96, 62, .filled(.pictureCoral), 5)
                dot(96, 76, 12, .filled(.pictureHighlight))
                rules(168, 52, [104, 96, 104, 70])
                rules(60, 124, [210, 196, 150])
                group(still: .gone, [.init(0, 14, .gone), .init(18, 62, .home), .init(68, 100, .gone)]) {
                    box(44, 18, 244, 148, .filled(.ink, opacity: 0.24), 7)
                }
                group(still: .gone, [.init(0, 30, .at(106, 0, scale: 1.1, opacity: 0)), .init(34, .at(106, 0, scale: 1.1)), .init(48, 64, .home), .init(70, 100, .gone)]) {
                    box(56, 46, 104, 70, .redMark, 7)
                }
                group([.init(0, 66, .at(-60, -30, scale: 0.8, opacity: 0)), .init(74, 100, .home)]) {
                    card(182, 100, 92, 56, 7)
                    box(188, 106, 42, 28, .filled(.pictureCoral), 3)
                    text(236, 122, "Copied", size: 9)
                    rule(188, 142, 60)
                }
                pointer([.init(0, 16, .at(260, 150)), .init(32, .at(220, 78)), .init(48, 58, .at(110, 82)), .init(62, .at(110, 82, scale: 0.8)), .init(66, 100, .at(110, 82))])
            }
            keys(["⇧", "⌘", "2"], 96, 160, 26, at: 10)
        }
    }

    private func justThePage() -> PictureLayer {
        func aside(_ away: PicturePose) -> [PictureMoment] { [.init(0, 22, .home), .init(32, 66, away), .init(76, 100, .home)] }
        return scene {
            shadow(28, 19, 268, 156, 10)
            box(24, 14, 268, 156, .outlined(.pictureCoral, 1.6), 10)
            group(aside(.at(-66, 0, opacity: 0))) {
                for index in 0..<3 { dot(33 + CGFloat(index) * 7, 24, 2.2, .filled(.settingsCard, opacity: 0.85)) }
                tab(30, 38, 54, chosen: true)
                tab(30, 56, 54, line: 24)
                tab(30, 74, 54, line: 28)
            }
            group(pivot: CGPoint(x: 288, y: 92), aside(.wide(1.3))) { box(88, 18, 200, 148, .page, 7) }
            group(aside(.at(-30, 0))) {
                words(106, 36, 90, heading: 90, [160, 150, 164, 120])
                box(106, 104, 164, 46, .area, 5)
            }
            keys(["⌘", "S"], 126, 160, 28, at: 16)
        }
    }

    // MARK: Tabs and Spaces

    private func keepATab() -> PictureLayer {
        scene {
            window(side: 96) {
                text(32, 40, "Pinned", .heading)
                pen("M31 43c12 1 22-1 34 0", .redLine)
                text(32, 92, "Today", .heading)
                pen("M31 95c10 1 18-1 28 0", .redLine)
                tab(30, 48, 84)
                tab(30, 118, 84, icon: .square)
                group(still: .at(0, -35), [.init(0, 28, .home), .init(54, 100, .at(0, -35))]) { tab(30, 100, 84, chosen: true, icon: .square) }
                widePage()
                pointer([.init(0, 8, .at(200, 140)), .init(22, .at(70, 106)), .init(26, .at(70, 106, scale: 0.8)), .init(54, .at(70, 72, scale: 0.8)), .init(58, 100, .at(76, 76))])
            }
        }
    }

    private func getATabBack() -> PictureLayer {
        scene {
            window(side: 96) {
                text(32, 40, "Today", .heading)
                tab(30, 48, 84)
                tab(30, 84, 84, icon: .square)
                group([.init(0, 22, .home), .init(30, 58, .at(-24, 0, opacity: 0)), .init(68, 100, .home)]) { tab(30, 66, 84, chosen: true) }
                widePage()
                pointer([.init(0, .at(200, 140)), .init(16, .at(106, 72)), .init(20, .at(106, 72, scale: 0.8)), .init(26, 40, .at(106, 72)), .init(60, 100, .at(190, 140))])
            }
            keys(["⇧", "⌘", "T"], 140, 158, 28, at: 48)
        }
    }

    private func recentTabs() -> PictureLayer {
        let shown = [PictureMoment(0, 14, .scaled(0.95, opacity: 0)), PictureMoment(18, 64, .home), PictureMoment(70, 100, .gone)]
        let pages: [(AereTheme.Swatch, CGFloat)] = [(.pictureCoral, 34), (.pictureBlue, 40), (.pictureMoss, 28)]
        return scene {
            window {
                tab(30, 38, 54, chosen: true)
                tab(30, 56, icon: .square)
                tab(30, 74)
                words(106, 34, 84, heading: 84, [164, 150, 160, 120])
            }
            group(shown) {
                card(52, 45, 220, 84, 12)
                group(still: .at(70, 0), [.init(0, 30, .home), .init(36, 100, .at(70, 0))]) {
                    box(60, 53, 64, 56, .area, 7)
                    box(60, 53, 64, 56, .redMark, 7)
                }
                for (index, page) in pages.enumerated() {
                    let x = 65 + CGFloat(index) * 70
                    box(x, 58, 54, 36, .filled(page.0), 4)
                    rule(x, 100, page.1, 4, Self.pencil)
                }
            }
            keys(["⌃", "⇥"], 128, 152, 28, at: 12)
        }
    }

    private func changeSpace() -> PictureLayer {
        func aside(_ x: CGFloat, _ color: AereTheme.Swatch, _ widths: [CGFloat]) -> [PictureLayer] {
            [box(x, 14, 66, 156, .filled(color), 0)] + widths.enumerated().map {
                tab(x + 6, 38 + CGFloat($0) * 18, 54, chosen: $0 == 0, icon: $0 % 2 == 0 ? .square : .round, line: $1)
            }
        }
        let there = [PictureMoment(0, 30, .gone), PictureMoment(42, 74, .home), PictureMoment(86, 100, .gone)]
        let here = [PictureMoment(0, 30, .home), PictureMoment(40, 76, .gone), PictureMoment(86, 100, .home)]
        return scene {
            shadow(28, 19, 268, 156, 10)
            box(24, 14, 268, 156, .outlined(.pictureCoral, 1.6), 10)
            group(still: .gone, there) { box(24, 14, 268, 156, .outlined(.pictureBlue, 1.6), 10) }
            clipped(CGRect(x: 25, y: 15, width: 65, height: 154), 9) {
                group(pivot: .zero, [.init(0, 30, .home), .init(42, 74, .at(-66, 0)), .init(86, 100, .home)]) {
                    aside(24, .pictureCoral, [26, 30, 20])
                    aside(90, .pictureBlue, [30, 20, 28, 26])
                }
            }
            box(88, 18, 200, 148, .page, 7)
            group(here) {
                words(106, 36, 90, heading: 90, [160, 150, 164, 120])
                box(106, 104, 164, 46, .filled(.pictureCoral), 5)
            }
            group(still: .gone, there) {
                rule(106, 36, 60, 8)
                box(106, 56, 76, 94, .filled(.pictureBlue), 5)
                rules(194, 58, [76, 70, 76, 60, 72])
            }
            group(pivot: .zero, still: .gone, [
                .init(0, 16, .at(72, 130, opacity: 0)), .init(22, .at(72, 130, opacity: 0.8)), .init(42, .at(38, 130, opacity: 0.8)),
                .init(48, 60, .at(38, 130, opacity: 0)), .init(66, .at(38, 130, opacity: 0.8)), .init(86, .at(72, 130, opacity: 0.8)),
                .init(92, 100, .at(72, 130, opacity: 0)),
            ]) {
                dot(0, 0, 6, .pointer)
                dot(15, -3, 6, .pointer)
            }
        }
    }

    private func paintASpace() -> PictureLayer {
        scene {
            window(over: [
                group(still: .gone, [.init(0, 34, .gone), .init(42, 58, .home), .init(66, 100, .gone)]) { box(24, 14, 268, 156, .outlined(.pictureMoss, 1.6), 10) },
                group([.init(0, 58, .gone), .init(66, 100, .home)]) { box(24, 14, 268, 156, .outlined(.pictureBlue, 1.6), 10) },
            ]) {
                tab(30, 38, 54, chosen: true)
                tab(30, 56, 54, line: 24)
                tab(30, 74, 54, line: 28)
                rule(212, 36, 56, 7)
                rules(212, 54, [64, 58, 64, 50, 62, 40])
            }
            card(100, 35, 96, 104, 10)
            for index in 0..<49 { dot(112 + CGFloat(index % 7) * 12, 48 + CGFloat(index / 7) * 12, 1.4, .words) }
            rule(110, 130, 76, 3)
            group(pivot: .zero, still: .at(148, 108), [.init(0, 24, .at(124, 60)), .init(42, 52, .at(172, 72)), .init(68, 100, .at(148, 108))]) {
                dot(0, 0, 8, .outlined(.pictureCoral, 1.6))
            }
            pointer([.init(0, .at(230, 150)), .init(20, .at(125, 61)), .init(24, .at(125, 61, scale: 0.8)), .init(42, 52, .at(173, 73, scale: 0.8)),
                     .init(68, .at(149, 109, scale: 0.8)), .init(72, .at(149, 109)), .init(84, 100, .at(220, 150))])
        }
    }

    // MARK: Reading

    private func aQuickLook() -> PictureLayer {
        scene {
            window {
                tab(30, 38, 54, chosen: true)
                tab(30, 56, icon: .square)
                rule(106, 34, 84, 8)
                rules(106, 54, [164, 150])
                rule(106, 76, 52)
                rule(162, 76, 60, 4, .link)
                rule(226, 76, 40)
                rules(106, 92, [164, 140, 160, 120])
                group(pivot: CGPoint(x: 190, y: 78), [.init(0, 42, .scaled(0.7, opacity: 0)), .init(50, 90, .home), .init(96, 100, .scaled(0.8, opacity: 0))]) {
                    card(113, 33, 150, 116, 9, lift: 5)
                    rule(124, 46, 64, 7)
                    box(124, 62, 128, 42, .filled(.pictureMoss), 5)
                    rules(124, 114, [128, 110, 80], gap: 10)
                }
                pointer([.init(0, .at(250, 150)), .init(26, 34, .at(190, 80)), .init(38, .at(190, 80, scale: 0.8)), .init(42, 100, .at(190, 80))])
            }
            shadow(34, 141, 38, 22, 6)
            group([.init(0, 28, .home), .init(32, 42, .at(0, 3)), .init(48, 100, .home)]) {
                box(34, 138, 38, 22, .card, 6)
                text(53, 153, "⇧", align: .center)
            }
        }
    }

    private func justTheWords() -> PictureLayer {
        scene {
            window(side: 20) {
                group(still: .gone, [.init(0, 26, .home), .init(34, 100, .gone)]) {
                    rule(60, 30, 96, 8)
                    rules(60, 50, [128, 120, 130, 110, 126, 118, 90], gap: 14)
                    box(204, 28, 76, 56, .outlined(.pictureAd, 1.1), 4)
                    box(204, 92, 76, 60, .area, 4)
                }
                group([.init(0, 30, .at(0, 8, opacity: 0)), .init(42, 100, .home)]) {
                    rule(112, 32, 104, 10)
                    [132, 126, 132, 118, 130, 124, 84].enumerated().map { rule(98, 56 + CGFloat($0) * 14, $1, 5, Self.pencil) }
                }
            }
            keys(["⇧", "⌘", "R"], 96, 160, 26, at: 20)
        }
    }

    private func translatePage() -> PictureLayer {
        scene {
            window {
                tab(30, 38, 54, chosen: true)
                tab(30, 56, icon: .square)
                box(216, 34, 60, 60, .filled(.pictureCoral), 5)
                group(still: .gone, [.init(0, 38, .home), .init(46, 92, .gone), .init(98, 100, .home)]) {
                    text(104, 48, "京都の秋", .big)
                    rules(104, 62, [84, 70, 80], gap: 12)
                    rules(104, 108, [172, 160, 120], gap: 12)
                }
                group([.init(0, 42, .gone), .init(52, 92, .home), .init(97, 100, .gone)]) {
                    text(104, 48, "Kyoto, autumn", .big)
                    [80, 84, 60].enumerated().map { rule(104, 62 + CGFloat($0) * 12, $1, 4, Self.pencil) }
                    [166, 172, 96].enumerated().map { rule(104, 108 + CGFloat($0) * 12, $1, 4, Self.pencil) }
                }
            }
            group(still: .gone, [.init(0, 10, .gone), .init(16, 40, .home), .init(46, 100, .gone)]) {
                card(148, 130, 124, 24, 8)
                text(210, 146, "Translate Page", align: .center)
            }
            pointer([.init(0, .at(260, 60)), .init(24, 30, .at(214, 144)), .init(34, .at(214, 144, scale: 0.8)), .init(38, 100, .at(236, 164))])
        }
    }

    // MARK: Keeping things

    private func sketchbook() -> PictureLayer {
        scene {
            card(24, 14, 268, 156, 10)
            for index in 0..<91 { dot(40 + CGFloat(index % 13) * 20, 30 + CGFloat(index / 13) * 20, 1, .words) }
            group(still: .turned(-2), [.init(0, 10, .at(60, -30, turn: 4, opacity: 0)), .init(24, 100, .turned(-2))]) {
                card(58, 38, 112, 84, 7)
                box(64, 44, 100, 42, .filled(.pictureCoral), 4)
                rules(66, 94, [60, 88, 72], gap: 9)
            }
            drawing("M112 32c46-6 74 12 72 34s-40 34-78 30-62-24-54-42 34-24 66-22", [.init(0, 34, .drawn(0)), .init(58, 100, .home)])
            group([.init(0, 64, .scaled(0.8, opacity: 0)), .init(72, 100, .home)]) {
                box(208, 86, 64, 54, .outlined(.pictureHighlight, 1.4), 3)
                [46, 38, 44].enumerated().map { rule(216, 98 + CGFloat($0) * 10, $1, 4, Self.pencil) }
            }
            nib(still: .at(260, 130), [.init(0, 30, .at(230, 130)), .init(34, .at(112, 32)), .init(42, .at(182, 60)), .init(50, .at(80, 92)),
                                       .init(58, .at(118, 34)), .init(70, 100, .at(260, 130))])
        }
    }

    private func note() -> PictureLayer {
        scene {
            window {
                tab(30, 38)
                tab(30, 56, icon: .square)
                group([.init(0, 20, .at(-10, 0, opacity: 0)), .init(28, 100, .home)]) {
                    box(30, 74, 54, 15, .chosen, 5)
                    pen("M36 78h7M36 81.5h7M36 85h4", .pen(.ink, 1.1))
                    rule(47, 79.7, 28, 3.6, Self.pencil)
                }
                group(appears(22)) {
                    typed(108, 50, "Things to pack", 34, 52, .big)
                    for (index, width) in [CGFloat(96), 72, 110, 64].enumerated() {
                        let y = 64 + CGFloat(index) * 20
                        group(appears(54 + Double(index) * 8)) {
                            box(108, y, 9, 9, .field, 2)
                            rule(124, y + 2.5, width, 4.5, Self.pencil)
                        }
                    }
                    group(appears(84)) { pen("M110 68l2.5 3 4-5.5", .redLine) }
                }
            }
            keys(["⌃", "⌘", "N"], 96, 160, 26, at: 12)
        }
    }

    private func library() -> PictureLayer {
        let things: [(PictureLook, CGFloat)] = [(.filled(.pictureCoral), 30), (.filled(.pictureBlue), 36), (.filled(.pictureMoss), 26), (.area, 34)]
        return scene {
            window {
                tab(30, 38, 54, chosen: true)
                tab(30, 56, icon: .square)
                words(206, 36, 64, heading: 60, [70, 62, 70, 50])
                group([.init(0, 18, .at(-40, 0, opacity: 0)), .init(28, 86, .home), .init(94, 100, .at(-40, 0, opacity: 0))]) {
                    card(80, 18, 112, 148, 9)
                    text(90, 36, "Library", .heading)
                    for index in 0..<4 { box(90 + CGFloat(index) * 24, 44, 20, 10, index == 0 ? .ink : .area, 5) }
                    for (index, thing) in things.enumerated() {
                        let x = 90 + CGFloat(index % 2) * 48, y = 62 + CGFloat(index / 2) * 50
                        box(x, y, 42, 32, thing.0, 4)
                        rule(x, y + 36, thing.1)
                    }
                }
            }
            keys(["⇧", "⌘", "L"], 206, 142, 24, at: 12)
        }
    }

    // MARK: With other apps

    private func paperPlane() -> PictureLayer {
        scene {
            card(24, 29, 150, 120, 9)
            text(36, 47, "Mail")
            rules(36, 58, [110, 124, 96])
            rule(36, 96, 70, 4.5, .link)
            rules(36, 110, [120, 90])
            group([.init(0, 34, .at(-90, 20, scale: 0.2, turn: -14, opacity: 0)), .init(50, 100, .home)]) {
                shadow(154, 28, 138, 136, 10)
                box(150, 23, 138, 136, .outlined(.pictureCoral, 1.6), 10)
                for index in 0..<3 { dot(159 + CGFloat(index) * 7, 32, 2.2, .filled(.settingsCard, opacity: 0.85)) }
                box(154, 40, 130, 115, .page, 6)
                rule(164, 50, 70, 7)
                box(164, 64, 110, 46, .filled(.pictureBlue), 4)
                rules(164, 118, [108, 96, 60], gap: 10)
            }
            group(pivot: .zero, still: .gone, [.init(0, 30, .at(80, 96, opacity: 0)), .init(34, .at(86, 92)), .init(46, .at(150, 60)), .init(50, 100, .at(170, 50, opacity: 0))]) {
                pen("M0 0l26-10-9 25-5-9z", .card)
            }
            pointer([.init(0, .at(150, 140)), .init(18, 26, .at(74, 96)), .init(30, .at(74, 96, scale: 0.8)), .init(36, 100, .at(66, 140))])
        }
    }

    private func extensionStore() -> PictureLayer {
        scene {
            window {
                tab(30, 38, 54, chosen: true)
                tab(30, 56, icon: .square)
                box(106, 34, 48, 48, .outlined(.pictureMoss, 1.4), 10)
                pen("M118 50h8c-4-9 10-9 6 0h8v8c8-4 8 10 0 6v8h-22z", .outlined(.settingsCard, 1.4))
                rule(164, 40, 80, 8)
                rules(164, 56, [104, 70])
                box(106, 96, 86, 22, .ink, 7)
                text(149, 111, "Add to Aere", .onInk, align: .center)
                rules(106, 130, [164, 140])
                group(pivot: CGPoint(x: 208, y: 107), [.init(0, 48, .scaled(2, opacity: 0)), .init(54, 100, .home)]) { check(208, 107) }
                group(appears(56)) {
                    box(32, 144, 20, 16, .chosen, 5)
                    pen("M37 156v-5h3.4c-2-4 4.200-4 2.200 0h3.400v5z", .ink)
                }
                pointer([.init(0, .at(250, 150)), .init(30, 40, .at(150, 108)), .init(44, .at(150, 108, scale: 0.8)), .init(48, 60, .at(150, 108)), .init(76, 100, .at(250, 150))])
            }
        }
    }

    // MARK: Agents

    private func project() -> PictureLayer {
        scene {
            window(side: 96, color: .pictureBlue) {
                group(still: .gone, [.init(0, 34, .home), .init(40, 84, .at(-5, 0, opacity: 0)), .init(92, 100, .home)]) {
                    text(32, 42, "Tabs", .heading)
                    tab(30, 50, 84, chosen: true)
                    tab(30, 68, 84, icon: .square)
                    tab(30, 86, 84)
                }
                group([.init(0, 38, .at(16, 0, opacity: 0)), .init(46, 82, .home), .init(88, 100, .gone)]) {
                    text(32, 42, "Agents", .heading)
                    for (index, width) in [CGFloat(50), 40, 56].enumerated() {
                        let y = 50 + CGFloat(index) * 24
                        box(30, y, 84, 19, .chosen, 6)
                        dot(39, y + 9.5, 3, index == 0 ? .red : .words)
                        rule(47, y + 7.5, width, 4, Self.pencil)
                    }
                }
                widePage()
            }
            keys(["⌘", "J"], 170, 156, 28, at: 30)
        }
    }
}
