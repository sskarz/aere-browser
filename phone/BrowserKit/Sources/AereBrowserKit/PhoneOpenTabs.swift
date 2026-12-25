//
//  PhoneOpenTabs.swift
//  AereBrowserKit
//
//  (iPhone browser) What is open on the person's other devices, as the screens show it under Today, and what is open here for them
//  (`SyncOpenTabs`). A list to look at: a tab of it opens here as a new one, and nothing here changes the other device.
//

import Foundation

/// Another device with what is open there in one Space.
public nonisolated struct PhoneDevice: Equatable, Identifiable, Sendable {
    public nonisolated enum Kind: Sendable { case laptop, desktop, phone }
    public nonisolated struct Tab: Equatable, Identifiable, Sendable {
        /// The address, with a number when it is open twice.
        public let id: String
        public let url: URL
        public let title: String
    }

    public let id: String
    public let name: String
    public let kind: Kind
    /// "3 days ago", when its list isn't of today.
    public let age: String?
    /// The one used last first.
    public let tabs: [Tab]
}

extension SyncTab {
    nonisolated var shownTitle: String { title.isEmpty ? URLDisplay.host(of: url) : title }
}

extension PhoneSidebar {
    /// Everything open in Today, for the other devices.
    nonisolated var openTabs: [SyncTab] {
        items.filter { $0.section == .today && $0.kind == .tab }.sorted { $0.used > $1.used }.compactMap { item in
            guard let url = item.url, let space = item.space else { return nil }
            return SyncTab(address: url.absoluteString, title: item.shownTitle, space: space.uuidString)
        }
    }

    /// Opens a page another device has open: the tab that shows it here already, or a new one.
    @discardableResult
    public mutating func openElsewhere(_ url: URL, title: String, in space: UUID) -> UUID {
        let key = HistorySuggestions.pageKey(url)
        let same = today(in: space).first { item in
            item.address == url || url.fragment == nil && item.address.map(HistorySuggestions.pageKey) == key
        }
        guard let same else { return open(url, title: title, in: space) }
        show(same.id)
        return same.id
    }
}

extension PhoneBrowser {
    /// What stands under Today of a Space.
    public func devices(in space: UUID, now: Date = Date()) -> [PhoneDevice] {
        sync.others.open(in: space.uuidString, of: sidebar.spaces.map(\.id.uuidString)).map { device in
            var times: [String: Int] = [:]
            let kind: PhoneDevice.Kind = switch device.kind { case .laptop: .laptop; case .desktop: .desktop; case .phone: .phone }
            return PhoneDevice(id: device.id, name: device.name, kind: kind, age: device.age(now: now), tabs: device.tabs.map { tab in
                let address = tab.url.absoluteString, time = times[address, default: 0]
                times[address] = time + 1
                return PhoneDevice.Tab(id: time == 0 ? address : "\(address) \(time)", url: tab.url, title: tab.shownTitle)
            })
        }
    }
}
