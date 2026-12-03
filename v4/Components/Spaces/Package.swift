// swift-tools-version: 6.3

import PackageDescription

let package = Package(
  name: "Spaces",
  platforms: [.macOS(.v14)],
  products: [.library(name: "Spaces", targets: ["Spaces"])],
  targets: [
    .target(name: "Spaces", path: "Sources"),
    .testTarget(name: "SpacesTests", dependencies: ["Spaces"], path: "Tests"),
  ],
)
