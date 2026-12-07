// swift-tools-version: 6.3

import Foundation
import PackageDescription

let infoPlist = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .appending(path: "Resources/Info.plist")
  .path()

let package = Package(
  name: "KeyboardCowboyService",
  platforms: [.macOS(.v14)],
  products: [.executable(name: "KeyboardCowboy", targets: ["ServiceApp"])],
  dependencies: [
    .package(path: "../Components/AccessibilitySystem"),
    .package(path: "../Components/ApplicationCatalog"),
    .package(path: "../Components/AppleScriptRuntime"),
    .package(path: "../Components/KeyCodeSystem"),
    .package(path: "../Components/MachPortSystem"),
    .package(path: "../Components/Commands"),
    .package(path: "../Components/Configuration"),
    .package(path: "../Components/FileSystem"),
    .package(path: "../Components/InputSourceSystem"),
    .package(path: "../Components/ServiceIPC"),
    .package(path: "../Components/Spaces"),
    .package(path: "../Components/WorkflowRuntime"),
    .package(path: "../Features/AppFocus"),
    .package(path: "../Features/Applications"),
    .package(path: "../Features/InputSource"),
    .package(path: "../Features/Open"),
    .package(path: "../Features/Shortcuts"),
    .package(path: "../Features/Keyboard"),
    .package(path: "../Features/ModifierRemapping"),
    .package(path: "../Features/Mouse"),
    .package(path: "../Features/Text"),
    .package(path: "../Features/System"),
    .package(path: "../Features/UIAutomation"),
    .package(path: "../Features/Window"),
    .package(path: "../Triggers/ApplicationTriggers"),
    .package(path: "../Triggers/KeyboardTriggers"),
  ],
  targets: [
    .executableTarget(
      name: "ServiceApp",
      dependencies: [
        .product(name: "ApplicationTriggers", package: "ApplicationTriggers"),
        "AccessibilitySystem",
        "ApplicationCatalog",
        .product(name: "AppFocusFeature", package: "AppFocus"),
        .product(name: "ApplicationsFeature", package: "Applications"),
        "Commands",
        "Configuration",
        "FileSystem",
        "HostInput",
        "HostOpen",
        .product(name: "KeyboardTriggers", package: "KeyboardTriggers"),
        "MachPortSystem",
        .product(name: "ModifierRemappingFeature", package: "ModifierRemapping"),
        "ServiceIPC",
        "Spaces",
        .product(name: "ShortcutsFeature", package: "Shortcuts"),
        .product(name: "SystemFeature", package: "System"),
        "WorkflowRuntime",
        .product(name: "WindowFeature", package: "Window"),
      ],
      path: "Sources",
      linkerSettings: [.unsafeFlags([
        "-Xlinker", "-sectcreate",
        "-Xlinker", "__TEXT",
        "-Xlinker", "__info_plist",
        "-Xlinker", infoPlist,
      ])],
    ),
    .target(
      name: "HostInput",
      dependencies: [
        "AccessibilitySystem",
        "Commands",
        "InputSourceSystem",
        "KeyCodeSystem",
        "MachPortSystem",
        "Spaces",
        .product(name: "InputSourceFeature", package: "InputSource"),
        .product(name: "KeyboardFeature", package: "Keyboard"),
        .product(name: "MouseFeature", package: "Mouse"),
        .product(name: "TextFeature", package: "Text"),
        .product(name: "UIAutomationFeature", package: "UIAutomation"),
        .product(name: "WindowFeature", package: "Window"),
      ],
      path: "RuntimeInput",
    ),
    .target(
      name: "HostOpen",
      dependencies: [
        "AppleScriptRuntime",
        "Commands",
        .product(name: "OpenFeature", package: "Open"),
      ],
      path: "RuntimeOpen",
    ),
    .testTarget(
      name: "HostInputTests",
      dependencies: [
        "HostInput",
        "AccessibilitySystem",
        "Commands",
        "InputSourceSystem",
        "KeyCodeSystem",
        "MachPortSystem",
        .product(name: "KeyboardFeature", package: "Keyboard"),
        .product(name: "TextFeature", package: "Text"),
      ],
    ),
    .testTarget(name: "HostOpenTests", dependencies: ["HostOpen", "Commands"]),
    .testTarget(name: "ServiceAppTests", dependencies: [
      "ServiceApp", "Commands", "Configuration", "MachPortSystem", "WorkflowRuntime",
      .product(name: "KeyboardTriggers", package: "KeyboardTriggers"),
      .product(name: "ModifierRemappingFeature", package: "ModifierRemapping"),
    ]),
  ],
)
