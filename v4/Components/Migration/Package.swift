// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "Migration",
  platforms: [.macOS(.v14)],
  products: [.library(name: "Migration", targets: ["Migration"])],
  dependencies: [.package(path: "../Commands"), .package(path: "../../Triggers/KeyboardTriggers")],
  targets: [
    .target(name: "Migration", dependencies: ["Commands", "KeyboardTriggers"], path: "Sources"),
    .testTarget(name: "MigrationTests", dependencies: ["Migration", "KeyboardTriggers"], path: "Tests"),
  ],
)
