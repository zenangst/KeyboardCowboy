import AppKit
import Commands
@testable import Configuration
import Foundation
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct SavedApplicationDispatchTests {
  private static let identifier = "com.apple.Notes"
  private static let savedPath = "/System/Applications/Notes.app"
  private static let otherPath = "/Fixtures/Notes.app"

  @Test(
    .enabled(if: NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").count == 1),
    arguments: [false, true],
  )
  func `saved open accepts the running Finder process`(pathless: Bool) async throws {
    let id = "com.apple.finder"
    let finder = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: id).first)
    let path = try #require(finder.bundleURL).path
    let command = Command.Application(id: "open", application: .init(
      bundleIdentifier: id, bundleName: "Finder", path: pathless ? "" : path,
    ), modifiers: [.background])
    var opened: [String] = []
    let runner = ServiceRunner(frontmostApplication: { nil }, openSavedApplication: {
      opened.append($0.application.path)
      return true
    }, openEditor: { Issue.record("Unexpected Editor launch") })
    defer { runner.stop() }
    try runner.loadConfiguration(document(command))

    #expect(try await runner.run("saved") == .succeeded)
    #expect(opened == [path])
  }

  @Test(.enabled(if: NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").count == 1))
  func `saved Open verifies live Finder for focus against the registered executable`() throws {
    let id = "com.apple.finder"
    let finder = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: id).first)
    let wrapper = try #require(finder.bundleURL)
    let application = Command.Application(id: "open", application: .init(
      bundleIdentifier: id, bundleName: "Finder", path: wrapper.path,
    ), modifiers: [.switchSpace])
    var host = ModeLaunchHost.native()
    let running = try #require(host.runningForSavedOpen([id]))
    let process = try #require(running.first)
    #expect(running.count == 1)
    let pinnedFinder = try #require(ApplicationSpaceOpen.PinnedApplication(finder))
    #expect(pinnedFinder.isCurrent())
    #expect(host.matchesSavedOpenFocus(finder, expected: process, command: application, pin: nil))
    if finder.launchDate == nil {
      #expect(ModeLaunchHost.process(finder) == nil)
      #expect(host.running([id]) == nil)
    }

    host.registrations = { _ in
      [.init(url: wrapper, info: ["CFBundleIdentifier": id],
             executable: wrapper.appending(path: "Contents/MacOS/DifferentExecutable"))]
    }
    #expect(!host.matchesSavedOpenFocus(finder, expected: process, command: application, pin: nil))
  }

  @Test(arguments: [
    "stable", "other URL", "other executable", "duplicate", "late duplicate", "invalid executable",
    "replacement", "mismatched saved",
  ])
  func `schema one pathless Open pins a unique target without an ID lookup`(scenario: String) async throws {
    let id = Self.identifier
    let url = URL(filePath: Self.savedPath, directoryHint: .isDirectory)
    let executable = url.appending(path: "Contents/MacOS/App")
    let app = Command.Application(id: "open", application: .init(
      bundleIdentifier: id, bundleName: "Notes", path: scenario == "mismatched saved" ? Self.otherPath : "",
    ))
    let doc = try document(app)
    let file = try #require(doc.file)
    #expect(file.schemaVersion == 1)
    #expect(try file.executionSupport(for: file.workflowForRun("saved")).editorRunBlocker == nil)

    var inspected = false
    var dispatching = false
    var opened: [String] = []
    var host = ModeLaunchHost.installedFixture(id, path: Self.savedPath)
    host.registrations = { _ in
      inspected = true
      let wrapper = dispatching && scenario == "other URL"
        ? URL(filePath: Self.otherPath, directoryHint: .isDirectory) : url
      let binary = dispatching && scenario == "other executable"
        ? wrapper.appending(path: "Contents/MacOS/Other") : wrapper.appending(path: "Contents/MacOS/App")
      let registration = GuardedApplicationLaunch.Registration(
        url: wrapper, info: ["CFBundleIdentifier": id], executable: scenario == "invalid executable" ? nil : binary,
      )
      let duplicate = scenario == "duplicate" || (scenario == "late duplicate" && dispatching)
      return duplicate ? [registration, registration] : [registration]
    }
    host.running = { _ in
      guard scenario == "replacement" else { return [] }

      return [.init(
        pid: dispatching ? 43 : 42, launched: .distantPast, identifier: id, wrapper: url, executable: executable,
      )]
    }
    let runner = ServiceRunner(frontmostApplication: {
      if inspected { dispatching = true }
      return nil
    }, runApplication: { _, _, _ in
      Issue.record("Unexpected bundle-ID lookup")
      return false
    }, modeHost: host, openSavedApplication: { command in
      opened.append(command.application.path)
      return true
    }, openEditor: { Issue.record("Unexpected Editor launch") })
    defer { runner.stop() }
    runner.loadConfiguration(doc)
    try await expectPinnedOpen(runner, scenario: scenario)
    #expect(opened == (scenario == "stable" ? [Self.savedPath] : []))
  }

  private func expectPinnedOpen(_ runner: ServiceRunner, scenario: String) async throws {
    switch scenario {
    case "stable":
      #expect(try await runner.run("saved") == .succeeded)
    case "duplicate", "invalid executable", "mismatched saved":
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("saved") }
    default:
      await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run("saved") }
    }
  }

  @Test(arguments: [
    "stable", "conditional", "alreadyRunning", "preferredChanged", "runningChanged", "executableChanged", "duplicate",
  ])
  func `ordinary open dispatch keeps the explicit saved destination`(scenario: String) async throws {
    let app = Command.Application(id: "open", application: .init(
      bundleIdentifier: Self.identifier, bundleName: "Notes", path: Self.savedPath,
    ), modifiers: Self.modifiers(scenario))
    let doc = try document(app)
    let canonical = ModeLaunchHost.installedFixture(Self.identifier, path: Self.savedPath)
    let other = ModeLaunchHost.installedFixture(Self.identifier, path: Self.otherPath)
    var preflight = false
    var beforeDispatch = true
    var pathByID: [String] = []
    var exactCommands: [Command.Application] = []
    var host = canonical
    host.registrations = { id in
      if beforeDispatch {
        preflight = true
        return canonical.registrations(id)
      }
      if scenario == "preferredChanged" { return other.registrations(id) }
      if scenario == "duplicate" { return canonical.registrations(id) + other.registrations(id) }

      return canonical.registrations(id)
    }
    host.running = { _ in beforeDispatch ? [] : Self.running(scenario) }
    host.tap = { _, _, _ in Issue.record("Unexpected keyboard input") }
    host.open = { _, _, _ in
      Issue.record("Unexpected guarded-mode launch")
      return nil
    }
    let runner = ServiceRunner(
      frontmostApplication: {
        if preflight { beforeDispatch = false }
        return nil
      }, runApplication: { _, _, _ in
        pathByID.append(scenario == "stable" ? Self.savedPath : Self.otherPath)
        return true
      }, modeHost: host, openSavedApplication: { command in
        exactCommands.append(command)
        return scenario != "alreadyRunning"
      }, openEditor: { Issue.record("Unexpected editor launch") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(doc)
    if ["stable", "conditional", "alreadyRunning"].contains(scenario) {
      #expect(try await runner.run("saved") == (scenario == "alreadyRunning" ? .noOp : .succeeded))
      #expect(exactCommands == [app])
    } else {
      await #expect(throws: ServiceIPC.Failure.workflowFailed) { try await runner.run("saved") }
      #expect(exactCommands.isEmpty)
    }
    #expect(preflight && !beforeDispatch)
    #expect(pathByID.isEmpty)
  }

  private static func modifiers(_ scenario: String) -> [Command.Application.Modifier] {
    if ["conditional", "alreadyRunning"].contains(scenario) {
      return [.switchSpace, .onlyIfNotRunning, .waitForAppToLaunch]
    }

    return [.background, .hidden, .waitForAppToLaunch]
  }

  private static func running(_ scenario: String) -> [GuardedApplicationLaunch.Process] {
    guard ["runningChanged", "executableChanged", "alreadyRunning"].contains(scenario) else { return [] }

    let bundle = URL(filePath: scenario == "runningChanged" ? otherPath : savedPath, directoryHint: .isDirectory)
    let executableRoot = scenario == "alreadyRunning" ? savedPath : otherPath
    let executable = URL(filePath: executableRoot, directoryHint: .isDirectory).appending(path: "Contents/MacOS/App")
    return [.init(pid: 42, launched: .distantPast, identifier: identifier, wrapper: bundle, executable: executable)]
  }

  private func document(_ app: Command.Application) throws -> ConfigurationDocument {
    let json = #"""
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Apps","workflows":[
      {"id":"saved","name":"Open","commands":[]}
    ]}]}]
    """#
    var file = try ConfigurationFile(
      configurations: ConfigurationReader.parse(Data(json.utf8)).configurations, requiresActivationReview: false,
    )
    file.configurations[0].groups[0].workflows[0].commands = [
      .init(id: app.meta.id, name: "Open", isEnabled: true, kind: "applicationCommand", content: .application(app)),
    ]
    return try ConfigurationReader.parse(file.encoded())
  }
}
