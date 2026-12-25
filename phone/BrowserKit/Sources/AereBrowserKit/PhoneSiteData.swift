//
//  PhoneSiteData.swift
//  AereBrowserKit
//
//  (iPhone browser) What sites keep on this phone: cookies, sign-ins, caches. Each profile has a store of its own.
//

#if canImport(WebKit)
import Foundation
import WebKit

@MainActor
public enum PhoneSiteData {
    /// How far back "Clear Browsing Data" goes, as on the Mac.
    public nonisolated struct Range: Hashable, Identifiable, Sendable {
        private let range: BrowsingDataRange
        fileprivate init(_ range: BrowsingDataRange) { self.range = range }
        public var id: String { range.rawValue }
        /// (It takes more than History along, so not "All History".)
        public var name: String { range == .all ? word : range.title }
        /// Where four of them stand side by side.
        public var word: String {
            switch range {
            case .todayAndYesterday: "2 Days"
            case .all: "All"
            default: range.title
            }
        }
        /// Nil: all of it.
        public var since: Date? { range.since() }
    }
    public nonisolated static let ranges = BrowsingDataRange.allCases.map(Range.init)

    private static func store(_ website: UUID) -> WKWebsiteDataStore { WKWebsiteDataStore(forIdentifier: website) }

    /// The sites that keep something.
    public static func sites(of website: UUID) async -> [String] {
        let records = await store(website).dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        return Set(records.map(\.displayName)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public static func forget(_ sites: Set<String>, of website: UUID) async {
        let store = store(website), types = WKWebsiteDataStore.allWebsiteDataTypes()
        await store.removeData(ofTypes: types, for: store.dataRecords(ofTypes: types).filter { sites.contains($0.displayName) })
    }

    public static func clear(cookies: Bool, files: Bool, since: Date?, of website: UUID) async {
        let types = (cookies ? WKWebsiteDataStore.siteDataTypes : []).union(files ? WKWebsiteDataStore.cachedFileTypes : [])
        guard !types.isEmpty else { return }
        // (Never a date to come: WebKit ends the app for one.)
        await store(website).removeData(ofTypes: types, modifiedSince: min(since ?? .distantPast, Date()))
    }
}
#endif
