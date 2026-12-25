//
//  SiteMark.swift
//  Aere Browser (iPhone)
//
//  What a site is known by: its own icon, and its first letter until that is there or when it has none (`PhoneIcons`).
//

import AereBrowserKit
import Foundation
import SwiftUI
import UIKit

/// In a list, on a stamp of paper.
struct SiteMark: View {
    let url: URL?
    var title = ""
    /// On paper of its own color it needs another one.
    var paper = Color.card
    /// The person has a tab there: its site may be asked for the icon.
    var isTab = false
    @ScaledMetric private var side = 28.0

    var body: some View {
        SitePicture(url: url, letter: PhonePageRules.letter(for: url, title: title), size: side * 0.5, picture: side * 0.68, mayAsk: isTab)
            .frame(width: side, height: side)
            .modifier(IconPaper(url: url, paper: paper, corner: side * 0.32))
            .accessibilityHidden(true)
    }
}

/// The icon, or the letter it stands in for. `size`: of the letter.
struct SitePicture: View {
    let url: URL?
    let letter: String
    let size: CGFloat
    let picture: CGFloat
    let mayAsk: Bool
    @Environment(BrowserModel.self) private var model

    var body: some View {
        let image = model.icon(for: url)
        ZStack {
            if let image {
                Image(uiImage: image).resizable().interpolation(.high).scaledToFit()
                    .frame(width: picture, height: picture)
                    .clipShape(.rect(cornerRadius: picture * 0.22, style: .continuous))
                    .transition(.opacity)
            } else {
                Text(letter).font(.system(size: size, weight: .heavy, design: .rounded)).foregroundStyle(Color.ink).lineLimit(1).fixedSize().transition(.opacity)
            }
        }
        .motion(value: image == nil)
        // (Again when it was deleted with the website data, or there is a connection again.)
        .task(id: Asked(url: url, profile: model.sidebar.space.profile, turn: model.browser.icons.turn)) { if mayAsk { model.wantIcon(for: url) } }
    }

    private struct Asked: Equatable {
        let url: URL?
        let profile: UUID
        let turn: Int
    }
}

/// Icons are drawn for light paper, many of them in black: they have it on a dark phone too.
struct IconPaper: ViewModifier {
    let url: URL?
    let paper: Color
    let corner: CGFloat
    @Environment(BrowserModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let hasIcon = model.icon(for: url) != nil
        content.background { RoundedRectangle(cornerRadius: corner, style: .continuous).fill(paper).environment(\.colorScheme, hasIcon ? .light : scheme) }
    }
}

extension BrowserModel {
    private static let images = NSCache<NSUUID, UIImage>(), menuImages = NSCache<UIImage, UIImage>()

    /// Of the profile the person is in: all that is listed is in it.
    func icon(for url: URL?) -> UIImage? {
        guard let icon = browser.icons.icon(for: url, profile: sidebar.keptSpace.profile) else { return nil }
        if let image = Self.images.object(forKey: icon.id as NSUUID) { return image }
        guard let image = UIImage(data: icon.png) else { return nil }
        Self.images.setObject(image, forKey: icon.id as NSUUID)
        return image
    }

    /// For one of iOS's own menus, which takes a picture as large as it is.
    func menuIcon(for url: URL?) -> Image {
        guard let icon = icon(for: url) else { return Image(systemName: "globe") }
        if let image = Self.menuImages.object(forKey: icon) { return Image(uiImage: image) }
        let place = CGRect(x: 0, y: 0, width: 24, height: 24)
        let image = UIGraphicsImageRenderer(size: place.size).image { _ in
            UIBezierPath(roundedRect: place, cornerRadius: 5.3).addClip()
            // (On light paper, like all of them: `IconPaper`.)
            UIColor.white.setFill()
            UIRectFill(place)
            icon.draw(in: place.insetBy(dx: 2, dy: 2))
        }.withRenderingMode(.alwaysOriginal)
        Self.menuImages.setObject(image, forKey: icon)
        return Image(uiImage: image)
    }

    /// (A private tab's site isn't asked: what it sends would be kept.)
    func wantIcon(for url: URL?) { if !sidebar.isPrivate { browser.icons.want(url, profile: sidebar.space.profile) } }
}
