@testable import Aere_Browser
import Foundation
import XCTest

/// (Perf, n6) Settings ▸ Websites & Extensions ▸ All websites with thousands of origins: listing them (`WebsiteEntry.list`), each website's summary
/// (its row), and the search field, which filters every website on each keystroke (`WebsiteEntry.matches`). Checks the
/// list, the summaries and every search's result against main's code (copied below), then times them and prints
/// `PERF-WEBSITES` lines. Uses only APIs main has too, so the same file times main and a branch (/tmp/n6/perf.md).
@MainActor
final class WebsitesListPerfUnitTests: AereUnitTestCase {
    private func perfMs(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let took = start.duration(to: .now).components
        return Double(took.seconds) * 1_000 + Double(took.attoseconds) / 1e15
    }

    private func perfMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    /// A long-used profile: 3,000 origins (some sharing a site, some http, some with a port) with one to three answers of
    /// every kind, and 1,500 sites with data (some of them also answered).
    private func fixture() -> (answers: [WebsiteAnswer], dataSites: [String]) {
        let kinds = WebsiteAnswer.Kind.allCases
        var answers: [WebsiteAnswer] = []
        for n in 0..<3_000 {
            // (A site is the registrable domain: www. and docs. of one brand are one site, and so are example.com's.)
            let host = n % 50 == 0 ? "a\(n).example.com" : n % 4 == 0 ? "www.brand\(n / 4).com" : n % 4 == 1 ? "docs.brand\(n / 4).com" : "shop\(n).org"
            let origin = n % 11 == 0 ? "http://\(host)" : n % 13 == 0 ? "https://\(host):8443" : "https://\(host)"
            for k in 0..<(1 + n % 3) {
                let kind = kinds[(n + k * 5) % kinds.count]
                let values = kind.choices.compactMap(\.value)
                answers.append(WebsiteAnswer(kind: kind, origin: origin, value: values[(n + k) % values.count],
                                             decidedAt: kind == .notifications ? Date(timeIntervalSince1970: Double(n)) : nil))
            }
        }
        let dataSites = (0..<1_500).map { n in n % 3 == 0 ? "www.brand\(n).com" : "cdn.data\(n).net" }
        return (answers, dataSites)
    }

    /// Typing in the search field, a keystroke at a time.
    private let typed = ["b", "br", "bra", "bran", "brand", "brand1", "c", "ca", "cam", "came", "camera", "camera a", "camera al",
                         "z", "zo", "zoo", "zoom", "zoom 1", "zoom 12", "zoom 125", "s", "sh", "sho", "shop", "shop7", "cookies"]

    func testPerfWebsitesListSearchAndSummaries() {
        let (answers, dataSites) = fixture()

        // The same list, summaries and search results as main.
        let entries = WebsiteEntry.list(answers: answers, dataSites: dataSites)
        let reference = Reference.list(answers: answers, dataSites: dataSites)
        XCTAssertEqual(entries, reference)
        XCTAssertGreaterThan(entries.count, 2_000)
        XCTAssertEqual(entries.map(\.summary), reference.map(Reference.summary))
        for query in typed + ["", " ", "Allow", "100 %", "nothing-matches", "EXAMPLE.com camera", "8443", "docs"] {
            XCTAssertEqual(entries.filter { $0.matches(query) }.map(\.site), reference.filter { Reference.matches($0, query) }.map(\.site),
                           "search “\(query)”")
        }
        for answer in answers.prefix(500) { XCTAssertEqual(answer.title, Reference.title(answer)) }

        // 1. Opening the page and every refresh: the list from the answers.
        var listMs: [Double] = []
        for _ in 0..<7 { listMs.append(perfMs { _ = WebsiteEntry.list(answers: answers, dataSites: dataSites) }) }
        // 2. Typing a search, a keystroke at a time (`listSites`: every website is matched).
        var typingMs: [Double] = []
        for _ in 0..<7 { typingMs.append(perfMs { for query in typed { _ = entries.filter { $0.matches(query) } } }) }
        // 3. The rows' summaries (a row shows it, says it and has it as its tooltip).
        var summaryMs: [Double] = []
        for _ in 0..<7 { summaryMs.append(perfMs { for entry in entries { _ = entry.summary } }) }
        let shape = "(\(entries.count) sites, \(answers.count) answers)"
        print("PERF-WEBSITES list \(shape): median \(String(format: "%.3f", perfMedian(listMs))) ms")
        print("PERF-WEBSITES search typing x\(typed.count) \(shape): median \(String(format: "%.3f", perfMedian(typingMs))) ms")
        print("PERF-WEBSITES summary of every site \(shape): median \(String(format: "%.3f", perfMedian(summaryMs))) ms")
    }
}

// MARK: - Reference

/// `WebsiteEntry` and `WebsiteAnswer.title` as main (686ef09) has them.
@MainActor
private enum Reference {
    static func choices(_ kind: WebsiteAnswer.Kind) -> [(value: String?, title: String)] {
        switch kind {
        case .notifications, .camera, .microphone, .location: [(nil, "Ask"), ("on", "Allow"), ("off", "Block")]
        case .popups: [(nil, "Block and Notify"), ("off", "Block"), ("on", "Allow")]
        case .autoplay: AutoplayPolicy.allCases.map { ($0.rawValue, $0.label) }
        case .blocking: [(nil, "On"), ("off", "Off")]
        case .httpsUpgrade, .linkCleaning, .cookieBanners, .forceDark, .developerBar: [("on", "On"), ("off", "Off")]
        case .zoom: Workspace.zoomSteps.map { $0 == 1 ? (nil, "100 %") : (String($0), WebsiteAnswer.percent($0)) }
        }
    }

    static func title(_ answer: WebsiteAnswer) -> String {
        choices(answer.kind).first { $0.value == answer.value }?.title
            ?? (answer.kind == .zoom ? WebsiteAnswer.percent(Double(answer.value) ?? 1) : answer.value)
    }

    static func summary(_ entry: WebsiteEntry) -> String {
        var parts: [String] = []
        for answer in entry.answers {
            let part = "\(answer.kind.label): \(title(answer))"
            if !parts.contains(part) { parts.append(part) }
        }
        return (parts + (entry.hasData ? ["Cookies and data"] : [])).joined(separator: " · ")
    }

    static func matches(_ entry: WebsiteEntry, _ query: String) -> Bool {
        query.split(separator: " ").allSatisfy { word in
            entry.site.localizedCaseInsensitiveContains(word) || summary(entry).localizedCaseInsensitiveContains(word)
                || entry.answers.contains { $0.host.localizedCaseInsensitiveContains(word) }
        }
    }

    static func list(answers: [WebsiteAnswer], dataSites: [String]) -> [WebsiteEntry] {
        var entries: [String: WebsiteEntry] = [:]
        for answer in answers { entries[answer.site, default: WebsiteEntry(site: answer.site)].answers.append(answer) }
        for name in dataSites {
            let site = Workspace.site(ofHost: name)
            guard !site.isEmpty else { continue }
            entries[site, default: WebsiteEntry(site: site)].hasData = true
        }
        let order = WebsiteAnswer.Kind.allCases
        for site in entries.keys {
            entries[site]?.answers.sort { (order.firstIndex(of: $0.kind)!, $0.origin) < (order.firstIndex(of: $1.kind)!, $1.origin) }
        }
        return entries.values.sorted {
            $0.answers.isEmpty == $1.answers.isEmpty ? $0.site < $1.site : !$0.answers.isEmpty
        }
    }
}
