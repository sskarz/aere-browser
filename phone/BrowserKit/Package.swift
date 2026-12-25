// swift-tools-version: 6.2
import PackageDescription

// What the iPhone's browser is made of apart from its screens: Spaces and tabs, sync, History, and what a search offers. It builds
// and tests on Linux too (docs/features/iphone-browser.md, "Tests").
//
// Sources/AereBrowserKit/Mac holds relative links to the Mac app's own files, no copies: both sides decide the same way.

// The Mac app's own settings, since its files are in here.
let macSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

#if os(Linux)
/// What talks to a server or to iCloud, or needs Apple's model.
let onlyApple = ["Mac/CloudKitSyncTransport.swift", "Mac/SearchSuggestionRequest.swift", "Mac/StatelessSession.swift", "Mac/FeedFetcher.swift", "Mac/GitHubSource.swift", "Mac/GitHubPullFetcher.swift",
                 "Mac/AIEngine.swift", "Mac/AITypes.swift", "Mac/AITokenBudget.swift", "Mac/AppleFoundationEngine.swift", "Mac/TidyTabsPlanner.swift", "Mac/TidyTabsModel.swift",
                 "Mac/TidyClustering.swift", "Mac/VectorMath.swift", "Mac/SiteIconFetch.swift",
                 "Mac/FilterLists.swift", "Mac/ContentBlocker.swift", "Mac/FilterListSources.swift", "Mac/SiteRuleIndex.swift", "Mac/ScriptletCatalog.swift", "Mac/ExtendedCssEngine.swift",
                 "Mac/RemoveParamEngine.swift", "Mac/FilterRegexCache.swift", "Mac/BrowsingData.swift"]
#else
let onlyApple: [String] = []
#endif

var targets: [Target] = [
    .target(name: "AereBrowserKit",
            dependencies: [.product(name: "PublicSuffixList", package: "swift-psl"),
                           .target(name: "SQLite3", condition: .when(platforms: [.linux]))],
            exclude: onlyApple,
            swiftSettings: macSettings),
    .testTarget(name: "AereBrowserKitTests", dependencies: ["AereBrowserKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
]
#if os(Linux)
// Apple's systems have this module.
targets.append(.systemLibrary(name: "SQLite3"))
#else
targets[0].dependencies.removeLast()
// Filter lists into WebKit's rules, as on the Mac.
targets[0].dependencies.append(.product(name: "ContentBlockerConverter", package: "SafariConverterLib"))
#endif

let package = Package(
    name: "AereBrowserKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "AereBrowserKit", targets: ["AereBrowserKit"])],
    dependencies: [.package(url: "https://github.com/ameshkov/swift-psl", from: "1.1.0"),
                   .package(url: "https://github.com/AdguardTeam/SafariConverterLib", from: "4.3.2")],
    targets: targets
)
