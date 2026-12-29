//
//  NewFolderRow.swift
//  Aere Agents
//
//  "New Folder" below the folders of a Mac: the row turns into the field for its name.
//

import AereAgentKit
import AerePhoneKit
import SwiftUI

struct NewFolderRow: View {
    let link: PhoneLink
    /// The folder it goes into, as that Mac named it.
    let place: String
    /// The air beside it: as the rows it stands with.
    var inset = 0.0
    /// The least room for its mark: as theirs.
    var mark = 28.0
    let made: (RemoteFolders.Folder) -> Void
    @State private var isNaming = false
    @State private var name = ""
    @State private var problem: String?
    @State private var isMaking = false
    @FocusState private var hasKeyboard: Bool
    @Environment(\.accessibilityReduceMotion) private var isCalm

    /// The field and its button, while there are any.
    fileprivate static let field = "new folder"

    /// Only in the person's own folder, where a phone may (`RemoteFolderLook.mayMake`). `home`: nil: not known (yet).
    static func isShown(in look: RemoteFolders, home: String?, on link: PhoneLink) -> Bool {
        guard link.makesFolders, look.problem == nil, let home, let path = look.path else { return false }
        return path == home || path.hasPrefix(home + "/")
    }

    private var isNameless: Bool { name.allSatisfy(\.isWhitespace) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .leading) {
                if isNaming {
                    HStack(spacing: 12) {
                        PenMark(.folder, side: 21).frame(minWidth: mark)
                        TextField("Name", text: $name, prompt: Text("Name").foregroundStyle(Color.inkSoft)).bold().focused($hasKeyboard).submitLabel(.done).autocorrectionDisabled()
                            .onSubmit(make)
                            // (Only once it is there: iOS gives the keyboard to nothing that isn't yet.)
                            .onAppear { hasKeyboard = true }
                        if isMaking { LoopMark(side: 20).accessibilityLabel("Making it") } else { Button("Make", action: make).buttonStyle(.inkSmall).disabled(isNameless || !link.isOn) }
                    }
                    .frame(minHeight: 48)
                    .id(Self.field)
                    .transition(.opacity)
                } else {
                    Button {
                        withAnimation(Feel.quiet.moving(isCalm) ?? .fade) { isNaming = true }
                    } label: {
                        HStack(spacing: 12) {
                            PenMark(.plus, side: 21).frame(minWidth: mark)
                            Text("New Folder").bold().frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(minHeight: 48)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.pressRow)
                    .disabled(!link.isOn)
                    .transition(.opacity)
                }
            }
            if let problem { Text(verbatim: problem).font(.footnote).foregroundStyle(Color.signal).padding(.bottom, 9).transition(.opacity) }
        }
        .padding(.horizontal, inset)
        .animation(.fade, value: problem)
        .animation(.fade, value: isMaking)
        // Put away with nothing written: the row again.
        .onChange(of: hasKeyboard) { if !hasKeyboard, isNameless, !isMaking { withAnimation(.fade) { (isNaming, problem) = (false, nil) } } }
    }

    private func make() {
        guard !isNameless, !isMaking else { return }
        (isMaking, problem) = (true, nil)
        Task {
            let new = await link.makeFolder(name, in: place)
            isMaking = false
            if let why = new.problem {
                problem = why
                hasKeyboard = true
                return
            }
            Keyboard.putAway()
            (isNaming, name) = (false, "")
            made(RemoteFolders.Folder(path: new.path, name: (new.path as NSString).lastPathComponent))
        }
    }
}

extension View {
    /// Around the list a `NewFolderRow` is in. iOS brings what is written above the keyboard, but not all of the button beside it.
    func showsNewFolder() -> some View {
        ScrollViewReader { page in
            onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height - $0.contentInsets.bottom } action: { old, new in
                if new < old { page.scrollTo(NewFolderRow.field, anchor: .bottom) }
            }
        }
    }
}

extension RemoteFolders {
    /// With one that was just made in it.
    func with(_ new: Folder) -> RemoteFolders {
        var all = self
        guard !folders.contains(where: { $0.path == new.path }) else { return all }
        all.folders = (folders + [new]).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return all
    }
}
