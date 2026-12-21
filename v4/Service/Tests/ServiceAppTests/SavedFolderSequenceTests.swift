import AppKit
import Commands
import Configuration
import KeyCodeSystem
@testable import ServiceApp
import Testing

@MainActor
struct SavedFolderSequenceTests {
  @Test func `folder sequence opens the archived path and target only in its reviewed scope`() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let folder = directory.appending(path: "A folder")
    let alias = directory.appending(path: "Saved link")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
    let target = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
    try await verifySavedFolderSequence(directory: directory, folder: folder, alias: alias, target: target)
  }

  private func verifySavedFolderSequence(
    directory: URL,
    folder _: URL,
    alias: URL,
    target: NSRunningApplication,
  ) async throws {
    let raw = #"""
    [{"id":"c","name":"Example","groups":[{"id":"g","name":"Files",\#
    "rule":{"allowedBundleIdentifiers":["com.apple.finder"]},"workflows":[
      {"id":"folder","name":"Folder","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"Space","modifiers":["fn"]},\#
    {"key":"f"},{"key":"a"}]}},
       "commands":[{"openCommand":{"path":"\#(alias.path)","meta":{"id":"on","name":"Folder","enabled":true},\#
    "application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder",\#
    "path":"/System/Library/CoreServices/Finder.app"}}}]}
    ]}]}]
    """#
    let url = directory.appending(path: "fixture.json")
    try Data(raw.utf8).write(to: url)
    let pending = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(pending.requiresSeparateActivationReview)
    #expect(pending.document.file?.approvedImportedKeyboardRoutes(layout: layout).isEmpty == true)
    let approved = try await ConfigurationWriter.prepareActivationApproval(in: pending.document).document
    let file = try #require(approved.file)
    let original = try #require(file.workflowForRun("folder").originalFolderOpenDestination)
    #expect(original.path == alias.path)
    #expect(original.application?.path == "/System/Library/CoreServices/Finder.app")
    let route = try #require(file.approvedImportedKeyboardRoutes(layout: layout)["folder"])
    let keys = route.keys.map(\.signature)
    try #require(keys.count == 3 && route.allowedBundles == ["com.apple.finder"])
    var session = try #require(KeyboardActivation.importedSession(file: file, layout: layout))
    #expect(session.keyDown(keys[0], isRepeat: false, bundle: "org.example.other").disposition == .passThrough)
    for key in keys.dropLast() {
      #expect(session.keyDown(key, isRepeat: false, bundle: target.bundleIdentifier).match == .partial)
      session.keyUp()
    }
    guard case let .exact(id) = session.keyDown(keys[2], isRepeat: false, bundle: target.bundleIdentifier).match else {
      Issue.record("Missing scoped folder"); return
    }

    var opened: [Command.Open] = []
    let runner = ServiceRunner(
      frontmostApplication: { target },
      openOriginalDestination: { opened.append($0) },
      openEditor: { Issue.record("Unexpected editor") },
    )
    defer { runner.stop() }
    runner.loadConfiguration(approved)
    #expect(try await runner
      .run(id, origin: .keyboardTrigger(processIdentifier: target.processIdentifier)) == .succeeded)
    #expect(opened == [original])

    try FileManager.default.removeItem(at: alias)
    #expect(try file.workflowForRun(id).originalFolderOpenDestination == nil)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)[id] == nil)
  }
}
