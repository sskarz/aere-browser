//
//  SettingsPictures+Browser.swift
//  Aere Browser
//
//  (Settings redesign) The pictures about the browser itself: its sidebar and tabs, search, and the Mac around it. Drawn after
//  docs/design/settings-redesign/mockup/demos.py; numbers are places in the 320 × 190 picture and percents of the loop.
//

import AppKit

extension PictureKit {
    /// The picture of a tutorial.
    static func picture(_ tutorial: SettingsTutorial, dark: Bool, scale: CGFloat) -> PictureLayer {
        let length: TimeInterval = switch tutorial {
        case .tabSleep: 6.5
        case .agentTab: 7
        case .yourMachines: 9
        case .reduceMotion, .smoothScrolling: 4
        default: 6
        }
        return PictureKit(dark: dark, length: length, scale: scale).draw(tutorial)
    }

    private func draw(_ tutorial: SettingsTutorial) -> PictureLayer {
        switch tutorial {
        case .sidebarSide: sidebarSide()
        case .tabSleep: tabSleep()
        case .archive: archive()
        case .floatingVideo: floatingVideo()
        case .flightPaths: flightPaths()
        case .cookieBanners: cookieBanners()
        case .cleanLinks: cleanLinks()
        case .adBlocking: adBlocking()
        case .privateLock: privateLock()
        case .searchKeywords: searchKeywords()
        case .searchSuggestions: searchSuggestions()
        case .findTabs: findTabs()
        case .searchByMeaning: searchByMeaning()
        case .groupTabs: groupTabs()
        case .tabTitles: tabTitles()
        case .linkPreviews: linkPreviews()
        case .askPage: askPage()
        case .summary: summary()
        case .nameDownloads: nameDownloads()
        case .suggestSpace: suggestSpace()
        case .voiceControl: voiceControl()
        case .agentTab: agentTab()
        case .agentMonitor: agentMonitor()
        case .developerBar: developerBar()
        case .spotlight: spotlight()
        case .handoff: handoff()
        case .yourMachines: yourMachines()
        case .reduceMotion: lessMotion()
        case .smoothScrolling: smoothScrolling()
        case .cueTips: cueTips(isAsleep: AereSettings.shared.tipsMode == .off)
        }
    }

    // MARK: Appearance

    private func sidebarSide() -> PictureLayer {
        func aside(_ x: CGFloat) -> [PictureMoment] {
            [.init(0, 14, .home), .init(28, 46, .at(x, 0)), .init(54, 82, .at(x, 0, opacity: 0)), .init(92, 100, .home)]
        }
        return group {
            shadow(28, 19, 268, 156, 10)
            box(24, 14, 268, 156, .outlined(.pictureCoral, 1.6), 10)
            group(still: .at(202, 0), aside(202)) {
                for (index, width) in [30, 24, 28, 20].enumerated() { tab(30, 38 + CGFloat(index) * 18, 54, chosen: index == 0, line: CGFloat(width)) }
                for index in 0..<3 { dot(33 + CGFloat(index) * 7, 24, 2.2, .filled(.settingsCard, opacity: 0.85)) }
                dot(36, 158, 4, .thin)
                space(50, 158, 4, .pictureBlue)
                space(64, 158, 4, .pictureMoss)
            }
            group(still: .at(-62, 0), aside(-62)) {
                box(90, 18, 198, 148, .page, 7)
                rule(106, 36, 90, 8)
                rules(106, 56, [160, 150, 164, 120])
                box(106, 104, 164, 46, .area, 5)
            }
            group(still: .gone, [.init(0, 46, .gone), .init(54, 82, .home), .init(92, 100, .gone)]) {
                for (index, width) in [30, 24, 28].enumerated() { tab(48 + CGFloat(index) * 60, 24, 54, chosen: index == 0, line: CGFloat(width)) }
                for index in 0..<3 { dot(33 + CGFloat(index) * 5, 32, 1.8, .filled(.settingsCard, opacity: 0.85)) }
                box(30, 44, 256, 122, .page, 7)
                rule(46, 60, 90, 8)
                rules(46, 78, [210, 190, 200])
            }
        }
    }

    private func lessMotion() -> PictureLayer {
        func half(_ x: CGFloat, _ label: String, _ ease: PictureEase, _ moments: [PictureMoment]) -> [PictureLayer] {
            [text(x + 58, 176, label, .small, align: .center), box(x, 24, 116, 134, .field, 9), group(moments, ease: ease) {
                shadow(x + 16, 46, 88, 92, 7)
                box(x + 12, 42, 88, 92, .card, 7)
                rule(x + 22, 54, 44, 7)
                rules(x + 22, 70, [66, 58, 68, 40])
            }]
        }
        let away = PicturePose.at(-70, 40, scale: 0.6, opacity: 0)
        return group {
            half(32, "Usual", .settle, [.init(0, away), .init(18, .at(8, -6, scale: 1.04)), .init(26, 80, .home), .init(94, 100, away)])
            half(172, "Reduced", .linear, [.init(0, .gone), .init(22, 80, .home), .init(94, 100, .gone)])
        }
    }

    private func smoothScrolling() -> PictureLayer {
        func half(_ x: CGFloat, _ label: String, _ ease: PictureEase) -> [PictureLayer] {
            [box(x, 24, 116, 134, .card, 9), clipped(CGRect(x: x + 1, y: 25, width: 114, height: 132), 8) {
                group([.init(0, .home), .init(100, .at(0, -208))], ease: ease) {
                    for index in 0..<7 {
                        rule(x + 14, 20 + CGFloat(index) * 52, 50, 6)
                        rules(x + 14, 32 + CGFloat(index) * 52, [88, 78, 84], gap: 8)
                    }
                }
            }, text(x + 58, 176, label, .small, align: .center)]
        }
        return group {
            half(32, "Off", .steps(26))
            half(172, "On", .linear)
        }
    }

    // MARK: Tabs & Spaces

    private func tabSleep() -> PictureLayer {
        func sleeper(_ y: CGFloat, _ icon: TabIcon, wakes: Bool = false) -> [PictureLayer] {
            let until: Double = wakes ? 72 : 100
            let wake: [PictureMoment] = wakes ? [.init(77, 100, .home)] : []
            return [group(still: .opacity(0.42), [.init(0, 28, .home), .init(36, until, .opacity(0.42))] + wake) { tab(30, y, 54, icon: icon) }]
        }
        return scene {
            window {
                group([.init(0, 70, .home), .init(76, 100, .at(0, 36))]) { box(30, 38, 54, 15, .chosen, 5) }
                tab(30, 38)
                sleeper(56, .square)
                sleeper(74, .round, wakes: true)
                sleeper(92, .square)
                group([.init(0, 70, .home), .init(76, 100, .gone)]) {
                    rule(106, 36, 84, 8)
                    rules(106, 56, [160, 150, 164, 120])
                }
                group(still: .gone, [.init(0, 70, .gone), .init(76, 100, .home)]) {
                    box(106, 34, 164, 40, .area, 5)
                    rules(106, 84, [160, 146, 110])
                }
                text(106, 148, "Memory used", .small)
                box(182, 141, 88, 8, .area, 4)
                group(pivot: CGPoint(x: 182, y: 145), still: .wide(0.38), [.init(0, 28, .wide(0.95)), .init(40, 72, .wide(0.38)), .init(80, 100, .wide(0.5))]) {
                    box(182, 141, 88, 8, .ink, 4)
                }
                pointer([.init(0, 50, .at(190, 120)), .init(66, .at(66, 82)), .init(70, .at(66, 82, scale: 0.8)), .init(73, 100, .at(66, 82))])
            }
        }
    }

    private func archive() -> PictureLayer {
        let middle = CGPoint(x: 202, y: 78)
        return scene {
            window(side: 96) {
                text(32, 40, "Pinned", .heading)
                tab(30, 45, 84)
                text(32, 78, "Today", .heading)
                tab(30, 83, 84, chosen: true)
                group(still: .at(0, 18, opacity: 0.45), [.init(0, 42, .home), .init(50, .at(6, 0)), .init(66, 100, .at(24, 40, scale: 0.4, opacity: 0))]) {
                    tab(30, 100, 84, icon: .square)
                }
                group([.init(0, 60, .home), .init(66, .scaled(1.25)), .init(74, 100, .home)]) {
                    box(66, 146, 20, 13, .card, 2)
                    pen("M72 151h8")
                }
                group(pivot: CGPoint(x: 63, y: 146.5), [.init(0, 46, .home), .init(54, 64, .turned(-28)), .init(72, 100, .home)]) {
                    box(63, 141.5, 26, 5, .card, 2)
                }
                dot(202, 78, 30, .card)
                pen("M202 58v4M202 94v4M182 78h4M218 78h4")
                group(pivot: middle, [.init(0, 8, .home), .init(46, 100, .turned(720))]) { pen("M202 78V63", .thick) }
                group(pivot: middle, [.init(0, 8, .home), .init(46, 100, .turned(180))]) { pen("M202 78l9 6", .thick) }
                group(appears(40)) { text(202, 132, "12 hours later", align: .center) }
            }
        }
    }

    private func flightPaths() -> PictureLayer {
        let arrives = [PictureMoment(0, 56, .gone), PictureMoment(64, 100, .home)]
        return scene {
            box(14, 48, 84, 96, .card, 8)
            text(24, 66, "Mail")
            rules(24, 76, [60, 52])
            rule(24, 100, 46, 4, .link)
            rules(24, 114, [60, 34])
            window(130, 22, 174, 136, side: 56, over: [group(arrives) { box(130, 22, 174, 136, .outlined(.pictureBlue, 1.6), 10) }]) {
                tab(135, 44, 46)
                tab(135, 62, 46, icon: .square)
                group(appears(66)) { tab(135, 80, 46, chosen: true) }
                rule(200, 42, 60, 7)
                rules(200, 60, [86, 78, 88, 60])
            }
            // The link flies over as a paper plane.
            group(still: .at(208, 30, turn: 10, opacity: 0), [
                .init(0, 20, .at(44, 92, opacity: 0)), .init(24, .at(44, 88, turn: -10)), .init(42, .at(104, 44, turn: 12)),
                .init(60, .at(146, 78, turn: 50)), .init(64, 100, .at(146, 82, scale: 0.4, turn: 50, opacity: 0)),
            ], ease: .linear) { pen("M0 7L20 0 11 18 8.5 10.5Z", .card) }
            pointer([.init(0, .at(80, 150)), .init(14, .at(50, 102)), .init(18, .at(50, 102, scale: 0.8)), .init(22, 100, .at(50, 102))])
            group([.init(0, 60, .at(0, 8, opacity: 0)), .init(68, 100, .home)]) {
                box(160, 146, 114, 20, .card, 10)
                text(217, 160, "github.com → Work", align: .center)
            }
        }
    }

    // MARK: Search

    private func searchKeywords() -> PictureLayer {
        scene {
            bar(30)
            group(still: .gone, [.init(0, 30, .home), .init(33, 100, .gone)]) { typed(46, 52, "yt", 8, 14) }
            group([.init(0, 31, .scaled(0.7, opacity: 0)), .init(37, 100, .home)]) {
                box(40, 37, 66, 20, .ink, 7)
                text(73, 51, "YouTube", .onInk, align: .center)
            }
            typed(116, 51, "lofi beats", 42, 58)
            key(136, 150, "Tab", 46, down: 24)
            list(72, 66, 60)
            result(78, "lofi beats", "Search YouTube", at: 62, chosen: true)
            result(104, "lofi beats to study to", at: 65)
        }
    }

    private func searchSuggestions() -> PictureLayer {
        scene {
            bar(26)
            magnifier(48, 43)
            typed(66, 48, "weath", 10, 30)
            list(68, 92, 30)
            result(74, "weather today", at: 33, chosen: true)
            result(100, "weather this weekend", at: 37)
            result(126, "weather radar", at: 41)
        }
    }

    // MARK: General

    private func spotlight() -> PictureLayer {
        scene {
            bar(34, x: 44, 232)
            magnifier(62, 51, 5.5)
            typed(80, 56, "recip", 10, 30, .big)
            list(76, 72, 34, x: 44, 232)
            for (index, row) in [("Recipes to try", "Pinned tab"), ("Recipe swaps", "Note")].enumerated() {
                let y = CGFloat(index) * 32
                group(drops(38 + Double(index) * 5)) {
                    if index == 0 { box(52, 82, 216, 28, .area, 7) }
                    box(60, 87 + y, 18, 18, .outlined(.pictureCoral, 1.2), 5)
                    pen("M60 \(92.5 + y)h18", .pen(.ink, 1.2))
                    text(88, 100 + y, row.0)
                    text(260, 100 + y, row.1, .small, align: .right)
                }
            }
        }
    }

    private func handoff() -> PictureLayer {
        let dashes = pen("M196 20c20-14 44-12 58 6", .redMark)
        dashes.lineDashPattern = [4, 6]
        let march = CAKeyframeAnimation(keyPath: "lineDashPhase")
        march.values = [40, 0]
        dashes.add(march, lasting: length)
        return scene {
            window(14, 24, 196, 136, side: 48) {
                tab(18, 46, 40, chosen: true)
                tab(18, 64, 40, icon: .square)
                rule(76, 44, 70, 8)
                rules(76, 62, [116, 104, 118, 80])
                box(76, 108, 118, 38, .area, 5)
            }
            card(232, 33, 64, 120, 12)
            box(254, 38, 20, 4, .ink, 2)
            group([.init(0, 58, .at(0, 20, opacity: 0)), .init(68, 100, .home)]) {
                rule(240, 52, 34, 6)
                rules(240, 66, [48, 42, 48, 30], gap: 8)
                box(240, 102, 48, 34, .area, 4)
            }
            dashes
            group(still: .gone, [.init(0, 26, .at(186, 16, scale: 0.6, opacity: 0)), .init(32, .at(186, 10)), .init(46, .at(222, 0)),
                                 .init(58, 100, .at(250, 44, scale: 0.7, opacity: 0))]) {
                box(0, 0, 26, 20, .card, 4)
                rules(5, 5, [16, 12, 14], gap: 5, 2.4)
            }
        }
    }
}
