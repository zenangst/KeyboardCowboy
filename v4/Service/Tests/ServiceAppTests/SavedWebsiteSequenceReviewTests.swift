#if DEBUG
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@MainActor
struct SavedWebsiteSequenceReviewTests {
  @Test
  func `saved website sequences require review and preserve unsupported command shapes`() async throws {
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let appURL = url.appendingPathExtension("app")
    try writeWebApp(at: appURL, uuid: "608D3B8D-F402-4CAD-B3D0-0F9C705DD735")
    defer { try? FileManager.default.removeItem(at: appURL) }
    let justWatchURL = url.appendingPathExtension("JustWatch.app")
    try writeWebApp(at: justWatchURL, uuid: "566E2A17-FBDD-4F91-9BB0-7E1576DB2BFA")
    defer { try? FileManager.default.removeItem(at: justWatchURL) }
    var file = try await importedWebsiteFile(at: url, githubAppPath: appURL.path, justWatchAppPath: justWatchURL.path)
    let github = try #require(file.configurations[0].groups[0].workflows.first { $0.id == "github-app-script" })
    let justWatch = try #require(file.configurations[0].groups[0].workflows.first { $0.id == "justwatch-app" })
    #expect(github.execution == "concurrent")
    #expect(github.commands.filter(\.isEffectivelyEnabled).count == 2)
    #expect(github.originalApplicationSequenceOpen == nil)
    #expect(justWatch.originalSwitchSpaceWebApp?.application.path == justWatchURL.path)
    try file.importOriginalKeyboardTriggers(in: "websites", layout: layout)
    let proposals = file.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    let githubRoute = try #require(proposals["github-app-script"])
    #expect(githubRoute.keys.last?.display == "g")
    #expect(githubRoute.claimsSharedPrefix == true)
    #expect(githubRoute.applicationScript?.application.meta.id == "github-app")
    #expect(githubRoute.applicationScript?.script.meta.id == "github-script")
    #expect(githubRoute.applicationScript?.execution == "concurrent")
    #expect(proposals["justwatch-app"] != nil)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)

    let reviewed = try await ConfigurationWriter
      .prepareActivationApproval(in: ConfigurationReader.parse(file.encoded()))
      .document
    let active = try #require(reviewed.file)
    let reviewHome = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: reviewHome)
    try location.prepareForObservation()
    defer { try? FileManager.default.removeItem(at: reviewHome) }
    try reviewed.source.write(to: location.url)
    #expect(InlineShellApproval.approvedKeyboardReviews(in: reviewed, at: location).isEmpty)
    let approved = active.approvedImportedKeyboardRoutes(layout: layout)
    #expect(approved["justwatch-app"] != nil)
    #expect(approved["github-app-script"] == githubRoute)
    #expect(active.configurations[0].groups[1].isEnabled == false)
    let activeGitHub = try #require(
      active.configurations[0].groups[0].workflows.first { $0.id == "github-app-script" },
    )
    #expect(activeGitHub.commands.map(\.kind) == ["applicationCommand", "scriptCommand"])
    #expect(activeGitHub.originalApplicationScript == githubRoute.applicationScript)
  }

  @Test
  func `application script binding expires after source target or scope edits`() async throws {
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let appURL = url.appendingPathExtension("app")
    try writeWebApp(at: appURL, uuid: "608D3B8D-F402-4CAD-B3D0-0F9C705DD735")
    defer { try? FileManager.default.removeItem(at: appURL) }
    let otherURL = url.appendingPathExtension("Other.app")
    try writeWebApp(at: otherURL, uuid: "566E2A17-FBDD-4F91-9BB0-7E1576DB2BFA")
    defer { try? FileManager.default.removeItem(at: otherURL) }
    let file = try await importedWebsiteFile(
      at: url, githubAppPath: appURL.path, justWatchAppPath: otherURL.path,
    )
    let workflow = try #require(file.configurations[0].groups[0].workflows.first { $0.id == "github-app-script" })
    let original = try #require(workflow.originalApplicationScript)

    var changedSource = file
    let scriptIndex = try #require(
      changedSource.configurations[0].groups[0].workflows[0].commands.firstIndex { $0.id == "github-script" },
    )
    let scriptRow = changedSource.configurations[0].groups[0].workflows[0].commands[scriptIndex]
    guard case var .script(script) = scriptRow.content else { throw CocoaError(.coderInvalidValue) }

    script.source = .inline("return \"changed\"")
    changedSource.configurations[0].groups[0].workflows[0].commands[scriptIndex] = .init(
      id: scriptRow.id, name: scriptRow.name, isEnabled: scriptRow.isEnabled, kind: scriptRow.kind,
      content: .script(script), legacyPayload: scriptRow.legacyPayload,
    )
    #expect(changedSource.configurations[0].groups[0].workflows[0].originalApplicationScript == nil)

    var changedTarget = file
    let appIndex = try #require(
      changedTarget.configurations[0].groups[0].workflows[0].commands.firstIndex { $0.id == "github-app" },
    )
    let appRow = changedTarget.configurations[0].groups[0].workflows[0].commands[appIndex]
    guard case var .application(open) = appRow.content else { throw CocoaError(.coderInvalidValue) }

    open.application = .init(
      bundleIdentifier: open.application.bundleIdentifier, bundleName: open.application.bundleName,
      displayName: open.application.displayName, path: otherURL.path,
    )
    changedTarget.configurations[0].groups[0].workflows[0].commands[appIndex] = .init(
      id: appRow.id, name: appRow.name, isEnabled: appRow.isEnabled, kind: appRow.kind,
      content: .application(open), legacyPayload: appRow.legacyPayload,
    )
    #expect(changedTarget.configurations[0].groups[0].workflows[0].originalApplicationScript == nil)

    var changedScope = file
    changedScope.configurations[0].groups[0].rule = .init(#"{"allowedBundleIdentifiers":["org.example.Other"]}"#)
    let changedRoute = changedScope.legacyKeyboardRoutes(layout: layout, requireMarker: false)["github-app-script"]
    #expect(changedRoute?.applicationScript == nil)
    #expect(changedRoute != file.legacyKeyboardRoutes(layout: layout, requireMarker: false)["github-app-script"])
  }

  func importedWebsiteFile(
    at url: URL, githubAppPath: String, justWatchAppPath: String,
  ) async throws -> ConfigurationFile {
    let source = #"""
    [{"id":"config","name":"Fixture","groups":[
      {"id":"websites","name":"Websites","workflows":[
        {"id":"github-app-script","name":"GitHub","execution":"concurrent","commands":[
          {"applicationCommand":{"action":"open","modifiers":["onlyIfNotRunning"],\#
          "application":{"bundleIdentifier":"com.apple.Safari.WebApp.608D3B8D-F402-4CAD-B3D0-0F9C705DD735",\#
          "bundleName":"GitHub","displayName":"GitHub","path":"\#(githubAppPath)"},\#
          "meta":{"id":"github-app","name":"","enabled":true}}},
          {"scriptCommand":{"kind":{"appleScript":{"variant":{"regular":{}}}},\#
          "source":{"inline":{"_0":"return \"fixture only\""}},\#
          "meta":{"id":"github-script","name":"Inert script","enabled":true}}}
        ],"trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[
          {"key":"⇥","modifiers":["^"]},{"key":"g"}]}}},
        {"id":"justwatch-app","name":"JustWatch","execution":"concurrent","commands":[
          {"applicationCommand":{"action":"peek","application":{"bundleIdentifier":\#
          "com.apple.Safari.WebApp.566E2A17-FBDD-4F91-9BB0-7E1576DB2BFA",\#
          "bundleName":"JustWatch","displayName":"JustWatch.app",\#
          "path":"\#(justWatchAppPath)"},"meta":{"id":"justwatch-open",\#
          "name":"Peek at JustWatch","enabled":true}}}
        ],"trigger":{"keyboardShortcuts":{"allowRepeat":false,"shortcuts":[
          {"key":"⇥","modifiers":["^"]},{"key":"j"}]}}}
      ]},
      {"id":"disabled","name":"Websites v4","disabled":true,"workflows":[
        {"id":"disabled-github","name":"GitHub","commands":[
          {"openCommand":{"path":"https://example.invalid","meta":{"id":"disabled-open",\#
          "name":"Open","enabled":true}}}
        ],"trigger":{"keyboardShortcuts":{"shortcuts":[
          {"key":"⇥","modifiers":["^"]},{"key":"g"}]}}}
      ]}
    ]}]
    """#
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    let pending = try await ConfigurationWriter.prepareLegacyImport(from: url)
    var file = try #require(pending.document.file)
    try switchSpaceJustWatch(in: &file)

    return file
  }

  func writeWebApp(at url: URL, uuid: String) throws {
    let contents = url.appending(path: "Contents", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let info: [String: Any] = [
      "CFBundleIdentifier": "com.apple.Safari.WebApp.\(uuid)",
      "CFBundlePackageType": "APPL",
      "LSTemplateApplication": true,
      "LSTemplateApplicationParameters": [
        "CFBundleIdentifier": "com.apple.Safari.WebApp",
        "TemplateAppUUID": uuid,
      ],
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appending(path: "Info.plist"))
  }

  func switchSpaceJustWatch(in file: inout ConfigurationFile) throws {
    let groupIndex = try #require(file.configurations[0].groups.firstIndex { $0.id == "websites" })
    let workflowIndex = try #require(
      file.configurations[0].groups[groupIndex].workflows.firstIndex { $0.id == "justwatch-app" },
    )
    let savedGitHub = try #require(
      file.configurations[0].groups[groupIndex].workflows.first { $0.id == "github-app-script" },
    )
    #expect(savedGitHub.execution == "concurrent")
    #expect(savedGitHub.commands.filter(\.isEffectivelyEnabled).count == 2)
    #expect(savedGitHub.originalApplicationSequenceOpen == nil)
    let row = file.configurations[0].groups[groupIndex].workflows[workflowIndex].commands[0]
    guard case var .application(command) = row.content else { throw CocoaError(.coderInvalidValue) }

    command.action = .open
    command.modifiers = [.switchSpace]
    file.configurations[0].groups[groupIndex].workflows[workflowIndex].commands[0] = .init(
      id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind,
      content: .application(command), legacyPayload: row.legacyPayload,
    )
  }
}
#endif
