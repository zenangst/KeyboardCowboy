// swift-tools-version: 6.3

import PackageDescription

let package = Package(
  name: "KeyboardCowboyCLI",
  platforms: [.macOS(.v14)],
  products: [.executable(name: "kc", targets: ["KC"])],
  dependencies: [.package(path: "../Components/ServiceIPC")],
  targets: [
    .executableTarget(name: "KC", dependencies: ["ServiceIPC"], path: "Sources"),
    .testTarget(name: "KCTests", dependencies: ["KC", "ServiceIPC"], path: "Tests"),
  ],
)
