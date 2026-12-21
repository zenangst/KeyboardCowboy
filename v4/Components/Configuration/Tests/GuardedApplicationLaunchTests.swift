import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@Test(arguments: [false, true])
func `executable identity resolves the base URL without accepting another path or process`(web: Bool) throws {
  typealias App = GuardedApplicationLaunch
  let host = "com.apple.Safari.WebApp"
  let uuid = UUID().uuidString
  let id = web ? "\(host).\(uuid)" : "example.fixture"
  let wrapper = URL(filePath: "/Applications/Fixture.app", directoryHint: .isDirectory)
  let template = URL(filePath: "/Applications/Host.app", directoryHint: .isDirectory)
  let directory = (web ? template : wrapper).appendingPathComponent("Contents/MacOS", isDirectory: true)
  let relative = try #require(URL(string: "Fixture", relativeTo: directory))
  let absolute = directory.appendingPathComponent("Fixture")
  func identity(_ executable: URL) -> App? {
    App(identifier: id, savedURL: wrapper) { identifier in
      if web, identifier == id {
        return [.init(url: wrapper, info: [
          "CFBundleIdentifier": id,
          "LSTemplateApplication": true,
          "LSTemplateApplicationParameters": ["CFBundleIdentifier": host, "TemplateAppUUID": uuid],
        ], executable: nil)]
      }
      return [.init(url: web ? template : wrapper, info: ["CFBundleIdentifier": identifier], executable: executable)]
    }
  }
  let target = try #require(identity(relative))
  #expect(target == identity(absolute))
  let date = Date()
  func process(_ executable: URL, launched: Date) -> App.Process {
    .init(pid: 10, launched: launched, identifier: id, wrapper: wrapper, executable: executable)
  }
  let returned = process(absolute, launched: date)
  #expect(target.matches(returned, running: [returned]))
  #expect(target.matches(returned, running: [process(relative, launched: date)]))
  #expect(!target.matches(returned, running: [process(relative, launched: date.addingTimeInterval(1))]))
  let other = try #require(URL(
    string: "Fixture",
    relativeTo: directory.appendingPathComponent("Other", isDirectory: true),
  ))
  #expect(identity(other) == nil)
  let wrong = process(other, launched: date)
  #expect(!target.matches(wrong, running: [wrong]))
}

@Test(arguments: [
  "open",
  "background",
  "peek",
  "running",
  "ambiguous",
  "wrong",
  "timeout",
  "expired",
  "stale",
  "reenabled",
  "missing",
  "reused",
  "duplicate",
  "changedRegistration",
  "noGuard",
  "foregroundPeek",
  "unavailable",
])
@MainActor func `guarded launch verifies the press and completed process`(_ scenario: String) async throws {
  typealias App = GuardedApplicationLaunch
  let peek = ["peek", "foregroundPeek", "wrong", "timeout"].contains(scenario)
  let host = "com.apple.Safari.WebApp"
  let uuid = UUID().uuidString
  let id = peek ? "example.native" : "\(host).\(uuid)"
  let wrapper = URL(fileURLWithPath: "/Applications/One.app", isDirectory: true)
  let template = URL(fileURLWithPath: "/System/Applications/Host.app", isDirectory: true)
  let executable = (peek ? wrapper : template).appendingPathComponent("Contents/MacOS/Host")
  var ambiguous = false
  func registrations(_ identifier: String) -> [App.Registration] {
    if peek || identifier == host {
      return [.init(url: peek ? wrapper : template, info: ["CFBundleIdentifier": identifier], executable: executable)]
    }
    let info: [String: Any] = [
      "CFBundleIdentifier": id,
      "LSTemplateApplication": true,
      "LSTemplateApplicationParameters": ["CFBundleIdentifier": host, "TemplateAppUUID": uuid],
    ]
    return Array(repeating: .init(url: wrapper, info: info, executable: nil), count: ambiguous ? 2 : 1)
  }
  let app = try #require(App(identifier: id, savedURL: wrapper, registrations: registrations))
  ambiguous = scenario == "ambiguous"
  let command = launchCommand(scenario, peek: peek, id: id, wrapper: wrapper)
  let background = command.modifiers.contains(.background)
  let process = App.Process(pid: 12, launched: Date(), identifier: id, wrapper: wrapper, executable: executable)
  var processes = scenario == "running" ? [process] : []
  let generation = UUID()
  var active = scenario == "stale" ? UUID() : generation
  var launches = 0
  let deadline = ContinuousClock.now + .seconds(scenario == "expired" ? -1 : 5)
  let accepted = try await app.press(
    command,
    mode: .init(enabled: true, generation: generation, current: { _ in active }, deadline: deadline),
    inventory: .init(registrations: registrations, running: { _ in scenario == "unavailable" ? nil : processes }),
    identifiers: [process.identifier],
    launchAndWait: { url, activates, limit in
      launches += 1
      #expect(url == wrapper && activates == !background && limit == deadline)
      if scenario == "reenabled" { active = UUID() }
      if scenario == "changedRegistration" { ambiguous = true }
      if scenario != "missing" { processes = [process] }
      if scenario == "duplicate" { processes.append(process) }
      return launchedProcess(scenario, process: process)
    },
  )
  #expect(accepted == ["open", "background", "peek", "running"].contains(scenario))
  let skipped = ["running", "ambiguous", "expired", "stale", "noGuard", "foregroundPeek", "unavailable"]
  #expect(launches == (skipped.contains(scenario) ? 0 : 1))
}

private func launchCommand(_ scenario: String, peek: Bool, id: String, wrapper: URL) -> Command.Application {
  let background = scenario == "background" || (peek && scenario != "foregroundPeek")
  var command = Command.Application(
    action: peek ? .peek : .open,
    application: .init(bundleIdentifier: id, bundleName: "One", path: wrapper.path),
    modifiers: scenario == "noGuard" ? [] : [.onlyIfNotRunning],
  )
  if background { command.modifiers.insert(.background) }
  return command
}

private func launchedProcess(
  _ scenario: String, process: GuardedApplicationLaunch.Process,
) -> GuardedApplicationLaunch.Process? {
  if scenario == "timeout" { return nil }
  if scenario == "wrong" { return .init(
    pid: 13,
    launched: Date(),
    identifier: "other",
    wrapper: process.wrapper,
    executable: process.executable,
  ) }
  if scenario == "reused" { return .init(
    pid: 12,
    launched: process.launched.addingTimeInterval(-1),
    identifier: process.identifier,
    wrapper: process.wrapper,
    executable: process.executable,
  ) }
  return process
}
