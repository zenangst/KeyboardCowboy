// swift-tools-version: 6.3

import PackageDescription

let package = Package(
  name: "WindowFeature",
  platforms: [.macOS(.v14)],
  products: [.library(name: "WindowFeature", targets: ["WindowFeature"])],
  dependencies: [
    .package(path: "../../Components/AccessibilitySystem"),
    .package(path: "../../../Packages/RingBuffer"),
  ],
  targets: [
    .target(name: "WindowFeature", dependencies: ["AccessibilitySystem", "RingBuffer"], path: "Sources"),
    .testTarget(name: "WindowFeatureTests", dependencies: ["AccessibilitySystem", "WindowFeature"], path: "Tests"),
  ],
)
