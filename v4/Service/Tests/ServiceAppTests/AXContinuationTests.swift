import AppKit
import Commands
@testable import Configuration
import Foundation
import HostInput
@testable import ServiceApp
import ServiceIPC
import Testing

@MainActor
struct AXContinuationTests {
  enum Shape: CaseIterable {
    case buttons, finalKey
  }

  enum Outcome: CaseIterable {
    case success, miss, failure, unconfirmed, cancelled, changedWindow, relaunched
  }

  enum UnavailableSuccessor: CaseIterable {
    case history, disableMode, menu
  }

  private enum TestFailure: Error { case effect, unexpected }

  private final class Application: NSRunningApplication, @unchecked Sendable {
    override var processIdentifier: pid_t { 125_001 }
    override var bundleIdentifier: String? { "org.example.inert-ax-continuation" }
    override var launchDate: Date? { .distantPast }
    override var isTerminated: Bool { false }
    override func isEqual(_ object: Any?) -> Bool { self === object as AnyObject? }
  }

  @Test(arguments: Shape.allCases, Outcome.allCases)
  func `supported AX chains require success and keep their window`(shape: Shape, outcome: Outcome) async throws {
    let app = Application()
    let expected = shape == .buttons ? ["first", "second"] : ["menu", "first", "button", "key"]
    let action = shape == .finalKey && outcome != .unconfirmed ? "button" : "first"
    var trace: [String] = []
    let runner = makeRunner(app, focused: { target in
      let changed = trace.last == action && outcome == .changedWindow
      let relaunched = trace.last == action && outcome == .relaunched
      return .init(id: changed ? 12 : 11, pid: target.processIdentifier,
                   launchDate: relaunched ? .distantFuture : target.launchDate)
    }, press: { id in
      // Plain button chains hand the pinned window to the AX transport for the next press.
      if shape == .buttons, id == "second", outcome == .changedWindow || outcome == .relaunched {
        return false
      }
      trace.append(id)
      if id == action {
        switch outcome {
        case .miss: return false
        case .failure: throw TestFailure.effect
        case .unconfirmed: throw HostInput.StaticTextFailure.submittedUnconfirmed
        case .cancelled: withUnsafeCurrentTask { $0?.cancel() }
        default: break
        }
      }
      return true
    }, pick: { trace.append("menu") }, post: { trace.append("key") })
    let document = try Self.document(rows: Self.rows(shape))
    let file = try #require(document.file)
    let workflow = try #require(file.configurations.first?.groups.first?.workflows.first)
    try #require(file.executionSupport(for: workflow).isRunnable)
    runner.loadConfiguration(document)

    if outcome == .success {
      #expect(try await runner.run("chain") == .succeeded)
      #expect(trace == expected)
    } else {
      let error: ServiceIPC.Failure = outcome == .cancelled ? .runCancelled : .workflowFailed
      await #expect(throws: error) { try await runner.run("chain") }
      let count = try #require(expected.firstIndex(of: action)) + 1
      #expect(trace == Array(expected.prefix(count)))
    }
  }

  @Test(arguments: [false, true], [false, true])
  func `manual AX chain aborts when the saved run becomes stale or cancelled`(
    cancel: Bool, duringWindowRead: Bool,
  ) async throws {
    let app = Application()
    let document = try Self.document(rows: Self.rows(.buttons))
    let replacement = try Self.document(rows: Self.rows(.buttons), name: "Replacement")
    var reload: (() -> Void)?
    var trace: [String] = []
    func interrupt() {
      if cancel {
        withUnsafeCurrentTask { $0?.cancel() }
      } else {
        reload?()
      }
    }
    let runner = makeRunner(app, focused: { target in
      await Task.yield()
      if duringWindowRead { interrupt() }
      return .init(id: 11, pid: target.processIdentifier, launchDate: target.launchDate)
    }, press: { id in
      trace.append(id)
      if !duringWindowRead, id == "first" { interrupt() }
      return true
    })
    runner.loadConfiguration(document)
    reload = { [weak runner] in runner?.loadConfiguration(replacement) }
    let error: ServiceIPC.Failure = cancel ? .runCancelled : .staleConfiguration
    await #expect(throws: error) { try await runner.run("chain") }
    #expect(trace == (duringWindowRead ? [] : ["first"]))
  }

  @Test(arguments: UnavailableSuccessor.allCases)
  func `manual planner rejects unsupported successors before either effect`(
    _ successor: UnavailableSuccessor,
  ) async throws {
    let mode = LegacyUserModeState.Key(configurationID: "fixture", modeID: "mode")
    let rows: [ConfigurationDocument.CommandRow] = switch successor {
    case .history: [
        Self.element("first", .button, .description),
        .init(id: "history", name: "", isEnabled: true, kind: "activateLastApplication",
              content: .activateLastApplication(.init(id: "history"))),
      ]
    case .disableMode: [
        Self.element("first", .staticText, .value),
        .init(id: "disable", name: "", isEnabled: true, kind: "userMode",
              content: .userMode(.disable, modeID: mode.modeID, metadata: .init(id: "disable"))),
      ]
    case .menu: [Self.element("first", .button, .description), Self.menu]
    }
    let document = try Self.document(rows: rows)
    let file = try #require(document.file)
    let workflow = try #require(file.configurations.first?.groups.first?.workflows.first)
    #expect(!file.executionSupport(for: workflow).isRunnable)
    var dispatched: [String] = []
    let runner = makeRunner(Application(), focused: { _ in
      dispatched.append("window")
      throw TestFailure.unexpected
    }, press: { id in dispatched.append(id); return true }, record: { _ in dispatched.append("dispatch") })
    runner.loadConfiguration(document)
    if successor == .disableMode {
      #expect(try runner.legacyUserModes.apply(.enable, to: mode))
      #expect(runner.legacyUserModes.enabledModes.contains(mode))
    }
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) { try await runner.run("chain") }
    #expect(dispatched.isEmpty)
    #expect(runner.legacyUserModes.enabledModes.contains(mode) == (successor == .disableMode))
  }

  private func makeRunner(
    _ app: Application,
    focused: @escaping @MainActor (NSRunningApplication) async throws -> WindowFocusTarget?,
    press: @escaping @MainActor (String) throws -> Bool,
    pick: @escaping @MainActor () -> Void = { Issue.record("Unexpected menu") },
    post: @escaping @MainActor () -> Void = { Issue.record("Unexpected keyboard") },
    record: (@MainActor @Sendable (ServiceRunner.Action) -> Void)? = nil,
  ) -> ServiceRunner {
    ServiceRunner(
      frontmostApplication: { app }, hasAccessibility: { true }, canPost: { true },
      presentNotification: { _, _ in Issue.record("Unexpected notification"); return false },
      focusedButtonWindow: focused,
      pressButton: { command, target, window, _ in
        #expect(target === app && window == 11)
        return try press(command.id)
      },
      pickOriginalMenuBar: { _, target in
        #expect(target === app)
        pick()
        return true
      },
      secureInput: { false }, modeHost: .init(
        registrations: { _ in Issue.record("Unexpected registration"); return [] },
        running: { _ in Issue.record("Unexpected app inventory"); return nil },
        tap: { _, _, _ in throw TestFailure.unexpected }, open: { _, _, _ in throw TestFailure.unexpected },
      ),
      postKeyboardSequence: { _, _, target in
        #expect(target === app)
        post()
        return true
      },
      recordAction: record, openEditor: { throw TestFailure.unexpected },
    )
  }

  private static func document(
    rows: [ConfigurationDocument.CommandRow], name: String = "Chain",
  ) throws -> ConfigurationDocument {
    let source = #"""
    {"schemaVersion":1,"requiresActivationReview":false,"configurations":[{"id":"fixture","name":"Fixture",
    "groups":[{"id":"group","name":"Group","symbol":"keyboard","color":"#000","isEnabled":true,
    "workflows":[{"id":"chain","name":"\#(name)","execution":"serial","isEnabled":true,
    "commands":[]}]}]}]}
    """#
    let parsed = try ConfigurationReader.parse(Data(source.utf8))
    var file = try #require(parsed.file)
    file.configurations[0].userModes = .init(#"[{"id":"mode","name":"Inert mode","isEnabled":false}]"#)
    file.configurations[0].groups[0].workflows[0].commands = rows
    return try ConfigurationReader.parse(JSONEncoder().encode(file))
  }

  private static func rows(_ shape: Shape) -> [ConfigurationDocument.CommandRow] {
    if shape == .buttons { return [element("first", .button, .title), element("second", .button, .title)] }

    let key = Command.KeyboardSequence(layoutPlayback: .init(keys: [.init(label: "↩")], iterations: 1),
                                       meta: .init(id: "key"))
    return [
      menu, element("first", .staticText, .value), element("button", .button, .description),
      .init(id: key.id, name: "", isEnabled: true, kind: "keyboardSequence", content: .keyboardSequence(key)),
    ]
  }

  private static func element(
    _ id: String, _ role: Command.UIElement.Role, _ property: Command.UIElement.Property,
  ) -> ConfigurationDocument.CommandRow {
    var command = Command.UIElement(role: role, property: property, value: id, meta: .init(id: id))
    command.predicateID = "predicate-\(id)"
    return .init(id: id, name: "", isEnabled: true, kind: "uiElementCommand", content: .uiElement(command))
  }

  private static var menu: ConfigurationDocument.CommandRow {
    let command = Command.MenuBar(tokens: [.menuItem(name: "Inert")], meta: .init(id: "menu"))
    return .init(id: "menu", name: "", isEnabled: true, kind: "menuBarCommand", content: .menuBar(command))
  }
}
