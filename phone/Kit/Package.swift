// swift-tools-version: 6.2
import PackageDescription

// What the iPhone app is made of apart from its screens: the line to a Mac and what comes over it. It builds and tests on
// Linux too (docs/features/iphone-app.md, "Tests").
//
// Sources/AereAgentKit holds relative links to the Mac app's own files, no copies: both sides speak from the same source.
// It has the framework's name so that the same tests run here.

let macSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "AerePhoneKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "AerePhoneKit", targets: ["AerePhoneKit", "AereAlertKit", "AereAgentKit"]),
               // The notification extension: opening an alert, and nothing else.
               .library(name: "AereAlertKit", targets: ["AereAlertKit", "AereAgentKit"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.0"),
        .package(url: "https://github.com/apple/swift-nio-ssh.git", .upToNextMinor(from: "0.15.5")),
        .package(url: "https://github.com/apple/swift-nio-transport-services.git", from: "1.20.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"6.0.0"),
    ],
    targets: [
        .target(name: "AereAgentKit",
                dependencies: [.product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux]))],
                swiftSettings: macSettings),
        .target(name: "AereAlertKit", dependencies: ["AereAgentKit"]),
        .target(name: "AerePhoneKit",
                dependencies: [
                    "AereAgentKit",
                    "AereAlertKit",
                    .product(name: "NIOSSH", package: "swift-nio-ssh"),
                    .product(name: "NIOCore", package: "swift-nio"),
                    .product(name: "NIOFoundationCompat", package: "swift-nio"),
                    .product(name: "NIOPosix", package: "swift-nio", condition: .when(platforms: [.linux])),
                    .product(name: "NIOTransportServices", package: "swift-nio-transport-services", condition: .when(platforms: [.iOS, .macOS])),
                    .product(name: "Crypto", package: "swift-crypto"),
                ]),
        // Without the main actor as the default: XCTest on Linux has none.
        .testTarget(name: "AereAgentKitTests", dependencies: ["AereAgentKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "AerePhoneKitTests", dependencies: ["AerePhoneKit", "AereAlertKit"]),
    ]
)
