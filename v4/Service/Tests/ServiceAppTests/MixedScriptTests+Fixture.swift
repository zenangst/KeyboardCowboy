import AppKit
@testable import Configuration
import Foundation
import KeyCodeSystem
import os
import ScriptingFeature
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

extension MixedScriptTests {
  static func fakeRoutes() -> ScriptCommandDispatcher.Routes {
    .init(
      appleScriptInline: { _, _ in Issue.record("Unexpected inline script"); return nil },
      appleScriptFile: { _, _ in Issue.record("Reopened script path"); return nil },
      jxaInline: { _ in Issue.record("Unexpected JXA"); return nil },
      shellInline: { _ in Issue.record("Unexpected shell"); return nil },
      shellFile: { _ in Issue.record("Unexpected file"); return nil }, clearAppleScriptCache: {},
    )
  }

  struct Recorder: Sendable {
    private let recorded = OSAllocatedUnfairLock(initialState: [String]())
    var effects: [String] { recorded.withLock { $0 } }
    func record(_ effect: String) { recorded.withLock { $0.append(effect) } }
    func clear() { recorded.withLock { $0.removeAll() } }
  }

  final class Fixture {
    static let firstSource = #"printf '%s' "$FILEPATH""#
    static let secondSource = "printf second"
    static let destination = "https://example.invalid/mixed"

    let home: URL
    let location: ConfigurationLocation
    let document: ConfigurationDocument

    @MainActor init(
      keyboardBundle: String? = nil,
      shared: Bool = false,
      repeatEnabled: Bool = false,
      owner: Bool = true,
      family: String? = nil,
      firstSource: String = Fixture.firstSource,
    ) async throws {
      let path = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
      defer { free(path) }
      home = URL(filePath: String(cString: path)).appending(path: UUID().uuidString)
      location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
      let legacy = home.appending(path: "v3.json")
      let first = try Self.script(id: "first", source: firstSource)
      let open = #"{"openCommand":{"path":"\#(Self.destination)","meta":{"id":"open","name":"Open","enabled":true}}}"#
      let second = try Self.script(id: "second", source: Self.secondSource)
      let rule = shared ? "" : keyboardBundle.map { #""rule":{"allowedBundleIdentifiers":["\#($0)"]},"# } ?? ""
      let prefix = #"{"key":"Space","modifiers":["fn"]},{"key":"f"},"#
      let branch = prefix + #"{"key":"j"}"#
      let keys = shared ? branch + (family == nil ? "" : #",{"key":"1"}"#) : #"{"key":"g","modifiers":["^","~","@"]}"#
      let siblings = Self.siblings(family, branch: branch, home: home)
      let repeats = repeatEnabled ? #""allowRepeat":true,"# : ""
      let trigger = keyboardBundle == nil
        ? ""
        : #""execution":"concurrent","trigger":{"keyboardShortcuts":{\#(repeats)"shortcuts":[\#(keys)]}},"#
      let folder = shared && owner ?
        #"""
        {"id":"owner","name":"Folder","commands":[{"openCommand":{"path":"\#(home.path)","meta":{"id":"openFolder",\#
        "name":"Folder","enabled":true}}}],"trigger":{"keyboardShortcuts":{"shortcuts":[\#(prefix){"key":"a"}]}}},
        """# :
        ""
      let group = keyboardBundle == nil
        ? ","
        : #"]},{"id":"scripts","name":"Scripts",\#(rule)"workflows":[\#(folder)\#(siblings)"#
      try Data(#"""
      [{"id":"config","name":"Fixture","groups":[{"id":"group","name":"Mixed","workflows":[
        {"id":"mixed","name":"Mixed","commands":[\#(first),\#(open),\#(second)]}\#(group)
        {"id":"compiled","name":"Compiled",\#(trigger)"commands":[{"scriptCommand":{"kind":{"appleScript":{"variant":\#
      {"regular":{}}}},"source":{"path":{"_0":"\#(home.path)/fixture.scpt"}},"meta":{"id":"file","enabled":true,\#
      "name":"Fixture"}}}]}
      ]}]}]
      """#.utf8).write(to: legacy)

      let preview = try await ConfigurationWriter.prepareLegacyImport(from: legacy)
      if shared, owner {
        var file = try #require(preview.document.file)
        try file.importOriginalKeyboardTriggers(in: "scripts", layout: .current())
        file.requiresActivationReview = false
        document = try ConfigurationReader.parse(file.encoded())
        try document.source.write(to: location.url)
      } else {
        document = try ConfigurationWriter.saveImport(preview, at: location, approveAll: true)
      }
    }

    private static func siblings(_ family: String?, branch: String, home: URL) -> String {
      family == nil ? "" : (2 ... 3)
        .map { i in
          let leaf = family == "family duplicate" ? 2 : i
          let timing = family == "family repeat" && i == 3 ? #""allowRepeat":true,"# : ""
          return #"""
          {"id":"w\#(i)","name":"Sibling","execution":"concurrent",\#
          "trigger":{"keyboardShortcuts":{\#(timing)"shortcuts":[\#(branch),{"key":"\#(leaf)"}]}},
          "commands":[{"scriptCommand":{"kind":{"appleScript":{"variant":{"regular":{}}}},\#
          "source":{"path":{"_0":"\#(home.path)/\#(i).scpt"}},"meta":{"id":"s\#(i)","enabled":true,\#
          "name":"Fixture"}}}]},
          """#
        }
        .joined()
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func review(commandID: String) throws -> InlineShellApproval.Review {
      try #require(InlineShellApproval.review(
        in: document, at: location,
        workflow: .init(configurationID: "config", groupID: "group", workflowID: "mixed"),
        commandID: commandID,
      ))
    }

    private static func script(id: String, source: String) throws -> String {
      let encodedSourceData = try JSONEncoder().encode(["inline": ["_0": source]])
      let encodedSource = try #require(String(data: encodedSourceData, encoding: .utf8))
      return #"""
      {"scriptCommand":{"kind":"sh","source":\#(encodedSource),"meta":{"id":"\#(id)","name":"Shell","enabled":true}}}
      """#
    }
  }
}
