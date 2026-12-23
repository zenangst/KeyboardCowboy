import AppKit
import Carbon
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
extension OriginalRebindingTests {
  func archivedOutput(_ output: String, commandMeta: String) -> String {
    #"""
    {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[\#(output)]}}},\#
    "meta":{\#(commandMeta)"id":"step","enabled":true,"name":"Replace"}}}
    """#
  }

  func fixture(
    competingGroup: String = "",
    repeatField: String = #""allowRepeat":false,"#,
    output: String = #"{"key":"d","modifiers":["@"]}"#,
    preceding: String = "",
    rule: String? = #"{"allowedBundleIdentifiers":["org.example.Source"]}"#,
    modifiers: String = #"["fn"]"#,
    key: String = "g",
    commandMeta: String = "",
    sibling: String? = nil,
    siblingFirst: Bool = false,
  ) async throws -> ConfigurationWriter.LegacyImport {
    let trigger = #"{"keyboardShortcuts":{\#(repeatField)"shortcuts":[{"key":"\#(key)","modifiers":\#(modifiers)}]}}"#
    let command = archivedOutput(output, commandMeta: commandMeta)
    let ruleField = rule.map { #""rule":\#($0),"# } ?? ""
    let commands = sibling.map { siblingFirst ? $0 + "," + command : command + "," + $0 } ?? command
    let source = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Scoped",\#(ruleField)"workflows":[\#(preceding){"id":"w",\#
    "name":"Replace","trigger":\#(trigger),"commands":[\#(commands)]}]}\#(competingGroup)]}]
    """#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await ConfigurationWriter.prepareLegacyImport(from: url)
  }
}
