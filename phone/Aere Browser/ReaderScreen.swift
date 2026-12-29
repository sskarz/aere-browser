//
//  ReaderScreen.swift
//  Aere Browser (iPhone)
//
//  Reader: the article of a page and nothing else, over the page. What the Mac's script finds (`ReaderPage`). While it is read aloud, the
//  sentence is underlined.
//

import AereBrowserKit
import Foundation
import SwiftUI

struct ReaderScreen: View {
    let page: TabPage
    let content: ReaderContent
    /// What is in front of it: the clock, the camera, the bar.
    let clear: EdgeInsets
    @Environment(BrowserModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var isCalm
    @ScaledMetric(relativeTo: .body) private var side = 18.0
    @State private var isTouched = false
    @State private var scroll = ReaderKeys.Scroll()
    private struct Way: Equatable { let offset: CGFloat, end: CGFloat }
    /// The site's text size counts here too.
    private var size: CGFloat { side * CGFloat(page.textSize) / 100 }

    var body: some View {
        let sentence = spoken
        // The article's way, whatever the phone's is. (The × stays where it always is.)
        let way: LayoutDirection = PhonePageRules.isRightToLeft(([content.title] + content.blocks.prefix(8).map(\.text)).joined(separator: " ")) ? .rightToLeft : .leftToRight
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 10) {
                        Text(content.title).font(.display).fontDesign(.serif).accessibilityAddTraits(.isHeader).frame(maxWidth: .infinity, alignment: .leading).environment(\.layoutDirection, way)
                        Button { page.closeReader() } label: { PenMark(.close, side: 19).frame(width: 44, height: 44) }.buttonStyle(.press).accessibilityLabel("Close Reader")
                    }
                    if !content.byline.isEmpty { Text(content.byline).font(.small).soft().frame(maxWidth: .infinity, alignment: .leading).environment(\.layoutDirection, way) }
                    ForEach(Array(content.blocks.enumerated()), id: \.offset) { index, block in
                        line(block, sentence.flatMap { $0.block == index ? $0.range : nil }).id(index)
                            // (The app's own rounded letters go before what a font says itself.)
                            .fontDesign(.serif)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .environment(\.layoutDirection, way)
                    }
                }
                .textSelection(.enabled)
                .padding(.horizontal, 22)
                .padding(.top, 20)
                .padding(.bottom, 24)
                .frame(maxWidth: 640)
                .padding(clear)
                .frame(maxWidth: .infinity)
                .background { ScrollFinder { scroll.view = $0 } }
            }
            .background { ReaderKeys(page: page, scroll: scroll, clear: clear) }
            .onScrollPhaseChange { _, phase in
                isTouched = phase == .interacting || phase == .decelerating
                if phase == .interacting { model.touched(page) }
            }
            .onScrollGeometryChange(for: Way.self) { Way(offset: $0.contentOffset.y + $0.contentInsets.top, end: $0.contentSize.height + $0.contentInsets.top + $0.contentInsets.bottom - $0.containerSize.height) } action: { _, way in
                page.readerMoved(to: way.offset, end: way.end, isTouched: isTouched)
            }
            .onAppear { if let block = sentence?.block { reader.scrollTo(block, anchor: UnitPoint(x: 0.5, y: 0.35)) } }
            .onChange(of: sentence?.block) { _, block in if let block { withAnimation(Feel.quiet.moving(isCalm)) { reader.scrollTo(block, anchor: UnitPoint(x: 0.5, y: 0.35)) } } }
        }
        .foregroundStyle(Color.ink)
        .background(Color.paper)
    }

    /// Only of this text: the page may have been read before it changed.
    private var spoken: ListenPlan.Sentence? {
        let listener = model.listener
        guard listener.tab == page.id, let plan = listener.plan, let sentence = listener.sentence, let block = sentence.block,
              content.blocks.indices.contains(block), plan.readerBlocks.indices.contains(block), plan.readerBlocks[block] == content.blocks[block].text else { return nil }
        return sentence
    }

    @ViewBuilder private func line(_ block: ReaderContent.Block, _ range: NSRange?) -> some View {
        let text = Text(marked(block.text, range))
        switch block.kind {
        case .heading: text.font(.system(size: size * 1.2, weight: .bold, design: .serif)).padding(.top, 8).accessibilityAddTraits(.isHeader)
        case .text: text.font(.system(size: size, design: .serif)).lineSpacing(6)
        case .item:
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\u{2013}").accessibilityHidden(true)
                text.lineSpacing(6)
            }
            .font(.system(size: size, design: .serif))
        }
    }

    private func marked(_ text: String, _ range: NSRange?) -> AttributedString {
        var new = AttributedString(text)
        if let range, let part = Range(range, in: text), let start = AttributedString.Index(part.lowerBound, within: new), let end = AttributedString.Index(part.upperBound, within: new) {
            new[start..<end].swiftUI.underlineStyle = Text.LineStyle(pattern: .solid, color: .signal)
        }
        return new
    }
}

/// Over the address, or the Spaces, while a page is read aloud, whatever tab is on screen.
struct ListenRow: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        let listener = model.listener, isPlaying = listener.state != .paused
        HStack(spacing: 0) {
            button(isPlaying ? .pause : .play, isPlaying ? "Pause" : "Play") { listener.toggle() }
            button(.before, "Previous Paragraph") { listener.skip(-1) }.disabled(listener.plan == nil)
            button(.after, "Next Paragraph") { listener.skip(1) }.disabled(listener.plan == nil)
            Button { if let tab = listener.tab { model.show(tab) } } label: {
                Text(listener.isPrivate && !model.sidebar.isPrivate ? "Private Tab" : listener.title).font(.footnote.weight(.semibold)).lineLimit(1).frame(maxWidth: .infinity, minHeight: StageLayout.listen, alignment: .leading).padding(.horizontal, 6)
            }
            .buttonStyle(.pressRow)
            .accessibilityHint("Shows the page that is read")
            Menu {
                Picker("Speed", selection: Binding { listener.speed } set: { listener.setSpeed($0) }) { ForEach(ListenSpeed.all, id: \.self) { Text(ListenSpeed.label($0)).tag($0) } }.pickerStyle(.inline)
                if !listener.voices.isEmpty {
                    Picker("Voice", selection: Binding { listener.voice } set: { listener.setVoice($0) }) {
                        Text("Automatic").tag(String?.none)
                        ForEach(listener.voices, id: \.identifier) { Text($0.name).tag(String?.some($0.identifier)) }
                    }
                    .pickerStyle(.menu)
                }
            } label: { Text(ListenSpeed.label(listener.speed)).font(.footnote.weight(.heavy)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).foregroundStyle(Color.ink).frame(width: 48, height: StageLayout.listen).contentShape(.rect) }
                .accessibilityLabel("Speed and voice")
            button(.close, "Stop Listening") { listener.stop() }
        }
        .padding(.horizontal, 4)
        .overlay(alignment: .bottom) {
            Line().stroke(Color.ink.opacity(0.28), style: .init(lineWidth: 2, lineCap: .round, dash: [0.1, 5])).frame(height: 2).padding(.horizontal, 14).accessibilityHidden(true)
        }
    }

    private func button(_ icon: PenIcon, _ name: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { PenMark(icon, side: icon == .close ? 16 : 20).frame(width: 40, height: StageLayout.listen) }.buttonStyle(.press).accessibilityLabel(name)
    }
}
