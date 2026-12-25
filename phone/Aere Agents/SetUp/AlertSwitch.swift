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
    @State private var isBusy = false
    @State private var outcome: Alerts.Outcome?
    @State private var isTrying = false
    @AppStorage(Alerts.otherAccountKey) private var isOtherAccount = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if !Alerts.areOut, !link.hasAlerts {
            Text("Alerts aren\u{2019}t in this test version yet. Open the app to see what needs you.").font(.subheadline).soft()
        } else if link.canAlert == false {
            Text("Alerts travel through your own iCloud, and this version of Aere on \(link.name) can\u{2019}t use it yet. A later one will.").font(.subheadline).soft()
        } else if link.canAlert == true || link.hasAlerts {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Tell me when an agent needs me", isOn: Binding { link.hasAlerts } set: { set($0) })
                    .disabled(isBusy || !link.isFresh)
                switch outcome {
                case .notAllowed:
                    Text("Notifications are off for Aere Agents on this iPhone.").font(.subheadline)
                    Button("Open Settings") { if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) } }.buttonStyle(.inkSmall)
                case .problem(let words): Text(words).font(.subheadline)
                case .done, nil:
                    if isOtherAccount, link.hasAlerts {
                        Text("This iPhone\u{2019}s Apple Account changed, so alerts don\u{2019}t get here. Turn them off and on again.").font(.subheadline)
                    } else if isTrying {
                        Text("Lock your iPhone now. An alert comes in about ten seconds.").font(.subheadline)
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

/// On the first page, once: that there are alerts.
struct AlertOffer: View {
    @Environment(AppModel.self) private var app
    static let key = "alertsOffered"
    @AppStorage(AlertOffer.key) private var wasOffered = false

    var body: some View {
        if Alerts.areOut, !wasOffered, app.demo == nil, app.macs.links.contains(where: { $0.canAlert == true }), !app.macs.links.contains(where: \.hasAlerts) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Know when an agent needs you").bold()
                Text("Your Mac tells this iPhone, also when it\u{2019}s locked. It goes through your own iCloud, and only this iPhone can read it.").font(.subheadline)
                HStack(spacing: 10) {
                    Button("Set Up Alerts") { wasOffered = true; app.sheet = .macs }.buttonStyle(.inkSmall)
                    Button("Not Now") { wasOffered = true }.buttonStyle(.inkSmall)
                }
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .paperCard()
        }
    }
}
