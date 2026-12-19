// swift-tools-version: 6.3

import PackageDescription

// BambuKit: Bambu Lab MQTT reports and commands, shared by the iOS app and the Linux service.
// Foundation only, so it builds on both.
let package = Package(
    name: "BambuKit",
    platforms: [.iOS("27.0"), .macOS(.v15)],
    products: [
        .library(name: "BambuKit", targets: ["BambuKit"]),
    ],
    targets: [
        .target(
            name: "BambuKit",
            resources: [.copy("Resources/error-text-en.json"), .copy("Resources/material-profiles.json"), .copy("Resources/bambu-variants.json")]
        ),
        .testTarget(
            name: "BambuKitTests",
            dependencies: ["BambuKit"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
