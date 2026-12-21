import AppKit
import Carbon
import Configuration
@testable import ServiceApp
import Testing

@Test func `reviewed original binding preserves key edges and side flags`() {
  var route = KeyboardActivation.OriginalInput()
  route.routes = [.init(id: "open", code: 5, bundle: "com.example.Source"), .init(id: "repeat", code: 47, bundle: nil)]
  // A v3 KeyShortcut's complete event signature: non-coalesced, four modifiers, all left.
  let flags = CGEventFlags(rawValue: 0x001E_012B)
  func claim(
    code: Int64 = 5,
    with flags: CGEventFlags,
    app: String = "com.example.Source",
    current: Bool = true,
  ) -> Bool {
    route.claim(code: code, flags: flags, bundleID: app, layoutIsCurrent: current) == "open"
  }
  #expect(!claim(with: flags, app: "com.example.Other"))
  #expect(!claim(with: flags.union(.maskSecondaryFn)))
  #expect(!claim(with: flags.union(.maskAlphaShift)))
  #expect(!claim(with: CGEventFlags(rawValue: 0x001E_0132)))
  #expect(!claim(code: 4, with: flags))
  #expect(!claim(with: flags, current: false))
  #expect(claim(with: flags))
  let repeated = route.suppressRepeat(.keyDown, isRepeat: true)
  let released = route.suppressRepeat(.keyUp, isRepeat: false)
  let unrelatedRepeat = route.suppressRepeat(.keyDown, isRepeat: true)
  #expect(repeated && !released && !unrelatedRepeat)
  let repeatID = route.claim(
    code: 47,
    flags: [.maskNonCoalesced, .maskSecondaryFn],
    bundleID: "com.example.Other",
    layoutIsCurrent: true,
  )
  #expect(repeatID == "repeat")
}

@MainActor
@Test func `reviewed original binding reaches the keyboard runner only after approval`() async throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let source = Data(#"""
  [{"id":"c","name":"Config","groups":[{"id":"g","name":"Scoped",
    "rule":{"allowedBundleIdentifiers":["com.example.Source"]},"workflows":[
      {"id":"w","name":"Open","commands":[{"applicationCommand":{"action":"open",
        "application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder",\#
  "path":"/System/Library/CoreServices/Finder.app"},
        "meta":{"enabled":true,"id":"cmd","name":"Open"}}}],
        "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":"g","modifiers":["$","^","~","@"]}]}}}
    ]},{"id":"global","name":"Global","workflows":[{"id":"unrelated","name":"Unmarked","commands":[]},{"id":"repeat",\#
  "name":"Repeat",
      "commands":[{"builtInCommand":{"kind":{"repeatLastWorkflow":{}},"meta":{"id":"step","name":"Repeat",\#
  "enabled":true}}}],
      "trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[{"key":".","modifiers":["fn"]}]}}}]}]}]
  """#.utf8)
  try source.write(to: url, options: .withoutOverwriting)
  try await verifyOriginalBinding(url: url)
}

@MainActor private func verifyOriginalBinding(
  url: URL,
) async throws {
  defer { try? FileManager.default.removeItem(at: url) }
  let imported = try await ConfigurationWriter.prepareLegacyImport(from: url).document
  var file = try #require(imported.file)
  #expect(file.keyboardActivations().isEmpty)
  file.configurations[0].groups[0].workflows[0].reviewedOriginalKeyCode = 5
  file.configurations[0].groups[1].workflows[1].reviewedOriginalKeyCode = 47
  var conflicting = file
  conflicting.configurations[0].groups[1].workflows[0].keyboardSequenceActivation = .init(chords: [
    .init(keyCode: 47, modifiers: [.function]), .init(keyCode: 12, modifiers: []),
  ])
  #expect(!conflicting.keyboardActivations().contains { $0.originalKey == "." })
  var shadowed = file
  shadowed.configurations[0].groups[1].workflows[0].trigger = file.configurations[0].groups[1].workflows[1].trigger
  #expect(!shadowed.keyboardActivations().contains { $0.originalKey == "." })
  let pending = try ConfigurationReader.parse(JSONEncoder().encode(file))
  let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
  let active = try #require(approved.file)
  let routes = active.keyboardActivations()
  #expect(routes.count == 2)
  let route = try #require(routes.first)
  #expect(route.originalKey == "g" && route.chord.bundleIdentifier == "com.example.Source")
  #expect(throws: ConfigurationFile.RunBlocker.pendingReview) { try file.workflowForRun(route.workflowID) }
  var opened: [String] = []
  let app = RepeatTestApplication()
  let runner = ServiceRunner(frontmostApplication: { app }, runApplication: { _, _, _ in
    Issue.record("Original binding used bundle-ID lookup")
    return false
  }, openOriginalApplication: { url, bundle in
    #expect(url.path == "/System/Library/CoreServices/Finder.app")
    opened.append(bundle)
    return true
  }, openEditor: { Issue.record("Unexpected editor launch") })
  defer { runner.stop() }
  runner.loadConfiguration(approved)
  // Reach the production dispatcher's stale-frontmost check; never launch the target.
  let result = try await runner.run(route.workflowID, origin: .keyboardTrigger(processIdentifier: -1))
  #expect(result == .noOp)
  let replay = try #require(routes.first { $0.originalKey == "." })
  #expect(replay.chord.bundleIdentifier == nil && replay.chord.modifiers == [.function])
  #expect(try await runner.run(replay.workflowID, origin: .keyboardTrigger(processIdentifier: -1)) == .noOp)
  #expect(opened.isEmpty)
  let pid = app.processIdentifier
  #expect(try await runner.run(route.workflowID, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
  #expect(try await runner.run(replay.workflowID, origin: .keyboardTrigger(processIdentifier: pid)) == .succeeded)
  #expect(opened == ["com.apple.finder", "com.apple.finder"])
}
