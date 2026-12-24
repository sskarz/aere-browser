//
//  SetUpScreen.swift
//  Aere Agents
//
//  Letting this iPhone in on a Mac: scan the code Aere shows there (or paste its link), compare six digits, press Allow there.
//

import Accessibility
import AereAgentKit
import AerePhoneKit
import SwiftUI
import UIKit

struct SetUpScreen: View {
    private enum Step { case start, scan, connect(PhoneLink), problem(PhoneTroubleText) }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var step = Step.start

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .start: start
                case .scan: scan
                case .connect(let link): ConnectView(link: link, again: { link.sleep(); step = .scan }, done: { dismiss() })
                case .problem(let text): problem(text)
                }
            }
            .onPaper()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .onDisappear { if case .connect(let link) = step, !link.isAdded { link.sleep() } }
    }

    private var start: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Set up your Mac").font(.display).accessibilityAddTraits(.isHeader)
                SetUpStep(mark: .number(1), title: "Open Aere on your Mac", line: "Settings, Your Machines, Connect an iPhone. It shows a code.")
                SetUpStep(mark: .number(2), title: "Scan the code with this iPhone", line: "At home, both on the same Wi-Fi is enough.")
                SetUpStep(mark: .number(3), title: "Press Allow on the Mac", line: "Both show the same six digits.")
                SetUpStep(mark: .none, title: "For away from home", line: "Tailscale, a free app, connects your own devices from anywhere. Have it on the Mac and on this iPhone.")
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomBar {
                Button("Scan the Code") { step = .scan }.buttonStyle(.inkPrimary)
                PasteLink { read($0) }
            }
        }
    }

    private var scan: some View {
        VStack(spacing: 16) {
            CodeScanner { read($0) }
                .clipShape(.drawn(18))
            Text("Point it at the code Aere shows on your Mac.").soft()
        }
        .padding(18)
        .safeAreaInset(edge: .bottom, spacing: 0) { BottomBar { PasteLink { read($0) } } }
    }

    private func problem(_ text: PhoneTroubleText) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text.title).font(.display)
            Text(text.detail).soft()
            Spacer()
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomBar {
                Button("Scan Again") { step = .scan }.buttonStyle(.inkPrimary)
                PasteLink { read($0) }
            }
        }
    }

    private func read(_ text: String) {
        if case .connect = step { return }
        switch app.macs.setUp(text) {
        case .success(let link): step = .connect(link)
        case .failure(let why): step = .problem(PhoneTroubleText(why))
        }
    }
}

/// For a link that came another way (AirDrop, Universal Clipboard).
private struct PasteLink: View {
    let read: (String) -> Void
    var body: some View {
        Button("Paste a Setup Link") { read(UIPasteboard.general.string ?? "") }.buttonStyle(.ink)
    }
}

private struct ConnectView: View {
    let link: PhoneLink
    let again: () -> Void
    let done: () -> Void

    private var code: String? { if case .waiting(let code) = link.state { code } else { nil } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(link.isAdded ? "\(link.name) is ready" : "Connecting to \(link.name)").font(.display).accessibilityAddTraits(.isHeader)
                SetUpStep(mark: .done, title: "Read its code", line: "No account, no password")
                if let trouble = link.troubleText, !link.isAdded {
                    TroubleBox(text: trouble)
                } else {
                    let isIn = code != nil || link.isOn || link.isAdded
                    SetUpStep(mark: isIn ? .done : .running, title: isIn ? "Reached it" : "Reaching it", line: "A straight line to your Mac")
                    if isIn { SetUpStep(mark: link.isAdded ? .done : .running, title: link.isAdded ? "Allowed there" : "Waiting for you to press Allow there", line: code == nil ? "" : "Check that it shows this number") }
                }
                if let code { DigitsView(code: code) }
                if link.isAdded { Text("From here you can read, write, answer and allow things once. What lasts is decided at the Mac.").soft() }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomBar {
                if link.isAdded { Button("Done", action: done).buttonStyle(.inkPrimary) }
                else if let trouble = link.troubleText {
                    if trouble.help == .tryAgain { Button("Try Again") { link.wake() }.buttonStyle(.inkPrimary) }
                    if trouble.help == .settings { Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }.buttonStyle(.inkPrimary) }
                    Button("Scan a New Code", action: again).buttonStyle(.ink)
                }
            }
        }
        .sensoryFeedback(.success, trigger: link.isAdded)
        // The person walks over to the Mac meanwhile.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: code) { if let code { AccessibilityNotification.Announcement("The number is \(code)").post() } }
    }
}

private struct TroubleBox: View {
    let text: PhoneTroubleText
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text.title).font(.headline)
            Text(text.detail).font(.subheadline).soft()
        }
        .padding(15).frame(maxWidth: .infinity, alignment: .leading).paperCard(.signal)
    }
}

/// "482 913", each digit in its own box as on the Mac.
struct DigitsView: View {
    let code: String
    var body: some View {
        HStack(spacing: 7) {
            ForEach(Array(code.enumerated()), id: \.offset) { _, digit in
                if digit == " " { Spacer().frame(width: 8) } else {
                    Text(String(digit)).font(.digits).minimumScaleFactor(0.5).frame(maxWidth: 46, minHeight: 58).paperCard(corner: 12)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Number \(code)")
    }
}

private struct SetUpStep: View {
    enum Mark: Equatable { case number(Int), running, done, none }
    let mark: Mark
    let title: String
    let line: String

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            Group {
                switch mark {
                case .number(let number): Text("\(number)").font(.small).foregroundStyle(Color.card).frame(width: 26, height: 26).background(Color.ink, in: .circle)
                case .running: ProgressView().frame(width: 26, height: 26)
                case .done: Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(Color.card).frame(width: 26, height: 26).background(Color.ink, in: .circle)
                case .none: Image(systemName: "globe").frame(width: 26, height: 26)
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).bold()
                if !line.isEmpty { Text(line).font(.subheadline).soft() }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
