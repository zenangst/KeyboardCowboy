// swift-tools-version: 6.3

import PackageDescription

let package = Package(
  name: "Bonzai",
  platforms: [.macOS(.v14)],
  products: [.library(name: "Bonzai", targets: ["Bonzai"])],
  targets: [
    .target(name: "Bonzai"),
    .testTarget(name: "BonzaiTests", dependencies: ["Bonzai"]),
  ],
)
