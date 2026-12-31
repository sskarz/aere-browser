//
//  AlertSwitch.swift
//  Aere Agents
//
//  Whether one Mac tells this iPhone that an agent needs the person, and a try.
//

import AerePhoneKit
import Foundation
import SwiftUI
import UIKit

struct AlertSwitch: View {
    let link: PhoneLink
    /// Under the heading "Notifications", with several Macs: its name alone.
    var isNamed = false
    @State private var isBusy = false
    @State private var outcome: Alerts.Outcome?
    @State private var isTrying = false
    @AppStorage(Alerts.otherAccountKey) private var isOtherAccount = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if let problem = link.alertProblem {
            Text(problem == .noCloud
                 ? "Aere on \(link.name) doesn\u{2019}t have iCloud."
                 : "Notifications need a newer Aere on \(link.name).").font(.subheadline).soft()
        } else if link.canAlert == true || link.hasAlerts {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isNamed ? link.name : "Notifications", isOn: Binding { link.hasAlerts } set: { set($0) })
                    .disabled(isBusy || !link.isFresh)
                switch outcome {
                case .notAllowed:
                    Text("Notifications are off for Aere Agents on this iPhone.").font(.subheadline)
                    Button("Open Settings") { if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) } }.buttonStyle(.inkSmall)
                case .problem(let words): Text(words).font(.subheadline)
                case .done, nil:
                    if isOtherAccount, link.hasAlerts {
                        Text("This iPhone\u{2019}s Apple Account changed, so notifications don\u{2019}t get here. Turn them off and on again.").font(.subheadline)
                    } else if isTrying {
                        Text("Lock your iPhone now. A notification comes within a minute.").font(.subheadline)
                    } else if link.hasAlerts {
                        Button("Try It") { tryIt() }.buttonStyle(.inkSmall).disabled(isBusy || !link.isFresh)
                    }
                }
            }
            // Also after a look at iOS's Settings.
            .task(id: phase) {
                guard phase == .active, link.hasAlerts else { return }
                if await Alerts.shared.areForbidden() { outcome = .notAllowed } else if outcome == .notAllowed { outcome = nil }
            }
        }
    }

    private func set(_ on: Bool) {
        isBusy = true
        outcome = nil
        isTrying = false
        Task {
            outcome = on ? await Alerts.shared.turnOn(for: link) : await Alerts.shared.turnOff(for: link)
            isBusy = false
        }
    }

    private func tryIt() {
        isBusy = true
        Task {
            if let problem = await link.tryAlert() { outcome = .problem(problem) } else { isTrying = true }
            isBusy = false
        }
    }
}

/// Where what needs the person is, once: that there are alerts.
struct AlertOffer: View {
    private let app = AppModel.shared
    static let key = "alertsOffered"
    @AppStorage(AlertOffer.key) private var wasOffered = false

    var body: some View {
        if !wasOffered, app.demo == nil, app.macs.links.contains(where: { $0.canAlert == true }), !app.macs.links.contains(where: \.hasAlerts) {
            HStack(spacing: 11) {
                PenMark(.bell, side: 26)
                Button { wasOffered = true; app.sheet = .settings } label: { Text("Hear from your agents").bold().multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect) }.buttonStyle(.pressRow)
                Button { wasOffered = true } label: { PenMark(.close, side: 16).soft().frame(width: 44, height: 44) }.buttonStyle(.press).accessibilityLabel("Not Now")
            }
            .padding(.leading, 14)
            .padding(.trailing, 4)
            .padding(.vertical, 5)
            .onInk()
            .padding(.bottom, 17)
        }
    }
}
