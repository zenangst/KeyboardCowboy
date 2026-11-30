// swift-tools-version: 6.3

import PackageDescription

let package = Package(
  name: "Configuration",
  platforms: [.macOS(.v14)],
  products: [.library(name: "Configuration", targets: ["Configuration"])],
  dependencies: [
    .package(path: "../Commands"),
    .package(path: "../FileSystem"),
  ],
  targets: [
    .target(name: "Configuration", dependencies: [
      "Commands",
      "FileSystem",
    ], path: "Sources"),
    .testTarget(name: "ConfigurationTests", dependencies: ["Configuration"], path: "Tests"),
  ],
)
