// swift-tools-version: 6.3

import PackageDescription

let package = Package(
  name: "WindowFeature",
  platforms: [.macOS(.v14)],
  products: [.library(name: "WindowFeature", targets: ["WindowFeature"])],
  dependencies: [.package(path: "../../Components/AccessibilitySystem")],
  targets: [
    .target(name: "WindowFeature", dependencies: ["AccessibilitySystem"], path: "Sources"),
    .testTarget(name: "WindowFeatureTests", dependencies: ["AccessibilitySystem", "WindowFeature"], path: "Tests"),
  ],
)
