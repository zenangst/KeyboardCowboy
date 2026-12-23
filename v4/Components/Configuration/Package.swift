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
    .package(path: "../KeyCodeSystem"),
    .package(path: "../Migration"),
    .package(path: "../../Triggers/ApplicationTriggers"),
    .package(path: "../../Triggers/KeyboardTriggers"),
    .package(path: "../../Features/Scripting"),
  ],
  targets: [
    .target(name: "Configuration", dependencies: [
      "ApplicationCatalog",
      "ApplicationTriggers",
      "Commands",
      "FileSystem",
      "KeyCodeSystem",
      "Migration",
      "KeyboardTriggers",
      .product(name: "ScriptingFeature", package: "Scripting"),
    ], path: "Sources"),
    .testTarget(name: "ConfigurationTests", dependencies: ["Configuration"], path: "Tests"),
  ],
)
