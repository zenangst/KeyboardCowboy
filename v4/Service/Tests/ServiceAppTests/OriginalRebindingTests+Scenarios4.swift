import AppKit
import Carbon
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
extension OriginalRebindingTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_TIMED_REBINDING_BASELINE"] != nil))
  func `retained timed replacement matches fresh import and rewrites synthetic edges`() async throws {
    let env = ProcessInfo.processInfo.environment
    let retained = try #require(env["KC_TIMED_REBINDING_BASELINE"])
    let source = try #require(env["KC_TEST_V3_EXPORT"])
    let file = try #require(ConfigurationReader.load(from: URL(fileURLWithPath: retained)).file)
    let fresh = try #require(await ConfigurationWriter.prepareLegacyImport(from: URL(fileURLWithPath: source))
      .document
      .file)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let active = file.approvedImportedKeyboardRoutes(layout: layout)
    var candidate = file
    var gained: Set<String> = []
    for (g, group) in file.configurations[0].groups.enumerated() {
      let timed = group.workflows.indices.filter { w in
        let row = group.workflows[w]
        return row.importedKeyboardRoute == nil && row.trigger?.source.contains(#""holdDuration""#) == true
      }
      guard !timed.isEmpty else { continue }

      var review = file
      try review.importOriginalKeyboardTriggers(in: group.id, layout: layout)
      for w in timed {
        let row = review.configurations[0].groups[g].workflows[w]
        guard let marker = row.importedKeyboardRoute, marker.replacement != nil else { continue }

        let original = try #require(fresh.configurations
          .flatMap(\.groups)
          .flatMap(\.workflows)
          .first { $0.id == row.id })
        #expect(original.importedKeyboardRoute == marker && original.trigger?.source == row.trigger?.source)
        #expect(review.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
        candidate.configurations[0].groups[g].workflows[w] = row
        gained.insert(row.id)
      }
    }
    let routes = candidate.approvedImportedKeyboardRoutes(layout: layout)
    #expect(!gained.isEmpty && Set(routes.keys).subtracting(active.keys) == gained)
    #expect(active.allSatisfy { routes[$0.key] == $0.value })
    try verifyTimedRoutes(gained, routes: routes)
  }

  func verifyTimedRoutes(
    _ gained: Set<String>,
    routes: [String: ConfigurationFile.ImportedKeyboardRoute],
  ) throws {
    for id in gained {
      let route = try #require(routes[id])
      let root = try #require(route.keys.first)
      let target = try #require(route.replacement)
      var input = Input()
      input.rebind.replace(with: routes)
      for type in [CGEventType.keyDown, .keyUp] {
        let edge = try input.edge(
          type,
          physical: root.code,
          flags: .init(rawValue: root.flags),
          bundle: route.bundleIdentifier ?? bundle,
        )
        #expect(edge?.getIntegerValueField(.keyboardEventKeycode) == Int64(target.code) && edge?.flags
          .rawValue == target.flags)
      }
    }
  }

  @Test func `workspace modifiers reserve their own side and concurrent replacements keep separate releases`(
  ) async throws {
    let workspace = #"""
    ,{"id":"space","name":"Workspace","workflows":[{"id":"space-key","name":"Toggle",\#
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["r~"]}]}},\#
    "commands":[{"bundledCommand":{"kind":{"workspace":{"command":{"id":"space","appToggleModifiers":["@"]}}},\#
    "meta":{"id":"ws","enabled":true,"name":""}}}]}]}
    """#
    let second = #"""
    {"id":"second","name":"Second","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"h"}]}},\#
    "commands":[{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[{"key":"b"}]}}},\#
    "meta":{"id":"second-step","enabled":true,"name":""}}}]},
    """#
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    for (modifier, allowed) in [("~", true), ("r~", false)] {
      let draft = try await fixture(
        competingGroup: workspace,
        repeatField: "",
        preceding: second,
        modifiers: #"["\#(modifier)","@"]"#,
      )
      let file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
      let routes = file.approvedImportedKeyboardRoutes(layout: layout)
      #expect((routes["w"] != nil) == allowed)
      guard allowed else { continue }

      let first = try #require(routes["w"]?.keys.first), second = try #require(routes["second"]?.keys.first)
      var input = Input()
      input.rebind.replace(with: routes)
      for (key, expected) in [(first, kVK_ANSI_D), (second, kVK_ANSI_B)] {
        let down = try input.edge(.keyDown, physical: key.code, flags: .init(rawValue: key.flags), bundle: bundle)
        #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(expected))
      }
      #expect(try input.edge(.keyDown, physical: second.code, flags: [], bundle: bundle, repeatKey: true) == nil)
      #expect(input.repeats.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [Int64(kVK_ANSI_B)])
      input.rebind.replace(with: [:])
      for (key, expected) in [(first, kVK_ANSI_D), (second, kVK_ANSI_B)] {
        let up = try input.edge(.keyUp, physical: key.code, flags: [], bundle: "other")
        #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(expected))
      }
      #expect(!input.rebind.isDraining)
    }
  }

  @Test func `workspace sequence reserves its generated modified terminal`() async throws {
    let group = #"""
    ,{"id":"space","name":"Workspace","workflows":[{"id":"seq","name":"Toggle",\#
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"x"},{"key":"g","modifiers":["r~"]}]}},\#
    "commands":[{"bundledCommand":{"kind":{"workspace":{"command":{"id":"space","appToggleModifiers":["@"]}}},\#
    "meta":{"id":"ws","enabled":true,"name":""}}}]}]}
    """#
    let draft = try await fixture(competingGroup: group, modifiers: #"["r~","@"]"#)
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
  }

  @Test func `last global replacement excludes the app owning a sequence prefix`() async throws {
    let older = #"""
    {"id":"old","name":"Older","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["fn"]}]}}},
    """#
    let scoped = #"""
    ,{"id":"app","name":"Scoped","rule":{"allowedBundleIdentifiers":["org.example.Other"]},"workflows":[{"id":"seq",\#
    "name":"Sequence","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["fn"]},{"key":"a"}]}}}]}
    """#
    let draft = try await fixture(competingGroup: scoped, preceding: older, rule: nil)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"]?
      .excludedBundleIdentifiers == ["org.example.Other"])
    file.configurations[0].groups[0].workflows.reverse()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
  }

  @Test func `scoped keypad rewrite uses the last exact row and preserves the original release`() async throws {
    let chord = ##"{"key":"#2","modifiers":["r^"]}"##
    let older = #"{"id":"old","name":"Older","trigger":{"keyboardShortcuts":{"shortcuts":[\#(chord)]}}},"#
    let apps = #"{"allowedBundleIdentifiers":["org.example.Source","org.example.Second"]}"#
    let draft = try await fixture(
      repeatField: "",
      preceding: older,
      rule: apps,
      modifiers: #"["r^"]"#,
      key: "#2",
      commandMeta: #""delay":75,"#,
    )
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["w"]), key = try #require(route.keys.first)
    #expect(key.code == kVK_ANSI_Keypad2 && route.allowedBundles == ["org.example.Second", bundle])
    var input = Input()
    input.rebind.replace(with: routes)
    let flags = CGEventFlags(rawValue: key.flags)
    for (app, observed) in [(bundle, flags.subtracting(.maskNumericPad)), ("other", flags)] {
      let miss = try input.edge(.keyDown, physical: key.code, flags: observed, bundle: app)
      #expect(miss?.getIntegerValueField(.keyboardEventKeycode) == Int64(key.code) && !input.rebind.isDraining)
      _ = try input.edge(.keyUp, physical: key.code, flags: [], bundle: app)
    }
    let down = try input.edge(.keyDown, physical: key.code, flags: flags, bundle: bundle)
    #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_D) && down?.flags == targetFlags)
    #expect(try input.edge(.keyDown, physical: key.code, flags: flags, bundle: bundle, repeatKey: true) == nil)
    #expect(input.repeats.map(\.flags) == [targetFlags])
    let up = try input.edge(.keyUp, physical: key.code, flags: [], bundle: "elsewhere")
    #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_D) && !input.rebind.isDraining)
    file.configurations[0].groups[0].workflows.reverse()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout)["w"] == nil)
    let continuation = #"""
    ,{"id":"other","name":"Sequence","workflows":[{"id":"seq","name":"Other",\#
    "trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"x"},\#(chord)]}}}]}
    """#
    let blocked = try await fixture(competingGroup: continuation, modifiers: #"["r^"]"#, key: "#2")
    #expect(blocked.document.file?.hasImportedKeyboardRoutes == false)
  }

  @Test func `keypad Enter matches v3 function fallbacks only inside the approved app`() async throws {
    let draft = try await fixture(modifiers: #"["r^"]"#, key: "⌅")
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let key = try #require(routes["w"]?.keys.first)
    let canonical = CGEventFlags(rawValue: key.flags)
    let noFn = canonical.subtracting(.maskSecondaryFn)
    let extra = CGEventFlags(rawValue: 1 << 25)
    var input = Input()
    input.rebind.replace(with: routes)
    for (app, flags, wins) in [
      (bundle, noFn, true),
      (bundle, canonical.union(extra), true),
      (bundle, noFn.union(extra), false),
      (bundle, noFn.union(.maskShift), false),
      (
        "other",
        noFn,
        false,
      ),
    ] {
      let expected = wins ? Int64(kVK_ANSI_D) : Int64(key.code)
      let down = try input.edge(.keyDown, physical: key.code, flags: flags, bundle: app)
      #expect(down?.getIntegerValueField(.keyboardEventKeycode) == expected && input.rebind.isDraining == wins)
      let up = try input.edge(.keyUp, physical: key.code, flags: [], bundle: "other")
      #expect(up?.getIntegerValueField(.keyboardEventKeycode) == expected && !input.rebind.isDraining)
    }
  }
}
