// swift-tools-version:5.9
// BandControlKit — client side of the reaper-bandcontrol protocol, in pure Swift.
// Protocol reference: https://github.com/nikarh/reaper-bandcontrol (MIT).
import PackageDescription

let package = Package(
    name: "BandControlKit",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "BandControlKit", targets: ["BandControlKit"]),
        .executable(name: "bandcontrol-cli", targets: ["bandcontrol-cli"]),
        .executable(name: "BandControlApp", targets: ["BandControlApp"]),
    ],
    targets: [
        // Sans-IO protocol + state + TCP & BLE transports.
        .target(name: "BandControlKit"),
        // Command line client for testing against REAPER / bandctl over the TCP debug transport.
        .executableTarget(name: "bandcontrol-cli", dependencies: ["BandControlKit"]),
        // SwiftUI application (linked to BandControl_iPhone_Prototype/BandControl-iPhone).
        .executableTarget(
            name: "BandControlApp",
            dependencies: ["BandControlKit"]
        ),
        .testTarget(
            name: "BandControlKitTests",
            dependencies: ["BandControlKit"],
            resources: [.copy("Resources/test-vectors.json")]
        ),
    ]
)
