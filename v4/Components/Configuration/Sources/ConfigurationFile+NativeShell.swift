import Commands
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

public extension ConfigurationDocument.CommandRow {
  /// Storage-only scripts can be edited, but are never executable literals or review proposals.
  var editableShellSource: (command: Command.Script, source: String)? {
    if let shell = editableLiteralInlineShell { return shell }
    guard legacyPayload == nil, !hasConflictingIdentity,
          case let .script(script) = content, script.kind == .shellScript,
          case let .inline(source) = script.source else { return nil }

    if script.shellExecution == .fileInterpreter {
      guard ConfigurationFile.isFileInterpreterSource(source, disabledStep: !script.meta.isEnabled) else { return nil }
    } else if isEnabled != false || script.shellExecution?.isTemplate != true { return nil }

    return (script, source)
  }
}

extension ConfigurationDocument.CommandRow {
  var requiresFileInterpreter: Bool {
    guard case let .script(script) = content else { return false }

    return script.shellExecution == .fileInterpreter
  }

  func migratedShell(allowEditedSingle: Bool = false) -> Self? {
    guard kind == "scriptCommand", let legacyPayload, let inlineShellRevision,
          case var .script(script) = content, script.meta.id == id, script.shellExecution == nil,
          var saved = Self.retainedLiteralInlineShell(legacyPayload),
          let source = script.literalInlineShellSource, let original = saved.literalInlineShellSource,
          preservesSavedNotification(script.meta, kind: "scriptCommand") else { return nil }

    if !source.utf8.elementsEqual(original.utf8) {
      guard allowEditedSingle, keyboardScriptDigest == nil,
            case .inline = saved.source, case .inline = script.source,
            Command.Script.legacyDirectInlineArguments(original) != nil else { return nil }

      // Mirror a native edit: only the archived invocation may regain direct execution.
      saved.shellExecution = .direct
      let digest = Self.scriptDigest(saved)
      saved.source = script.source
      saved.shellExecution = nil
      guard let digest, saved == script else { return nil }

      script.shellExecution = .shell
      return .init(
        id: id, name: name, isEnabled: isEnabled, kind: kind, content: .script(script),
        inlineShellRevision: inlineShellRevision, keyboardScriptDigest: digest,
      )
    }
    guard saved == script else { return nil }

    switch script.source {
    case .path: script.shellExecution = .executable
    case .inline:
      script.shellExecution = Command.Script.legacyDirectInlineArguments(source) == nil ? .shell : .direct
    }
    return .init(
      id: id, name: name, isEnabled: isEnabled, kind: kind, content: .script(script),
      inlineShellRevision: inlineShellRevision, keyboardScriptDigest: Self.scriptDigest(script),
    )
  }

  static func scriptDigest(_ command: Command.Script) -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let bytes = try? encoder.encode(command) else { return nil }

    return Data(SHA256.hash(data: bytes))
  }

  func editedInlineShell(_ script: Command.Script, source: String) -> Command.Script {
    var edited = script
    edited.source = .inline(source)
    guard script.shellExecution != nil else { return edited }

    // Only the exact original direct invocation may regain argv semantics after an edit.
    edited.shellExecution = .direct
    if keyboardScriptDigest == nil || keyboardScriptDigest != Self.scriptDigest(edited) {
      edited.shellExecution = .shell
    }
    return edited
  }

  var pinnedShell: Command.Script? {
    guard let keyboardScriptDigest, let command = nativeShell,
          keyboardScriptDigest == Self.scriptDigest(command) else { return nil }

    return command
  }

  var nativeShell: Command.Script? {
    guard legacyPayload == nil, inlineShellRevision != nil, !hasConflictingIdentity,
          let shell = editableLiteralInlineShell, shell.command.shellExecution != nil else { return nil }

    return shell.command
  }
}

extension ConfigurationFile {
  mutating func preserveEditedShellClaims(previous: Self, layout: KeyCodeSystem.Layout.ShortcutLookup) throws {
    guard configurations.count == 1 else { return }

    func proposals(_ file: Self) -> [String: ImportedKeyboardRoute] {
      var projection = file
      projection.requiresActivationReview = false
      return projection.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    }
    lazy var prior = proposals(previous)
    let baseline = self
    let configurationID = configurations[0].id
    var restored = [String: ImportedKeyboardRoute]()
    for (groupIndex, group) in configurations[0].groups.enumerated() {
      let original = previous.configurations[0].groups[groupIndex]
      for (offset, workflow) in group.workflows.enumerated() {
        guard original.workflows[offset].commands.first?.legacyPayload != nil,
              let evidence = workflow.editedShellClaimDigest(configurationID: configurationID, group: group),
              let route = prior[workflow.id], route.keys.count == 1 else { continue }

        configurations[0].groups[groupIndex].workflows[offset].commands[0].migratedShellClaimDigest = evidence
        restored[workflow.id] = route
      }
    }
    guard !restored.isEmpty else { return }

    let expected = proposals(baseline).merging(restored) { unchanged, _ in unchanged }
    guard restored.allSatisfy({ expected[$0.key] == $0.value }), proposals(self) == expected else {
      throw ConfigurationWriter.SaveError.keyboardShortcutConflict
    }
  }
}

extension ConfigurationDocument.Workflow {
  func editedShellClaimDigest(configurationID: String, group: ConfigurationDocument.Group) -> Data? {
    guard execution == "serial", commands.count == 1, let row = commands.first,
          let revision = row.inlineShellRevision, let origin = row.keyboardScriptDigest,
          let script = row.nativeShell, script.shellExecution == .shell,
          let binding = try? resolvedKeyboardBinding(), binding.shortcuts.count == 1,
          let source = ConfigurationDocument.CommandRow.scriptDigest(script), source != origin else { return nil }

    let scope = group.originalKeyboardScope
    guard scope.supported else { return nil }

    let evidence = EditedShellClaim(
      owners: [configurationID, group.id, id, row.id], revision: revision, originalPin: origin,
      shellDigest: source, binding: binding, bundles: scope.claims,
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let bytes = try? encoder.encode(evidence) else { return nil }

    return Data(SHA256.hash(data: bytes))
  }

  private struct EditedShellClaim: Encodable {
    let owners: [String]
    let revision: UUID
    let originalPin: Data
    let shellDigest: Data
    let binding: KeyboardTriggers.Binding
    let bundles: [String?]
  }
}
