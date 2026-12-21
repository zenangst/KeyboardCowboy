import AppKit
import Carbon
import Commands
@testable import Configuration
import KeyboardTriggers
import KeyCodeSystem
@testable import MachPortSystem
import ModifierRemappingFeature
@testable import ServiceApp
import ServiceIPC
import Testing
@testable import WindowFeature
import WorkflowRuntime

extension LegacyKeyboardMigrationTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_FOCUS_REVIEWED_COPY"] != nil))
  func `compare original focus markers on a full retained configuration`() async throws {
    let source = try #require(ProcessInfo.processInfo.environment["KC_FOCUS_REVIEWED_COPY"])
    let before = try #require(ConfigurationReader.load(from: URL(fileURLWithPath: source)).file)
    var file = before
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let baseline = before.approvedImportedKeyboardRoutes(layout: layout)
    let candidates = file.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    var added: [String: ConfigurationFile.ImportedKeyboardRoute] = [:]
    for group in file.configurations[0].groups.indices {
      for index in file.configurations[0].groups[group].workflows.indices {
        let row = file.configurations[0].groups[group].workflows[index]
        guard row.importedKeyboardRoute == nil, row.importedOriginalWindowFocus != nil,
              let route = candidates[row.id] else { continue }

        file.configurations[0].groups[group].workflows[index].importedKeyboardRoute = route
        added[row.id] = route
      }
    }
    let after = file.approvedImportedKeyboardRoutes(layout: layout)
    #expect(!added.isEmpty)
    #expect(after == baseline.merging(added) { first, _ in first })
    print("Baseline route IDs: \(baseline.keys.sorted().joined(separator: ","))")
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    for (id, route) in added {
      let key = try #require(route.keys.first?.signature)
      for bundle in route.allowedBundles.isEmpty ? ["org.example.Unlisted"] : route.allowedBundles {
        #expect(session.keyDown(key, isRepeat: false, bundle: bundle).match == .exact(id))
        #expect(session.keyDown(key, isRepeat: true, bundle: bundle).disposition == .suppress)
        session.keyUp()
      }
      for bundle in route.excludedBundleIdentifiers ?? [] {
        #expect(session.keyDown(key, isRepeat: false, bundle: bundle).match != .exact(id))
        session.keyUp()
      }
    }
    if let export = ProcessInfo.processInfo.environment["KC_FOCUS_LEGACY_COPY"] {
      let fresh = try await ConfigurationWriter.prepareLegacyImport(from: URL(fileURLWithPath: export))
      #expect(fresh.requiresSeparateActivationReview)
      let workflows = try #require(fresh.document.file).configurations.flatMap(\.groups).flatMap(\.workflows)
      for id in added.keys {
        let original = try #require(workflows.first { $0.id == id })
        let reviewed = try file.workflowForRun(id)
        #expect(original.trigger?.source == reviewed.trigger?.source)
        #expect(original.importedOriginalWindowFocus == reviewed.importedOriginalWindowFocus)
      }
    }
    let json = try JSONEncoder().encode(added)
    let additions = try #require(String(data: json, encoding: .utf8))
    print("Focus route additions: \(additions)")
  }

  @Test func `serial keystrokes without a saved delivery target stay unbound`() async throws {
    func tap(_ id: String, _ key: String, delay: Int) -> String {
      #"""
      {"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"\#(key)",\#
      "modifiers":["@"]}]}}},"meta":{"id":"\#(id)","name":"","delay":\#(delay),"enabled":true}}}
      """#
    }
    let commands = tap("first", "n", delay: 50) + "," + tap("second", "a", delay: 0)
    let binding = #"""
    {"id":"serial","name":"Two steps","execution":"serial","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":\#
    "d"}],"allowRepeat":false}},"commands":[\#(commands)]}
    """#
    let draft = try await imported([binding, row("other", #"{"key":"g","modifiers":["@"]}"#)])
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let file = try #require(approved.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let saved = try file.workflowForRun("serial")
    guard case let .steps(steps) = file.executionSupport(for: saved) else {
      Issue.record("Ordinary saved commands must survive import")
      return
    }

    #expect(steps.count == 2 && saved.execution == "serial")
    #expect(saved.importedKeyboardRoute == nil)
    #expect(Set(file.approvedImportedKeyboardRoutes(layout: layout).keys) == ["other"])
    let signature = try #require(KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
      .signature(for: .init(key: "d")))
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(signature, isRepeat: false, bundle: scope).disposition == .passThrough)
    session.reset()
    #expect(session.keyDown(signature, isRepeat: true, bundle: scope).disposition == .passThrough)
    session.keyUp()
    #expect(!session.hasPendingPrefix)

    let runner = ServiceRunner(hasAccessibility: { true }, canPost: { false }, recordAction: { _ in
      Issue.record("Ungranted or unbound playback reached dispatch")
    }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    await #expect(throws: ServiceIPC.Failure.unsupportedWorkflow) {
      try await runner.run("serial", origin: .keyboardTrigger(processIdentifier: getpid()))
    }
    await #expect(throws: ServiceIPC.Failure.accessibilityRequired) { try await runner.run("serial") }
  }

  /// Optional read-only migration witness for a private v3 export and its corresponding reviewed v4 copy.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_TEST_V3_EXPORT"] != nil))
  func `measure keyboard migration against a retained import`() async throws {
    let env = ProcessInfo.processInfo.environment
    let source = try #require(env["KC_TEST_V3_EXPORT"])
    let previous = try #require(env["KC_TEST_REVIEWED_IMPORT"])
    let before = try #require(ConfigurationReader.load(from: URL(fileURLWithPath: previous)).file)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: URL(fileURLWithPath: source))
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let after = try #require(approved.file)
    func rows(_ file: ConfigurationFile) -> [ConfigurationDocument.Workflow] { file.configurations
      .flatMap(\.groups)
      .flatMap(\.workflows)
    }
    let old = rows(before), new = rows(after)
    #expect(old.map(\.id) == new.map(\.id))
    #expect(zip(old, new).allSatisfy { $0.trigger?.source == $1.trigger?.source })
    let beforeReview = before.activationReview(), afterReview = after.activationReview()
    #expect(beforeReview.workflowsRequiringInlineShellApproval.map(\.id) == afterReview
      .workflowsRequiringInlineShellApproval
      .map(\.id))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let baseline = Set(before.keyboardActivations().filter { $0.originalKey != nil }.map(\.workflowID))
      .union(before.approvedImportedKeyboardRoutes(layout: layout).keys)
    let routes = after.approvedImportedKeyboardRoutes(layout: layout)
    func recognized(_ workflow: ConfigurationDocument.Workflow) -> Bool {
      guard let trigger = workflow.trigger,
            let fields = (try? JSONSerialization.jsonObject(with: Data(trigger.source.utf8))) as? [String: Any]
      else { return false }

      return fields["keyboardShortcuts"] != nil
    }
    let enabled = after.configurations
      .flatMap(\.groups)
      .filter(\.isEnabled)
      .flatMap(\.workflows)
      .filter(\.isEnabled)
      .filter(recognized)
    #expect(baseline.isSubset(of: Set(routes.keys)))
    #expect(Set(routes.keys) == Set(new.filter { $0.importedKeyboardRoute != nil }.map(\.id)))
    print(
      """
      Keyboard import: rows=\(new.count) recognized=\(new.filter(recognized).count) enabledRecognized=\(enabled.count) \
      originalBefore=\(baseline.count) migrated=\(routes.count) enabledBlocked=\(enabled.count - routes.count) \
      newOriginalRoutes=\(Set(routes.keys).subtracting(baseline).count) \
      sequences=\(routes.values.filter { $0.keys.count > 1 }.count)
      """,
    )
  }
}
