//
//  PageScreen.swift
//  Aere Agents
//
//  (iPhone browser) A web page on the Space's color, with what a thumb needs below it.
//

import AereBrowserKit
import AerePhoneKit
import Foundation
import SwiftUI
import UIKit
import WebKit

struct PageScreen: View {
    @Environment(BrowserModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                if let page = model.page { PageCard(page: page).id(page.id) } else if model.isWide { NothingOpen() } else { Color.clear }
                if let note = model.note { NoteView(note: note).padding(10).transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .motion(value: model.note)
            .padding(.horizontal, 7)
            .padding(.top, 4)
            PageBar(page: model.page)
        }
        // The page moves its own fields above the keyboard; the bar stays where it is.
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

/// Beside the tabs, where a page would be. At the top: in the middle it would stand in the bend of a half open phone.
private struct NothingOpen: View {
    @Environment(BrowserModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Nothing is open.").soft()
            Button("New Tab") { model.newTab() }.buttonStyle(.inkSmall)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct PageCard: View {
    let page: TabPage
    @Environment(\.barEdge) private var edge

    var body: some View {
        // There its corner is close to the screen's own, which is much rounder.
        let corner: CGFloat = edge == nil ? 17 : 26
        WebHolder(web: page.web)
            .opacity(page.problem == nil ? 1 : 0)
            .accessibilityHidden(page.problem != nil)
            .overlay { if let problem = page.problem { ProblemView(problem: problem) { page.reload() } } }
            .overlay(alignment: .top) { if page.isLoading { LoadingLine(progress: page.progress) } }
            .background(Color.card)
            .clipShape(.drawn(corner))
            .overlay { UnevenRoundedRectangle.drawn(corner).strokeBorder(Color.ink, lineWidth: 2).allowsHitTesting(false) }
            .modifier(Questions(page: page))
    }
}

/// WebKit's view. The model keeps it, this only shows it.
private struct WebHolder: UIViewRepresentable {
    let web: WKWebView

    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ holder: UIView, context: Context) {
        guard web.superview !== holder else { return }
        holder.subviews.forEach { $0.removeFromSuperview() }
        web.frame = holder.bounds
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.addSubview(web)
    }
}

private struct LoadingLine: View {
    let progress: Double
    var body: some View {
        GeometryReader { space in Rectangle().fill(Color.signal).frame(width: space.size.width * max(0.06, progress)) }
            .frame(height: 3)
            .motion(value: progress)
            .accessibilityHidden(true)
    }
}

private struct ProblemView: View {
    let problem: PhonePageRules.Problem
    let again: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(problem.title).font(.headline2).fontDesign(.serif).accessibilityAddTraits(.isHeader)
                Text(problem.detail).soft()
                if problem.canRetry { Button("Try Again", action: again).buttonStyle(.inkSmall) }
            }
            .padding(24)
            .padding(.top, 60)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.card)
    }
}

/// "example.com asks", "Open Mail?"
private struct Questions: ViewModifier {
    let page: TabPage
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .alert(page.question?.title ?? "", isPresented: Binding { page.question != nil } set: { if !$0 { page.dismissed(page.question?.id) } }, presenting: page.question) { question in
                if question.canSilence { Button("Stop Asking", role: .destructive) { page.silence() } }
                switch question.kind {
                case .alert: Button("OK") { page.answer("") }
                case .confirm:
                    Button("OK") { page.answer("") }
                    Button("Cancel", role: .cancel) { page.answer(nil) }
                case .prompt:
                    TextField("", text: $text)
                    Button("OK") { page.answer(text) }
                    Button("Cancel", role: .cancel) { page.answer(nil) }
                case .leave:
                    Button("Open") { page.answer("") }
                    Button("Stay Here", role: .cancel) { page.answer(nil) }
                }
            } message: { Text($0.text) }
            .onChange(of: page.question?.id) { if case .prompt(let given) = page.question?.kind { text = given } }
    }
}

struct FileSheet: View {
    let file: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(PhonePageRules.title(file.lastPathComponent)).font(.headline2).fontDesign(.serif)
            Text("Keep it in Files, or send it on. Aere doesn\u{2019}t keep it.").soft()
            ShareLink(item: file) { Text("Save or Share") }.buttonStyle(.inkPrimary)
            Button("Done") { dismiss() }.buttonStyle(.ink)
        }
        .padding(24)
        .presentationDetents([.medium])
        .onPaper()
        .onDisappear { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }
}

struct NoteView: View {
    let note: BrowserModel.Note
    @Environment(BrowserModel.self) private var model

    var body: some View {
        HStack(spacing: 11) {
            VStack(alignment: .leading, spacing: 1) {
                Text(note.text).font(.subheadline.bold()).lineLimit(2)
                if let detail = note.detail { Text(detail).font(.footnote).soft() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let button = note.button {
                Button(button) { model.dismissNote(); note.action() }.font(.subheadline.bold()).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 54)
        .paperCard(corner: 16)
        .shadow(color: .black.opacity(0.35), radius: 0, x: 4, y: 4)
    }
}

// MARK: - The bar

/// Only the address where iOS has the buttons beside the page (`SideBar`).
private struct PageBar: View {
    let page: TabPage?
    @Environment(\.barEdge) private var edge
    @Environment(BrowserModel.self) private var model
    @Environment(AppModel.self) private var agents

    var body: some View {
        HStack(spacing: 2) {
            if edge == nil { BarButton(name: "Back", symbol: "chevron.left") { model.back() }.disabled(!model.canGoBack) }
            HStack(spacing: 0) {
                Button { model.search() } label: {
                    HStack(spacing: 9) {
                        SiteMark(url: page?.url)
                        Text(host).font(.subheadline.bold()).lineLimit(1).truncationMode(.head).frame(maxWidth: .infinity, alignment: .leading)
                        if PhonePageRules.isPlain(page?.url) { Text("Not private").font(.small).foregroundStyle(Color.signal).lineLimit(1).minimumScaleFactor(0.7).layoutPriority(-1) }
                    }
                    .padding(.leading, 9)
                    .frame(minHeight: 48)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(PhonePageRules.isPlain(page?.url) ? "\(host), not private" : host)
                .accessibilityHint("Search or enter an address")
                if let page, edge == nil { PageMenu(page: page) }
            }
            .paperCard(corner: 16)
            if edge == nil {
                BarButton(name: "Hand this page to an agent", symbol: "cursorarrow") { model.sheet = .hand }
                    .overlay(alignment: .topTrailing) {
                        if !agents.shown.needs.isEmpty { Circle().fill(Color.signal).strokeBorder(Color.card, lineWidth: 1.6).frame(width: 11, height: 11).padding(7).accessibilityHidden(true) }
                    }
                BarButton(name: model.tabsName, symbol: "sidebar.left") { model.pressTabs() }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        // The address has to fit beside four buttons. Its whole text is on the search page, as large as the person likes.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var host: String {
        let host = PhonePageRules.shownHost(page?.url)
        return host.isEmpty ? "Search or enter an address" : host
    }
}

struct BarButton: View {
    let name: String
    let symbol: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(Color.ink).frame(width: 44, height: 48).contentShape(.rect).opacity(isEnabled ? 1 : 0.3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

private struct PageMenu: View {
    let page: TabPage

    var body: some View {
        Menu { PageActions(page: page) } label: {
            Image(systemName: "ellipsis").font(.body.bold()).foregroundStyle(Color.ink).frame(width: 42, height: 48).contentShape(.rect)
        }
        .accessibilityLabel("More for this page")
    }
}

struct PageActions: View {
    let page: TabPage
    @Environment(BrowserModel.self) private var model

    var body: some View {
        if let url = page.url {
            ShareLink(item: url)
            Button("Copy Address", systemImage: "link") { UIPasteboard.general.url = url; model.say("Address copied") }
        }
        Button("Reload", systemImage: "arrow.clockwise") { page.reload() }
        if page.canGoForward { Button("Forward", systemImage: "chevron.right") { page.web.goForward() } }
        Divider()
        if let item = model.sidebar[page.id] { TabActions(item: item) }
    }
}
