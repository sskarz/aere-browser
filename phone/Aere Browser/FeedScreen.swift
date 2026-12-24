//
//  FeedScreen.swift
//  Aere Browser (iPhone)
//
//  A new folder that fills itself: a site's feed or a GitHub repository. The page that is open offers its own.
//

import AereBrowserKit
import Foundation
import SwiftUI
import UIKit

struct FeedScreen: View {
    @Environment(BrowserModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var trouble: String?
    @State private var adding: Task<Void, Never>?
    @FocusState private var isWriting: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Above what scrolls: with large letters and the keyboard there is room for little else.
                TextField("Feed address or GitHub repository", text: $text, prompt: Text("Feed address or GitHub repository").foregroundStyle(Color.inkSoft))
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go)
                    .padding(14).paperCard().focused($isWriting).onSubmit(add)
                    .padding(.horizontal, 18)
                    .padding(.top, 18)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let trouble { Text(trouble).foregroundStyle(Color.signal) }
                        Text("What is new there comes into a folder in \(model.sidebar.space.name) by itself, the newest first.").font(.subheadline).soft()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                BottomBar { Button(adding == nil ? "Create" : "One Moment", action: add).buttonStyle(.inkPrimary).disabled(text.isEmpty || adding != nil) }
            }
            .onPaper()
            .navigationTitle("New Feed Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .task {
            isWriting = true
            if let offer = await model.feedOfPage(), text.isEmpty { text = offer }
        }
        .onDisappear { adding?.cancel() }
    }

    private func add() {
        guard adding == nil, !text.isEmpty else { return }
        trouble = nil
        let space = model.sidebar.current
        adding = Task {
            let answer = await model.browser.feeds.add(text, in: space)
            guard !Task.isCancelled else { return }
            adding = nil
            trouble = answer
            if let answer { UIAccessibility.post(notification: .announcement, argument: answer) } else {
                dismiss()
                model.showTabs()
            }
        }
    }
}
