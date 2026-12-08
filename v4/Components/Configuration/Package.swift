// swift-tools-version: 6.3

import PackageDescription

let package = Package(
  name: "Configuration",
  platforms: [.macOS(.v14)],
  products: [.library(name: "Configuration", targets: ["Configuration"])],
  dependencies: [
    .package(path: "../ApplicationCatalog"),
    .package(path: "../Commands"),
    .package(path: "../FileSystem"),
    .package(path: "../../Features/Workspaces"),
  ],
  targets: [
    .target(name: "Configuration", dependencies: [
      "ApplicationCatalog",
      "Commands",
      "FileSystem",
      .product(name: "WorkspacesFeature", package: "Workspaces"),
    ], path: "Sources"),
    .testTarget(name: "ConfigurationTests", dependencies: ["Configuration"], path: "Tests"),
  ],
)
