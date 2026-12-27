import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler.ClaimCandidate {
  @inline(never) func compileShellRoute() {
    let reservedLeaf = !group.hasApplicationScope && plainFunctionPath &&
      Set(signatures).count == signatures.count && owner.installedRoots.contains(root)
    let applicationScript = workflow.originalApplicationScript
    let compiled = isCompiled(reservedLeaf)
    let isolated = isolatedShortcut()
    let shortcut = isShortcut(isolated, reservedLeaf: reservedLeaf)
    let validPhysicalPath = (shortcuts.count > 2 || shortcuts.allSatisfy { !$0.modifiers.isEmpty }) &&
      signatures.allSatisfy { $0.keyCode <= 50 }
    let selectedRow = applicationScript.flatMap { sequence in
      workflow.commands.first { $0.id == sequence.script.meta.id }
    } ?? workflow.commands.first
    guard !owner.file.requiresActivationReview, source.keyboardOnly,
          compiled || shortcut || inheritedLeaf || timedShell || scopedPair ||
          explicitOnce && (shortcuts.count <= 2 || !group.hasApplicationScope),
          (1 ... 4).contains(shortcuts.count), signatures.count == shortcuts.count, source.knownChords,
          applicationScript != nil || scopedPair || shortcut && isolated || validPhysicalPath,
          scope.supported, owner.counts[workflow.id] == 1,
          workflow.legacyFields == nil, workflow.metadata == nil, workflow.keyboardShortcuts == nil,
          workflow.applicationActivationBundleID == nil, workflow.applicationCompanionActivation == nil,
          workflow.importedKeyboardRoute == nil ||
          workflow.importedKeyboardRoute?.applicationScript == applicationScript, workflow
          .reviewedOriginalKeyCode == nil,
          workflow.keyboardActivation == nil, workflow.keyboardModeActivation == nil,
          workflow.keyboardSequenceActivation == nil,
          let row = selectedRow, row.isEffectivelyEnabled,
          shortcut || compiled || row.hasShellClaimEvidence || hasMigratedShellClaimEvidence(row),
          compiled || shortcut ||
          (shortcuts.count == 1 && scope.bundle != nil && workflow.originalCopyHandoff(layout: owner.layout) != nil) ||
          (workflow.commands
            .count == 1 &&
            (workflow
              .execution == "serial" || timedShell || scopedPair ||
              (shortcuts.count > 2 && workflow.execution == "concurrent")) && row.inlineShellRevision != nil && row
            .editableLiteralInlineShell != nil &&
            workflow.executionSupport.literalInlineShellCommandIDsRequiringApproval == [row.id]) ||
          (workflow.commands.count == 1 && ["serial", "concurrent"].contains(workflow.execution) && row
            .originalInlineAppleScript != nil &&
            workflow.executionSupport.isRunnable) ||
          (applicationScript != nil && workflow.executionSupport.isRunnable) else { return }

    if shortcut || (compiled && reservedLeaf) { owner.pinnedLeaves.insert(workflow.id) }
    route = .init(keys: zip(shortcuts, signatures).map { shortcut, signature in
      .init(
        display: (shortcut.modifiers.map(\.rawValue) + [shortcut.key]).joined(separator: " "),
        code: signature.keyCode,
        flags: signature.flags,
      )
    }, bundleIdentifier: scope.bundle)
    route?.applicationScript = applicationScript
    if timedShell { route?.prefixHoldMilliseconds = controlDelay }
    if scopedPair { route?.isolatedShellContinuations = [] }
  }

  private func isolatedShortcut() -> Bool {
    // A pinned Shortcut may own an isolated numbered function key, never a sequence prefix.
    let functionKey = shortcuts.count == 1 && shortcuts[0].modifiers.isEmpty &&
      shortcuts[0].key.hasPrefix("F") && KeyCodeSystem.specialKeys[Int(root.keyCode)] == shortcuts[0].key
    let shortcutPair = shortcuts.count == 2 && shortcuts[0].key == "Space" &&
      (shortcuts[0].modifiers == [.rightShift] || shortcuts[0].modifiers == [.leftShift]) &&
      shortcuts[1].modifiers.isEmpty && shortcuts[1].key.utf8.count == 1 &&
      shortcuts[1].key.first?.isLetter == true && signatures.last?.keyCode != root.keyCode
    return functionKey || shortcutPair
  }

  private func isCompiled(_ reservedLeaf: Bool) -> Bool {
    guard workflow.commands.count == 1, let row = workflow.commands.first,
          let script = row.reviewedAppleScriptFile, row.legacyPayload != nil ||
          (row.keyboardScriptDigest != nil && row.keyboardScriptDigest == ConfigurationDocument.CommandRow
            .scriptDigest(script)) else { return false }

    return !group.hasUserModes && group.legacyFields == nil &&
      (reservedLeaf ||
        (scope.bundle != nil && scope.claims.count == 1 && shortcuts.count == 1 && !shortcuts[0].modifiers
          .isEmpty)) &&
      options?.present.isEmpty == true && workflow.execution == "concurrent" && workflow.executionSupport.isRunnable
  }

  private func isShortcut(_ isolated: Bool, reservedLeaf: Bool) -> Bool {
    !group.hasApplicationScope && !group.hasUserModes && group.legacyFields == nil &&
      (isolated || (reservedLeaf && signatures.count == 3)) &&
      options?.present.isSubset(of: [.allowRepeat]) == true && options?.validRepeat == true &&
      workflow.execution == "concurrent" && workflow.commands.count == 1 && workflow.commands[0]
      .keyboardShortcutTarget != nil
  }

  /// v3 never caches repeat execution for a script. Only fill a reserved leaf, never arm a prefix.
  private var inheritedLeaf: Bool {
    shortcuts.count > 2 && owner.installedRoots
      .contains(root) && (!group.hasApplicationScope || (scope.bundle != nil && shortcuts.count == 3)) &&
      options?.present.isEmpty == true && workflow.hasPinnedInlineShell
  }

  private var timedShell: Bool {
    (controlDelay ?? 0) > 0 && options?.present.count == 1 && shortcuts.count == 2 &&
      shortcuts[0].modifiers == shortcuts[1].modifiers && owner.installedRoots.contains(root) &&
      !group.hasUserModes && group.legacyFields == nil && workflow.execution == "concurrent" && workflow
      .hasPinnedInlineShell
  }

  private var scopedPair: Bool {
    scope.bundle != nil && scope.claims.count == 1 && owner.installedRoots.contains(root) &&
      shortcuts.count == 2 && options?.present.isEmpty == true && shortcuts
      .allSatisfy { $0.modifiers == [.function] } &&
      (root.keyCode <= 50 || root.keyCode == kVK_Escape) && signatures.last
      .map { $0.keyCode <= 50 && $0 != root } == true &&
      !group.hasUserModes && group.legacyFields == nil && workflow.execution == "concurrent" && workflow
      .hasPinnedInlineShell
  }

  private var explicitOnce: Bool {
    options?.present == [.allowRepeat] && options?.validRepeat == true && options?.allowRepeat == false
  }

  private func hasMigratedShellClaimEvidence(_ row: ConfigurationDocument.CommandRow) -> Bool {
    guard explicitOnce, let digest = row.migratedShellClaimDigest else { return false }

    return digest == workflow.editedShellClaimDigest(configurationID: owner.configuration.id, group: group)
  }
}

private extension ConfigurationDocument.CommandRow {
  var hasShellClaimEvidence: Bool {
    if legacyPayload != nil || pinnedShell != nil { return true }
    guard let keyboardScriptDigest, let script = originalInlineAppleScript else { return false }

    return keyboardScriptDigest == Self.scriptDigest(script)
  }
}
