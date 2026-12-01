// swift-tools-version: 6.3

import PackageDescription

let package = Package(
  name: "ModifierRemappingFeature",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "ModifierRemappingFeature", targets: ["ModifierRemappingFeature"]),
    .executable(name: "ModifierFlagsProbe", targets: ["ModifierFlagsProbe"]),
  ],
  dependencies: [
    .package(path: "../../Components/FileSystem"),
    .package(path: "../../Components/MachPortSystem"),
    .package(path: "../../Triggers/KeyboardTriggers"),
  ],
  targets: [
    .target(name: "ModifierRemappingFeature", dependencies: ["FileSystem"], path: "Sources"),
    .executableTarget(
      name: "ModifierFlagsProbe",
      dependencies: ["ModifierRemappingFeature", "MachPortSystem"],
      path: "Tools/ModifierFlagsProbe",
    ),
    .testTarget(name: "ModifierRemappingFeatureTests", dependencies: [
      "ModifierRemappingFeature", "MachPortSystem", .product(
        name: "KeyboardTriggers",
        package: "KeyboardTriggers",
      ),
    ], path: "Tests"),
  ],
)
