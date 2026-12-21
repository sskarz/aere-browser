//
//  SettingsPictures+Web.swift
//  Aere Browser
//
//  (Settings redesign) The pictures about pages: what Aere keeps out of them, video, private windows, and local sites. Drawn
//  after docs/design/settings-redesign/mockup/demos.py.
//

import AppKit

extension PictureKit {
    func floatingVideo() -> PictureLayer {
        scene {
            window {
                group(still: .at(0, 18), [.init(0, 34, .home), .init(40, 100, .at(0, 18))]) { box(30, 38, 54, 15, .chosen, 5) }
                tab(30, 38)
                tab(30, 56, icon: .square)
                tab(30, 74, line: 20)
                group([.init(0, 36, .gone), .init(42, 100, .home)]) {
                    rule(106, 34, 84, 8)
                    rules(106, 54, [164, 152, 166, 140, 158, 96])
                }
                group(still: .at(60, 58, scale: 0.5), [.init(0, 38, .home), .init(54, 100, .at(60, 58, scale: 0.5))]) {
                    box(112, 34, 156, 88, .video, 6)
                    pen("M182 66l18 12-18 12z", .filled(.pictureVideoPlay))
                    box(122, 110, 136, 4, .filled(.pictureVideoTrack), 2)
                    group(pivot: CGPoint(x: 122, y: 112), still: .wide(0.6), [.init(0, .wide(0.15)), .init(100, .wide(0.85))], ease: .linear) {
                        box(122, 110, 136, 4, .red, 2)
                    }
                }
                pointer([.init(0, 12, .at(150, 140)), .init(30, .at(62, 60)), .init(34, .at(62, 60, scale: 0.8)), .init(37, 100, .at(62, 60))])
            }
        }
    }

    func cookieBanners() -> PictureLayer {
        scene {
            window {
                tab(30, 38, 54, chosen: true)
                tab(30, 56, icon: .square)
                rule(106, 34, 84, 8)
                rules(106, 54, [164, 152, 166, 140])
                box(106, 102, 164, 50, .area, 5)
                group([.init(0, 14, .at(0, 70, opacity: 0)), .init(24, 56, .home), .init(66, 100, .at(0, 60, opacity: 0))]) {
                    box(100, 112, 176, 46, .card, 7)
                    text(110, 128, "We use cookies")
                    button(110, 136, 62, 14, "Accept all", filled: true)
                    button(178, 136, 44, 14, "Reject")
                }
                drawing("M184 151c10 3 24 2 34-1", [.init(0, 34, .drawn(0)), .init(44, 56, .home), .init(58, 100, .gone)])
            }
        }
    }

    func cleanLinks() -> PictureLayer {
        scene {
            shadow(24, 72, 280, 40, 12)
            box(20, 67, 280, 40, .card, 12)
            dot(38, 87, 5, .line)
            pen("M42 91l4 4")
            text(164, 91, "shop.com/shoes", .big, align: .right)
            group(still: .opacity(0.6), [.init(0, 50, .home), .init(66, 100, .at(0, 46, turn: 7, opacity: 0))], ease: .fall) {
                text(165, 91, "?utm_source=mail", .trail)
            }
            drawing("M165 88c30-4 70 3 104-1", [.init(0, 24, .drawn(0)), .init(40, 50, .home), .init(58, 100, .gone)])
            group([.init(0, 50, .home), .init(56, 100, .gone)]) { text(160, 44, "The link you got", .small, align: .center) }
            group(still: .gone, [.init(0, 58, .gone), .init(64, 100, .home)]) { text(160, 44, "The link Aere opens", .small, align: .center) }
        }
    }

    func adBlocking() -> PictureLayer {
        func ad(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> [PictureLayer] {
            [box(x, y, w, h, .outlined(.pictureAd, 1.1), 4), text(x + w / 2, y + h / 2 + 4, "Ad", .onAd, align: .center)]
        }
        return scene {
            window {
                tab(30, 38, 54, chosen: true)
                tab(30, 56, icon: .square)
                rule(106, 32, 84, 8)
                group(pivot: CGPoint(x: 188, y: 48), [.init(0, 30, .home), .init(42, 100, .tall(0, opacity: 0))]) {
                    ad(106, 48, 164, 26)
                }
                group([.init(0, 34, .home), .init(48, 100, .at(0, -34))]) {
                    rules(106, 84, [100, 92, 104, 88, 60])
                    group([.init(0, 36, .home), .init(48, 100, .scaled(0.4, opacity: 0))]) { ad(222, 82, 48, 52) }
                    group(still: .gone, [.init(0, 46, .gone), .init(56, 100, .home)]) { box(222, 82, 48, 52, .area, 5) }
                }
                group(still: .gone, [.init(0, 48, .at(0, 12, opacity: 0)), .init(58, 100, .home)]) { rules(106, 112, [164, 150, 160]) }
                drawing("M112 52c50 10 100 4 150 20M262 52c-50 6-100 8-150 20", [.init(0, 14, .drawn(0)), .init(28, 32, .home), .init(38, 100, .gone)])
            }
        }
    }

    func privateLock() -> PictureLayer {
        let locked = [PictureMoment(0, 34, .gone), PictureMoment(42, 72, .home), PictureMoment(80, 100, .gone)]
        return scene {
            window(color: .picturePrivate, page: .picturePrivate) {
                tab(30, 38, 54, chosen: true)
                tab(30, 56, icon: .square)
                rule(106, 36, 84, 8)
                rules(106, 56, [160, 150, 164, 120])
                box(106, 104, 164, 46, .area, 5)
                group(locked) {
                    box(89, 19, 198, 146, .filled(.settingsCard), 6)
                    box(174, 82, 32, 25, .card, 5)
                    pen("M180 82v-7a10 10 0 0 1 20 0v7")
                    dot(190, 94, 2.6, .ink)
                    text(190, 126, "Locked", align: .center)
                }
                group(still: .gone, [.init(0, 56, .scaled(0.8, opacity: 0)), .init(62, 72, .home), .init(80, 100, .gone)]) {
                    for radius in [4, 8, 12] { pen("M\(190 - radius) 146a\(radius) \(radius) 0 0 1 \(2 * radius) 0", .redLine) }
                }
            }
            group([.init(0, 16, .at(0, -8, opacity: 0)), .init(22, 46, .home), .init(52, 100, .gone)]) {
                box(112, 3, 100, 22, .card, 11)
                pen("M129 8a6 6 0 1 0 5 9.5 5.2 5.2 0 0 1-5-9.5z", .ink)
                text(142, 18, "Mac sleeps")
            }
        }
    }

    func linkPreviews() -> PictureLayer {
        group {
            scene {
                window {
                    tab(30, 38, 54, chosen: true)
                    tab(30, 56, icon: .square)
                    rule(106, 32, 84, 8)
                    rules(106, 50, [164, 150])
                    rule(106, 122, 60)
                    rule(170, 122, 56, 4, .link)
                    rule(230, 122, 40)
                    rules(106, 133, [164, 100])
                    group(pivot: CGPoint(x: 198, y: 110), [.init(0, 40, .scaled(0.6, opacity: 0)), .init(48, 84, .home), .init(90, 100, .scaled(0.8, opacity: 0))]) {
                        card(146, 42, 126, 64, 8)
                        text(156, 58, "Sourdough, step by step", size: 9)
                        rules(156, 68, [104, 96, 70], gap: 9)
                    }
                    pointer([.init(0, .at(250, 150)), .init(24, 100, .at(196, 125))])
                }
            }
            shadow(34, 125, 38, 22, 6)
            group([.init(0, 34, .home), .init(38, 84, .at(0, 3)), .init(88, 100, .home)]) {
                box(34, 122, 38, 22, .card, 6)
                text(53, 137, "⇧", align: .center)
            }
        }
    }

    func developerBar() -> PictureLayer {
        scene {
            window(side: 20) {
                box(50, 24, 232, 20, .field, 7)
                text(62, 38, "localhost:3000", .tab)
                group(still: .at(0, 20), [.init(0, 26, .home), .init(38, 100, .at(0, 20))]) {
                    rule(60, 60, 90, 8)
                    rules(60, 80, [210, 196, 214])
                    box(60, 122, 212, 18, .area, 5)
                }
                group(pivot: CGPoint(x: 166, y: 48), [.init(0, 24, .tall(0, opacity: 0)), .init(34, 100, .home)]) {
                    box(50, 48, 232, 22, .ink, 7)
                    text(92, 63, "Inspector", .onInk, align: .center)
                    text(166, 63, "Reload", .onInk, align: .center)
                    text(240, 63, "Capture", .onInk, align: .center)
                }
                group(still: .gone, [.init(0, 56, .scaled(1.2, opacity: 0)), .init(62, 80, .home), .init(86, 100, .gone)]) {
                    box(202, 46, 76, 26, .pen(.accent, 2), 8)
                }
            }
        }
    }
}
