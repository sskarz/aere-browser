// swift-tools-version: 6.2
import PackageDescription

// The phone's connection against a real OpenSSH server, on Linux: run.sh (docs/features/iphone-app.md, "Tests").
let package = Package(
    name: "SSHTest",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "../Kit")],
    targets: ["fake-mac", "prepare", "check"].map {
        .executableTarget(name: $0, dependencies: [.product(name: "AerePhoneKit", package: "Kit")], swiftSettings: [.swiftLanguageMode(.v5)])
    }
)
