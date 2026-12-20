import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

private struct SlotTrigger: Decodable {
  struct Keys: Decodable {
    let shortcuts: [KeyboardTriggers.SavedShortcut]

    init(from decoder: Decoder) throws {
      struct Fields: Decodable { let shortcuts: [KeyboardTriggers.SavedShortcut] }
      let value = try decoder.singleValueContainer()
      if let list = try? value.decode([KeyboardTriggers.SavedShortcut].self) {
        shortcuts = list
      } else {
        shortcuts = try value.decode(Fields.self).shortcuts
      }
    }
  }

  let keyboardShortcuts: Keys?
}

public extension ConfigurationFile {
  struct MacroCommand: Hashable, Sendable {
    public let workflowID: String
    public let index: Int
    public let commandID: String
    public let digest: Data
  }

  enum MacroStep: Sendable {
    case command(MacroCommand, keyboard: Command.KeyboardSequence?)
    case delay(Duration)
  }

  /// Pins complete rows and ordered enabled calls, never execution authority.
  func macroWorkflowFingerprint(_ id: String, in bundle: String) -> Data? {
    macroWorkflowReview(id, in: bundle)?.fingerprint
  }

  func macroWorkflowReview(
    _ id: String,
    in bundle: String
  ) -> (fingerprint: Data, commands: Set<MacroCommand>, steps: [MacroStep])? {
    guard !id.isEmpty, configurations.count == 1, Self.isExactBundleID(bundle) else { return nil }

    var commands = Set<MacroCommand>()
    var steps = [MacroStep]()
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    // Match executionSupport's depth and expanded call budgets, including repeated children.
    var remainingCalls = 256
    func fingerprint(_ id: String, ancestors: Set<String>) -> Data? {
      guard ancestors.count < 16, !ancestors.contains(id), let row = macroWorkflow(id, in: bundle),
            row.execution == nil || row.execution == "serial" || row.execution == "concurrent",
            let data = try? encoder.encode(row) else { return nil }

      // Validate the whole call tree once; a macro grant cannot resolve a missing mode or opaque command.
      if ancestors.isEmpty {
        guard case .steps = executionSupport(for: row) else { return nil }
      }

      var hash = SHA256()
      hash.update(data: data)
      // v3 applies its override at the macro boundary, not to calls inside the workflow.
      let keyboardOnly = ancestors.isEmpty && row.commands.allSatisfy {
        if case .keyboardSequence = $0.content { return true }
        return false
      }
      let serial = ancestors.isEmpty || row.execution != "concurrent"
      for (index, command) in row.commands.enumerated() where command.isEffectivelyEnabled {
        guard !command.id.isEmpty, let bytes = try? encoder.encode(command) else { return nil }

        let step = MacroCommand(
          workflowID: id,
          index: index,
          commandID: command.id,
          digest: Data(SHA256.hash(data: bytes))
        )
        commands.insert(step)
        // Calls need permission but dispatch only their children, inline at the call site.
        if case let .runWorkflow(call) = command.content {
          guard call.isValid, remainingCalls > 0 else { return nil }

          remainingCalls -= 1
          guard let child = fingerprint(call.workflowID, ancestors: ancestors.union([id])) else { return nil }

          hash.update(data: child)
        } else if case let .keyboardSequence(sequence) = command.content {
          // MacroSession supplies the final 5 ms after the workflow itself.
          if keyboardOnly, !steps.isEmpty { steps.append(.delay(.milliseconds(5))) }
          steps.append(.command(step, keyboard: sequence))
          if keyboardOnly { continue }
        } else {
          steps.append(.command(step, keyboard: nil))
        }
        // The caller's delay follows the entire child, even when the child uses another mode.
        if serial, let delay = command.content.commandMetadata?.delay,
           delay > 0, delay < Double(Int64.max) {
          steps.append(.delay(.milliseconds(delay)))
        }
      }
      return Data(hash.finalize())
    }
    guard let digest = fingerprint(id, ancestors: []) else { return nil }

    return (digest, commands, steps)
  }

  private func macroWorkflow(_ id: String, in bundle: String) -> ConfigurationDocument.Workflow? {
    let matches = configurations[0].groups.flatMap { group in
      group.workflows.filter { $0.id == id }.map { (group, $0) }
    }
    guard matches.count == 1, let (group, row) = matches.first, group.isEnabled, row.isEnabled,
          !row.supportsMacroSlotPreview,
          group.userModes == nil, row.keyboardModeActivation == nil,
          row.importedKeyboardRoute?.matchesScope(bundle) != false else { return nil }

    let scope = group.originalKeyboardScope
    guard scope.supported || scope.excluded != nil, scope.excluded?.contains(bundle) != true,
          scope.claims.contains(nil) || scope.claims.contains(bundle) else { return nil }

    let bundles = [
      row.keyboardActivation?.bundleIdentifier,
      row.keyboardSequenceActivation?.bundleIdentifier,
      row.applicationActivationBundleID,
      row.applicationCompanionActivation?.bundleIdentifier
    ]
    guard bundles.compactMap(\.self).allSatisfy({ $0 == bundle }) else { return nil }

    return row
  }

  typealias MacroSlotModifier = KeyboardTriggers.Modifier

  struct MacroSlotPreview: Sendable {
    public struct Claim: Sendable {
      public enum Kind: String, Sendable {
        case shortcut, prefix, continuation, workspace, wildcard
      }

      public let workflowID: String
      public let name: String
      public let kind: Kind
    }

    public let signature: KeyboardTriggers.Signature
    public var keyCode: UInt16 { signature.keyCode }
    public let claims: [Claim]
    public let unresolvedIDs: Set<String>
  }

  /// Reports reservations, not just runnable winners. An empty result is not authorization to bind a key.
  func previewMacroSlot(
    key: String,
    modifiers: [MacroSlotModifier],
    bundleIdentifier: String,
    layout: KeyCodeSystem.Layout.ShortcutLookup
  ) -> MacroSlotPreview? {
    let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
    guard Self.isExactBundleID(bundleIdentifier), configurations.count == 1,
          let slot = compiler.signature(for: .init(key: key, modifiers: modifiers)) else { return nil }

    var claims = [MacroSlotPreview.Claim]()
    var unresolved = Set<String>()
    let ordinary = slot.workflowSignature
    for group in applyingLayoutConversions(layout).configurations[0].groups where group.isEnabled {
      let scope = group.originalKeyboardScope
      let inScope = scope.claims
        .contains(bundleIdentifier) ||
        (scope.claims.contains(nil) && scope.excluded?.contains(bundleIdentifier) != true)
      for row in group.workflows where row.isEnabled {
        var seen = Set<MacroSlotPreview.Claim.Kind>()
        func add(_ kind: MacroSlotPreview.Claim.Kind) {
          guard seen.insert(kind).inserted else { return }

          claims.append(.init(workflowID: row.id, name: "\(group.name) › \(row.name)", kind: kind))
        }
        func position(_ index: Int, _ count: Int) -> MacroSlotPreview.Claim.Kind {
          index > 0 ? .continuation : count > 1 ? .prefix : .shortcut
        }
        // Only v4-authored chords deliberately match either side.
        for chord in [row.keyboardActivation, row.keyboardModeActivation].compactMap(\.self)
          where chord.bundleIdentifier == nil || chord.bundleIdentifier == bundleIdentifier {
          let signature = KeyboardTriggers.Signature(keyCode: chord.keyCode, workflowModifiers: chord.modifiers)
          if signature == ordinary || (row.keyboardPeek == nil && signature.keyCode == ordinary.keyCode &&
            signature.flags | CGEventFlags.maskSecondaryFn.rawValue == ordinary.flags) { add(.shortcut) }
        }
        if let sequence = row.keyboardSequenceActivation,
           sequence.bundleIdentifier == nil || sequence.bundleIdentifier == bundleIdentifier {
          for (index, chord) in sequence.chords.enumerated() where ordinary == .init(
            keyCode: chord.keyCode,
            workflowModifiers: chord.modifiers
          ) {
            add(position(index, sequence.chords.count))
          }
        }
        guard inScope else { continue }

        if let route = row.importedKeyboardRoute, route.matchesScope(bundleIdentifier) {
          for (index, stroke) in route.keys.enumerated()
            where stroke.signature == slot || slot.functionKeyFallbacks.contains(stroke.signature) {
            add(position(index, route.keys.count))
          }
        }
        for (wrapped, source) in [(true, row.trigger), (false, row.keyboardShortcuts)] {
          guard let source else { continue }

          let data = Data(source.source.utf8)
          guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data)
          else { unresolved.insert(row.id); continue }

          do {
            let decoder = JSONDecoder()
            let keys = try wrapped ? decoder.decode(SlotTrigger.self, from: data).keyboardShortcuts : decoder.decode(
              SlotTrigger.Keys.self,
              from: data
            )
            guard let shortcuts = keys?.shortcuts else { continue }

            for (index, shortcut) in shortcuts.enumerated() {
              if shortcut.key == "any" { add(.wildcard); continue }
              guard let stroke = compiler.signature(for: shortcut) else { unresolved.insert(row.id); continue }

              if stroke == slot || slot.functionKeyFallbacks.contains(stroke) { add(position(index, shortcuts.count)) }
              if index == shortcuts.count - 1, stroke.keyCode == slot.keyCode,
                 row.workspaceToggleModifiers
                   .contains(where: { stroke.flags | $0.flags.rawValue == slot.flags }) { add(.workspace) }
            }
          } catch { unresolved.insert(row.id) }
        }
      }
    }
    return .init(signature: slot, claims: claims, unresolvedIDs: unresolved)
  }
}
