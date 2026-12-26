//
//  DeviceLists.swift
//  Aere Browser (iPhone)
//
//  Under Today: a line for each of the person's other devices with what is open there in this Space. It unfolds beside a line of ink, and a
//  tab of it opens here as one of this iPhone's own.
//

import AereBrowserKit
import Foundation
import SwiftUI

struct DeviceLists: View {
    let devices: [PhoneDevice]
    let space: UUID
    let start: Int

    var body: some View {
        ForEach(Array(devices.enumerated()), id: \.element.id) { index, device in
            DeviceList(device: device, space: space).rises(start + index).transition(Settling())
        }
    }
}

private struct DeviceList: View {
    let device: PhoneDevice
    let space: UUID
    /// All of a long list.
    @State private var showsAll = false
    @ScaledMetric private var side = 28.0
    @Environment(BrowserModel.self) private var model
    @Environment(BrowserStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var isCalm
    private static let few = 5

    var body: some View {
        let isOpen = model.browser.openDevices.contains(device.id)
        // (One more is shown instead of a button for it.)
        let shown = showsAll || device.tabs.count <= Self.few + 1 ? device.tabs : Array(device.tabs.prefix(Self.few)), rest = device.tabs.count - shown.count
        VStack(alignment: .leading, spacing: ListSize.between) {
            Button { if !stage.isHeld { model.browser.openDevices.formSymmetricDifference([device.id]) } } label: { heading(isOpen) }
                .buttonStyle(.pressRow)
                .accessibilityLabel(device.name)
                .accessibilityValue([isOpen ? "Open" : "Closed", "\(device.tabs.count) tab\(device.tabs.count == 1 ? "" : "s")", device.age].compactMap { $0 }.joined(separator: ", "))
            if isOpen {
                VStack(alignment: .leading, spacing: ListSize.between) {
                    ForEach(shown) { tab in row(tab).transition(Settling()) }
                    if rest > 0 {
                        Button { if !stage.isHeld { showsAll = true } } label: {
                            Text("Show \(rest) more").font(.subheadline.weight(.semibold)).softOnSpace().padding(.leading, ListSize.lead + side + ListSize.icon).frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                        }
                        .buttonStyle(.pressRow)
                        // (Gone at once: a row comes in its place.)
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                    }
                }
                // Clear of the line, however large the text.
                .padding(.leading, ListSize.lead - 4 + side / 2)
                .background(alignment: .leading) {
                    PenDrawing(data: "M3 0C1 20 5 35 3 52C1 69 2 82 3 100", box: CGSize(width: 6, height: 100), fills: true)
                        .stroke(Color.ink.opacity(0.45), style: .init(lineWidth: 2, lineCap: .round))
                        .frame(width: 6).padding(.vertical, 5)
                        // Under the middle of the device.
                        .padding(.leading, ListSize.lead - 3 + side / 2).accessibilityHidden(true)
                }
                .transition(Settling())
            }
        }
        .animation(Feel.panel.moving(isCalm), value: showsAll)
        .onChange(of: isOpen) { if !isOpen { showsAll = false } }
    }

    private func heading(_ isOpen: Bool) -> some View {
        HStack(spacing: ListSize.icon) {
            PenMark(device.kind.icon, side: 23).frame(width: side)
            Text(device.name).fontWeight(.semibold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if let age = device.age { Text(age).font(.footnote).softOnSpace().lineLimit(1) }
            Text("\(device.tabs.count)").font(.footnote.bold()).monospacedDigit().contentTransition(.numericText()).softOnSpace()
            PenMark(.next, side: 15).rotationEffect(.degrees(isOpen ? 90 : 0)).softOnSpace().animation(Feel.panel.moving(isCalm), value: isOpen)
        }
        .padding(.leading, ListSize.lead)
        .padding(.trailing, 12)
        .frame(minHeight: ListSize.row)
    }

    private func row(_ tab: PhoneDevice.Tab) -> some View {
        Button { if !stage.isHeld { model.openElsewhere(tab, in: space) } } label: {
            HStack(spacing: ListSize.icon) {
                SiteMark(url: tab.url, title: tab.title, isTab: true)
                Text(tab.title).fontWeight(.semibold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, ListSize.lead)
            .frame(minHeight: ListSize.row)
        }
        .buttonStyle(.pressRow)
        .accessibilityHint("Opens it on this iPhone")
    }
}

private extension PhoneDevice.Kind {
    var icon: PenIcon {
        switch self {
        case .laptop: .laptop
        case .desktop: .mac
        case .phone: .phone
        }
    }
}
