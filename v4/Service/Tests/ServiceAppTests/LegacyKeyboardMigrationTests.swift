import AppKit
import Carbon
import Configuration
import KeyboardTriggers
import KeyCodeSystem
@testable import ServiceApp
import Testing

@MainActor
struct LegacyKeyboardMigrationTests {
  private let open = #"{"applicationCommand":{"action":"open","application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder","path":"/System/Library/CoreServices/Finder.app"},"meta":{"id":"cmd","enabled":true,"name":"Open"}}}"#
  private let space = #"{"key":"Space","modifiers":["fn"]}"#
  private let scope = "org.example.Source"

  private func row(_ id: String, _ keys: String, command: String? = nil, options: String = "") -> String {
    #"{ "id":"\#(id)", "name":"Open", "commands":[\#(command ?? open)], "trigger":{"keyboardShortcuts":{\#(options)"shortcuts":[\#(keys)]}} }"#
  }

  private func imported(_ rows: [String]) async throws -> ConfigurationWriter.LegacyImport {
    let json = #"[{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["\#(scope)"]},"workflows":[\#(rows.joined(separator: ","))]}]}]"#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(json.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await ConfigurationWriter.prepareLegacyImport(from: url)
  }

  @Test func `import review and original keyboard dispatch preserve the whole scoped family`() async throws {
    let draft = try await imported([
      row("single", #"{"key":"g","modifiers":["@"]}"#),
      row("one", space + #",{"key":"/"},{"key":"d"}"#),
      row("two", space + #",{"key":","},{"key":","}"#),
    ])
    let file = try #require(draft.document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(draft.requiresSeparateActivationReview && file.requiresActivationReview)
    #expect(KeyboardActivation.importedSession(file: file, layout: layout) == nil)
    let review = file.activationReview()
    #expect(review.runnableWorkflows.compactMap(\.importedKeyboardRoute).count == 3)
    #expect(review.legacyTriggerWorkflows.isEmpty)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
    let active = try #require(approved.file)
    let routes = active.approvedImportedKeyboardRoutes(layout: layout)
    let one = try #require(routes["one"]).keys.map(\.signature)
    let two = try #require(routes["two"]).keys.map(\.signature)
    let single = try #require(routes["single"]?.keys.first?.signature)
    #expect(one.count == 3 && two.count == 3)
    #expect(one.first == .init(keyCode: UInt16(kVK_Space), flags: CGEventFlags([.maskNonCoalesced, .maskSecondaryFn]).rawValue))
    #expect(try active.workflowForRun("one").trigger?.source.contains(#""key":"/""#) == true)
    var session = try #require(KeyboardActivation.importedSession(file: active, layout: layout))
    #expect(session.keyDown(one[0], isRepeat: false, bundle: "org.example.Other").disposition == .passThrough)
    #expect(session.keyDown(one[0], isRepeat: false, bundle: scope).match == .partial)
    #expect(session.keyDown(one[1], isRepeat: false, bundle: "org.example.Other").disposition == .passThrough)
    #expect(session.keyDown(one[2], isRepeat: false, bundle: scope).match == .noMatch)
    #expect(session.keyDown(one[0], isRepeat: false, bundle: scope).disposition == .suppress)
    session.keyUp()
    #expect(session.keyDown(one[1], isRepeat: false, bundle: scope).match == .partial)
    session.keyUp()
    let finish = session.keyDown(one[2], isRepeat: false, bundle: scope)
    #expect(finish.match == .exact("one") && finish.disposition == .suppress)
    #expect(session.keyDown(one[2], isRepeat: true, bundle: scope).match == .noMatch)
    #expect(session.keyDown(one[2], isRepeat: true, bundle: scope).disposition == .suppress)
    session.keyUp()
    #expect(session.keyDown(one[2], isRepeat: true, bundle: scope).disposition == .passThrough)
    #expect(session.keyDown(two[0], isRepeat: false, bundle: scope).match == .partial)
    let fallback = session.keyDown(single, isRepeat: false, bundle: scope)
    #expect(fallback.match == .exact("single") && fallback.immediateReplay == nil)
    #expect(session.keyDown(two[0], isRepeat: false, bundle: scope).match == .partial)
    let escape = KeyboardTriggers.Signature(keyCode: UInt16(kVK_Escape), flags: CGEventFlags.maskNonCoalesced.rawValue)
    #expect(session.keyDown(escape, isRepeat: false, bundle: scope).disposition == .suppress)
    #expect(session.keyDown(two[1], isRepeat: false, bundle: scope).match == .noMatch)
    for key in two.dropLast() {
      #expect(session.keyDown(key, isRepeat: false, bundle: scope).match == .partial)
      session.keyUp()
    }
    let last = try #require(two.last)
    #expect(session.keyDown(last, isRepeat: false, bundle: scope).match == .exact("two"))
    var paths: [String] = []
    let runner = ServiceRunner(runApplication: { _, _, _ in
      Issue.record("Used bundle-ID lookup"); return false
    }, openOriginalApplication: { url, _ in paths.append(url.path); return true }, openEditor: {})
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    let pid = try #require(NSWorkspace.shared.frontmostApplication?.processIdentifier)
    if case let .exact(id) = finish.match {
      #expect(try await runner.run(id, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
    }
    #expect(paths == ["/System/Library/CoreServices/Finder.app"])
    var conflicting = active
    // An edit after import cannot install a reviewed branch alongside a changed sibling.
    conflicting.configurations[0].groups[0].workflows[2].trigger = try active.workflowForRun("one").trigger
    #expect(Set(conflicting.approvedImportedKeyboardRoutes(layout: layout).keys) == ["single"])
  }

  @Test func `unsupported or conflicting branch blocks its entire prefix but not unrelated roots`() async throws {
    let branch = space + #",{"key":"d"}"#
    let good = row("valid", branch)
    let independent = row("single", #"{"key":"g","modifiers":["@"]}"#)
    for blocked in [
      row("same", space + #",{"key":"D"}"#), row("terminal", space),
      row("longer", branch + #",{"key":"f"}"#),
      row("hold", space + #",{"key":"h"}"#, options: #""holdDuration":0.3,"#),
      row("leader", space + #",{"key":"h"}"#, options: #""leaderKey":true,"#),
      row("pass", space + #",{"key":"h"}"#, options: #""passthrough":true,"#),
      row("missing", space + #",{"key":"unknown-label"}"#),
      row("script", space + #",{"key":"s"}"#, command: #"{"scriptCommand":{"kind":{"shellScript":{}},"source":{"inline":{"_0":"echo fixture"}},"meta":{"id":"s","name":"Script","enabled":true}}}"#),
    ] {
      let draft = try await imported([good, blocked, independent])
      let approved = try await ConfigurationWriter.prepareActivationApproval(in: draft.document).document
      let file = try #require(approved.file)
      let routes = try file.approvedImportedKeyboardRoutes(layout: .current())
      #expect(Set(routes.keys) == ["single"])
      #expect(file.activationReview().legacyTriggerWorkflows.count == 2)
    }
  }

  @Test func `ordinary focus action is routed only after separate approval`() async throws {
    let focus = #"{"windowFocusCommand":{"kind":"moveFocusToNextWindowGlobal","meta":{"id":"step","enabled":true,"name":"Focus"}}}"#
    let draft = try await imported([row("focus", #"{"key":"g","modifiers":["@"]}"#, command: focus)])
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()
    let pending = try ConfigurationWriter.saveImport(draft, at: location, approveAll: true)
    #expect(pending.file?.requiresActivationReview == true)
    let active = try #require(await ConfigurationWriter.prepareActivationApproval(in: pending).document.file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let expected = try #require(active.approvedImportedKeyboardRoutes(layout: layout)["focus"]?.keys.first?.signature)
    var session = try #require(KeyboardActivation.importedSession(file: active, layout: layout))
    #expect(session.keyDown(.init(keyCode: expected.keyCode, flags: CGEventFlags.maskCommand.rawValue),
                            isRepeat: false, bundle: scope)
        .match == .noMatch)
    #expect(session.keyDown(expected, isRepeat: false, bundle: scope).match == .exact("focus"))
    #expect(try active.workflowForRun("focus").importedOriginalWindowFocus?.kind == .moveFocusToNextWindowGlobal)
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
    func rows(_ file: ConfigurationFile) -> [ConfigurationDocument.Workflow] { file.configurations.flatMap(\.groups).flatMap(\.workflows) }
    let old = rows(before), new = rows(after)
    #expect(old.map(\.id) == new.map(\.id))
    #expect(zip(old, new).allSatisfy { $0.trigger?.source == $1.trigger?.source })
    let beforeReview = before.activationReview(), afterReview = after.activationReview()
    #expect(beforeReview.workflowsRequiringInlineShellApproval.map(\.id) == afterReview.workflowsRequiringInlineShellApproval.map(\.id))
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let baseline = Set(before.keyboardActivations().filter { $0.originalKey != nil }.map(\.workflowID))
      .union(before.approvedImportedKeyboardRoutes(layout: layout).keys)
    let routes = after.approvedImportedKeyboardRoutes(layout: layout)
    func recognized(_ workflow: ConfigurationDocument.Workflow) -> Bool {
      guard let trigger = workflow.trigger,
            let fields = (try? JSONSerialization.jsonObject(with: Data(trigger.source.utf8))) as? [String: Any] else { return false }

      return fields["keyboardShortcuts"] != nil
    }
    let enabled = after.configurations.flatMap(\.groups).filter(\.isEnabled).flatMap(\.workflows).filter(\.isEnabled).filter(recognized)
    #expect(baseline.isSubset(of: Set(routes.keys)))
    #expect(Set(routes.keys) == Set(new.filter { $0.importedKeyboardRoute != nil }.map(\.id)))
    print("Keyboard import: rows=\(new.count) recognized=\(new.filter(recognized).count) enabledRecognized=\(enabled.count) originalBefore=\(baseline.count) migrated=\(routes.count) enabledBlocked=\(enabled.count - routes.count) newOriginalRoutes=\(Set(routes.keys).subtracting(baseline).count) sequences=\(routes.values.filter { $0.keys.count > 1 }.count)")
  }
}
