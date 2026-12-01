import Configuration
import Foundation
import Testing

@Test func readsCheckedInV3FixtureWithoutChangingIt() throws {
  let fixture = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../../../../Fixtures/json/designTime.json")
  let original = try Data(contentsOf: fixture)
  let document = try ConfigurationReader.load(from: fixture)
  let configuration = try #require(document.configurations.first)
  #expect(configuration.id == "294FB803-71A1-4849-94A1-8D43F5134B71")
  #expect(configuration.groups.map(\.name) == [
    "Automation", "Applications", "AppleScripts", "Files & Folders",
    "Rebinding", "ShellScripts", "System", "Websites",
  ])
  let commands = configuration.groups.flatMap(\.workflows).flatMap(\.commands)
  #expect(!commands.isEmpty)
  let focusCommands = commands.filter { $0.kind == "windowFocusCommand" }
  #expect(focusCommands.count == 12)
  #expect(focusCommands.allSatisfy { if case .windowFocus = $0.content { true } else { false } })
  #expect(document.source == original)
  #expect(try Data(contentsOf: fixture) == original)
}

@Test func keepsMixedRowsAndDiagnosticsInSavedOrder() throws {
  let data = Data("""
  [{"id":"config","name":"Example","groups":[{"name":"Group","disabled":true,"workflows":[
    {"name":"Focus","enabled":true,"disabled":true,"commands":[
      {"futureCommand":{"meta":{"id":"future","name":"Future","enabled":false},"unknown":42}},
      {"windowFocusCommand":{"kind":"cycleWindowStack","meta":{"id":"stack","name":"Stack","enabled":true}}},
      {"windowFocusCommand":{"kind":"unknown"}},
      null
    ]}
  ]}]}]
  """.utf8)
  let document = try ConfigurationReader.parse(data)
  let group = try #require(document.configurations.first?.groups.first)
  let workflow = try #require(group.workflows.first)
  #expect(!group.isEnabled)
  #expect(workflow.isEnabled)
  let rows = workflow.commands
  #expect(rows.map(\.kind) == ["futureCommand", "windowFocusCommand", "windowFocusCommand", nil])
  #expect(rows.prefix(2).map(\.id) == ["future", "stack"])
  #expect(rows.first?.name == "Future")
  #expect(rows.first?.isEnabled == false)
  guard case .unsupported = rows[0].content, case let .windowFocus(command) = rows[1].content,
        case .invalid = rows[2].content, case .invalid = rows[3].content else {
    Issue.record("Expected unsupported, typed, and invalid rows without dropping any")
    return
  }

  #expect(command.kind.rawValue == "cycleWindowStack")
  #expect(document.source == data)
  let reloaded = try ConfigurationReader.parse(data)
  #expect(reloaded.configurations[0].groups[0].workflows[0].commands.map(\.id) == rows.map(\.id))
}

@Test func distinguishesEmptyMalformedMissingAndUnreadableDocuments() throws {
  #expect(try ConfigurationReader.parse(Data("[]".utf8)).configurations.isEmpty)
  for invalid in ["", "{", "{}", #"[{"id":"a","name":"A"}]"#] {
    #expect(throws: ConfigurationReader.ReadError.self) {
      _ = try ConfigurationReader.parse(Data(invalid.utf8))
    }
  }
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let missing = directory.appendingPathComponent("missing.json")
  do {
    _ = try ConfigurationReader.load(from: missing)
    Issue.record("A missing file unexpectedly loaded")
  } catch ConfigurationReader.ReadError.missingFile(let url) {
    #expect(url == missing)
  }
  #expect(!FileManager.default.fileExists(atPath: missing.path))
  do {
    _ = try ConfigurationReader.load(from: directory)
    Issue.record("A directory unexpectedly loaded as a file")
  } catch ConfigurationReader.ReadError.unreadableFile(let url, _) {
    #expect(url == directory)
  }
}

@Test func otherTilingKindsRemainUnsupportedAndMalformedFillIsInvalid() throws {
  let data = Data("""
  [{"id":"config","name":"Config","groups":[{"name":"Group","workflows":[
    {"name":"Tiling","commands":[
      {"windowTilingCommand":{"kind":"left"}},
      {"windowTilingCommand":{"kind":"fill"}}
    ]}
  ]}]}]
  """.utf8)
  let document = try ConfigurationReader.parse(data)
  let rows = document.configurations[0].groups[0].workflows[0].commands
  guard case .unsupported = rows[0].content, case .invalid = rows[1].content else {
    Issue.record("Expected unsupported tiling and invalid Fill")
    return
  }
}
