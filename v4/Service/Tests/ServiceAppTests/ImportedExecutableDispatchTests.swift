import AppKit
import Carbon
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import MachPortSystem
import ScriptingFeature
@testable import ServiceApp
import ServiceIPC
import Testing
import WorkflowRuntime

@MainActor
struct ImportedExecutableDispatchTests {
  private static let chords = [("h", kVK_ANSI_H), ("j", kVK_ANSI_J), ("k", kVK_ANSI_K), ("l", kVK_ANSI_L)]
}

extension ImportedExecutableDispatchTests {
  @Test(arguments: [(false, false), (true, false), (true, true)])
  func `rapid Fn matcher taps dispatch exact approved executables`(native: Bool, protected: Bool) async throws {
    let fixture = try await Fixture(chords: Self.chords, scenario: .plain, native: native, protected: protected)
    defer { fixture.remove() }
    let reviews = try fixture.approve()
    #expect(reviews["l"]?.executableShellArguments == [fixture.path("l")])
    #expect(reviews["l"]?.usesLegacyDirectShell == false)
    let runner = fixture.runner()
    defer { runner.stop() }
    let keyboard = fixture.keyboard()
    defer { keyboard.stop() }
    var first: CheckedContinuation<Void, Never>?
    var busy = false
    keyboard.replace(
      from: fixture.document, activeModeID: nil, shellLocation: fixture.location, canRunShell: { !busy },
      runShell: { id, pid, token, app in
        #expect(pid == fixture.app.processIdentifier)
        #expect(app === fixture.app)
        #expect(!busy)
        if fixture.recorder.effects.isEmpty {
          busy = true
          await withCheckedContinuation { first = $0 }
          busy = false
        }
        do {
          #expect(try await fixture.run(id, on: runner, review: token, app: app) == .succeeded)
        } catch { Issue.record(error) }
      },
      pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected ordinary dispatch") },
    )

    #expect(keyboard.importedExecutableIDs == Set(Self.chords.map(\.0)))
    #expect(try !Self.forwarded(kVK_ANSI_L, .keyDown, on: keyboard))
    let deadline = ContinuousClock.now + .seconds(2)
    while first == nil, ContinuousClock.now < deadline { await Task.yield() }
    let paused = try #require(first)
    do {
      defer { paused.resume() }
      try Self.burst(on: keyboard)
      #expect(fixture.recorder.effects.isEmpty)
    }
    await keyboard.pending?.value
    #expect(try !Self.forwarded(kVK_ANSI_L, .keyDown, repeatKey: true, on: keyboard))
    #expect(try !Self.forwarded(kVK_ANSI_L, .keyUp, on: keyboard))
    let expected = ["l", "l", "l", "h", "j"] + Array(repeating: "k", count: 12)
    #expect(fixture.recorder.effects == expected.map { fixture.path($0) })
  }

  private static func burst(on keyboard: KeyboardActivation) throws {
    #expect(try !forwarded(kVK_ANSI_L, .keyDown, on: keyboard))
    #expect(try !forwarded(kVK_ANSI_L, .keyDown, repeatKey: true, on: keyboard))
    #expect(try !forwarded(kVK_ANSI_L, .keyUp, on: keyboard))
    for code in [kVK_ANSI_L, kVK_ANSI_L, kVK_ANSI_H, kVK_ANSI_J] { try tap(code, on: keyboard) }
    #expect(try forwarded(kVK_ANSI_P, .keyDown, on: keyboard))
    #expect(try forwarded(kVK_ANSI_P, .keyUp, on: keyboard))
    #expect(try forwarded(kVK_ANSI_K, .keyDown, repeatKey: true, on: keyboard))
    #expect(try forwarded(kVK_ANSI_W, .keyDown, on: keyboard))
    #expect(try forwarded(kVK_ANSI_W, .keyUp, on: keyboard))
    #expect(try forwarded(kVK_ANSI_H, .keyDown, on: keyboard))
    #expect(try forwarded(kVK_ANSI_H, .keyUp, on: keyboard))
    for _ in 0 ..< 12 { try tap(kVK_ANSI_K, on: keyboard) }
    #expect(try !forwarded(kVK_ANSI_L, .keyDown, on: keyboard))
  }

  @Test(arguments: [Boundary.focus, .interruption, .revocation], [false, true])
  func `queued taps respect dispatch boundaries`(boundary: Boundary, native: Bool) async throws {
    let fixture = try await Fixture(chords: Self.chords, scenario: .plain, native: native)
    defer { fixture.remove() }
    let reviews = try fixture.approve()
    let other = RepeatTestApplication()
    other.bundle = "com.example.Other"
    let input = Foreground(app: fixture.app)
    let keyboard = fixture.keyboard(frontmost: { input.app })
    defer { keyboard.stop() }
    let runner = fixture.runner(frontmost: { input.app })
    defer { runner.stop() }
    var first: CheckedContinuation<Void, Never>?
    var dispatched: [String] = []
    keyboard.replace(
      from: fixture.document, activeModeID: nil, shellLocation: fixture.location, canRunShell: { true },
      runShell: { id, _, token, app in
        dispatched.append(id)
        do {
          #expect(try await fixture.run(id, on: runner, review: token, app: app) == .succeeded)
        } catch { Issue.record(error) }
        if dispatched.count == 1 {
          #expect(app === fixture.app)
          await withCheckedContinuation { first = $0 }
        } else { #expect(app === other) }
      },
      pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected ordinary dispatch") },
    )
    try Self.tap(kVK_ANSI_L, on: keyboard)
    let deadline = ContinuousClock.now + .seconds(2)
    while first == nil, ContinuousClock.now < deadline { await Task.yield() }
    let paused = try #require(first)
    do {
      defer { paused.resume() }
      #expect(try !Self.forwarded(kVK_ANSI_H, .keyDown, on: keyboard))
      switch boundary {
      case .focus:
        input.app = other
        try Self.tap(kVK_ANSI_J, on: keyboard)
      case .interruption: keyboard.invalidateQueuedDispatch()
      case .revocation: try InlineShellApproval.revoke(#require(reviews["h"]), at: fixture.location)
      }
      #expect(try !Self.forwarded(kVK_ANSI_H, .keyDown, repeatKey: true, on: keyboard))
      #expect(try !Self.forwarded(kVK_ANSI_H, .keyUp, on: keyboard))
    }
    await keyboard.pending?.value
    #expect(dispatched == (boundary == .focus ? ["l", "j"] : ["l"]))
    #expect(fixture.recorder.effects == dispatched.map { fixture.path($0) })
  }

  enum Boundary: Sendable { case focus, interruption, revocation }

  @MainActor private final class Foreground {
    var app: RepeatTestApplication
    init(app: RepeatTestApplication) { self.app = app }
  }

  private static func tap(_ code: Int, on keyboard: KeyboardActivation) throws {
    #expect(try !forwarded(code, .keyDown, on: keyboard))
    #expect(try !forwarded(code, .keyDown, repeatKey: true, on: keyboard))
    #expect(try !forwarded(code, .keyUp, on: keyboard))
  }

  private static func forwarded(
    _ code: Int, _ type: CGEventType, repeatKey: Bool = false, on keyboard: KeyboardActivation,
  ) throws -> Bool {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: type == .keyDown))
    event.flags = [.maskNonCoalesced, .maskSecondaryFn]
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
    return keyboard.handle(.init(
      id: UUID(), event: event, eventSource: nil, type: type, keyCode: Int64(code), isRepeat: repeatKey, proxy: nil,
    ), remap: { _ in true })
  }
}

extension ImportedExecutableDispatchTests {
  @Test(arguments: [false, true])
  func `preferred imports retain approval and dispatch each exact executable`(native: Bool) async throws {
    let fixture = try await Fixture(chords: Self.chords, scenario: .plain, native: native)
    defer { fixture.remove() }
    let reviews = try fixture.approve()
    let runner = fixture.runner()
    defer { runner.stop() }

    let file = try #require(fixture.document.file)
    for (letter, _) in Self.chords {
      let review = try #require(reviews[letter])
      #expect(review.executableShellArguments == [fixture.path(letter)])
      #expect(review.binding?.guardedPrecedingKeys?.map(\.code) == [UInt16(kVK_ANSI_W)])
      await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
        try await runner.run(letter, keyboardShell: (fixture.location, review))
      }
      #expect(try await fixture.run(letter, on: runner, review: review) == .succeeded)
    }
    let wrongReceipt = try #require(reviews["h"])
    let workflow = try file.workflowForRun("h")
    guard case let .steps(steps) = file.executionSupport(for: workflow) else {
      Issue.record("Expected executable workflow steps")
      return
    }

    let step = try #require(steps.first)
    #expect(!ServiceRunner.matchesImportedExecutable(workflow, step: step, review: wrongReceipt, schema: 3))
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await fixture.run("l", on: runner, review: wrongReceipt)
    }
    #expect(fixture.recorder.effects == Self.chords.map { fixture.path($0.0) })

    var edited = try #require(fixture.document.file)
    for index in edited.configurations[0].groups[1].workflows.indices {
      edited.configurations[0].groups[1].workflows[index].importedKeyboardRoute = nil
    }
    let withoutMarkers = try ConfigurationReader.parse(edited.encoded())
    try withoutMarkers.source.write(to: fixture.location.url, options: .atomic)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: withoutMarkers, at: fixture.location).isEmpty)
  }

  @Test(arguments: [Scenario.inline, .repeatMarker, .sharedMarker, .otherScope, .savedGuard], [false, true])
  func `a valid receipt does not authorize other imported routes`(scenario: Scenario, native: Bool) async throws {
    let chord = try #require(Self.chords.last)
    let fixture = try await Fixture(chords: [chord], scenario: scenario, native: native)
    defer { fixture.remove() }
    let reviews = try fixture.approve()
    let review = try #require(reviews[chord.0])
    #expect(review.isPinnedForExecution)
    let keyboard = fixture.keyboard()
    defer { keyboard.stop() }
    keyboard.replace(
      from: fixture.document, activeModeID: nil, shellLocation: fixture.location, canRunShell: { true },
      runShell: { _, _, _, _ in Issue.record("Unexpected shell dispatch") },
      pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
      run: { _, _ in Issue.record("Unexpected ordinary dispatch") },
    )
    #expect(keyboard.importedExecutableIDs.isEmpty)
    let runner = fixture.runner()
    defer { runner.stop() }

    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await fixture.run(chord.0, on: runner, review: review)
    }
    #expect(fixture.recorder.effects.isEmpty)
  }

  enum Scenario: Sendable {
    case plain, inline, repeatMarker, sharedMarker, otherScope, savedGuard
  }

  @MainActor
  struct Fixture {
    let home: URL
    let location: ConfigurationLocation
    var document: ConfigurationDocument
    let app = RepeatTestApplication()
    let recorder = MixedScriptTests.Recorder()

    init(
      chords: [(String, Int)], scenario: Scenario, native: Bool = false, protected: Bool = false,
    ) async throws {
      home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      try location.prepareForObservation()
      var file = try Self.file(chords: chords, scenario: scenario)
      for (letter, _) in chords {
        let path = home.appending(path: "inert-focus-\(letter)")
        try Data("#!/bin/sh\nexit 97\n".utf8).write(to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "focus", workflowID: letter)
        try file.appendShell(scenario == .inline ? "exit 97" : path.path, executable: scenario != .inline, at: address)
      }
      file.requiresActivationReview = false
      document = try ConfigurationReader.parse(file.encoded())
      try document.source.write(to: location.url, options: .atomic)
      if native {
        let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
        let pending = try await ConfigurationWriter.NativePublication(upgrading: location.url, layout: layout).document
        document = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
        if protected {
          document = try await ConfigurationWriter.prepareEdit(in: document) { edited in
            for (letter, _) in chords {
              try edited.editWorkflow(at: .init(configurationID: "c", groupID: "focus", workflowID: letter)) {
                $0.requiresTriggerForRun = true
              }
            }
          }.document
        }
        try document.source.write(to: location.url, options: .atomic)
      }
      try #require(document.file?.schemaVersion ==
        (native ? ConfigurationFile.nativeVersion : ConfigurationFile.currentVersion))
    }

    private static func file(chords: [(String, Int)], scenario: Scenario) throws -> ConfigurationFile {
      let focus = chords.map { workflow($0, scenario: scenario, competing: false) }
      var competing = chords.map { workflow($0, scenario: .plain, competing: true) }
      if scenario == .plain || scenario == .savedGuard {
        competing += chords.map { precedingClaim($0.0) }
      }
      let groups: [[String: Any]] = [
        ["id": "other", "name": "Other", "symbol": "", "color": "", "isEnabled": true, "workflows": competing],
        ["id": "focus", "name": "Focus", "symbol": "", "color": "", "isEnabled": true, "workflows": focus],
      ]
      let data = try JSONSerialization.data(withJSONObject: [
        "schemaVersion": 1, "requiresActivationReview": false,
        "configurations": [
          ["id": "c", "name": "Fixture", "preferredImportedKeyboardGroupIDs": ["focus"], "groups": groups],
        ],
      ])
      return try #require(ConfigurationReader.parse(data).file)
    }

    private static func workflow(
      _ chord: (String, Int), scenario: Scenario, competing: Bool,
    ) -> [String: Any] {
      let (letter, code) = chord
      let shortcut = #"{"id":"\#(UUID())","key":"\#(letter)","modifiers":["fn"]}"#
      let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[\#(shortcut)]}}"#
      let id = competing ? "other-\(letter)" : letter
      var row: [String: Any] = [
        "id": id, "name": id, "execution": "serial", "isEnabled": true, "commands": [], "trigger": trigger,
      ]
      if !competing {
        var marker: [String: Any] = ["keys": [["code": code, "display": "fn \(letter)", "flags": 8_388_864]]]
        if scenario == .repeatMarker { marker["dispatchesRepeat"] = true }
        if scenario == .sharedMarker { marker["claimsSharedPrefix"] = true }
        if scenario == .otherScope { marker["bundleIdentifier"] = "org.example.Other" }
        if scenario == .savedGuard {
          marker["guardedPrecedingKeys"] = [["code": kVK_ANSI_W, "display": "fn w", "flags": 8_388_864]]
        }
        row["importedKeyboardRoute"] = marker
      }
      return row
    }

    private static func precedingClaim(_ letter: String) -> [String: Any] {
      let prefix = #"{"id":"\#(UUID())","key":"w","modifiers":["fn"]}"#
      let leaf = #"{"id":"\#(UUID())","key":"\#(letter)","modifiers":["fn"]}"#
      let trigger = #"{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[\#(prefix),\#(leaf)]}}"#
      return ["id": "sequence-\(letter)", "name": letter, "isEnabled": true, "commands": [], "trigger": trigger]
    }

    func approve() throws -> [String: InlineShellApproval.Review] {
      let file = try #require(document.file)
      for workflow in file.configurations[0].groups[1].workflows {
        let id = try #require(workflow.commands.first?.id)
        let address = ConfigurationWriter.WorkflowAddress(
          configurationID: "c", groupID: "focus", workflowID: workflow.id,
        )
        let review = try #require(InlineShellApproval.keyboardReview(
          in: document, at: location, workflow: address, commandID: id,
        ))
        try InlineShellApproval.approve(review, at: location)
      }
      return InlineShellApproval.approvedKeyboardReviews(in: document, at: location)
    }

    func runner(
      frontmost: (@MainActor @Sendable () -> NSRunningApplication?)? = nil,
      previousWindowFocus: PreviousWindowFocus? = nil,
      onLaunch: @escaping @Sendable () -> Void = {},
    ) -> ServiceRunner {
      let runner = ServiceRunner(
        frontmostApplication: frontmost ?? { app }, hasAccessibility: { true }, canPost: { false },
        makeScriptDispatcher: {
          var routes = MixedScriptTests.fakeRoutes()
          routes.reviewedShellFile = { arguments in
            #expect(arguments.count == 1)
            arguments.forEach(recorder.record)
            onLaunch()
            return nil
          }
          return .init(routes: routes)
        },
        secureInput: { false }, previousWindowFocus: previousWindowFocus,
        openEditor: { Issue.record("Unexpected Editor launch") },
      )
      runner.loadConfiguration(document)
      return runner
    }

    func keyboard(frontmost: (() -> NSRunningApplication?)? = nil) -> KeyboardActivation {
      let keyboard = KeyboardActivation(
        frontmost: frontmost ?? { app }, canPost: { false }, hasAccess: { true }, secureInput: { false },
      )
      keyboard.makeBindingTap = { configuration in
        { signature, handler, disruption in
          .init(
            configuration: configuration, syntheticSignature: signature, handler: handler, onDisruption: disruption,
            operations: .init(start: { _, _, context in context }, stop: { _, _, _ in }),
          )
        }
      }
      return keyboard
    }

    func run(
      _ workflow: String, on runner: ServiceRunner, review: InlineShellApproval.Review,
      app pinned: NSRunningApplication? = nil,
    ) async throws -> ServiceIPC.RunOutcome {
      try await runner.run(
        workflow, origin: .keyboardTrigger(processIdentifier: (pinned ?? app).processIdentifier),
        keyboardShell: (location, review), matchedApplication: pinned,
      )
    }

    func path(_ letter: String) -> String { home.appending(path: "inert-focus-\(letter)").path }
    func remove() { try? FileManager.default.removeItem(at: home) }
  }
}
