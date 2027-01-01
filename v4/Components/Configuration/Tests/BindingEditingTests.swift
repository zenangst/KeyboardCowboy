@testable import Configuration
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Testing

@MainActor
struct BindingEditingTests {
  private let address = ConfigurationWriter.WorkflowAddress(configurationID: "c", groupID: "g", workflowID: "first")
  private let layout: KeyCodeSystem.Layout.ShortcutLookup

  init() throws {
    layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  }

  private func fixture(chain: Bool) async throws -> ConfigurationFile {
    func row(_ id: String, key: String) -> String {
      let keys = chain
        ? #"{"key":"Space","modifiers":["fn"]},{"key":"f"},{"key":"\#(key)","id":"leaf"}"#
        : #"{"key":"\#(key)","id":"leaf","modifiers":["r$","fn"]}"#
      return """
      {"id":"\(id)","name":"Folder","trigger":{"keyboardShortcuts":{"shortcuts":[\(keys)]}},
       "commands":[{"openCommand":{"path":"/","meta":{"id":"cmd-\(id)","name":"Folder","enabled":true}}}]}
      """
    }
    let source = """
    [{"id":"c","name":"Config","groups":[{"id":"g","name":"Group","rule":{"allowedBundleIdentifiers":["example.app"]},
      "workflows":[\(row("first", key: "a")),\(row("second", key: "b"))]}]}]
    """
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let file = try #require(try await ConfigurationWriter.prepareLegacyImport(from: url).document.file)
    var native = try file.withholdingIncompleteWorkflows(layout: layout)
    native.requiresActivationReview = false
    let proposals = native.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    for index in 0 ... 1 {
      let id = native.configurations[0].groups[0].workflows[index].id
      native.configurations[0].groups[0].workflows[index].importedKeyboardRoute = proposals[id]
    }
    try #require(native.approvedImportedKeyboardRoutes(layout: layout).count == 2)
    return native
  }

  @Test(arguments: [false, true])
  func `editing an unreviewed proposal never installs its route`(chain: Bool) async throws {
    var file = try await fixture(chain: chain)
    try file.editWorkflow(at: address) { $0.importedKeyboardRoute = nil }
    let owners = file.approvedImportedKeyboardRoutes(layout: layout)
    let row = try file.workflow(at: address)
    var chords = try #require(row.bindingChords(layout: layout))
    let leaf = chords.count - 1
    chords[leaf] = .init(keyCode: 2, modifiers: chords[leaf].modifiers)
    try file.setBindingChords(at: address, chords: chords, layout: layout)
    var saved = try #require(ConfigurationReader.parse(file.encoded()).file)
    #expect(saved.requiresActivationReview)
    let changed = try saved.workflow(at: address)
    #expect(changed.importedKeyboardRoute == nil && changed.keyboardActivation == nil)
    #expect(changed.keyboardSequenceActivation == nil)
    #expect(changed.keyboardBinding?.shortcuts.last?.id == "leaf")
    #expect(changed.bindingChords(layout: layout)?.last?.keyCode == 2)
    saved.requiresActivationReview = false
    #expect(saved.approvedImportedKeyboardRoutes(layout: layout) == owners)
    let proposals = saved.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    #expect(proposals[row.id]?.allowedBundles == ["example.app"])
    #expect(proposals[row.id]?.keys.last?.code == 2)
  }

  @Test(arguments: [false, true])
  func `clearing a typed shortcut preserves reservations`(reviewed: Bool) async throws {
    var file = try await fixture(chain: false)
    if !reviewed { try file.editWorkflow(at: address) { $0.importedKeyboardRoute = nil } }
    file.configurations[0].groups[0].shortcutReservations = [.init(
      id: "held", position: 0, isEnabled: true, trigger: nil,
      keyboardBinding: .init(shortcuts: [.init(key: "z", modifiers: [.rightOption])]), generatedModifiers: [],
    )]
    let owners = file.approvedImportedKeyboardRoutes(layout: layout)
    try file.clearBinding(at: address, layout: layout)
    var saved = try #require(ConfigurationReader.parse(file.encoded()).file)
    let row = try saved.workflow(at: address)
    #expect(saved.requiresActivationReview && !row.hasTrigger && row.importedKeyboardRoute == nil)
    #expect(row.commands.map(\.id) == ["cmd-first"])
    let reservation = try #require(saved.configurations[0].groups[0].shortcutReservations?.first)
    #expect(reservation.id == "held" && reservation.position == 0 && reservation.generatedModifiers == [])
    #expect(reservation.keyboardBinding?.shortcuts.first?.modifiers == [.rightOption])
    saved.requiresActivationReview = false
    #expect(saved.approvedImportedKeyboardRoutes(layout: layout) == owners.filter { $0.key != row.id })
  }

  @Test func `clearing a conflicting claim cannot expose a dormant reviewed peer`() async throws {
    var file = try await fixture(chain: false)
    let peer = file.configurations[0].groups[0].workflows[1]
    try file.editWorkflow(at: address) {
      $0.importedKeyboardRoute = nil
      $0.keyboardBinding = peer.keyboardBinding
    }
    try #require(file.approvedImportedKeyboardRoutes(layout: layout)[peer.id] == nil)
    let original = try file.encoded()
    #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
      try file.clearBinding(at: address, layout: layout)
    }
    #expect(try file.encoded() == original)
  }

  @Test func `clearing a protected typed shortcut does not preserve or require its manual review`() async throws {
    var file = try await fixture(chain: false)
    try file.editWorkflow(at: address) { $0.requiresTriggerForRun = true }
    let document = try ConfigurationReader.parse(file.encoded())
    let review = try await ConfigurationWriter.prepareManualInvocationOptIn(in: document, workflow: address)
    let current = try #require(review.document.file)
    #expect(try current.workflowForRun(address.workflowID).id == address.workflowID)
    let address = address
    let layout = layout
    let edited = try await ConfigurationWriter.prepareEdit(in: review.document) {
      try $0.clearBinding(at: address, layout: layout)
    }
    let cleared = try #require(edited.document.file)
    let row = try cleared.workflow(at: address)
    #expect(cleared.requiresActivationReview)
    #expect(!row.hasTrigger && row.requiresTriggerForRun == true && row.manualInvocationReviewDigest == nil)
  }

  @Test(arguments: [false, true])
  func `reviewed rekey persists only the selected path pending review`(chain: Bool) async throws {
    var file = try await fixture(chain: chain)
    let original = try file.workflow(at: address)
    var chords = try #require(original.editableBindingChords)
    let leaf = chords.count - 1
    try file.setBindingChords(at: address, chords: chords, layout: layout)
    #expect(!file.requiresActivationReview)
    chords[leaf] = .init(keyCode: 2, modifiers: chords[leaf].modifiers)
    try file.setBindingChords(at: address, chords: chords, layout: layout)
    var saved = try #require(ConfigurationReader.parse(file.encoded()).file)
    #expect(saved.requiresActivationReview)
    #expect(saved.approvedImportedKeyboardRoutes(layout: layout).isEmpty)
    let edited = try saved.workflow(at: address)
    #expect(edited.keyboardBinding?.shortcuts[leaf].id == "leaf")
    #expect(edited.keyboardBinding?.shortcuts[leaf].modifiers == original.keyboardBinding?.shortcuts[leaf].modifiers)
    #expect(edited.trigger == nil)
    saved.requiresActivationReview = false
    let route = try #require(saved.approvedImportedKeyboardRoutes(layout: layout)["first"])
    #expect(route.allowedBundles == ["example.app"])
    #expect(route.keys.map(\.code) == chords.map(\.keyCode))
  }

  @Test(arguments: [false, true], [false, true])
  func `rekey rejects occupied paths and length changes atomically`(chain: Bool, reviewed: Bool) async throws {
    var file = try await fixture(chain: chain)
    if !reviewed { try file.editWorkflow(at: address) { $0.importedKeyboardRoute = nil } }
    let before = try file.encoded()
    var chords = try #require(file.workflow(at: address).bindingChords(layout: layout))
    chords[chords.count - 1] = .init(keyCode: 11, modifiers: try #require(chords.last).modifiers)
    #expect(throws: ConfigurationWriter.SaveError.self) {
      try file.setBindingChords(at: address, chords: chords, layout: layout)
    }
    #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
      try file.setBindingChords(at: address, chords: [], layout: layout)
    }
    #expect(try file.encoded() == before)
  }

  @Test func `modifier edits retain the saved side and reject stale markers`() async throws {
    var file = try await fixture(chain: false)
    let chord = ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord(
      keyCode: 0, modifiers: [.shift, .control],
    )
    try file.setBindingChords(at: address, chords: [chord], layout: layout)
    let row = try file.workflow(at: address)
    #expect(row.keyboardBinding?.shortcuts.first?.modifiers == [.rightShift, .leftControl])
    try file.editWorkflow(at: address) { $0.keyboardBinding?.shortcuts[0].key = "d" }
    let before = try file.encoded()
    #expect(throws: ConfigurationWriter.SaveError.unsupportedKeyboardShortcut) {
      try file.setBindingChords(at: address, chords: [chord], layout: layout)
    }
    #expect(try file.encoded() == before)
  }

  @Test(arguments: [false, true], [false, true])
  func `dormant editing checks enabled peers without enabling the target`(group: Bool, chain: Bool) async throws {
    var file = try await fixture(chain: chain)
    file.configurations[0].groups[0].isEnabled = !group
    try file.editWorkflow(at: address) {
      $0.isEnabled = group
      $0.importedKeyboardRoute = nil
      $0.preventsReplay = true
    }
    let original = try file.encoded()
    let owners = file.approvedImportedKeyboardRoutes(layout: layout)
    var chords = try #require(file.workflow(at: address).bindingChords(layout: layout))
    let leaf = chords.count - 1
    chords[leaf] = .init(keyCode: 11, modifiers: chords[leaf].modifiers)
    #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
      try file.setBindingChords(at: address, chords: chords, layout: layout)
    }
    #expect(try file.encoded() == original)
    chords[leaf] = .init(keyCode: 2, modifiers: chords[leaf].modifiers)
    try file.setBindingChords(at: address, chords: chords, layout: layout)
    var saved = try #require(ConfigurationReader.parse(file.encoded()).file)
    let row = try saved.workflow(at: address)
    #expect(saved.requiresActivationReview && saved.configurations[0].groups[0].isEnabled == !group)
    #expect(row.isEnabled == group && row.importedKeyboardRoute == nil && !row.hasOnlyRepeatableCommands)
    #expect(row.bindingChords(layout: layout)?.last?.keyCode == 2)
    saved.requiresActivationReview = false
    #expect(saved.approvedImportedKeyboardRoutes(layout: layout) == owners)
    #expect(saved.legacyKeyboardRoutes(layout: layout, requireMarker: false)[row.id] == nil)
  }

  @Test(arguments: [true, false])
  func `withheld shortcuts remain unavailable for rekeying`(enabled: Bool) async throws {
    var file = try await fixture(chain: false)
    try file.editWorkflow(at: address) { $0.isEnabled = enabled }
    let target = try #require(file.workflow(at: address).editableBindingChords?.first)
    let peer = file.configurations[0].groups[0].workflows.removeLast()
    file.configurations[0].groups[0].shortcutReservations = [.init(
      id: peer.id, position: 1, isEnabled: true, trigger: nil, keyboardBinding: peer.keyboardBinding,
      generatedModifiers: nil,
    )]
    let before = try file.encoded()
    #expect(throws: ConfigurationWriter.SaveError.keyboardShortcutConflict) {
      try file.setBindingChords(at: address, chords: [.init(keyCode: 11, modifiers: target.modifiers)], layout: layout)
    }
    #expect(try file.encoded() == before)
  }
}

extension BindingEditingTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil), arguments: [false, true])
  func `isolated inactive and script rekeys preserve owners and replay`(script: Bool) throws {
    let path = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
    let file = try #require(ConfigurationReader.parse(Data(contentsOf: URL(filePath: path))).file)
    let lookup = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let config = try #require(file.configurations.first)
    var active = file
    active.requiresActivationReview = false
    let scripts = active.legacyKeyboardRoutes(layout: lookup, requireMarker: false, shellOnly: true)
    for group in config.groups where group.isEnabled {
      for row in group.workflows where row.isEnabled == script && row.importedKeyboardRoute == nil {
        guard !script || scripts[row.id] != nil,
              let chords = row.bindingChords(layout: lookup), chords.count == 1,
              let chord = chords.first, chord.keyCode != 6, !chord.modifiers.isEmpty else { continue }

        let target = ConfigurationWriter.WorkflowAddress(
          configurationID: config.id, groupID: group.id, workflowID: row.id,
        )
        var edited = file
        do {
          try edited.setBindingChords(
            at: target, chords: [.init(keyCode: 6, modifiers: chord.modifiers)], layout: lookup,
          )
        } catch ConfigurationWriter.SaveError.keyboardShortcutConflict {
          continue
        }
        let saved = try #require(ConfigurationReader.parse(edited.encoded()).file)
        let changed = try saved.workflow(at: target)
        #expect(saved.requiresActivationReview && changed.isEnabled == row.isEnabled)
        #expect(changed.importedKeyboardRoute == nil && changed.bindingChords(layout: lookup)?.first?.keyCode == 6)
        #expect(changed.hasOnlyRepeatableCommands == row.hasOnlyRepeatableCommands)
        #expect(changed.preventsManualExecution == row.preventsManualExecution)
        #expect(changed.commands.map(\.id) == row.commands.map(\.id))
        try file.verifyClaimPeers(in: saved, excluding: [], layout: lookup, rekeying: row)
        return
      }
    }
    Issue.record("No eligible single accepted the isolated rekey")
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil))
  func `held timing edits retain typed claims without resetting daily repeat overrides`() throws {
    let path = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
    let bytes = try Data(contentsOf: URL(filePath: path))
    let file = try #require(ConfigurationReader.parse(bytes).file)
    let lookup = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let compiler = KeyboardTriggers.Compiler(lookup: lookup.triggerKeyCode)
    let config = try #require(file.configurations.first)
    let routes = file.keyboardSequenceActivations()
    try #require(routes.count == 13 && routes.allSatisfy { $0.sequence.heldLeader == true })
    let ids = Set(routes.map(\.workflowID))
    let group = try #require(config.groups.first { Set($0.workflows.map(\.id)) == ids })
    for row in group.workflows {
      let binding = try #require(row.keyboardBinding)
      let sequence = try #require(row.keyboardSequenceActivation)
      let keys = try #require(compiler.signatures(for: binding.savedShortcuts))
      #expect(keys.map(\.keyCode) == sequence.chords.map(\.keyCode))
      #expect(row.editableBindingChords == nil)
      #expect(binding.allowRepeat == false && binding.keepLastPartialMatch == true)
      if sequence.allowRepeat == true {
        #expect(sequence.minimumHoldMilliseconds == nil)
      } else {
        #expect(sequence.minimumHoldMilliseconds == row.legacyLeaderDelay)
      }
    }
    let first = try #require(routes.first)
    let target = ConfigurationWriter.WorkflowAddress(
      configurationID: config.id, groupID: group.id, workflowID: first.workflowID,
    )
    var edited = file
    try edited.setKeyboardSequence(at: target, sequence: .init(
      chords: first.sequence.chords, heldLeader: true, minimumHoldMilliseconds: 237,
      allowRepeat: first.sequence.allowRepeat,
    ))
    let saved = try #require(ConfigurationReader.parse(edited.encoded()).file)
    let updated = try saved.workflow(at: target)
    #expect(updated.keyboardSequenceActivation?.minimumHoldMilliseconds == 237)
    #expect(updated.keyboardSequenceActivation?.allowRepeat == first.sequence.allowRepeat)
    #expect(try updated.keyboardBinding == file.workflow(at: target).keyboardBinding)
    #expect(saved.requiresActivationReview)
    try file.verifyClaimPeers(in: saved, excluding: [], layout: lookup)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil), arguments: [1, 2])
  func `isolated unreviewed edits and clearing leave every approved owner unchanged`(length: Int) throws {
    let path = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
    let file = try #require(ConfigurationReader.parse(Data(contentsOf: URL(filePath: path))).file)
    let lookup = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let config = try #require(file.configurations.first)
    try #require(file.requiresActivationReview && file.configurations.count == 1)
    let proposals = file.legacyKeyboardRoutes(layout: lookup, requireMarker: false)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let reservations = try encoder.encode(config.groups.compactMap(\.shortcutReservations))
    for group in config.groups where group.isEnabled {
      for row in group.workflows where row.importedKeyboardRoute == nil && proposals[row.id] != nil {
        guard var chords = row.bindingChords(layout: lookup), chords.count == length, let last = chords.last,
              last.keyCode != 6 else { continue }

        let target = ConfigurationWriter.WorkflowAddress(
          configurationID: config.id, groupID: group.id, workflowID: row.id,
        )
        chords[length - 1] = .init(keyCode: 6, modifiers: last.modifiers)
        var edited = file
        do {
          try edited.setBindingChords(at: target, chords: chords, layout: lookup)
          let updated = try #require(ConfigurationReader.parse(edited.encoded()).file)
          let changed = try updated.workflow(at: target)
          #expect(changed.importedKeyboardRoute == nil && updated.requiresActivationReview)
          #expect(changed.bindingChords(layout: lookup)?.last?.keyCode == 6)
          try file.verifyClaimPeers(in: updated, excluding: [], layout: lookup, rekeying: row)
          try edited.clearBinding(at: target, layout: lookup)
        } catch ConfigurationWriter.SaveError.keyboardShortcutConflict {
          continue
        }
        let saved = try #require(ConfigurationReader.parse(edited.encoded()).file)
        #expect(try !saved.workflow(at: target).hasTrigger && saved.requiresActivationReview)
        #expect(try encoder.encode(saved.configurations[0].groups.compactMap(\.shortcutReservations)) == reservations)
        try file.verifyClaimPeers(in: saved, excluding: [row.id], layout: lookup)
        return
      }
    }
    Issue.record("No unreviewed proposal accepted both changes")
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"] != nil), arguments: [1, 2])
  func `isolated rekey preserves held layers and all other owners`(length: Int) throws {
    let path = try #require(ProcessInfo.processInfo.environment["KC_ACCEPTANCE_SNAPSHOT"])
    let bytes = try Data(contentsOf: URL(filePath: path))
    let file = try #require(ConfigurationReader.parse(bytes).file)
    try #require(file.requiresActivationReview && file.configurations.count == 1)
    let lookup = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let config = file.configurations[0]
    let held = file.keyboardSequenceActivations()
    try #require(held.count == 13)
    for group in config.groups where group.isEnabled {
      for row in group.workflows {
        guard var chords = row.editableBindingChords, chords.count == length, let last = chords.last,
              last.keyCode != 6, row.importedKeyboardRoute?.bundleIdentifier != nil else { continue }

        let target = ConfigurationWriter.WorkflowAddress(
          configurationID: config.id, groupID: group.id, workflowID: row.id,
        )
        chords[length - 1] = .init(keyCode: 6, modifiers: last.modifiers)
        var edited = file
        do {
          try edited.setBindingChords(at: target, chords: chords, layout: lookup)
        } catch ConfigurationWriter.SaveError.keyboardShortcutConflict {
          continue
        } catch ConfigurationWriter.SaveError.unsupportedKeyboardShortcut {
          continue
        }
        let saved = try #require(ConfigurationReader.parse(edited.encoded()).file)
        #expect(saved.requiresActivationReview)
        #expect(try saved.workflow(at: target).editableBindingChords?.last?.keyCode == 6)
        #expect(ConfigurationFile.sameKeyboardSequenceCoverage(held, saved.keyboardSequenceActivations()))
        try file.verifyClaimPeers(in: saved, excluding: [], layout: lookup, rekeying: row)
        try edited.clearBinding(at: target, layout: lookup)
        let cleared = try #require(ConfigurationReader.parse(edited.encoded()).file)
        #expect(try !cleared.workflow(at: target).hasTrigger && cleared.requiresActivationReview)
        try file.verifyClaimPeers(in: cleared, excluding: [row.id], layout: lookup)
        return
      }
    }
    Issue.record("No scoped binding accepted the edit")
  }
}
