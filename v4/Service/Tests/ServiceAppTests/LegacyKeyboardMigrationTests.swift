import AppKit
import Carbon
import Commands
@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import ServiceIPC
import Testing
@testable import WindowFeature
import WorkflowRuntime

/// The locked session's frontmost process can be loginwindow, which has no launch date.
@MainActor
func injectedKeyboardTarget(excluding bundle: String? = nil) throws -> NSRunningApplication {
  try #require(NSWorkspace.shared.runningApplications.first {
    $0.launchDate != nil && $0.bundleIdentifier != nil && $0.bundleIdentifier != bundle && !$0.isTerminated && $0
      .processIdentifier != getpid()
  })
}

@MainActor
struct LegacyKeyboardMigrationTests {
  let open = #"""
  {"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder",\#
  "displayName":"Finder","path":"/System/Library/CoreServices/Finder.app"},"meta":{"id":"cmd","enabled":true,\#
  "name":"Open"}}}
  """#
  let space = #"{"key":"Space","modifiers":["fn"]}"#
  let scope = "org.example.Source"

  func row(_ id: String, _ keys: String, command: String? = nil, options: String = "") -> String {
    #"""
    { "id":"\#(id)", "name":"Open", "commands":[\#(command ?? open)], \#
    "trigger":{"keyboardShortcuts":{\#(options)"shortcuts":[\#(keys)]}} }
    """#
  }

  func imported(
    _ rows: [String],
    bundle: String? = nil,
    groupID: String = "g",
  ) async throws -> ConfigurationWriter.LegacyImport {
    let json = #"""
    [{"id":"c","name":"Config","groups":[{"id":"\#(groupID)","name":"Group",\#
    "rule":{"allowedBundleIdentifiers":["\#(bundle ?? scope)"]},"workflows":[\#(rows.joined(separator: ","))]}]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(json.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await ConfigurationWriter.prepareLegacyImport(from: url)
  }
}
