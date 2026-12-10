import Carbon
import Configuration
import Foundation
import KeyCodeSystem
import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
struct OriginalRebindingTests {
  private let bundle = "org.example.Source"
  private let sourceFlags = CGEventFlags([.maskNonCoalesced, .maskSecondaryFn])
  private let targetFlags = CGEventFlags(rawValue: 0x0010_0108)

  /// The same event instance crosses both stages. A forwarded replacement must never reach the ordinary workflow queue.
  @MainActor
  private struct Input {
    var rebind = KeyboardActivation.OriginalRebinding()
    let router = MachPortSystem.EventRouter(syntheticSignature: KeyboardActivation.syntheticSignature)
    var ordinaryDowns = 0
    var repeats: [CGEvent] = []
    var modifier = SystemFunctionInput()

    mutating func edge(_ type: CGEventType, physical: UInt16, flags: CGEventFlags, bundle: String?, repeatKey: Bool = false,
                       secure: Bool = false, mayBegin: Bool = true, pid: Int64 = 0, transform: (CGEvent) -> Void = { _ in }) throws -> CGEvent?
    {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: physical, keyDown: type == .keyDown))
      event.flags = flags
      event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
      let result = router.route(event, type: type) { input in
        KeyboardActivation.route(input, remap: { raw in
          transform(raw.event)
          guard modifier.rule != nil else { return true }

          do { return try modifier.route(raw, eligible: true, emit: { _, _, _, _ in }) ?? true }
          catch { Issue.record(error); return false }
        }, afterRemap: { input in
          switch rebind.receive(input, bundle: bundle, secure: secure, mayBegin: mayBegin) {
          case let .dispatchRepeat(down):
            #expect(down !== event && down.type == .keyDown && down.getIntegerValueField(.keyboardEventAutorepeat) == 1)
            #expect(down.getIntegerValueField(.eventSourceUserData) == KeyboardActivation.syntheticSignature)
            repeats.append(down)
            return false
          case .forward:
            if modifier.rule != nil, input.type == .keyDown {
              do { return try modifier.finishMatch(input, forwards: true, emit: { _, _, _, _ in }) }
              catch { Issue.record(error); return false }
            }
            return true
          case .suppress: return false
          case .unhandled: return nil
          }
        }, match: { _ in ordinaryDowns += 1 }) ? .passThrough : .suppress
      }
      #expect(result == nil || result === event)
      return result
    }
  }

  @Test(arguments: [false, true])
  func `physical Tab decorates the shared event before replacement lookup`(releaseTabFirst: Bool) async throws {
    let draft = try await fixture()
    let file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = try file.approvedImportedKeyboardRoutes(layout: .current())
    let source = try #require(routes["w"]?.keys.first?.code)
    let destination = try #require(routes["w"]?.replacement?.code)
    let physical = UInt16(kVK_ANSI_E)
    var input = Input()
    input.rebind.replace(with: routes)
    input.modifier.rule = .init()
    input.modifier.rule?.functionTranslations[String(physical)] = source
    #expect(try input.edge(.keyDown, physical: UInt16(kVK_Tab), flags: .maskNonCoalesced, bundle: bundle) == nil)
    let down = try input.edge(.keyDown, physical: physical, flags: .maskNonCoalesced, bundle: bundle)
    #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(destination) && down?.flags == targetFlags)
    if releaseTabFirst { _ = try input.edge(.keyUp, physical: UInt16(kVK_Tab), flags: [], bundle: bundle) }
    for repeating in [true, false] {
      #expect(try input.edge(.keyDown, physical: physical, flags: [], bundle: bundle, repeatKey: repeating) == nil)
    }
    let up = try input.edge(.keyUp, physical: physical, flags: [], bundle: bundle)
    #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(destination) && up?.flags == targetFlags)
    if !releaseTabFirst { _ = try input.edge(.keyUp, physical: UInt16(kVK_Tab), flags: [], bundle: bundle) }
    #expect(input.ordinaryDowns == 0 && !input.modifier.awaitsRelease && !input.rebind.isDraining)
    let other = "org.example.Other"
    let letter = UInt16(kVK_ANSI_B)
    #expect(try input.edge(.keyDown, physical: UInt16(kVK_Tab), flags: .maskNonCoalesced, bundle: other) == nil)
    for type in [CGEventType.keyDown, .keyUp] {
      let edge = try input.edge(type, physical: letter, flags: .maskNonCoalesced, bundle: other)
      #expect(edge?.getIntegerValueField(.keyboardEventKeycode) == Int64(letter) && edge?.flags == sourceFlags)
    }
    _ = try input.edge(.keyUp, physical: UInt16(kVK_Tab), flags: [], bundle: other)
    #expect(input.ordinaryDowns == 1 && !input.modifier.awaitsRelease && !input.rebind.isDraining)
  }

  @Test func `interrupted composed pair releases the actual replacement rather than its intermediate code`() async throws {
    let draft = try await fixture()
    let file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = try file.approvedImportedKeyboardRoutes(layout: .current())
    let route = try #require(routes["w"])
    let source = try #require(route.keys.first?.code)
    let final = try #require(route.replacement)
    var input = Input()
    input.rebind.replace(with: routes)
    input.modifier.rule = .init()
    _ = try input.edge(.keyDown, physical: UInt16(kVK_Tab), flags: .maskNonCoalesced, bundle: bundle)
    _ = try input.edge(.keyDown, physical: source, flags: .maskNonCoalesced, bundle: bundle)
    var releases: [UInt16] = []
    try input.modifier.cancel { _, _, _, _ in }
    try input.modifier.releasePairs { code, type, flags, _ in
      releases.append(code)
      #expect(type == .keyUp && flags.rawValue == final.flags)
    }
    input.rebind.lostStream()
    #expect(releases == [final.code])
    #expect(try input.edge(.keyUp, physical: source, flags: [], bundle: bundle) == nil)
    #expect(try input.edge(.keyUp, physical: UInt16(kVK_Tab), flags: [], bundle: bundle) == nil)
    #expect(!input.modifier.awaitsRelease && !input.rebind.isDraining)
  }

  @Test(arguments: ["", #""allowRepeat":true,"#])
  func `only owned physical repeats dispatch and the final up survives cancellation`(repeatField: String) async throws {
    let draft = try await fixture(repeatField: repeatField)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    #expect(draft.document.file?.approvedImportedKeyboardRoutes(layout: layout).isEmpty == true)
    let approved = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = approved.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["w"])
    let physical = UInt16(kVK_ANSI_E), logical = try #require(route.keys.first?.code)
    let target = try #require(route.replacement)
    var input = Input()
    input.modifier.rule = .init()
    input.modifier.rule?.functionTranslations[String(physical)] = logical
    for interruption in ["focus", "reload", "duplicate", "modifier"] {
      input.rebind.replace(with: routes)
      input.repeats.removeAll()
      _ = try input.edge(.keyDown, physical: UInt16(kVK_Tab), flags: .maskNonCoalesced, bundle: bundle)
      let down = try input.edge(.keyDown, physical: physical, flags: .maskNonCoalesced, bundle: bundle)
      #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(target.code))
      for _ in 0 ..< 3 {
        #expect(try input.edge(.keyDown, physical: physical, flags: [], bundle: bundle, repeatKey: true) == nil)
      }
      switch interruption {
      case "reload": input.rebind.replace(with: [:])
      case "duplicate": _ = try input.edge(.keyDown, physical: physical, flags: [], bundle: bundle)
      case "modifier": _ = try input.edge(.flagsChanged, physical: UInt16(kVK_Shift), flags: .maskShift, bundle: bundle)
      default: _ = try input.edge(.keyDown, physical: physical, flags: [], bundle: "other", repeatKey: true)
      }
      #expect(try input.edge(.keyDown, physical: physical, flags: [], bundle: bundle, repeatKey: true) == nil)
      let up = try input.edge(.keyUp, physical: physical, flags: [], bundle: "other")
      #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(target.code) && up?.flags == targetFlags)
      _ = try input.edge(.keyUp, physical: UInt16(kVK_Tab), flags: [], bundle: bundle)
      #expect(input.repeats.count == 3 && input.ordinaryDowns == 0 && !input.rebind.isDraining)
    }
  }

  @Test func `a scoped prefix reserves its app even when the prefix cannot migrate`() async throws {
    let prefix = #",{"id":"g2","name":"Shared leader","rule":{"allowedBundleIdentifiers":["org.example.Excluded","org.example.Leader"]},"workflows":[{"id":"leader","name":"Hold","trigger":{"keyboardShortcuts":{"holdDuration":0.08,"shortcuts":[{"key":"g","modifiers":["fn"]},{"key":"x"}]}}}]}"#
    let draft = try await fixture(competingGroup: prefix, rule: #"{"disallowedBundleIdentifiers":["org.example.Excluded"]}"#)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    var file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let w = try #require(routes["w"])
    #expect(w.excludedBundleIdentifiers == ["org.example.Excluded", "org.example.Leader"] && routes.count == 1)
    let code = try #require(w.keys.first?.code), target = try #require(w.replacement?.code)
    var input = Input()
    input.rebind.replace(with: routes)
    for app in [nil, "org.example.Excluded", "org.example.Leader", "unlisted"] {
      let eligible = app == "unlisted"
      let down = try input.edge(.keyDown, physical: code, flags: sourceFlags, bundle: app)
      #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(eligible ? target : code))
      #expect(input.rebind.isDraining == eligible)
      _ = try input.edge(.keyUp, physical: code, flags: [], bundle: app)
    }
    let pending = try input.edge(.keyDown, physical: code, flags: sourceFlags, bundle: "unlisted", mayBegin: false)
    #expect(pending?.getIntegerValueField(.keyboardEventKeycode) == Int64(code) && !input.rebind.isDraining)
    file.configurations[0].groups.removeLast()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  }

  @Test func `fixed page output follows the last exact scoped row and releases in the original pair`() async throws {
    let preceding = #"{"id":"older","name":"Older","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"g","modifiers":["fn"]}]}}},"#
    let draft = try await fixture(output: #"{"key":"⇞"}"#, preceding: preceding,
                                  rule: #"{"allowedBundleIdentifiers":["org.example.Source","org.example.Second"]}"#)
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let pending = try #require(draft.document.file)
    #expect(pending.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    var file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["w"])
    let source = try #require(route.keys.first?.code)
    #expect(routes.count == 1 && route.allowedBundles == ["org.example.Second", bundle])
    var input = Input()
    input.rebind.replace(with: routes)
    for app in [bundle, "org.example.Second", "org.example.Unlisted"] {
      let code = app == "org.example.Unlisted" ? source : UInt16(kVK_PageUp)
      let down = try input.edge(.keyDown, physical: source, flags: sourceFlags, bundle: app)
      #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(code))
      let up = try input.edge(.keyUp, physical: source, flags: [], bundle: "elsewhere")
      #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(code))
    }
    file.configurations[0].groups[0].workflows.reverse()
    #expect(file.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
  }

  @Test func `global continuation vetoes an exact scoped fixed output`() async throws {
    let group = #",{"id":"other","name":"Global","workflows":[{"id":"sequence","name":"Sequence","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"a"},{"key":"g","modifiers":["fn"]}]}}}]}"#
    let draft = try await fixture(competingGroup: group, output: #"{"key":"⇞"}"#)
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
  }

  private func fixture(competingGroup: String = "", repeatField: String = #""allowRepeat":false,"#,
                       output: String = #"{"key":"d","modifiers":["@"]}"#, preceding: String = "",
                       rule: String = #"{"allowedBundleIdentifiers":["org.example.Source"]}"#) async throws -> ConfigurationWriter.LegacyImport
  {
    let trigger = #"{"keyboardShortcuts":{\#(repeatField)"shortcuts":[{"key":"g","modifiers":["fn"]}]}}"#
    let command = #"{"keyboardCommand":{"kind":{"key":{"command":{"iterations":1,"keyboardShortcuts":[\#(output)]}}},"meta":{"id":"step","enabled":true,"name":"Replace"}}}"#
    let source = #"[{"id":"c","name":"Config","groups":[{"id":"g","name":"Scoped","rule":\#(rule),"workflows":[\#(preceding){"id":"w","name":"Replace","trigger":\#(trigger),"commands":[\#(command)]}]}\#(competingGroup)]}]"#
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await ConfigurationWriter.prepareLegacyImport(from: url)
  }

  @Test func `transformed physical events are rewritten once and drain across focus and reload`() async throws {
    let draft = try await fixture()
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    let pending = try #require(draft.document.file)
    #expect(pending.approvedImportedKeyboardRoutes(layout: layout).isEmpty && draft.requiresSeparateActivationReview)
    let file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
    let routes = file.approvedImportedKeyboardRoutes(layout: layout)
    let route = try #require(routes["w"])
    let source = try #require(route.keys.first?.code), destination = try #require(route.replacement?.code)
    var input = Input()
    input.rebind.replace(with: routes)
    let physical = UInt16(kVK_ANSI_B)
    func decorate(_ event: CGEvent) {
      event.setIntegerValueField(.keyboardEventKeycode, value: Int64(source))
      event.flags = sourceFlags
    }
    let down = try input.edge(.keyDown, physical: physical, flags: .maskNonCoalesced, bundle: bundle, transform: decorate)
    #expect(down?.getIntegerValueField(.keyboardEventKeycode) == Int64(destination) && down?.flags == targetFlags)
    #expect(input.ordinaryDowns == 0)
    input.rebind.replace(with: [:])
    #expect(try input.edge(.keyDown, physical: physical, flags: [], bundle: "org.example.Other", repeatKey: true) == nil)
    let orphan = try input.edge(.keyUp, physical: source, flags: [], bundle: bundle)
    #expect(orphan?.getIntegerValueField(.keyboardEventKeycode) == Int64(source))
    let up = try input.edge(.keyUp, physical: physical, flags: [], bundle: "org.example.Other")
    #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(destination) && up?.flags == targetFlags)
    #expect(!input.rebind.isDraining && KeyboardActivation.importedSession(file: file, layout: layout) == nil)
    input.rebind.replace(with: routes)
    for (scope, secure, eligible, pid) in [(bundle, true, true, 0), (bundle, false, false, 0), (bundle, false, true, 99),
                                           ("org.example.Other", false, true, 0)]
    {
      let miss = try input.edge(.keyDown, physical: source, flags: sourceFlags, bundle: scope, secure: secure, mayBegin: eligible, pid: Int64(pid))
      #expect(miss?.getIntegerValueField(.keyboardEventKeycode) == Int64(source) && !input.rebind.isDraining)
      #expect(try input.edge(.keyDown, physical: source, flags: [], bundle: scope, repeatKey: true) != nil)
    }
    for secure in [false, true] {
      _ = try input.edge(.keyDown, physical: source, flags: sourceFlags, bundle: bundle)
      if !secure { input.rebind.lostStream() }
      let up = try input.edge(.keyUp, physical: source, flags: [], bundle: bundle, secure: secure)
      #expect(up?.getIntegerValueField(.keyboardEventKeycode) == Int64(source) && !input.rebind.isDraining)
    }
    _ = try input.edge(.keyDown, physical: source, flags: .maskNonCoalesced, bundle: bundle)
    #expect(!input.rebind.isDraining)
  }

  @Test(arguments: [
    #""rule":{"allowedBundleIdentifiers":["org.example.Source","org.example.Other"]}"#,
    #""rule":{"disallowedBundleIdentifiers":["org.example.Source"]}"#,
    #""rule":{"allowedBundleIdentifiers":["org.example.Source"],"disallowedBundleIdentifiers":["org.example.Other"]}"#,
    #""userModes":[{"id":"m","name":"Mode","isEnabled":false}]"#,
  ])
  func `an overlapping unsupported claim blocks rather than changing scope`(constraint: String) async throws {
    let group = #",{"id":"g2","name":"Other",\#(constraint),"workflows":[{"id":"other","name":"Partial","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"G","modifiers":["fn"]},{"key":"a"}]}}}]}"#
    let draft = try await fixture(competingGroup: group)
    #expect(draft.document.file?.hasImportedKeyboardRoutes == false)
  }

  @Test(arguments: [
    #"{"key":"G","modifiers":["fn"]},{"key":"a"}"#,
    #"{"key":"a"},{"key":"G","modifiers":["fn"]}"#,
  ])
  func `a sequence in one named app blocks the multi-app replacement everywhere`(shortcuts: String) async throws {
    let group = #",{"id":"g2","name":"Other","rule":{"allowedBundleIdentifiers":["org.example.Other"]},"workflows":[{"id":"seq","name":"Sequence","trigger":{"keyboardShortcuts":{"shortcuts":[\#(shortcuts)]}}}]}"#
    let layout = try KeyCodeSystem.Layout.LegacyShortcutLookup.current()
    for competitor in ["", group] {
      let draft = try await fixture(competingGroup: competitor, rule: #"{"allowedBundleIdentifiers":["org.example.Source","org.example.Other"]}"#)
      let file = try #require(await ConfigurationWriter.prepareActivationApproval(in: draft.document).document.file)
      let route = file.approvedImportedKeyboardRoutes(layout: layout)["w"]
      #expect(route?.allowedBundles == (competitor.isEmpty ? ["org.example.Other", "org.example.Source"] : nil))
    }
  }
}
