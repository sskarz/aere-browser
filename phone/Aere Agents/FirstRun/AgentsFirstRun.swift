//
//  AgentsFirstRun.swift
//  Aere Agents
//
//  (First run, 2026-12-24) Aere Agents' first run: the Mac shows up by itself, the same number on both, Allow on both, then alerts
//  (docs/features/iphone-first-run.md). Which page comes when is decided in `PhoneFirstRun`. The same pages add another Mac later.
//

import AereAgentKit
import AerePhoneKit
import Foundation
import Observation
import SwiftUI
import UIKit
import UserNotifications

/// There whenever this phone knows no Mac and nobody looks around, and until its last page is over.
@Observable
final class AgentsFirstRun {
    static let shared = AgentsFirstRun()
    static let key = "firstRun.place"
    private(set) var run: PhoneFirstRun?

    /// Looked at again whenever the Macs change: the first one was connected, or the last one was taken off.
    func look(_ app: AppModel) {
        if app.demo != nil { return end() }
        if let run {
            guard run.isOvertaken else { return }
            // Its Macs couldn't be read while the phone was locked: its last pages are still to come.
            if place == "alerts" { end(); start(app, at: place) } else { giveWay(app) }
        } else if app.macs.links.isEmpty || place == "alerts" { start(app, at: place) }
    }

    /// From the pretend Mac: straight to the real one.
    func connect(_ app: AppModel) {
        UserDefaults.standard.set("mac", forKey: Self.key)
        app.stopLookingAround()
        look(app)
    }

    /// An alert was tapped: what it leads to comes before the last pages.
    func giveWay(_ app: AppModel) {
        guard run != nil, !app.macs.links.isEmpty else { return }
        UserDefaults.standard.set("done", forKey: Self.key)
        end()
    }

    private var place: String? { UserDefaults.standard.string(forKey: Self.key) }

    private func start(_ app: AppModel, at place: String?) {
        run = PhoneFirstRun(.whole, place: place, world: Self.world(app) { UserDefaults.standard.set($0, forKey: Self.key) })
    }

    private func end() {
        run?.close()
        run = nil
    }

    func finish(_ app: AppModel) {
        guard let run, let end = run.end else { return }
        self.run = nil
        switch end {
        case .connected:
            Task {
                // The Mac says what it has a moment later. Without an agent or a project there is nobody to tell anything.
                for _ in 0..<30 where app.addressee == nil { try? await Task.sleep(for: .milliseconds(100)) }
                if app.addressee != nil, app.demo == nil { app.teach(hasQuestions: false) }
            }
        case .lookAround:
            app.lookAround()
            app.teach(hasQuestions: true)
        case .left: break
        }
    }

    static func world(_ app: AppModel, keep: @escaping (String) -> Void = { _ in }) -> PhoneFirstRunWorld {
        PhoneFirstRunWorld(macs: app.macs, finder: PhoneMacFinder(), canOfferAlerts: { link in
            guard Alerts.areOut, !link.hasAlerts else { return false }
            // The Mac says so a moment after it let the phone in.
            for _ in 0..<15 where link.canAlert == nil { try? await Task.sleep(for: .milliseconds(100)) }
            // After a No only the Settings app can change it, and Your Macs says so.
            guard link.canAlert == true else { return false }
            guard await UNUserNotificationCenter.current().notificationSettings().authorizationStatus != .denied else { return false }
            // Asked here, so not again over the projects.
            UserDefaults.standard.set(true, forKey: AlertOffer.key)
            return true
        }, turnOnAlerts: { link in
            switch await Alerts.shared.turnOn(for: link) {
            case .done, .notAllowed: nil
            case .problem(let words): words
            }
        }, hasTailscale: { !RemoteWhere.ownTailscaleAddresses().isEmpty }, waitsForPerson: { UIAccessibility.isVoiceOverRunning }, keep: keep)
    }
}

/// Over the list, while there is none.
struct AgentsFirstRunView: View {
    let run: PhoneFirstRun
    @Environment(AppModel.self) private var app
    var body: some View { MacPage(run: run) { AgentsFirstRun.shared.finish(app) } }
}

/// Another Mac, or one that has to be connected again.
struct SetUpScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var run: PhoneFirstRun?

    var body: some View {
        ZStack {
            Color.paper.ignoresSafeArea()
            if let run { MacPage(run: run) { dismiss() } }
        }
        .onAppear { if run == nil { run = PhoneFirstRun(.mac, world: AgentsFirstRun.world(app)) } }
        .onDisappear { run?.close() }
    }
}

private struct MacPage: View {
    let run: PhoneFirstRun
    let done: () -> Void
    @State private var hasNoCamera = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL

    var body: some View {
        FirstRunPage(content: run.end == nil ? FirstRunContent(scene: FirstRunScene(run), text: text, page: page) : nil, isBusy: run.isBusy, hidesDrawing: run.page == .scan && !hasNoCamera,
                     press: press, pressOther: run.pressOther) { below } instead: { CodeScanner(hasNoCamera: $hasNoCamera) { run.read($0) }.clipShape(.drawn(24)).padding(6) }
            // The person looks from one to the other: neither the page nor the phone goes meanwhile.
            .interactiveDismissDisabled(isComparing || run.isBusy)
            .sensoryFeedback(.success, trigger: run.page == .ready) { _, isReady in isReady }
            // Not for good: one that was put down goes dark like any other.
            .task(id: "\(page) \(isAwake)") {
                UIApplication.shared.isIdleTimerDisabled = isAwake
                guard isAwake, (try? await Task.sleep(for: .seconds(run.page == .find ? 180 : 330))) != nil else { return }
                UIApplication.shared.isIdleTimerDisabled = false
            }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
            .onChange(of: phase, initial: true) { _, phase in if phase == .active { run.active() } else { run.inactive() } }
            .onChange(of: run.end) { _, end in if end != nil { done() } }
    }

    private var isAwake: Bool { isComparing || run.page == .find || run.isBusy }
    private var isComparing: Bool { run.page == .digits || run.page == .wait }

    private func press() {
        if run.page == .trouble(.refused) {
            if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
        } else { run.press() }
    }

    private var text: FirstRunText {
        if run.page == .scan, hasNoCamera, !run.isBusy {
            return FirstRunText(title: "Paste its link", detail: "On your Mac, press Copy Link under the code.", other: "Back",
                                picture: "A phone and a Mac with a tangled line between them")
        }
        let words = run.words
        return FirstRunText(title: words.title, detail: words.detail, checks: words.checks, steps: words.steps, wait: words.wait, button: words.button, other: words.other, picture: words.picture, isName: run.page == .hello)
    }

    /// Pages that differ only in a word stay the same one.
    private var page: String {
        switch run.page {
        case .mac: run.isBusy ? "connecting" : "mac"
        case .scan: run.isBusy ? "connecting" : hasNoCamera ? "paste" : "scan"
        case .trouble(let trouble): "trouble \(trouble)"
        case .alerts: run.alertProblem == nil ? "alerts" : "no alerts"
        case .hello: "hello"
        default: "\(run.page)"
        }
    }

    @ViewBuilder private var below: some View {
        switch run.page {
        case .digits, .wait: DigitsView(code: run.digits)
        case .several:
            VStack(spacing: 8) {
                ForEach(run.macs) { mac in
                    Button { run.connect(mac) } label: {
                        HStack(spacing: 12) {
                            MachinePicture(kind: MachineKind(mac.kind))
                            Text(mac.name).bold().lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 54)
                        .paperCard(.ink, corner: 15)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        // Apple's own button: iOS doesn't ask whether the app may look at the clipboard, and with nothing there it can't be pressed.
        case .scan where !run.isBusy:
            PasteButton(payloadType: String.self) { texts in Task { @MainActor in if let text = texts.first { run.read(text) } } }
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .tint(.ink)
                // Its height isn't counted on an open iPhone Duo, and iOS doesn't draw it with another button over it.
                .frame(minHeight: 44)
        default: EmptyView()
        }
    }
}

/// "482 913", each digit in its own box as on the Mac.
struct DigitsView: View {
    let code: String
    var body: some View {
        HStack(spacing: 7) {
            ForEach(Array(code.enumerated()), id: \.offset) { _, digit in
                if digit == " " { Spacer().frame(width: 8) } else {
                    Text(String(digit)).font(.digits).minimumScaleFactor(0.5).frame(maxWidth: 48, minHeight: 58).paperCard(.ink, corner: 12)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Number \(code.map(String.init).joined(separator: " "))")
    }
}

extension MachineKind {
    init(_ kind: RemoteMachineKind) { self = MachineKind(rawValue: kind.rawValue) ?? .mac }
}

extension FirstRunScene {
    init(_ run: PhoneFirstRun) {
        self = .tangled
        let kind = run.kind.map(MachineKind.init(_:)) ?? .mac
        switch run.page {
        case .hello: self = FirstRunScene(cue: .large)
        case .find: self = FirstRunScene(film: FilmReel(story: .machines))
        case .help, .scan, .done, .trouble(.refused): break
        case .mac:
            macs = [kind]
            cue = .mac
            tangle = run.isBusy ? 0.3 : 0.45
        case .several:
            macs = run.macs.isEmpty ? [.mac] : run.macs.prefix(2).map { MachineKind($0.kind) }
            tangle = 0.45
        case .digits, .wait:
            macs = [kind]
            digits = run.digits
            tangle = run.page == .digits ? 0.16 : 0.08
        case .ready:
            macs = [kind]
            tangle = 0
            isDone = true
            cue = .mac
        case .alerts: self = FirstRunScene(hasAlert: true)
        case .trouble(let trouble):
            macs = [kind]
            switch trouble {
            case .gone, .dropped, .apart: (cue, isAsleep) = (.mac, true)
            default: break
            }
        }
        isWaiting = switch run.page {
        // The two troubles go on by themselves: when the Mac is back, and when the app may look.
        case .find, .wait, .trouble(.gone), .trouble(.refused): true
        case .mac, .scan, .alerts: run.isBusy
        default: false
        }
    }
}
