import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler {
  struct TriggerPath {
    let group: ConfigurationDocument.Group
    let workflow: ConfigurationDocument.Workflow
    let scope: ConfigurationDocument.Group.KeyboardScope
    let envelope: [String: Any]
    let fields: [String: Any]?
    let raw: [[String: Any]]
    let shortcuts: [KeyboardTriggers.SavedShortcut]
    let signatures: [KeyboardTriggers.Signature]
    let root: KeyboardTriggers.Signature
    let sameModifiers: Bool
  }

  struct ContinuationPaths {
    var incoming: [ImportedKeyboardRoute.Key]?
    var playback: [ImportedKeyboardRoute.Key]?
    var window: [ImportedKeyboardRoute.Key]?
  }

  private func isScopedPassthrough(_ source: TriggerPath) -> Bool {
    let workflow = source.workflow
    guard source.scope.bundle != nil, source.scope.claims.count > 1, source.sameModifiers,
          source.signatures.count == 2, source.root.workflowSignature.flags == CGEventFlags.maskControl.rawValue,
          !preferred.contains(source.group.id), source.group.userModes == nil, workflow.importedKeyboardRoute == nil,
          workflow.commands.count == 1, workflow.commands[0].isNativeKeyboardOutput,
          workflow.commands[0].isEffectivelyEnabled, let fields = source.fields,
          Set(fields.keys) == ["shortcuts", "allowRepeat", "passthrough"],
          let pass = fields["passthrough"], CFGetTypeID(pass as CFTypeRef) == CFBooleanGetTypeID(),
          let repeats = fields["allowRepeat"], CFGetTypeID(repeats as CFTypeRef) == CFBooleanGetTypeID()
    else { return false }

    return pass as? Bool == true && repeats as? Bool == false
  }

  private func continuationPaths(_ source: TriggerPath) -> ContinuationPaths {
    let group = source.group
    let workflow = source.workflow
    let scope = source.scope
    let shortcuts = source.shortcuts
    let signatures = source.signatures
    let root = source.root
    let sameModifiers = source.sameModifiers
    // A global two-stroke continuation may change modifiers (e.g. Fn to Command).
    let playbackPrefix = group.rule == nil && !preferred.contains(group.id) && shortcuts.count == 2 &&
      shortcuts.allSatisfy { !$0.modifiers.isEmpty }
    let passthrough = isScopedPassthrough(source)
    guard !heldOnly, !shellOnly, source.envelope.count == 1, scope.supported, counts[workflow.id] == 1,
          let fields = source.fields, (2 ... 3).contains(shortcuts.count), signatures.count == shortcuts.count,
          !signatures.dropFirst().contains(root),
          source.raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) }),
          passthrough || playbackPrefix || signatures
            .allSatisfy({ $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue }) ||
            ((scope.bundle != nil || signatures.count == 2) && scope.claims.count == 1 && !preferred
              .contains(group.id) &&
              root.workflowSignature.flags != 0 && sameModifiers &&
              (Set(fields.keys).isSubset(of: ["shortcuts", "allowRepeat"]) ||
                (scope.bundle != nil && signatures.count == 2 && Set(fields.keys) == [
                  "shortcuts",
                  "holdDuration",
                ])))
    else { return .init() }

    let path: [ImportedKeyboardRoute.Key] = zip(shortcuts, signatures).map { shortcut, signature in
      .init(
        display: (shortcut.modifiers.map(\.rawValue) + [shortcut.key]).joined(separator: " "),
        code: signature.keyCode,
        flags: signature.flags,
      )
    }
    if passthrough {
      // Observation only: this path must never make the pass-through workflow executable.
      passthroughPaths[workflow.id] = path
      return .init()
    }
    let repeatFlag = fields["allowRepeat"].map { CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() } ?? true
    if Set(fields.keys).isSubset(of: ["shortcuts", "allowRepeat"]), repeatFlag {
      return .init(incoming: sameModifiers ? path : nil, playback: playbackPrefix ? path : nil)
    }
    guard let bundle = scope.bundle, scope.claims.count == 1, !preferred.contains(group.id),
          Set(fields.keys) == ["shortcuts", "holdDuration"], workflow.legacyLeaderDelay != nil else { return .init() }

    if path.count == 2 { timedPrefixes[signatures[1]] = (bundle, path[0]) }
    return .init(window: Set(signatures).count == 3 ? path : nil)
  }

  @inline(never) func collectContinuations(_ source: TriggerPath) -> ContinuationPaths? {
    let paths = continuationPaths(source)
    let scope = source.scope
    let workflow = source.workflow
    let signatures = source.signatures
    let shortcuts = source.shortcuts
    let root = source.root
    if shortcuts.dropFirst()
      .contains(where: { $0.key == "any" }) { wildcardContinuationScopes.formUnion(scope.claims) }
    if shellOnly, !wildcardContinuationScopes.isEmpty { return nil }
    for key in signatures.dropFirst() {
      continuationScopes[key, default: []].formUnion(scope.claims)
      if !heldOnly, !shellOnly { recordIncoming(paths, for: key, source: source) }
      if scope.claims.contains(nil) { globalContinuations[key, default: []].insert(workflow.id) }
      if key != root { otherPrefixScopes[key, default: []].formUnion(scope.claims) }
      if shellOnly {
        recordScriptPrefix(key, source: source)
        recordPrecedingKey(key, source: source)
      }
    }
    recordGlobalRoots(source)
    return paths
  }

  private func recordIncoming(_ paths: ContinuationPaths, for key: KeyboardTriggers.Signature, source: TriggerPath) {
    for bundle in source.scope.claims {
      incomingPaths[key, default: []].append(.init(
        bundle: bundle, path: paths.incoming, playback: paths.playback, id: source.workflow.id,
      ))
      if key != source.root {
        let path = key == source.signatures.last ? paths.window : nil
        incomingWindowPaths[key, default: []].append((bundle, path))
      }
    }
  }

  private func recordGlobalRoots(_ source: TriggerPath) {
    let scope = source.scope
    let workflow = source.workflow
    let signatures = source.signatures
    let shortcuts = source.shortcuts
    let root = source.root
    if !heldOnly, !shellOnly, scope.claims.contains(nil), signatures.count > 1 {
      if signatures.count == shortcuts.count {
        precedingGlobalRoots[signatures[1], default: []].insert(root)
        unguardableGlobalContinuations.formUnion(signatures.dropFirst(2))
      } else {
        unguardableGlobalContinuations.formUnion(signatures.dropFirst())
      }
    }
    if source.group.generatedModifiers(for: workflow) != nil {
      workspaceOwners[root.keyCode, default: []].insert(workflow.id)
      workspaceRootFlags[root.keyCode, default: []].insert(shortcuts.count == 1 ? root.flags : 0)
      if shortcuts.count > 1, let terminal = signatures.last {
        workspaceOwners[terminal.keyCode, default: []].insert(workflow.id)
        // v3 also generates modified terminals after a workspace sequence's prefix.
        workspaceRootFlags[terminal.keyCode, default: []].insert(0)
      }
    }
  }

  private func recordScriptPrefix(_ key: KeyboardTriggers.Signature, source: TriggerPath) {
    let scope = source.scope
    let root = source.root
    guard scope.supported, scope.bundle != nil, !preferred.contains(source.group.id), source.envelope.count == 1,
          source.shortcuts.count == 2, source.signatures.count == 2, key != root, let prefix = source.shortcuts.first,
          !prefix.modifiers.isEmpty, let fields = source.fields,
          Set(fields.keys) == ["shortcuts"] ||
          (Set(fields.keys) == ["shortcuts", "holdDuration"] && source.workflow.legacyLeaderDelay != nil),
          source.raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) })
    else {
      uncertainPrefixes[key, default: []].formUnion(scope.claims)
      return
    }

    for bundle in scope.claims.compactMap(\.self) {
      if let prior = scriptPrefixes[key]?[bundle], prior.signature != root {
        uncertainPrefixes[key, default: []].insert(bundle)
      }
      scriptPrefixes[key, default: [:]][bundle] = .init(
        display: (prefix.modifiers.map(\.rawValue) + [prefix.key]).joined(separator: " "),
        code: root.keyCode,
        flags: root.flags,
      )
    }
  }

  private func recordPrecedingKey(_ key: KeyboardTriggers.Signature, source: TriggerPath) {
    let scope = source.scope
    let root = source.root
    guard source.shortcuts.count == 2, source.signatures.count == 2, key != root,
          let fields = source.fields, Set(fields.keys).isSubset(of: ["shortcuts", "allowRepeat"]) ||
          (scope.supported && scope.bundle != nil && source.envelope.count == 1 &&
            Set(fields.keys) == ["shortcuts", "allowRepeat", "holdDuration"] &&
            CFGetTypeID(fields["allowRepeat"] as CFTypeRef) == CFBooleanGetTypeID() &&
            source.raw.allSatisfy { Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) } &&
            fields["allowRepeat"] as? Bool == false && source.workflow.legacyLeaderDelay != nil),
          let prefix = source.shortcuts.first
    else {
      complexContinuationScopes[key, default: []].formUnion(scope.claims)
      return
    }

    let preceding = ImportedKeyboardRoute.Key(
      display: (prefix.modifiers.map(\.rawValue) + [prefix.key]).joined(separator: " "),
      code: root.keyCode,
      flags: root.flags,
    )
    if precedingKeys[key]?.contains(where: { $0.signature == root }) != true {
      precedingKeys[key, default: []].append(preceding)
    }
  }

  func collectModeBindings(_ source: TriggerPath) {
    guard !heldOnly, !shellOnly else { return }

    recordModeBridge(source)
    let root = source.root
    let scope = source.scope
    let workflow = source.workflow
    guard root.keyCode == kVK_Escape, root.workflowSignature.flags == 0,
          let bundle = scope.bundle, scope.claims.count == 1, counts[workflow.id] == 1,
          let mode = file.originalModeExit(source.group, workflow, configurationID: configuration.id)
    else { return }

    modeExits[workflow.id] = .init(
      keys: [.init(display: source.shortcuts[0].key, code: root.keyCode, flags: root.flags)],
      bundleIdentifier: bundle,
      disableModeID: mode,
    )
  }

  private func recordModeBridge(_ source: TriggerPath) {
    let group = source.group
    let workflow = source.workflow
    let root = source.root
    let shortcuts = source.shortcuts
    guard group.rule == nil, group.legacyFields == nil, !preferred.contains(group.id),
          counts[workflow.id] == 1, !workflow.id.isEmpty, source.envelope.count == 1, let fields = source.fields,
          Set(fields.keys) == ["shortcuts", "allowRepeat"], let repeats = fields["allowRepeat"] as? NSNumber,
          CFGetTypeID(repeats) == CFBooleanGetTypeID(), !repeats.boolValue,
          shortcuts.count == 1, root.keyCode <= 50, !shortcuts[0].modifiers.isEmpty,
          Set(source.raw[0].keys).isSubset(of: ["id", "key", "modifiers"]),
          workflow.applicationActivationBundleID == nil, workflow.applicationCompanionActivation == nil
    else { return }

    let display = (shortcuts[0].modifiers.map(\.rawValue) + [shortcuts[0].key]).joined(separator: " ")
    let key = ImportedKeyboardRoute.Key(display: display, code: root.keyCode, flags: root.flags)
    if let mode = file.singleLegacyMode(group, configurationID: configuration.id) {
      modeClaims[workflow.id] = mode
      guard workflow.commands.filter(\.isEffectivelyEnabled).allSatisfy(\.isKeyboardClaim),
            let digest = workflow.originalKeyboardPairDigest(layout: layout, allowTriple: false)
      else { return }

      modePairs[workflow.id] = .init(
        keys: [key],
        bundleIdentifier: nil,
        requiredModeID: mode,
        keyboardPairDigest: digest,
      )
      return
    }
    guard group.userModes == nil, root.flags & CGEventFlags.maskSecondaryFn.rawValue != 0,
          workflow.keyboardActivation == nil, workflow.keyboardModeActivation == nil,
          workflow.keyboardSequenceActivation == nil,
          workflow.reviewedOriginalKeyCode == nil,
          let source = workflow.commands.first?.keyboardReviewSource,
          let bridge = workflow.focusBridgeKind.map(NativeBridge.focus) ?? workflow.spaceBridgeAction
            .map(NativeBridge.space)
    else { return }

    nativeBridges[workflow.id] = .init(
      key: key,
      kind: bridge,
      digest: Data(SHA256.hash(data: Data(source.utf8))),
    )
  }
}
