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

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("Feed address or GitHub repository", text: $text)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go)
                        .padding(14).paperCard().focused($isWriting).onSubmit(add)
                    if let trouble { Text(trouble).foregroundStyle(Color.signal) }
                    Text("What is new there comes into a folder in \(model.sidebar.space.name) by itself, the newest first.").font(.subheadline).soft()
                }
                .padding(18)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                BottomBar { Button(adding == nil ? "Create" : "One Moment", action: add).buttonStyle(.inkPrimary).disabled(text.isEmpty || adding != nil) }
            }
            .onPaper()
            .navigationTitle("New Feed Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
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
