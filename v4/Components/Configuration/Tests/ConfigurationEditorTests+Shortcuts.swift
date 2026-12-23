import ApplicationCatalog
import Commands
@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

private typealias Writer = EditorFixture.Writer
private typealias Workflow = EditorFixture.Workflow
private typealias Chord = EditorFixture.Chord
private typealias Chain = EditorFixture.Chain
private let target = EditorFixture.target
private let app = EditorFixture.app

@MainActor @Test func `authored chords and sequences honor sided generated and Fn reservations`() throws {
  let layout = try KeyCodeSystem.Layout(inputSourceID: "com.apple.keylayout.US").legacyShortcutLookup()
  let unmarked = Workflow(
    id: "unmarked", name: "Pending", isEnabled: true, commands: Workflow.nextWindow.commands,
    keyboardBinding: .init(shortcuts: [.init(key: "f", modifiers: [.leftControl])]),
  )
  var file = try #require(EditorFixture.snapshot().file)
  file.schemaVersion = ConfigurationFile.nativeVersion
  file.configurations[0].groups[0].workflows.append(unmarked)
  file.configurations[0].groups[0].shortcutReservations = [
    .init(id: "base", position: 0, isEnabled: true, trigger: nil,
          keyboardBinding: .init(shortcuts: [.init(key: "a", modifiers: [.rightControl])]),
          generatedModifiers: [.leftShift]),
    .init(id: "alias", position: 1, isEnabled: true, trigger: nil,
          keyboardBinding: .init(shortcuts: [.init(key: "s", modifiers: [.rightControl, .function])]),
          generatedModifiers: nil),
  ]
  let original = try file.encoded()
  for (key, modifiers) in [(UInt16(0), [Chord.Modifier.control]), (0, [.control, .shift]), (1, [.control]),
                           (3, [.control])] {
    #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
      try file.setKeyboardShortcut(at: target, keyCode: key, modifiers: modifiers, layout: layout)
    }
  }
  #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try file.setKeyboardSequence(at: target, sequence: .init(chords: [
      .init(keyCode: 0, modifiers: [.control]), .init(keyCode: 2, modifiers: []),
    ]), layout: layout)
  }
  #expect(throws: Writer.SaveError.unsupportedKeyboardShortcut) {
    try file.setKeyboardShortcut(at: target, keyCode: 0, modifiers: [.control])
  }
  #expect(try file.encoded() == original)
  try file.setKeyboardShortcut(at: target, keyCode: 2, modifiers: [.control], layout: layout)
  #expect(file.requiresActivationReview && file.keyboardActivations().map(\.workflowID) == [target.workflowID])
}

@Test func `group rules narrow native shortcuts and sequences without rewriting triggers`() throws {
  let snapshot = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]))
  var file = try #require(snapshot.file)
  let apps = [app, "example.second"]
  try file.editGroup("group", in: "config", name: "Group", icon: ("folder", "#000"), rule: .allow(apps))
  #expect(file.keyboardActivations().map(\.chord.bundleIdentifier) == apps)
  #expect(try file.workflow(at: target).keyboardActivation?.bundleIdentifier == nil)
  try file.clearKeyboardShortcut(at: target)
  try file.setKeyboardSequence(at: target, sequence: .init(chords: [
    .init(keyCode: 12, modifiers: [.control]), .init(keyCode: 13, modifiers: []),
  ]))
  #expect(file.keyboardSequenceActivations().map(\.sequence.bundleIdentifier) == apps)
  try file.editGroup("group", in: "config", name: "Group", icon: ("folder", "#000"), rule: .disallow(apps))
  #expect(file.keyboardSequenceActivations().first?.excludedBundleIdentifiers == Set(apps))
  try file.clearKeyboardSequence(at: target)
  try file.setKeyboardShortcut(at: target, keyCode: 12, modifiers: [.control])
  #expect(file.keyboardActivations().first?.excludedBundleIdentifiers == Set(apps))
}

@Test(arguments: [nil, false, true] as [Bool?])
func `shortcut save preserves scope and consumption and requires review`(consumesInput: Bool?) async throws {
  let original = try EditorFixture.snapshot(chord: .init(
    keyCode: 12,
    modifiers: [.control, .option],
    bundleIdentifier: app,
    consumesInput: consumesInput,
  ))
  let noOp = try await EditorFixture.shortcut(original, keyCode: 12, modifiers: [.option, .control])
  #expect(noOp.document.source == original.source)
  #expect(noOp.document.file?.requiresActivationReview == false)

  let edit = try await EditorFixture.shortcut(original, keyCode: 13)
  let pending = try #require(edit.document.file)
  let current = try #require(pending.workflow(at: target).keyboardActivation)
  #expect(current.bundleIdentifier == app && current.consumesInput == consumesInput)
  #expect(pending.requiresActivationReview)
  #expect(pending.activationReview().keyboardActivations.map(\.workflowID) == [target.workflowID])

  let approved = try await Writer.prepareActivationApproval(in: edit.document)
  #expect(approved.document.file?.requiresActivationReview == false)
  #expect(approved.document.file?.keyboardActivations().first?.chord.keyCode == 13)
}

@Test func `fresh shortcut requires review and cannot rewrite modes or sequences`() async throws {
  let original = try EditorFixture.snapshot()
  let edit = try await EditorFixture.shortcut(original, keyCode: 12)
  let pending = try #require(edit.document.file)
  #expect(pending.requiresActivationReview)
  #expect(try pending.workflow(at: target).keyboardActivation?.consumesInput == nil)
  await #expect(throws: Writer.SaveError.invalidKeyboardShortcut) {
    try await EditorFixture.shortcut(original, keyCode: 12, modifiers: [.shift])
  }

  let advanced = try await Writer.prepareEdit(in: original) { file in
    try file.editWorkflow(at: target) {
      $0.keyboardModeActivation = .init(keyCode: 12, modifiers: [.control], modeID: "example")
    }
  }
  await #expect(throws: Writer.SaveError.unsupportedKeyboardShortcut) {
    try await EditorFixture.shortcut(advanced.document, keyCode: 13)
  }
  let sequence = try await Writer.prepareEdit(in: original) { file in
    try file.editWorkflow(at: target) {
      $0.keyboardSequenceActivation = .init(chords: [
        .init(keyCode: 12, modifiers: [.control]),
        .init(keyCode: 13, modifiers: []),
      ])
    }
  }
  await #expect(throws: Writer.SaveError.unsupportedKeyboardShortcut) {
    try await EditorFixture.shortcut(sequence.document, keyCode: 13)
  }
}

@Test func `shortcut rejects losing or changing other effective routes`() async throws {
  let otherChord = Chord(keyCode: 12, modifiers: [.control])
  let other = Workflow(
    id: "other",
    name: "Other",
    isEnabled: true,
    commands: Workflow.nextWindow.commands,
    keyboardActivation: otherChord,
  )
  let duplicate = try EditorFixture.snapshot(others: [other])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await EditorFixture.shortcut(duplicate, keyCode: 12)
  }

  let scoped = try EditorFixture.snapshot(
    chord: .init(keyCode: 13, modifiers: [.control], bundleIdentifier: app),
    others: [other],
  )
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await EditorFixture.shortcut(scoped, keyCode: 12) // Would remove the app from the global route.
  }

  let fn = try EditorFixture.snapshot(others: [other])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await EditorFixture.shortcut(fn, keyCode: 12, modifiers: [
      .control,
      .function,
    ]) // Would steal the global route's Fn events.
  }

  var sequence = other
  sequence.keyboardActivation = nil
  sequence.keyboardSequenceActivation = .init(chords: [
    .init(keyCode: 12, modifiers: [.control]),
    .init(keyCode: 13, modifiers: []),
  ])
  let prefix = try EditorFixture.snapshot(others: [sequence])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await EditorFixture.shortcut(prefix, keyCode: 12)
  }

  let restoresAnotherRoute = try EditorFixture.snapshot(chord: otherChord, others: [other])
  for (snapshot, code, modifiers) in [
    (duplicate, UInt16(12), otherChord.modifiers), (scoped, 12, [.control]), (fn, 12, [.control, .function]),
    (prefix, 12, [.control]), (restoresAnotherRoute, 13, [.control]),
  ] {
    let file = try #require(snapshot.file)
    #expect(try file.keyboardShortcutConflicts(at: target, keyCode: code, modifiers: modifiers) == ["other"])
  }
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await EditorFixture.shortcut(restoresAnotherRoute, keyCode: 13)
  }
}

@Test func `chord chain saves round trip and require review for add edit and removal`() async throws {
  let original = try EditorFixture.snapshot()
  let chords: [Chain.Chord] = [
    .init(keyCode: 12, modifiers: [.control, .option]), .init(keyCode: 13, modifiers: []),
    .init(keyCode: 14, modifiers: [.shift]),
  ]
  let added = try await EditorFixture.chain(original, .init(chords: chords))
  let pending = try #require(added.document.file)
  let reviewed = try #require(pending.activationReview().keyboardSequenceActivations.first)
  #expect(reviewed.workflowID == target.workflowID)
  #expect(reviewed.sequence.chords.map(\.keyCode) == [12, 13, 14])
  #expect(reviewed.sequence.leaderKey == nil && reviewed.sequence.bundleIdentifier == nil)
  #expect(pending.requiresActivationReview)
  #expect(try pending.workflow(at: target).keyboardActivation == nil)

  let approved = try await Writer.prepareActivationApproval(in: added.document)
  let reorderedModifiers = [Chain.Chord(keyCode: 12, modifiers: [.option, .control])] + chords.dropFirst()
  let noOp = try await EditorFixture.chain(approved.document, .init(chords: reorderedModifiers, leaderKey: false))
  #expect(noOp.document.source == approved.document.source)
  #expect(noOp.document.file?.requiresActivationReview == false)

  let leader = try await EditorFixture.chain(
    approved.document,
    .init(chords: chords, bundleIdentifier: app, leaderKey: true),
  )
  let leaderFile = try #require(leader.document.file)
  #expect(leaderFile.requiresActivationReview)
  #expect(leaderFile.keyboardSequenceActivations().first?.sequence.leaderKey == true)
  #expect(leaderFile.keyboardSequenceActivations().first?.sequence.bundleIdentifier == app)

  let approvedLeader = try await Writer.prepareActivationApproval(in: leader.document)
  let cleared = try await Writer.prepareEdit(in: approvedLeader.document) { try $0.clearKeyboardSequence(at: target) }
  let clearedFile = try #require(cleared.document.file)
  #expect(clearedFile.requiresActivationReview)
  #expect(try clearedFile.workflow(at: target).keyboardSequenceActivation == nil)
}

@Test func `chord chain rejects invalid shape and suppression without exact scope`() async throws {
  let original = try EditorFixture.snapshot()
  let prefix = Chain.Chord(keyCode: 12, modifiers: [.control])
  let suffix = Chain.Chord(keyCode: 13, modifiers: [])
  let valid = [prefix, suffix]
  let invalid: [Chain] = [
    .init(chords: [prefix]),
    .init(chords: [prefix] + Array(repeating: suffix, count: 32)),
    .init(chords: [.init(keyCode: 12, modifiers: [.shift]), suffix]),
    .init(chords: [prefix, .init(keyCode: 13, modifiers: [.shift, .shift])]),
    .init(chords: [prefix, .init(keyCode: 128, modifiers: [])]),
    .init(chords: valid, bundleIdentifier: "com.example.*", leaderKey: true),
    .init(chords: valid, leaderKey: true),
  ]
  for sequence in invalid {
    await #expect(throws: Writer.SaveError.invalidKeyboardSequence) {
      try await EditorFixture.chain(original, sequence)
    }
  }
  let longest = try await EditorFixture.chain(original, .init(chords: [prefix] + Array(repeating: suffix, count: 31)))
  #expect(longest.document.file?.keyboardSequenceActivations().first?.sequence.chords.count == 32)
}

@Test func `chord chain cannot replace single or mode shortcuts or use manual only commands`() async throws {
  let sequence = Chain(chords: [.init(keyCode: 12, modifiers: [.control]), .init(keyCode: 13, modifiers: [])])
  let single = try EditorFixture.snapshot(chord: .init(keyCode: 12, modifiers: [.control]))
  let mode = try await Writer.prepareEdit(in: EditorFixture.snapshot()) {
    try $0.editWorkflow(at: target) {
      $0.keyboardModeActivation = .init(keyCode: 12, modifiers: [.control], modeID: "example")
    }
  }
  let manual = try await Writer.prepareEdit(in: EditorFixture.snapshot()) {
    try $0.setCommandText(at: target, commandID: nil, input: "text")
  }
  for document in [single, mode.document, manual.document] {
    #expect(document.file?.canClearKeyboardSequence(at: target) == false)
    await #expect(throws: Writer.SaveError.unsupportedKeyboardSequence) {
      try await EditorFixture.chain(document, sequence)
    }
  }
}

@Test func `chord chain saves preserve effective keyboard routes`() async throws {
  let prefix = Chain.Chord(keyCode: 12, modifiers: [.control])
  let suffix = Chain.Chord(keyCode: 13, modifiers: [])
  let chords = [prefix, suffix]
  var other = Workflow(
    id: "other",
    name: "Other",
    isEnabled: true,
    commands: Workflow.nextWindow.commands,
    keyboardActivation: .init(keyCode: 12, modifiers: [.control]),
  )
  let shortcut = try EditorFixture.snapshot(others: [other])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await EditorFixture.chain(
      shortcut,
      .init(chords: [.init(keyCode: 12, modifiers: [.control, .function]), suffix]),
    )
  }

  other.keyboardActivation = nil
  other.keyboardSequenceActivation = .init(chords: chords)
  let global = try EditorFixture.snapshot(others: [other])
  let conflicts: [Chain] = [
    .init(chords: chords),
    .init(chords: chords, bundleIdentifier: app),
    .init(chords: [prefix, .init(keyCode: 14, modifiers: [])], bundleIdentifier: app, leaderKey: true),
    .init(chords: chords + [suffix]),
  ]
  for sequence in conflicts {
    await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
      try await EditorFixture.chain(global, sequence)
    }
  }

  other.keyboardSequenceActivation = .init(chords: chords + [suffix], bundleIdentifier: app)
  let scoped = try EditorFixture.snapshot(others: [other])
  await #expect(throws: Writer.SaveError.keyboardShortcutConflict) {
    try await EditorFixture.chain(scoped, .init(chords: chords))
  }
  let divergent = try await EditorFixture.chain(scoped, .init(chords: [prefix, .init(keyCode: 14, modifiers: [])]))
  #expect(divergent.document.file?.keyboardSequenceActivations().map(\.workflowID) == [target.workflowID, other.id])
}
