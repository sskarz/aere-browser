// swift-tools-version: 6.2
import PackageDescription

// `aere` for Linux: a machine without a screen as the home of projects (docs/features/linux-host.md). It builds and tests on
// Linux only.
//
// Sources/AereAgentKit holds relative links to the Mac app's own files, no copies: the agents and the line to the person's Mac
// are the same source on both.

let shared: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "aere-linux",
    products: [.executable(name: "aere", targets: ["aere"])],
    dependencies: [.package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"6.0.0")],
    targets: [
        .target(name: "CAereLinux"),
        .target(name: "AereAgentKit", dependencies: ["CAereLinux", .product(name: "Crypto", package: "swift-crypto")], swiftSettings: shared),
        .target(name: "AereHost", dependencies: ["AereAgentKit", "CAereLinux"], swiftSettings: shared),
        .executableTarget(name: "aere", dependencies: ["AereHost", "AereAgentKit"], swiftSettings: shared),
        // Without the main actor as the default: XCTest on Linux has none.
        .testTarget(name: "AereHostTests", dependencies: ["AereAgentKit", "aere"], exclude: ["stand-in-agent.py"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
