// swift-tools-version: 6.2
import PackageDescription

// Turns lists of ads and trackers into finished rules for the iPhone browser, which has no converter of its own
// (docs/features/iphone-browser.md, "Ads"). .github/workflows/filter-rules.yml runs it every day.
//
// Sources/FilterRules/Mac holds relative links to the Mac app's own files, no copies: both get the same rules.

let package = Package(
    name: "FilterRules",
    platforms: [.macOS(.v26)],
    // (The Mac app's versions.)
    dependencies: [.package(url: "https://github.com/AdguardTeam/SafariConverterLib", exact: "4.3.2"),
                   .package(url: "https://github.com/ameshkov/swift-psl", exact: "1.1.216")],
    targets: [
        .executableTarget(name: "FilterRules",
                          dependencies: [.product(name: "ContentBlockerConverter", package: "SafariConverterLib"), .product(name: "PublicSuffixList", package: "swift-psl")],
                          swiftSettings: [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self), .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                                          .enableUpcomingFeature("InferIsolatedConformances"), .enableUpcomingFeature("MemberImportVisibility")]),
    ]
)
