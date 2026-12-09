// swift-tools-version: 6.3
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "Mediaforge",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [.package(path: "Vendor/SoundbrennerAppUI")],
    targets: [
        .executableTarget(
            name: "Mediaforge",
            dependencies: [.product(name: "SoundbrennerAppUI", package: "SoundbrennerAppUI")]
        ),
        .testTarget(
            name: "MediaforgeTests",
            dependencies: ["Mediaforge"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
