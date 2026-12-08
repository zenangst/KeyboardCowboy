// swift-tools-version: 6.3

import CompilerPluginSupport
import Foundation
import PackageDescription

let swiftSettings: [SwiftSetting] = [
  .unsafeFlags(["-strict-concurrency=complete"]),
  .unsafeFlags([
    "-Xfrontend", "-debug-time-function-bodies",
    "-Xfrontend", "-warn-long-function-bodies=400",
    "-Xfrontend", "-warn-long-expression-type-checking=400",
    "-DDEBUG",
  ], .when(configuration: .debug)),
]

var linkerSettings: [LinkerSetting] {
  let packageDirectory = URL(filePath: #filePath).deletingLastPathComponent()
  let infoPlistPath = packageDirectory.appending(path: "Resources/Info.plist").path()

  let settings: [LinkerSetting] = [
    .unsafeFlags([
      "-Xlinker", "-sectcreate",
      "-Xlinker", "__TEXT",
      "-Xlinker", "__info_plist",
      "-Xlinker", infoPlistPath,
    ]),
    .unsafeFlags(["-Xlinker", "-interposable"], .when(configuration: .debug)),
  ]

  return settings
}

let package = Package(
  name: "WorkflowEditor",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "v4", targets: ["WorkflowEditor"]),
  ],
  dependencies: [
    .package(path: "../Components/ApplicationCatalog"),
    .package(path: "../Components/Bonzai"),
    .package(path: "../Components/Commands"),
    .package(path: "../Components/Configuration"),
    .package(path: "../Components/FileSystem"),
    .package(path: "../Components/InputSourceSystem"),
    .package(path: "../Components/KeyCodeSystem"),
    .package(path: "../Components/ServiceIPC"),
    .package(path: "../Features/ModifierRemapping"),
    .package(path: "../Features/Shortcuts"),
    .package(url: "https://github.com/swiftlang/swift-syntax.git", .upToNextMinor(from: "603.0.2")),
  ],
  targets: [
    .macro(
      name: "InjectionMacros",
      dependencies: [
        .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
      ],
      path: "Macros",
    ),
    .testTarget(
      name: "InjectionMacrosTests",
      dependencies: [
        "InjectionMacros",
        .product(name: "SwiftSyntaxMacrosTestSupport", package: "swift-syntax"),
      ],
      path: "MacroTests",
    ),
    .testTarget(
      name: "EditorConfigurationTests",
      dependencies: ["WorkflowEditor", "Configuration"],
      path: "EditorConfigurationTests",
    ),
    .executableTarget(
      name: "WorkflowEditor",
      dependencies: [
        "InjectionMacros",
        "ApplicationCatalog",
        "Bonzai",
        "Commands",
        "Configuration",
        "FileSystem",
        "InputSourceSystem",
        "KeyCodeSystem",
        "ServiceIPC",
        .product(name: "ModifierRemappingFeature", package: "ModifierRemapping"),
        .product(name: "ShortcutsFeature", package: "Shortcuts"),
      ],
      path: "Sources",
      resources: [.copy("Resources/WorkflowSample.json")],
      swiftSettings: swiftSettings,
      linkerSettings: linkerSettings,
    ),
  ],
)
