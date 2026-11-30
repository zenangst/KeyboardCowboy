// swift-tools-version: 6.3

import PackageDescription

let package = Package(
  name: "ServiceIPC",
  platforms: [.macOS(.v14)],
  products: [.library(name: "ServiceIPC", targets: ["ServiceIPC"])],
  targets: [
    .target(name: "ServiceIPC", path: "Sources"),
    .testTarget(name: "ServiceIPCTests", dependencies: ["ServiceIPC"], path: "Tests"),
  ],
)
