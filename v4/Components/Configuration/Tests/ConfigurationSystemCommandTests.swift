import Commands
@testable import Configuration
import Foundation
import Testing

struct ConfigurationSystemCommandTests {
  private typealias Writer = ConfigurationWriter
  private static let address = EditorFixture.target

  @Test func `Navigation edits preserve identity and request review only for changed settings`() throws {
    let row = ConfigurationDocument.CommandRow(
      id: "space", name: "Custom", isEnabled: false, kind: "navigationCommand",
      content: .navigation(.desktop(2), metadata: .init(delay: 12, id: "space", name: "Custom")),
    )
    let snapshot = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]), commands: [row])
    var file = try #require(snapshot.file)
    try file.setNavigation(.desktop(2), at: Self.address, commandID: row.id)
    #expect(!file.requiresActivationReview)
    #expect(throws: Writer.SaveError.unsupportedSource) {
      try file.setNavigation(.moveWindowToDesktop(3), at: Self.address, commandID: row.id)
    }
    try file.setNavigation(.desktop(3), at: Self.address, commandID: row.id)
    #expect(file.requiresActivationReview)
    let saved = try #require(try ConfigurationReader.parse(file.encoded()).file)
    let edited = try #require(try saved.workflow(at: Self.address).commands.first)
    #expect(edited.id == row.id && edited.name == row.name && edited.isEnabled == false)
    #expect(edited.content.commandMetadata == row.content.commandMetadata)
    #expect(edited.editableNavigation == .desktop(3))
  }

  @Test func `Native Dock and Notification Center commands duplicate with new identities`() throws {
    var file = try #require(try EditorFixture.snapshot(commands: []).file)
    try file.appendSystemCommand(.dock(.showDesktop), at: Self.address)
    try file.appendSystemCommand(.showNotificationCenter, at: Self.address)
    for row in try file.workflow(at: Self.address).commands {
      try file.duplicateCommand(row.id, at: Self.address)
    }
    let rows = try file.workflow(at: Self.address).commands
    let expected = ["Show Desktop", "Show Desktop", "Show Notification Center", "Show Notification Center"]
    #expect(rows.map(\.name) == expected)
    #expect(Set(rows.map(\.id)).count == 4)
    #expect(rows.allSatisfy { !$0.hasConflictingIdentity })
  }

  @Test(arguments: [false, true])
  func `System commands serialize, resolve, and request review for assigned workflows`(assigned: Bool) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let original = try EditorFixture.snapshot(
      chord: assigned ? .init(keyCode: 12, modifiers: [.control]) : nil, commands: [],
    )
    try original.source.write(to: location.url)

    let commands: [ConfigurationFile.SystemCommand] = [
      .dock(.applicationWindows),
      .dock(.missionControl),
      .dock(.showDesktop),
      .showNotificationCenter,
      .navigation(.desktop(2)),
      .navigation(.moveWindowToDesktop(3)),
      .navigation(.nextSpace(wrap: true)),
      .navigation(.previousSpace(wrap: false)),
      .navigation(.backSpace),
      .navigation(.lastFocusedWindow(acrossSpaces: true)),
      .navigation(.openAppInSpace(bundleID: "com.example.app")),
    ]
    let addition = try await Writer.prepareEdit(in: original) { file in
      for command in commands { try file.appendSystemCommand(command, at: Self.address) }
    }
    try Writer.save(addition, at: location)

    let saved = try ConfigurationReader.load(from: location.url)
    let file = try #require(saved.file)
    let workflow = try file.workflow(at: Self.address)
    #expect(workflow.commands.map(\.name) == commands.map(\.name))
    #expect(file.requiresActivationReview == assigned)
    guard case let .steps(steps) = file.executionSupport(for: workflow) else {
      Issue.record("Expected supported system command steps")
      return
    }

    #expect(steps.count == commands.count)
    for (command, step) in zip(commands, steps) {
      switch (command, step) {
      case let (.dock(expected), .dock(actual, _)):
        #expect(actual == expected)
      case (.showNotificationCenter, .showNotificationCenter):
        break
      case let (.navigation(expected), .navigation(actual, _)):
        #expect(actual == expected)
      default:
        Issue.record("The saved system command resolved to the wrong execution step")
      }
    }
    #expect(try ConfigurationReader.read(from: location.url) == saved.source)
    #expect(throws: Writer.SaveError.conflict) { try Writer.save(addition, at: location) }
  }

  @Test func `System command creation rejects invalid navigation and standalone button workflows`() async throws {
    let original = try EditorFixture.snapshot(commands: [])
    await #expect(throws: Writer.SaveError.invalidOpenApplication) {
      try await Writer.prepareEdit(in: original) {
        try $0.appendSystemCommand(.navigation(.desktop(0)), at: Self.address)
      }
    }

    let button = ConfigurationDocument.CommandRow(
      id: "button", name: "Button", isEnabled: true, kind: "uiElementCommand",
      content: .uiElement(.init(property: .title, value: "Button", meta: .init(id: "button", name: "Button"))),
    )
    let withButton = try EditorFixture.snapshot(commands: [button])
    await #expect(throws: Writer.SaveError.uiElementRequiresEmptyWorkflow) {
      try await Writer.prepareEdit(in: withButton) {
        try $0.appendSystemCommand(.showNotificationCenter, at: Self.address)
      }
    }
  }
}
