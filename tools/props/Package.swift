// swift-tools-version: 6.2
import PackageDescription

// Property and model tests for Aere's pure logic, built with tear (https://github.com/anomalyco/tear).
// A side package on purpose: not part of the Xcode project or CI. See README.md.
//
// Sources/AereLogic and Sources/AereAgentLogic hold relative symlinks to the app's own files (no copies),
// plus small stubs. Both are compiled the way the Xcode project compiles them: Swift 5 language mode,
// default MainActor isolation, approachable concurrency, member import visibility.

let aereSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "AereProps",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Exact pin: tear is young (0.x) and its API moves. Bump deliberately, then re-run everything.
        .package(url: "https://github.com/anomalyco/tear", exact: "0.3.1"),
        // The public suffix list AddressResolver reads (the app links the same package).
        .package(url: "https://github.com/ameshkov/swift-psl", "1.1.0"..<"2.0.0"),
    ],
    targets: [
        .target(name: "AereLogic", dependencies: [.product(name: "PublicSuffixList", package: "swift-psl")],
                swiftSettings: aereSettings),
        .target(name: "AereAgentLogic", swiftSettings: aereSettings),
        .testTarget(
            name: "AereLogicProps",
            dependencies: [
                "AereLogic",
                .product(name: "TearPBT", package: "tear"),
                .product(name: "TearPBTSwiftTesting", package: "tear"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "AereAgentLogicProps",
            dependencies: [
                "AereAgentLogic",
                .product(name: "TearPBT", package: "tear"),
                .product(name: "TearPBTSwiftTesting", package: "tear"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
