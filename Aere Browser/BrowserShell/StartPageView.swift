//
//  StartPageView.swift
//  Aere Browser
//
//  What the page card shows with no tab selected: the animated mark and a nudge toward ⌘T. Incognito
//  windows say that nothing is kept.
//

import AppKit
import SwiftUI

struct StartPageView: View {
    var isIncognito = false
    var onNewTab: () -> Void

    var body: some View {
        ZStack {
            ScribblePaperBackground()
            VStack(spacing: 18) {
                AereBrowserMark(mode: .hero, identifier: "aere.heroMark")
                    .frame(maxWidth: 340, maxHeight: 200)

                Text(isIncognito ? "Incognito." : "Untangle the web.")
                    .aereTitleFont(.largeTitle)
                    .foregroundStyle(AereTheme.ink)

                Text(isIncognito
                     ? "No history, cookies or tabs from this window are kept after you close it."
                     : "Press ⌘T to open a page or search. ⌘S tucks the sidebar away.")
                    .font(AereTheme.bodyFont(.title3))
                    .foregroundStyle(AereTheme.inkSecondary)
                    .multilineTextAlignment(.center)

                ScribbleActionButton(title: "New Tab", identifier: "aere.startNewTabButton", style: .primary,
                                     action: onNewTab)
                    .fixedSize()
            }
            .padding(32)
        }
        .fontDesign(AereTheme.fontDesign)
    }
}
