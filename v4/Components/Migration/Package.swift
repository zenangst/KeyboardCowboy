// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "Migration",
  platforms: [.macOS(.v14)],
  products: [.library(name: "Migration", targets: ["Migration"])],
  dependencies: [.package(path: "../Commands")],
  targets: [
    .target(name: "Migration", dependencies: ["Commands"], path: "Sources"),
    .testTarget(name: "MigrationTests", dependencies: ["Migration"], path: "Tests"),
  ],
)
