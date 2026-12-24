//
//  WriteScreen.swift
//  Aere Agents
//
//  A message to a project's coordinator, from anywhere in the app.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import SwiftUI

struct WriteScreen: View {
    /// Nil: the person picks it, or picked it before.
    var to: ProjectID?
    @State private var isLeaving = false
    @FocusState private var isWriting: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var app = app
        NavigationStack {
            WritingPage {
                VStack(alignment: .leading, spacing: 15) {
                    ForEach(app.shown.links.filter { !$0.projects.isEmpty }) { link in
                        Text(app.shown.links.count > 1 ? "On \(link.name)" : "Which project?").font(.small).soft()
                        FlowRow(spacing: 8) {
                            ForEach(link.projects) { project in
                                let id = ProjectID(mac: link.id, project: project.id)
                                Button { app.message.to = id } label: {
                                    HStack(spacing: 8) { ProjectMark(stored: project.icon, side: 24); Text(project.name).font(.subheadline.bold()) }
                                        .padding(.horizontal, 11).frame(minHeight: 44).paperCard(app.message.to == id ? .ink : nil, corner: 14).contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(app.message.to == id ? .isSelected : [])
                            }
                        }
                    }
                    TextField(Self.hint, text: $app.message.text, prompt: Text(Self.hint).foregroundStyle(Color.inkSoft), axis: .vertical)
                        .lineLimit(7...20).padding(15).paperCard().focused($isWriting).keptInSight(while: isWriting)
                    Text("Agents keep working on the Mac after you lock your phone.").font(.subheadline).soft()
                }
                .padding(18)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { BottomBar { Button("Send", action: send).buttonStyle(.inkPrimary).disabled(app.message.to == nil || app.message.isEmpty) } }
            .onPaper()
            .navigationTitle("New Message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if app.message.isEmpty { leave(keeping: false) } else { isLeaving = true } }.tint(.signal)
                        .confirmationDialog("Keep what you wrote?", isPresented: $isLeaving, titleVisibility: .visible) {
                            Button("Keep It") { leave(keeping: true) }
                            Button("Delete It", role: .destructive) { leave(keeping: false) }
                        } message: { Text("It will be here the next time you press New Message.").foregroundStyle(Color.ink) }
                        // Keep It in ink. (Only what deletes is red, as everywhere on iOS.)
                        .tint(.ink)
                }
            }
        }
        .interactiveDismissDisabled(!app.message.isEmpty)
        .onAppear {
            app.bringMessageBack()
            if let to { app.message.to = to }
            let all = app.shown.links.flatMap { link in link.projects.map { ProjectID(mac: link.id, project: $0.id) } }
            if let picked = app.message.to, !all.contains(picked) { app.message.to = nil }
            // The only one there is needs no choice. What is written already may have been for one that is gone: that one isn't swapped.
            if app.message.to == nil, app.message.isEmpty, all.count == 1 { app.message.to = all.first }
            isWriting = true
        }
    }

    private static let hint = "What should they work on? The microphone on your keyboard works here too."

    private func leave(keeping: Bool) {
        if !keeping { app.message = NewMessage() }
        dismiss()
    }

    private func send() {
        guard let to = app.message.to, let link = app.shown[to.mac] else { return }
        link.send(app.message.text, project: to.project, chat: link.project(to.project)?.coordinator?.id)
        app.message = NewMessage()
        app.path = [.project(mac: to.mac, to.project)]
        dismiss()
    }
}

/// Side by side, onto the next line when there is no room.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(subviews, width: proposal.width ?? .infinity).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, point) in zip(subviews, place(subviews, width: bounds.width).points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }

    private func place(_ views: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in views {
            let size = view.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: widest, height: y + row))
    }
}
