import Commands
@testable import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct ApplicationOpenFailureTests {
  private static let identifier = "org.example.ApplicationOpenFailure"

  @Test func `destination diagnostics distinguish missing app from mismatched bundle`() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).app")
    let target = command(path: url.path)
    let missing = try #require(ApplicationOpenFailure.unavailable(target))
    #expect(missing.message.contains("not found"))
    #expect(missing.message.contains(url.path))

    let contents = url.appending(path: "Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url) }
    let actualID = "org.example.OtherApp.\(UUID())"
    try PropertyListEncoder()
      .encode(["CFBundleIdentifier": actualID])
      .write(to: contents.appending(path: "Info.plist"))

    let mismatch = try #require(ApplicationOpenFailure.unavailable(target))
    #expect(mismatch.message.contains(Self.identifier))
    #expect(mismatch.message.contains(actualID))
    #expect(mismatch.message.contains(url.path))

    let unregistered = command(path: url.path, identifier: actualID)
    #expect(ApplicationOpenFailure.unavailable(unregistered, requiresRegisteredURL: false) == nil)
    let registration = try #require(ApplicationOpenFailure.unavailable(unregistered))
    #expect(registration.message.contains("registration"))
  }

  @Test func `running mismatch includes both paths`() {
    let target = command(path: "/Configured/App.app")
    let failure = ApplicationOpenFailure.runningPath(target, actualPath: "/Running/App.app")
    #expect(failure.message.contains(target.application.path))
    #expect(failure.message.contains("/Running/App.app"))
  }

  @Test(arguments: [false, true])
  func `missing destination is only reported when the workflow is invoked`(multipleCommands: Bool) async throws {
    let path = "/Missing/\(UUID()).app"
    var reports: [String] = []
    let runner = ServiceRunner(frontmostApplication: { nil }, openSavedDestination: { _, _ in
      Issue.record("Unexpected URL open")
      return false
    }, openSavedApplication: { _ in
      Issue.record("Unexpected app open")
      return false
    }, openEditor: {})
    defer { runner.stop() }
    runner.reportApplicationFailure = { id, failure in
      #expect(failure.message.contains(path))
      reports.append(id)
    }

    let sibling = ConfigurationDocument.CommandRow(
      id: "url", name: "Open URL", isEnabled: true, kind: "openCommand",
      content: .open(.init(path: "https://example.invalid/", meta: .init(id: "url"))),
    )
    try runner.loadConfiguration(document(command(path: path), preceding: multipleCommands ? [sibling] : []))
    #expect(reports.isEmpty)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("saved") }
    #expect(reports == ["saved"])
  }

  @Test func `unregistered pathless Open reports its child workflow`() async throws {
    var file = try #require(document(command(path: "")).file)
    let parent = ConfigurationDocument.Workflow(id: "parent", name: "Parent", isEnabled: true, commands: [
      .init(id: "call", name: "Run Child", isEnabled: true, kind: "runWorkflow",
            content: .runWorkflow(.init(workflowID: "saved", meta: .init(id: "call")))),
    ])
    file.configurations[0].groups[0].workflows.append(parent)
    var host = ModeLaunchHost.native()
    host.registrations = { _ in [] }
    var reports: [String] = []
    let runner = ServiceRunner(frontmostApplication: { nil }, modeHost: host, openSavedApplication: { _ in
      Issue.record("Unexpected app open")
      return false
    }, openEditor: {})
    defer { runner.stop() }
    runner.reportApplicationFailure = { id, failure in
      #expect(failure.message.contains(Self.identifier))
      reports.append(id)
    }

    try runner.loadConfiguration(ConfigurationReader.parse(file.encoded()))
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("parent") }
    #expect(reports == ["saved"])
  }

  private enum Outcome: CaseIterable {
    case launchFailure, cancelled, refused, systemRefusal, stale, noOp
  }

  @Test(arguments: Outcome.allCases)
  private func `only a current launch error is reported`(_ outcome: Outcome) async throws {
    let target = command(path: "/Fixture/App.app")
    var reports: [String] = []
    var invalidate = {}
    let runner = ServiceRunner(
      frontmostApplication: { nil },
      modeHost: .installedFixture(Self.identifier, path: target.application.path),
      openSavedApplication: { _ in
        switch outcome {
        case .launchFailure: throw CocoaError(.fileReadUnknown)
        case .cancelled: throw CancellationError()
        case .refused: throw ServiceIPC.Failure.unsupportedWorkflow
        case .systemRefusal: throw CocoaError(.fileReadNoPermission)
        case .stale:
          invalidate()
          throw CocoaError(.fileReadUnknown)
        case .noOp: false
        }
      },
      openEditor: {},
    )
    defer { runner.stop() }
    invalidate = { [weak runner] in runner?.configurationRevision &+= 1 }
    runner.reportApplicationFailure = { id, failure in
      #expect(failure.message.contains("launch"))
      reports.append(id)
    }
    try runner.loadConfiguration(document(target))

    if outcome == .noOp {
      #expect(try await runner.run("saved") == .noOp)
    } else {
      await #expect(throws: ServiceIPC.Failure.self) { try await runner.run("saved") }
    }
    #expect(reports == (outcome == .launchFailure ? ["saved"] : []))
  }

  private func command(path: String, identifier: String = Self.identifier) -> Command.Application {
    .init(id: "open", application: .init(bundleIdentifier: identifier, bundleName: "Example App", path: path))
  }

  private func document(
    _ command: Command.Application, preceding: [ConfigurationDocument.CommandRow] = [],
  ) throws -> ConfigurationDocument {
    let json = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Apps","workflows":[
      {"id":"saved","name":"Open","commands":[]}
    ]}]}]
    """#
    var file = try ConfigurationFile(
      configurations: ConfigurationReader.parse(Data(json.utf8)).configurations, requiresActivationReview: false,
    )
    file.configurations[0].groups[0].workflows[0].commands = preceding + [
      .init(
        id: command.meta.id, name: "Open", isEnabled: true, kind: "applicationCommand", content: .application(command),
      ),
    ]
    return try ConfigurationReader.parse(file.encoded())
  }
}
