import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile {
  struct ShellKeyboardShortcut {
    let binding: KeyboardTriggers.Binding
    let chord: ConfigurationDocument.Workflow.KeyboardSequenceActivation.Chord
  }

  func shellKeyboardShortcut(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) -> ShellKeyboardShortcut? {
    guard schemaVersion == 1, configurations.count == 1,
          let workflow = try? workflow(at: address), workflowIDCounts[workflow.id] == 1,
          workflow.isEnabled, workflow.importedKeyboardRoute == nil, workflow.trigger != nil,
          workflow.commands.count == 1, let row = workflow.commands.first,
          row.inlineShellRevision != nil, row.editableLiteralInlineShell != nil,
          let binding = try? workflow.resolvedKeyboardBinding(), binding.shortcuts.count == 1,
          let route = shellShortcutRoutes(layout: layout)[workflow.id], route.keys.count == 1,
          let key = route.keys.first,
          [key.signature] == KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode).signatures(
            for: binding.savedShortcuts,
          ) else { return nil }

    let sides = binding.shortcuts[0].modifiers ?? []
    let modifiers = sides.compactMap(\.family)
    guard modifiers.count == sides.count, Self.isValidKeyboardChord(keyCode: key.code, modifiers: modifiers)
    else { return nil }

    return .init(binding: binding, chord: .init(keyCode: key.code, modifiers: modifiers))
  }

  private func shellShortcutRoutes(
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) -> [String: ImportedKeyboardRoute] {
    var preview = self
    preview.requiresActivationReview = false
    return preview.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
  }

  mutating func setShellKeyboardShortcut(
    _ shortcut: ShellKeyboardShortcut, at address: ConfigurationWriter.WorkflowAddress, keyCode: UInt16,
    modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    guard Self.isValidKeyboardChord(keyCode: keyCode, modifiers: modifiers) else {
      throw ConfigurationWriter.SaveError.invalidKeyboardShortcut
    }

    var binding = shortcut.binding
    if keyCode != shortcut.chord.keyCode {
      guard let label = KeyCodeSystem.specialKeys[Int(keyCode)] ?? layout.printableLabel(at: Int(keyCode)) else {
        throw ConfigurationWriter.SaveError.invalidKeyboardShortcut
      }

      binding.shortcuts[0].key = label
    }
    if Set(modifiers) != Set(shortcut.chord.modifiers) {
      binding.shortcuts[0].modifiers = binding.shortcuts[0].sides(for: modifiers)
    }
    guard binding != shortcut.binding else { return }

    struct Trigger: Encodable { let keyboardShortcuts: KeyboardTriggers.Binding }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let bytes = try encoder.encode(Trigger(keyboardShortcuts: binding))
    guard let trigger = String(data: bytes, encoding: .utf8) else {
      throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut
    }

    let workflow = try workflow(at: address)
    var candidate = self
    try candidate.editWorkflow(at: address) {
      $0.trigger = .init(trigger)
      // Returning to an earlier chord must still require new consent.
      $0.commands[0].inlineShellRevision = UUID()
    }
    guard let route = candidate.shellShortcutRoutes(layout: layout)[workflow.id],
          route.keys.map(\.code) == [keyCode], !candidate.hasExplicitShortcut(overlapping: route) else {
      throw ConfigurationWriter.SaveError.keyboardShortcutConflict
    }

    try verifyClaimPeers(in: candidate, excluding: [], layout: layout, rekeying: workflow)
    candidate.requiresActivationReview = true
    self = candidate
  }

  private func hasExplicitShortcut(overlapping route: ImportedKeyboardRoute) -> Bool {
    keyboardCandidates().contains { candidate in
      let chord = candidate.chord
      return WorkflowRoot(
        code: chord.keyCode, modifiers: chord.modifiers, bundle: chord.bundleIdentifier,
        acceptsFnAlias: candidate.peek == nil,
      ).overlaps(route)
    }
  }

  mutating func clearShellKeyboardShortcut(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws {
    var candidate = self
    try candidate.editWorkflow(at: address) {
      $0.trigger = nil
      $0.commands[0].inlineShellRevision = UUID()
    }
    try verifyClaimPeers(in: candidate, excluding: [address.workflowID], layout: layout)
    candidate.requiresActivationReview = true
    self = candidate
  }
}
