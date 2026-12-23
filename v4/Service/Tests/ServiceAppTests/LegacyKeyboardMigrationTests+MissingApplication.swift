@testable import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing

extension ModeLaunchHost {
  static func installedFixture(_ id: String, path: String) -> Self {
    var host = native()
    let url = URL(filePath: path, directoryHint: .isDirectory)
    host.registrations = { identifier in
      guard identifier == id else { return [] }

      return [.init(url: url, info: ["CFBundleIdentifier": id], executable: url.appending(path: "Contents/MacOS/App"))]
    }
    return host
  }
}

extension LegacyKeyboardMigrationTests {
  @Test(arguments: ["applicationCommand", "openCommand"])
  func `missing app preserves import and blocks every step until restored`(_ kind: String) async throws {
    let target = "/Fixtures/Absent.app"
    let id = "org.example.Absent"
    let operation = kind == "openCommand" ? #""path":"https://example.invalid""# : #""action":"open""#
    let commands = #"""
    {"openCommand":{"path":"https://example.invalid","meta":{"id":"first","name":"First","enabled":true}}},
    {"\#(kind)":{\#(operation),"application":{"bundleIdentifier":"\#(id)","bundleName":"Absent",\#
    "displayName":"Absent","path":"\#(target)"},"meta":{"id":"second","name":"Second","enabled":true}}}
    """#
    let draft = try await imported([row("saved", space, command: commands)])
    let document = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let workflow = try #require(document.file).workflowForRun("saved")
    #expect(workflow.commands.map(\.id) == ["first", "second"])
    #expect(workflow.commands.allSatisfy { $0.isEffectivelyEnabled })
    #expect(workflow.commands[0].legacyPayload == nil)
    #expect(workflow.commands[1].legacyPayload == nil)

    let replacement = ModeLaunchHost.installedFixture("org.example.Other", path: "/Fixtures/Other.app")
    var installed = replacement
    var inventory = replacement
    inventory.registrations = { installed.registrations($0) }
    var calls = 0
    let runner = ServiceRunner(modeHost: inventory, recordAction: { _ in calls += 1 }, openEditor: {
      Issue.record("Unexpected editor")
    })
    defer { runner.stop() }
    runner.loadConfiguration(document)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("saved") }
    #expect(calls == 0)
    installed = .installedFixture(id, path: "/Fixtures/Moved.app")
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("saved") }
    #expect(calls == 0)
    installed = .installedFixture(id, path: target)
    #expect(try await runner.run("saved") == .succeeded)
    #expect(calls == 2)
    installed = replacement
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("saved") }
    #expect(calls == 2)
    try await runner.loadConfiguration(retarget(document, kind: kind))
    #expect(try await runner.run("saved") == .succeeded)
    #expect(calls == 4)
  }

  private func retarget(_ document: ConfigurationDocument, kind: String) async throws -> ConfigurationDocument {
    let edited = try await ConfigurationWriter.prepareEdit(in: document) { file in
      let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "saved")
      if kind == "applicationCommand" {
        try file.setOpenAppTarget(
          at: address, commandID: "second",
          application: .init(bundleIdentifier: "org.example.Other", bundleName: "Other", path: "/Fixtures/Other.app"),
        )
      } else {
        try file.setOpenCommand(
          at: address, commandID: "second", path: "https://example.invalid",
          application: .init(bundleIdentifier: "org.example.Other", bundleName: "Other", path: "/Fixtures/Other.app"),
        )
      }
    }
    return try await ConfigurationWriter.prepareActivationApproval(in: edited.document).document
  }
}
