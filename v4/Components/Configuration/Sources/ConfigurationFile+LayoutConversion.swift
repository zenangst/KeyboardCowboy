import Commands
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Migration

extension ConfigurationFile {
  /// Keep archived review data off the route compiler's worker stack.
  public final class LayoutConversion: Codable, Sendable {
    public struct GlobalFallback: Codable, Sendable, Equatable {
      let id: String
      public let name: String
      public let bundle: String
      let digest: Data
    }

    public let globalFallback: GlobalFallback?
    public let sourceID: String
    public let original: String
    public let destination: String
    public let code: Int
    public let output: Bool
    let layoutDigest: Data
    let workflowDigest: Data

    fileprivate func replacingKey(in archive: LegacyJSON) -> LegacyJSON? {
      let data = Data(archive.source.utf8)
      guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data) else { return nil }

      let key: V3LayoutKey = output ? .playback : .trigger
      return key.replacing(original, with: destination, in: data).map(LegacyJSON.init)
    }

    init(
      globalFallback: GlobalFallback?,
      sourceID: String,
      original: String,
      destination: String,
      code: Int,
      output: Bool,
      layoutDigest: Data,
      workflowDigest: Data,
    ) {
      self.globalFallback = globalFallback
      self.sourceID = sourceID
      self.original = original
      self.destination = destination
      self.code = code
      self.output = output
      self.layoutDigest = layoutDigest
      self.workflowDigest = workflowDigest
    }
  }

  public struct LayoutPreview: Sendable {
    public let conversion: LayoutConversion
    public let blockers: [String]
    public let staged: ConfigurationFile?
    public let scopedAlternative: ConfigurationFile?
  }

  private struct LayoutCandidate {
    let conversion: LayoutConversion
    let signature: KeyboardTriggers.Signature?
    let bundle: String?
  }

  private struct LayoutConflictContext {
    let baseline: ConfigurationFile
    let copy: ConfigurationFile
    let address: ConfigurationWriter.WorkflowAddress
    let target: KeyCodeSystem.Layout.ShortcutLookup
    let fallback: LayoutConversion.GlobalFallback?
    let before: [String: ImportedKeyboardRoute]
    let expected: [String: ImportedKeyboardRoute]
  }

  public func previewLayoutConversion(
    at address: ConfigurationWriter.WorkflowAddress,
    sourceID: String,
    source: KeyCodeSystem.Layout.ShortcutLookup,
    target: KeyCodeSystem.Layout.ShortcutLookup,
  ) throws -> LayoutPreview {
    let before = legacyKeyboardRoutes(layout: target, requireMarker: true)
    let candidate = try layoutCandidate(at: address, sourceID: sourceID, source: source, target: target, before: before)
    let conversion = candidate.conversion
    let fallback = conversion.globalFallback
    var copy = self
    try copy.editWorkflow(at: address) { $0.reviewedLayoutConversion = conversion }
    var blockers = [String]()
    do {
      try copy.importOriginalKeyboardTrigger(at: address, layout: target)
    } catch {
      blockers.append(error.localizedDescription)
    }
    let expected = try copy.expectedLayoutRoutes(
      at: address,
      conversion: conversion,
      before: before,
      blockers: &blockers,
    )
    if copy.legacyKeyboardRoutes(layout: target, requireMarker: true) != expected {
      blockers.append("An existing reviewed shortcut would change.")
    }
    copy.requiresActivationReview = false
    var baseline = self
    baseline.requiresActivationReview = false
    var conflicts = copy.archivedConflicts(
      at: address,
      target: target,
      signature: candidate.signature,
      bundle: candidate.bundle,
      fallback: fallback,
    )
    conflicts.formUnion(layoutConflicts(.init(baseline: baseline, copy: copy, address: address, target: target,
                                              fallback: fallback, before: before, expected: expected)))
    blockers.append(contentsOf: conflictBlockers(conflicts))
    copy.requiresActivationReview = true
    let scoped = blockers.isEmpty && fallback != nil ? copy : nil
    if let fallback {
      blockers
        .append("\(fallback.name) owns this key globally. The scoped option replaces it only in \(fallback.bundle).")
    }
    return .init(
      conversion: conversion,
      blockers: blockers,
      staged: blockers.isEmpty ? copy : nil,
      scopedAlternative: scoped,
    )
  }

  private func conflictBlockers(_ conflicts: Set<String>) -> [String] {
    configurations.flatMap(\.groups).flatMap { group in
      group.keyboardClaimRows.filter { conflicts.contains($0.id) }.map { "Conflict: \(group.name) — \($0.name)" }
    }
  }

  private func layoutConflicts(
    _ context: LayoutConflictContext,
  ) -> Set<String> {
    var conflicts = Set<String>()
    for (held, shell) in [(false, false), (true, false), (false, true)] {
      let prior = context.baseline.legacyKeyboardRoutes(
        layout: context.target, requireMarker: false, heldOnly: held, shellOnly: shell,
      )
      let next = context.copy.legacyKeyboardRoutes(
        layout: context.target, requireMarker: false, heldOnly: held, shellOnly: shell,
      )
      for id in Set(prior.keys).union(next.keys) {
        guard id != context.address.workflowID, prior[id] != next[id] else { continue }

        let isExpectedFallback = !held && !shell && id == context.fallback?.id &&
          prior[id] == context.before[id] && next[id] == context.expected[id]
        if isExpectedFallback { continue }
        conflicts.insert(id)
      }
    }
    return conflicts
  }

  /// Keep large workflow and route temporaries out of the compiler's call stack.
  @inline(never) private func layoutCandidate(
    at address: ConfigurationWriter.WorkflowAddress,
    sourceID: String,
    source: KeyCodeSystem.Layout.ShortcutLookup,
    target: KeyCodeSystem.Layout.ShortcutLookup,
    before: [String: ImportedKeyboardRoute],
  ) throws -> LayoutCandidate {
    let workflow = try workflow(at: address)
    guard workflow.reviewedLayoutConversion == nil, workflow.importedKeyboardRoute == nil,
          let input = workflow.singleInput,
          !sourceID.isEmpty else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }

    let compiler = KeyboardTriggers.Compiler(lookup: target.triggerKeyCode)
    let output = compiler.signature(for: input) != nil
    let label: String
    let code: Int
    if output {
      guard let key = workflow.singleOutput, key.expectedKeyCode == nil, target.keyCode(for: key.label) == nil,
            let resolved = source.keyCode(for: key.label)
      else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }

      label = key.label
      code = resolved
    } else {
      guard let signature = KeyboardTriggers.Compiler(lookup: source.triggerKeyCode).signature(for: input) else {
        throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut
      }

      label = input.key
      code = Int(signature.keyCode)
    }
    guard label.count == 1,
          let destination = target.printableLabel(at: code)
    else { throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut }

    let physical = KeyboardTriggers.SavedShortcut(key: output ? input.key : destination, modifiers: input.modifiers)
    let signature = compiler.signature(for: physical)
    let bundle = configurations.first?.groups.first(where: { $0.id == address.groupID })?.originalKeyboardScope.bundle
    let fallback = !output && workflow.originalMenuBar != nil ? try globalFallback(
      bundle: bundle, signature: signature, before: before,
    ) : nil
    let conversion = try LayoutConversion(
      globalFallback: fallback,
      sourceID: sourceID,
      original: label,
      destination: destination,
      code: code,
      output: output,
      layoutDigest: target.fingerprint,
      workflowDigest: workflow.conversionDigest(),
    )
    return LayoutCandidate(conversion: conversion, signature: signature, bundle: bundle)
  }

  private func globalFallback(
    bundle: String?, signature: KeyboardTriggers.Signature?, before: [String: ImportedKeyboardRoute],
  ) throws -> LayoutConversion.GlobalFallback? {
    guard let bundle, let signature,
          let owner = before.first(where: { _, route in
            route.replacement != nil && route.keys.count == 1 && route.keys.first?.signature == signature &&
              route.allowedBundles.isEmpty && route.excludedBundleIdentifiers == nil
          }), let global = configurations.first?.groups.flatMap(\.workflows).first(where: { $0.id == owner.key })
    else { return nil }

    return try .init(id: global.id, name: global.name, bundle: bundle, digest: global.conversionDigest())
  }

  @inline(never) private func expectedLayoutRoutes(
    at address: ConfigurationWriter.WorkflowAddress,
    conversion: LayoutConversion,
    before: [String: ImportedKeyboardRoute],
    blockers: inout [String],
  ) throws -> [String: ImportedKeyboardRoute] {
    let workflow = try workflow(at: address)
    let route = workflow.importedKeyboardRoute
    let hasInvalidScope = route?.allowedBundles.count != 1 ||
      (conversion.output ? route?.usesPlaybackEdges != true : workflow.originalMenuBar == nil)
    if hasInvalidScope {
      blockers.append("Only a scoped native menu or reviewed key playback can be converted.")
    }
    var expected = before
    if let fallback = conversion.globalFallback { expected[fallback.id]?.excludedBundleIdentifiers = [fallback.bundle] }
    expected[address.workflowID] = route
    return expected
  }

  @inline(never) private func archivedConflicts(
    at address: ConfigurationWriter.WorkflowAddress,
    target: KeyCodeSystem.Layout.ShortcutLookup,
    signature: KeyboardTriggers.Signature?,
    bundle: String?,
    fallback: LayoutConversion.GlobalFallback?,
  ) -> Set<String> {
    let compiler = KeyboardTriggers.Compiler(lookup: target.triggerKeyCode)
    var conflicts = Set<String>()
    // A losing archived claim may not appear in either proposal map.
    if let signature, let bundle {
      for group in applyingLayoutConversions(target).configurations.flatMap(\.groups) where group.isEnabled {
        let scope = group.originalKeyboardScope
        guard scope.claims.contains(bundle) || (scope.claims.contains(nil) && scope.excluded?.contains(bundle) != true)
        else { continue }

        for peer in group.keyboardClaimRows where peer.isEnabled &&
          peer.id != address.workflowID && peer.id != fallback?.id {
          if let key = peer.singleInput, compiler.signature(for: key) == signature { conflicts.insert(peer.id) }
        }
      }
    }
    return conflicts
  }

  /// The compiler sees translated labels. The document and its archived bytes never do.
  func applyingLayoutConversions(_ layout: KeyCodeSystem.Layout.ShortcutLookup) -> Self {
    guard configurations.count == 1 else { return self }

    var copy = self
    for (g, group) in configurations[0].groups.enumerated() {
      for (w, workflow) in group.workflows.enumerated() {
        guard let conversion = workflow.reviewedLayoutConversion else { continue }

        if let fallback = conversion.globalFallback {
          guard group.isEnabled, workflow.isEnabled, group.originalKeyboardScope.claims == [fallback.bundle],
                let owner = configurations[0].groups.first(where: { $0.workflows.contains { $0.id == fallback.id } }),
                owner.isEnabled, !owner.hasApplicationScope, !owner.hasUserModes,
                let global = owner.workflows.first(where: { $0.id == fallback.id }), global.isEnabled,
                global.importedKeyboardRoute?.replacement != nil, (try? global.conversionDigest()) == fallback.digest
          else {
            copy.configurations[0].groups[g].workflows[w].importedKeyboardRoute = nil
            continue
          }
        }
        if let translated = workflow.translated(conversion, layout: layout) {
          copy.configurations[0].groups[g].workflows[w] = translated
        } else {
          copy.configurations[0].groups[g].workflows[w].importedKeyboardRoute = nil
        }
      }
    }
    return copy
  }
}

extension ConfigurationDocument.Workflow {
  func conversionDigest() throws -> Data {
    var copy = self
    copy.importedKeyboardRoute = nil
    copy.reviewedLayoutConversion = nil
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try Data(SHA256.hash(data: encoder.encode(copy)))
  }

  public func needsLayoutReview(on layout: KeyCodeSystem.Layout.ShortcutLookup) -> Bool {
    guard reviewedLayoutConversion == nil, importedKeyboardRoute == nil, let input = singleInput else { return false }

    if KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode).signature(for: input) == nil {
      return input.key.count == 1
    }
    guard let key = singleOutput, key.expectedKeyCode == nil else { return false }

    return layout.keyCode(for: key.label) == nil
  }
}

private extension ConfigurationDocument.Workflow {
  var singleInput: KeyboardTriggers.SavedShortcut? {
    if let keyboardBinding {
      return keyboardBinding.shortcuts.count == 1 ? keyboardBinding.savedShortcuts.first : nil
    }
    return trigger?.singleShortcut(for: .layoutInspection)
  }

  var singleOutput: Command.KeyboardSequence.LayoutPlayback.Key? {
    let rows = commands.filter(\.isEffectivelyEnabled)
    guard rows.count == 1, case let .keyboardSequence(sequence) = rows[0].content,
          let keys = sequence.layoutPlayback?.keys, keys.count == 1 else { return nil }

    return keys[0]
  }

  func translated(
    _ conversion: ConfigurationFile.LayoutConversion,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) -> Self? {
    guard layout.fingerprint == conversion.layoutDigest,
          layout.printableLabel(at: conversion.code) == conversion.destination,
          (try? conversionDigest()) == conversion.workflowDigest, let input = singleInput else { return nil }

    var copy = self
    if !conversion.output {
      guard originalMenuBar != nil, input.key == conversion.original,
            KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode).signature(for: input) == nil else { return nil }

      if var binding = copy.keyboardBinding, binding.shortcuts.count == 1 {
        binding.shortcuts[0].key = conversion.destination
        copy.keyboardBinding = binding
      } else {
        guard let trigger, let updated = conversion.replacingKey(in: trigger) else { return nil }

        copy.trigger = updated
      }
    } else {
      guard let index = commands.firstIndex(where: \.isEffectivelyEnabled),
            singleOutput?.label == conversion.original, layout.keyCode(for: conversion.original) == nil,
            let updated = commands[index].translatedOutput(conversion) else { return nil }

      copy.commands[index] = updated
    }
    return copy
  }
}

private extension ConfigurationDocument.CommandRow {
  func translatedOutput(_ conversion: ConfigurationFile.LayoutConversion) -> Self? {
    guard case let .keyboardSequence(saved) = content else { return nil }

    if isNativeKeyboardOutput, let playback = saved.layoutPlayback, playback.keys.count == 1 {
      var key = playback.keys[0]
      key.label = conversion.destination
      let output = Command.KeyboardSequence.LayoutPlayback(keys: [key], iterations: playback.iterations)
      return .init(
        id: id, name: name, isEnabled: isEnabled, kind: kind,
        content: .keyboardSequence(.init(layoutPlayback: output, meta: saved.meta)),
      )
    }
    guard let payload = legacyPayload,
          let original = try? V3KeyboardCommand.archivedEditingSequence(payload.source),
          original == saved || original.reviewedPlayback == saved,
          let updated = conversion.replacingKey(in: payload),
          let updatedSequence = try? V3KeyboardCommand.archivedEditingSequence(updated.source) else { return nil }

    return .init(
      id: id, name: name, isEnabled: isEnabled, kind: kind,
      content: .keyboardSequence(updatedSequence),
      legacyPayload: updated,
    )
  }
}
