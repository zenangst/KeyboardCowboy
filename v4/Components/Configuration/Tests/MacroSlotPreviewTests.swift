@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@MainActor @Test func `macro preview distinguishes native Fn aliases from physical chains and wildcard reservations`(
) throws {
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let code = try UInt16(#require(layout.triggerKeyCode(for: "q", matchDisplayValue: true)))
  let group = aliasGroup(code)
  let file = ConfigurationFile(configurations: [.init(id: "c", name: "", groups: [group])])
  func hits(_ modifiers: [ConfigurationFile.MacroSlotModifier], app: String = "example.app") throws -> [String] {
    let result = try #require(file.previewMacroSlot(
      key: "q",
      modifiers: modifiers,
      bundleIdentifier: app,
      layout: layout,
    ))
    #expect(result.unresolvedIDs == ["invalid"])
    return result.claims.map { "\($0.workflowID):\($0.kind.rawValue)" }
  }
  #expect(try hits([.rightOption]) == ["mode:shortcut", "chain:prefix", "wildcard:prefix", "wildcard:wildcard"])
  #expect(try hits([.leftOption]) == ["mode:shortcut", "chain:prefix", "wildcard:wildcard"])
  #expect(try hits([.leftOption, .function]) == ["mode:shortcut", "wildcard:wildcard"])
  #expect(try hits([]) == ["chain:continuation", "wildcard:wildcard"])
  #expect(try hits([], app: "example.other") == ["wildcard:wildcard"])
}

private func aliasGroup(_ code: UInt16) -> ConfigurationDocument.Group {
  ConfigurationDocument.Group(id: "g", name: "", symbol: "", color: "", isEnabled: true, workflows: [
    .init(
      id: "mode",
      name: "",
      isEnabled: true,
      commands: [],
      keyboardModeActivation: .init(keyCode: code, modifiers: [.option], modeID: "mode"),
    ),
    .init(
      id: "chain",
      name: "",
      isEnabled: true,
      commands: [],
      keyboardSequenceActivation: .init(
        chords: [.init(keyCode: code, modifiers: [.option]), .init(keyCode: code, modifiers: [])],
        bundleIdentifier: "example.app",
      ),
    ),
    .init(
      id: "wildcard",
      name: "",
      isEnabled: true,
      commands: [],
      keyboardShortcuts: LegacyJSON(#"[{"key":"q","modifiers":["r~"]},{"key":"any"}]"#),
    ),
    .init(
      id: "invalid",
      name: "",
      isEnabled: true,
      commands: [],
      trigger: LegacyJSON(#"{"keyboardShortcuts":[{"key":"q","key":"a"}]}"#),
    ),
  ])
}

@MainActor @Test func `macro slot preview keeps physical sides scopes and inactive reservations separate`() throws {
  let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
  let code = try UInt16(#require(layout.triggerKeyCode(for: "q", matchDisplayValue: true)))
  let file = physicalReservations(code)
  let before = try file.encoded()
  func claims(_ modifier: ConfigurationFile.MacroSlotModifier, _ bundle: String) throws -> [String] {
    let preview = try #require(file.previewMacroSlot(
      key: "q",
      modifiers: [modifier],
      bundleIdentifier: bundle,
      layout: layout,
    ))
    #expect(preview.keyCode == code && preview.unresolvedIDs == ["unknown"])
    return preview.claims.map { "\($0.workflowID):\($0.kind.rawValue)" }
  }
  #expect(try claims(.leftCommand, "example.one") == ["native:shortcut", "left:shortcut", "chain:continuation"])
  #expect(try claims(.rightCommand, "example.one") == [
    "native:shortcut",
    "workspace:workspace",
    "right:shortcut",
    "chain:prefix",
    "mode:shortcut",
  ])
  #expect(try claims(.rightCommand, "example.two") == [
    "workspace:workspace",
    "right:shortcut",
    "chain:prefix",
    "except:shortcut",
  ])
  #expect(try claims(.rightOption, "example.one").isEmpty)
  #expect(file.previewMacroSlot(key: "any", modifiers: [], bundleIdentifier: "example.one", layout: layout) == nil)
  #expect(file.previewMacroSlot(key: "q", modifiers: [], bundleIdentifier: "*", layout: layout) == nil)
  #expect(try file.encoded() == before)
}

private func physicalReservations(_ code: UInt16) -> ConfigurationFile {
  typealias Row = ConfigurationDocument.Workflow
  func row(_ id: String, _ modifiers: String, suffix: String = "") -> Row {
    .init(id: id, name: id, isEnabled: true, commands: [], trigger: LegacyJSON(
      #"{"keyboardShortcuts":{"shortcuts":[{"key":"q","modifiers":[\#(modifiers)]}\#(suffix)]}}"#,
    ))
  }
  var disabled = row("off", #""r@""#)
  disabled.isEnabled = false
  var workspace = row("workspace", "")
  workspace.commands = [.init(
    id: "first",
    name: "",
    isEnabled: false,
    kind: "bundledCommand",
    content: .unsupported,
    legacyPayload: LegacyJSON(#"{"bundledCommand":{"kind":{"workspace":{"command":{"appToggleModifiers":["r@"]}}}}}"#),
  )]
  let native = Row(
    id: "native",
    name: "",
    isEnabled: true,
    commands: [],
    keyboardActivation: .init(keyCode: code, modifiers: [.command], bundleIdentifier: "example.one"),
  )
  let global = ConfigurationDocument.Group(id: "g", name: "", symbol: "", color: "", isEnabled: true, workflows: [
    native, disabled, workspace, row("left", #""@""#), row("right", #""r@""#),
    row("chain", #""r@""#, suffix: #",{"key":"q","modifiers":["@"]}"#),
    row("unknown", #""bad""#),
  ])
  let scoped = ConfigurationDocument.Group(
    id: "s",
    name: "",
    symbol: "",
    color: "",
    isEnabled: true,
    workflows: [row("mode", #""r@""#)],
    rule: LegacyJSON(#"{"allowedBundleIdentifiers":["example.one"]}"#),
    userModes: LegacyJSON(#"[{"id":"work","name":"Work","isEnabled":false}]"#),
  )
  let excluded = ConfigurationDocument.Group(
    id: "e",
    name: "",
    symbol: "",
    color: "",
    isEnabled: true,
    workflows: [row("except", #""r@""#)],
    rule: LegacyJSON(#"{"disallowedBundleIdentifiers":["example.one"]}"#),
  )
  return ConfigurationFile(configurations: [.init(id: "c", name: "", groups: [global, scoped, excluded])])
}
