import Configuration
import Foundation
import Testing

private let fixture = URL(filePath: #filePath)
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .appending(path: "Scripts/Fixtures/LegacyAppFocusWorkflows.json")

@Test func legacyAppFocusRoundTripsThroughApprovedConfigurationAsAManualStep() async throws {
  let preview = try await ConfigurationWriter.prepareLegacyImport(from: fixture)
  var file = try #require(preview.document.file)
  #expect(file.requiresActivationReview)
  let workflows = file.configurations[0].groups[0].workflows
  guard case .steps(let focus) = file.executionSupport(for: workflows[0]), focus.count == 1,
        case .appFocus(let command) = focus[0],
        case .steps(let center) = file.executionSupport(for: workflows[1]), center.count == 1,
        case .appFocus(let centered) = center[0] else {
    Issue.record("Expected imported App Focus steps")
    return
  }

  #expect(command.bundleIdentifier == "com.apple.TextEdit")
  #expect(command.tiling == nil)
  #expect(command.hideOtherApps == false)
  #expect(command.meta.variableName == "focusedApp")
  #expect(centered.tiling == .center)
  #expect(workflows[0].commands[0].legacyPayload?.source.contains(#""bundleIdentifer""#) == true)
  file.configurations[0].groups[0].workflows[0].keyboardActivation = .init(keyCode: 12, modifiers: [.control])
  file.configurations[0].groups[0].workflows[0].applicationActivationBundleID = "com.example.fixture"
  #expect(file.activationReview().runnableWorkflows.map(\.id) == ["focus-textedit", "center-textedit"])
  #expect(file.keyboardActivations().isEmpty)
  #expect(file.applicationActivation() == nil)
}

@Test(arguments: [
  ("bundleIdentifer", "*.*.future"),
  ("tiling", "futureLayout"),
])
func legacyAppFocusDefersUnimplementedVariants(key: String, value: String) throws {
  let source = try String(contentsOf: fixture, encoding: .utf8)
  let replacements = switch key {
  case "tiling": (#""tiling": "center""#, #""tiling": "\#(value)""#)
  default: (#""bundleIdentifer": "com.apple.TextEdit""#, #""bundleIdentifer": "\#(value)""#)
  }
  let document = try ConfigurationReader.parse(Data(source.replacingOccurrences(of: replacements.0, with: replacements.1).utf8))
  let workflow = document.configurations[0].groups[0].workflows[1]
  guard case .unsupported = workflow.commands[0].content, case .unsupported = workflow.executionSupport else {
    Issue.record("Unsupported App Focus effects must not be silently discarded")
    return
  }
}

@Test func legacyAppFocusPreservesHideOtherApps() throws {
  let source = try String(contentsOf: fixture, encoding: .utf8)
    .replacingOccurrences(of: #""hideOtherApps": false"#, with: #""hideOtherApps": true"#)
  let document = try ConfigurationReader.parse(Data(source.utf8))
  let workflow = document.configurations[0].groups[0].workflows[0]
  guard case .steps(let steps) = workflow.executionSupport, steps.count == 1,
        case .appFocus(let command) = steps[0] else {
    Issue.record("Expected an executable App Focus step")
    return
  }

  #expect(command.hideOtherApps == true)
}

@Test(arguments: [
  "arrangeLeftRight", "arrangeRightLeft", "arrangeTopBottom", "arrangeBottomTop",
  "arrangeLeftQuarters", "arrangeRightQuarters", "arrangeTopQuarters", "arrangeBottomQuarters",
  "arrangeQuarters", "arrangeDynamicQuarters",
])
func legacyAppFocusImportsItsMultiWindowLayouts(tiling: String) throws {
  let source = try String(contentsOf: fixture, encoding: .utf8)
    .replacingOccurrences(of: #""tiling": "center""#, with: #""tiling": "\#(tiling)""#)
  let document = try ConfigurationReader.parse(Data(source.utf8))
  let workflow = document.configurations[0].groups[0].workflows[1]
  guard case .steps(let steps) = workflow.executionSupport, steps.count == 1,
        case .appFocus(let command) = steps[0] else {
    Issue.record("Expected a runnable App Focus layout")
    return
  }

  #expect(command.tiling?.rawValue == tiling)
}

@Test(arguments: [("*.*.current", Optional(false)), ("*.*.current", nil), ("*.*.previous", nil)])
func legacyRelativeAppFocusPreservesTheTargetAndReopenOption(bundleID: String, createNewWindow: Bool?) throws {
  var source = try String(contentsOf: fixture, encoding: .utf8)
  source = source.replacingOccurrences(of: "com.apple.TextEdit", with: bundleID)
  if let createNewWindow {
    source = source.replacingOccurrences(
      of: #""hideOtherApps": false"#, with: #""hideOtherApps": false, "createNewWindow": \#(createNewWindow)"#,
    )
  }
  let document = try ConfigurationReader.parse(Data(source.utf8))
  let workflow = document.configurations[0].groups[0].workflows[0]
  guard case .steps(let steps) = workflow.executionSupport, steps.count == 1,
        case .appFocus(let command) = steps[0] else {
    Issue.record("Expected a manual relative App Focus step")
    return
  }

  #expect(command.bundleIdentifier == bundleID)
  #expect(command.createNewWindow == createNewWindow)
  switch command.target {
  case .current: #expect(bundleID == "*.*.current")
  case .previous: #expect(bundleID == "*.*.previous")
  case .application: Issue.record("Expected a relative target")
  }
}
