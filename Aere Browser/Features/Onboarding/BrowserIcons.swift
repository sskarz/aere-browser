//
//  BrowserIcons.swift
//  Aere Browser
//
//  (Importers) The icon of a browser in the import list. An installed app's own icon is used when the app
//  can be found under any of its bundle identifiers (`BrowserKind.bundleIdentifiers`: stable channel first,
//  then Beta / Dev / Canary / Nightly / Developer Edition / GX). Otherwise (the browser's data is still on
//  disk but the app is gone, or never was) a neutral Scribble icon is drawn: the browser's initial in New York
//  italic inside a hand-drawn box with a checker shadow. Aere never bundles or draws another company's logo.
//

import AppKit
import Foundation

enum BrowserIconSource: String {
    case app, fallback
}

enum BrowserFallbackIcon {
    /// Draws the fallback icon into `rect` (a square). Seeded per browser so each box wobbles differently.
    static func draw(_ ctx: CGContext, kind: BrowserKind, in rect: CGRect, dark: Bool) {
        let seed = AereTheme.seed(for: "icon." + kind.rawValue)
        let box = rect.insetBy(dx: 1, dy: 1)
        ScribbleCardPainter.drawCard(ctx, rect: CGRect(x: box.minX, y: box.minY, width: box.width - 3, height: box.height - 3),
                                     seed: seed, dark: dark, radius: 8, offset: 3, face: .paper,
                                     lineWidth: AereTheme.line, wobble: 0.5)
        let letter = String(kind.displayName.prefix(1)).uppercased() as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsTitleFont(size: 22),
            .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark),
        ]
        let size = letter.size(withAttributes: attributes)
        letter.draw(at: CGPoint(x: box.minX + (box.width - 3 - size.width) / 2, y: box.minY + (box.height - 3 - size.height) / 2),
                    withAttributes: attributes)
    }
}
