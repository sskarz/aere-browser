// swift-tools-version: 6.2
import PackageDescription

// SwiftTerm 1.21.0, only what draws a terminal (README.md says what was left out). Aere's own package file: the original's brings
// a build plugin, benchmarks and a command-line tool with their packages, none of which the apps need.

let package = Package(
    name: "SwiftTerm",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "SwiftTerm", targets: ["SwiftTerm"])],
    targets: [.target(name: "SwiftTerm", path: "Sources/SwiftTerm")],
    swiftLanguageModes: [.v5]
)
