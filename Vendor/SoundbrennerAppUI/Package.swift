// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "SoundbrennerAppUI",
  platforms: [
    .iOS(.v17),
    .macOS(.v14),
  ],
  products: [
    .library(name: "SoundbrennerAppUI", targets: ["SoundbrennerAppUI"]),
  ],
  targets: [
    .target(name: "SoundbrennerAppUI"),
  ]
)
