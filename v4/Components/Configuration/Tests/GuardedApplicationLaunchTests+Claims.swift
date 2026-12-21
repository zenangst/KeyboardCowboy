import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@MainActor @Test(arguments: [
  "global",
  "otherApp",
  "otherMode",
  "later",
  "earlier",
  "otherPrefix",
  "disabled",
  "noLayout",
])
func `workspace preview preserves physical sides scope mode and exact write order`(_ scenario: String) throws {
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let config = workspaceConfig(scenario)
  var warnings = [String]()
  config
    .reviewLegacyKeyboardClaims(layout: scenario == "noLayout" ? nil : layout, registrations: { _ in
      []
    }, report: { _, workflow, reason in
      if workflow != nil { warnings.append(reason) }
    })
  if ["disabled", "noLayout"].contains(scenario) {
    #expect(warnings.isEmpty)
    return
  }
  #expect(warnings.count == (scenario == "later" ? 1 : 2))
  #expect(warnings.allSatisfy { $0.contains("a → Fn + ") && $0.contains("example.app") && $0.contains("Work (work)") })
  #expect(warnings.contains { $0.contains("Right Command + p") && !$0.contains("Peer") })
  #expect(warnings.contains { $0.contains("Left Command + p") && $0.contains("Peer › Saved") } == ["global", "earlier"]
    .contains(scenario))
}

private func workspaceConfig(_ scenario: String) -> ConfigurationDocument.Configuration {
  let mode = LegacyJSON(#"[{"id":"work","name":"Work","isEnabled":false}]"#)
  let rule = LegacyJSON(#"{"allowedBundleIdentifiers":["example.app"]}"#)
  let trigger = LegacyJSON(#"{"keyboardShortcuts":{"shortcuts":[{"key":"a"},{"key":"p","modifiers":["fn"]}]}}"#)
  var source = ConfigurationDocument.Group(
    id: "source",
    name: "Source",
    symbol: "",
    color: "",
    isEnabled: true,
    workflows: [.init(
      id: "toggle",
      name: "Toggle",
      isEnabled: scenario != "disabled",
      commands: [workspace("first", #""@","r@""#), workspace("second", #""~""#)],
      trigger: trigger,
    )],
    rule: rule,
  )
  source.userModes = mode
  let prefix = scenario == "otherPrefix" ? "b" : "a"
  let saved =
    LegacyJSON(#"{"keyboardShortcuts":{"shortcuts":[{"key":"\#(prefix)"},{"key":"p","modifiers":["fn","@"]}]}}"#)
  var peer = ConfigurationDocument.Group(
    id: "peer",
    name: "Peer",
    symbol: "",
    color: "",
    isEnabled: true,
    workflows: [.init(
      id: "saved",
      name: "Saved",
      isEnabled: true,
      commands: [],
      trigger: saved,
    )],
    rule: rule,
  )
  peer.userModes = mode
  if scenario == "global" { peer.rule = nil; peer.userModes = nil }
  if scenario == "otherApp" { peer.rule = LegacyJSON(#"{"allowedBundleIdentifiers":["example.other"]}"#) }
  if scenario == "otherMode" { peer.userModes = LegacyJSON(#"[{"id":"other","name":"Work","isEnabled":false}]"#) }
  return ConfigurationDocument.Configuration(
    id: "config",
    name: "Fixture",
    groups: scenario == "earlier" ? [peer, source] : [source, peer],
  )
}

private func workspace(_ id: String, _ modifiers: String) -> ConfigurationDocument.CommandRow {
  .init(
    id: id,
    name: id,
    isEnabled: false,
    kind: "bundledCommand",
    content: .unsupported,
    legacyPayload: LegacyJSON(
      #"{"bundledCommand":{"kind":{"workspace":{"command":{"appToggleModifiers":[\#(modifiers)]}}}}}"#,
    ),
  )
}

@MainActor @Test(arguments: [
  "same",
  "disabled",
  "differentScope",
  "broader",
  "mode",
  "right",
  "partial",
  "noLayout",
  "unresolved",
])
func `keyboard import preview compares complete physical claims and preserves missing scopes`(
  _ scenario: String,
) throws {
  let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
  let first = LegacyJSON(#"{"keyboardShortcuts":{"shortcuts":[{"key":"p","modifiers":["@"]}]}}"#)
  let second = switch scenario {
  case "right": LegacyJSON(#"{"keyboardShortcuts":{"shortcuts":[{"key":"p","modifiers":["r@"]}]}}"#)
  case "partial": LegacyJSON(#"{"keyboardShortcuts":{"shortcuts":[{"key":"p","modifiers":["@"]},{"key":"any"}]}}"#)
  case "unresolved": LegacyJSON(
      #"{"keyboardShortcuts":{"shortcuts":[{"key":"p","modifiers":["@"]},{"key":"unknown fixture key"}]}}"#,
    )
  default: first
  }
  let earlier = claimGroup(
    scenario,
    "first",
    first,
    scenario == "broader" ? #""example.app""# : #""example.app","example.missing""#,
  )
  var later = claimGroup(scenario,
                         "last",
                         second,
                         scenario == "differentScope" ? #""example.app""# : #""example.missing","example.app""#)
  if scenario == "mode" { later.userModes = LegacyJSON(#"["mode"]"#) }
  let config = ConfigurationDocument.Configuration(id: "config", name: "Fixture", groups: [earlier, later])
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  let before = try encoder.encode(config)
  var warnings = [String](), conflicts = [String]()
  config.reviewLegacyKeyboardClaims(layout: scenario == "noLayout" ? nil : layout, registrations: { id in
    guard id == "example.app" else { return [] }

    let url = URL(filePath: "/Applications/Fixture.app", directoryHint: .isDirectory)
    return [.init(
      url: url,
      info: ["CFBundleIdentifier": id],
      executable: url.appendingPathComponent("Contents/MacOS/Fixture"),
    )]
  }, report: { group, workflow, reason in
    if let workflow {
      #expect(reason.contains(scenario == "unresolved" ? "unknown fixture key" : "last › last"))
      conflicts.append(workflow.id)
    } else {
      #expect(reason.contains("1 of 2") && reason.contains("example.missing"))
      warnings.append(group.id)
    }
  })
  #expect(conflicts == (scenario == "unresolved" ? ["last"] : ["same", "broader"].contains(scenario) ? ["first"] : []))
  #expect(warnings ==
    (scenario == "broader" ? ["last"] : ["disabled", "differentScope"].contains(scenario) ? ["first"] : [
      "last",
      "first",
    ]))
  #expect(try encoder.encode(config) == before)
}

private func claimGroup(
  _ scenario: String, _ id: String, _ trigger: LegacyJSON, _ ids: String,
) -> ConfigurationDocument.Group {
  .init(
    id: id,
    name: id,
    symbol: "",
    color: "",
    isEnabled: true,
    workflows: [.init(
      id: id,
      name: id,
      isEnabled: id != "last" || scenario != "disabled",
      commands: [],
      trigger: trigger,
    )],
    rule: LegacyJSON(#"{"allowedBundleIdentifiers":[\#(ids)]}"#),
  )
}
