#if DEBUG
import AppKit
import Carbon
import Commands
@testable import Configuration
import KeyCodeSystem
import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
struct KeyboardApplicationFailureTests {
  @Test func `unavailable application is reported once on a completed shared shortcut`() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let destination = try makeApplication(in: folder)
    let document = try await makeDocument(in: folder, destination: destination)
    let app = RepeatTestApplication()
    var secure = false
    var authorized = true
    let keyboard = KeyboardActivation(
      frontmost: { app }, canPost: { true }, hasAccess: { authorized }, secureInput: { secure },
      postReplay: { _, _ in Issue.record("Unexpected replay") },
    )
    // Drive the remap handler directly without installing an event tap.
    keyboard.isRemapping = true
    defer { keyboard.stop() }
    var failures: [String] = []
    let saved = try #require(document.file?.configurations.first?.groups.first?.workflows.first?
      .originalApplicationSequenceOpen)
    keyboard.reportApplicationFailure = { id, command in
      #expect(command == saved)
      failures.append(id)
    }
    keyboard.replace(from: document, activeModeID: nil, pressPeek: { _, _ in nil }, releasePeek: { _, _ in },
                     run: { _, _ in Issue.record("Unexpected dispatch") })
    try #require(keyboard.sharedApplicationOpens["open"] == saved)
    try FileManager.default.removeItem(at: destination)

    #expect(try edge(kVK_ANSI_D, on: keyboard))
    try prefix(on: keyboard)
    #expect(failures.isEmpty)
    #expect(try !edge(kVK_ANSI_Z, on: keyboard))
    #expect(try !edge(kVK_ANSI_Z, on: keyboard, down: false))
    #expect(failures.isEmpty)

    try prefix(on: keyboard)
    #expect(try !edge(kVK_ANSI_D, on: keyboard))
    #expect(try !edge(kVK_ANSI_D, on: keyboard, repeats: true))
    #expect(try !edge(kVK_ANSI_D, on: keyboard, down: false))
    #expect(failures == ["open"])

    try prefix(on: keyboard)
    secure = true
    #expect(try edge(kVK_ANSI_D, on: keyboard))
    secure = false
    try prefix(on: keyboard)
    authorized = false
    #expect(try edge(kVK_ANSI_D, on: keyboard))
    #expect(failures == ["open"])
  }

  private func prefix(on keyboard: KeyboardActivation) throws {
    let leftControl: CGEventFlags = [.maskControl, .init(rawValue: UInt64(NX_DEVICELCTLKEYMASK))]
    #expect(try !edge(kVK_Tab, on: keyboard, modifiers: leftControl))
    #expect(try !edge(kVK_Tab, on: keyboard, down: false, modifiers: leftControl))
  }

  private func edge(
    _ code: Int, on keyboard: KeyboardActivation, down: Bool = true, repeats: Bool = false,
    modifiers: CGEventFlags = [],
  ) throws -> Bool {
    let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down))
    event.flags = modifiers.union(.maskNonCoalesced)
    event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: repeats ? 1 : 0)
    let router = MachPortSystem.EventRouter(syntheticSignature: KeyboardActivation.syntheticSignature)
    return router.route(event, type: event.type) { input in
      keyboard.handle(input, remap: { _ in true }, requiresRemapping: true) ? .passThrough : .suppress
    } != nil
  }

  private func makeApplication(in folder: URL) throws -> URL {
    let app = folder.appending(path: "Fixture.app")
    let executable = app.appending(path: "Contents/MacOS/Fixture")
    try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try Data().write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    let info = ["CFBundleIdentifier": "org.example.AppOpenFixture", "CFBundleExecutable": "Fixture",
                "CFBundlePackageType": "APPL"]
    try PropertyListEncoder().encode(info).write(to: app.appending(path: "Contents/Info.plist"))
    return app
  }

  private func makeDocument(in folder: URL, destination: URL) async throws -> ConfigurationDocument {
    let source = #"""
    [{"id":"c","name":"Test","groups":[{"id":"apps","name":"Apps","workflows":[
      {"id":"open","name":"Open","trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[
        {"key":"⇥","modifiers":["^"]},{"key":"d"}]}},
       "commands":[{"applicationCommand":{"action":"open",
        "application":{"bundleIdentifier":"org.example.AppOpenFixture","bundleName":"Fixture","displayName":"Fixture",
         "path":"\#(destination.path)"},"meta":{"id":"a","name":"Open","enabled":true}}}]},
      {"id":"sibling","name":"Finder","trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[
        {"key":"⇥","modifiers":["^"]},{"key":"f"}]}},
       "commands":[{"applicationCommand":{"action":"open",
        "application":{"bundleIdentifier":"com.apple.finder","bundleName":"Finder","displayName":"Finder",
         "path":"/System/Library/CoreServices/Finder.app"},"meta":{"id":"f","name":"Open","enabled":true}}}]},
      {"id":"blocked","name":"Reserved","trigger":{"keyboardShortcuts":{"shortcuts":[
        {"key":"⇥","modifiers":["^"]},{"key":"z"}]}},"commands":[{"futureCommand":{}}]}
    ]}]}]
    """#
    let url = folder.appending(path: "legacy.json")
    try Data(source.utf8).write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url).document
    var file = try #require(draft.file)
    try file.importOriginalKeyboardTriggers(in: "apps", layout: KeyCodeSystem.Layout.LegacyShortcutLookup.current())
    return try await ConfigurationWriter.prepareActivationApproval(in: ConfigurationReader.parse(file.encoded()))
      .document
  }
}
#endif
