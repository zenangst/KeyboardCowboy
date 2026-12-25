import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler.ClaimCandidate {
  @inline(never) func compileSpecialRoute() -> Bool {
    if owner.heldOnly {
      compileHeld()
      return true
    }
    if compileNotified() { return true }
    return compileTimed()
  }

  private func compileHeld() {
    guard root.flags == CGEventFlags.maskNonCoalesced.rawValue, source.keyboardOnly, let options,
          options.present == [.allowRepeat, .holdDuration, .keepLastPartialMatch],
          workflow.legacyLeaderDelay != nil,
          options.validPartialMatch, options.keepLastPartialMatch == true,
          options.validRepeat, options.allowRepeat == false,
          shortcuts.count == 2, source.knownChords, source.omitsModifiers, signatures.count == 2,
          let leaf = signatures.last, leaf.flags == root.flags, scope.supported, !group.hasApplicationScope,
          !group.hasUserModes, owner.counts[workflow.id] == 1,
          let target = workflow.originalReplacement(layout: owner.layout, allowFixed: true),
          target.flags == root.flags else { return }

    route = .init(
      keys: zip(shortcuts, signatures).map { .init(display: $0.key, code: $1.keyCode, flags: $1.flags) },
      bundleIdentifier: nil,
      replacement: target,
    )
  }

  private func compileNotified() -> Bool {
    guard ordinaryChord, source.keyboardOnly, options?.present.isEmpty == true,
          !group.hasApplicationScope, !group.hasUserModes,
          group.legacyFields == nil, owner.counts[workflow.id] == 1, !workflow.id.isEmpty,
          workflow.applicationActivationBundleID == nil, workflow.applicationCompanionActivation == nil,
          source.knownChords,
          shortcuts[0].modifiers.contains(where: { $0 != .function }),
          shortcuts[0].key.hasPrefix("F"), KeyCodeSystem.specialKeys[Int(root.keyCode)] == shortcuts[0].key,
          let sequence = workflow.originalGeneratedKeyboardSequence(
            layout: owner.layout,
            allowReturn: false,
            allowNotification: true,
          ),
          sequence.meta.notification != nil, sequence.meta.id == workflow.commands.first?.id,
          let keys = sequence.layoutPlayback?.keys, keys.count == 1, !keys[0].modifiers.isEmpty,
          let output = ConfigurationDocument.Workflow.replacementKey(keys[0], layout: owner.layout)
    else { return false }

    // v3 rewrites the physical down/up and generates only repeat downs for a single saved key.
    let display = (shortcuts[0].modifiers.map(\.rawValue) + [shortcuts[0].key]).joined(separator: " ")
    owner.notifiedReplacements[workflow.id] = .init(
      keys: [.init(display: display, code: root.keyCode, flags: root.flags)],
      bundleIdentifier: nil,
      replacement: output,
      replacementNotification: sequence.meta,
      dispatchesRepeat: true,
    )
    return true
  }

  private func compileTimed() -> Bool {
    guard source.keyboardOnly, let options,
          options.present.isSubset(of: [.allowRepeat, .holdDuration, .keepLastPartialMatch]) ||
          (options.present == [.allowRepeat, .leaderKey] &&
            options.leaderKey == true),
          options.validPartialMatch, options.validRepeat, options.allowRepeat == false,
          scope.supported, let bundle = scope.bundle,
          options.present.contains(.leaderKey) || (scope.claims.count == 1 && (workflow.legacyLeaderDelay ?? 0) > 0),
          owner.counts[workflow.id] == 1, !workflow.id.isEmpty, workflow.applicationActivationBundleID == nil,
          workflow.applicationCompanionActivation == nil,
          shortcuts.count == 2, source.knownChords,
          signatures.count == 2, signatures[0].keyCode != signatures[1].keyCode,
          signatures.allSatisfy({ $0.keyCode <= 50 }),
          (timedMenu && !timedFunctionMenu) || workflow.originalOpenDestination?.literalURL?
            .scheme == "https" ||
            (
              keyboardSequence != nil && !options.present.contains(.leaderKey) && options.keepLastPartialMatch ==
                true &&
                signatures.allSatisfy { $0.workflowSignature.flags == 0 }
            ) else { return false }

    owner.timedSequences[workflow.id] = .init(
      keys: zip(shortcuts, signatures).map { shortcut, signature in
        .init(
          display: (shortcut.modifiers.map(\.rawValue) + [shortcut.key]).joined(separator: " "),
          code: signature.keyCode,
          flags: signature.flags,
        )
      },
      bundleIdentifier: bundle,
      generatedKeyboardSequence: keyboardSequence,
      prefixHoldMilliseconds: workflow.legacyLeaderDelay,
      leaderKey: options.leaderKey,
    )
    if timedMenu { owner.timedSequences[workflow.id]?.menuHoldDuration = options.holdDuration }
    return true
  }

  @inline(never) func ordinaryRouteFields() -> KeyboardTriggers.ClaimOptions? {
    guard source.keyboardOnly, let options,
          keypadText || sheet != nil || searchKey != nil || modeSwitch != nil ||
          options.present.isSubset(of: [.allowRepeat]) ||
          passthroughMenu || (timedMenu && signatures.count == 1) || timedFunctionMenu || nestedMenu ||
          (timedPlayback && playback != nil) || timedFunctionTap || timedCycle || (timedSerial && pair != nil) ||
          (keyboardSequence == nil && sharedDestinationSequence && workflow.legacyLeaderDelay != nil &&
            options.present.isSubset(of: [.allowRepeat, .holdDuration])) ||
          (replacement != nil && workflow.legacyLeaderDelay != nil && scope.supported && scope.claims.count == 1 &&
            options.present.isSubset(of: [.allowRepeat, .holdDuration])),
          options.validRepeat,
          signatures.count == shortcuts.count, (1 ... 32).contains(signatures.count),
          keypadText || signatures
            .allSatisfy({ $0.keyCode <= 50 }) || ((timedMenu || passthroughMenu) && root.keyCode == kVK_Escape) ||
            (ordinaryScopedChord && KeyCodeSystem.keypad
              .contains(Int(root.keyCode)) && (replacement != nil || chain != nil)) ||
            ((text != nil || sharedOutput != nil || sharedPair) && signatures.count == 2 && root
              .keyCode == kVK_Escape && signatures[1].keyCode <= 50),
          source.knownChords,
          scope.supported || (replacement != nil && scope.excluded != nil && !group.hasUserModes),
          scope.claims
            .count == 1 || sheet != nil || replacement != nil || savedFocus != nil || hide != nil || isMenu ||
            keyboardSequence != nil || playback != nil || sharedOutput != nil,
          owner.counts[workflow.id] == 1, !workflow.id.isEmpty,
          workflow
            .isOrdinaryOriginalKeyboardAction || relocation != nil || macro != nil || switcher != nil ||
            replacement !=
            nil || keyTap != nil || spaceOpen != nil || systemAction != nil || isMenu || openDestination ||
            sharedDestinationSequence || hide != nil ||
            applicationSequence || text != nil || pair != nil || searchKey != nil || playback != nil ||
            sharedOutput !=
            nil || button != nil || predicate != nil || sheet != nil || resize != nil || tidy != nil ||
            modeSwitch !=
            nil ||
            (functionLeaf && dismissalBridge != nil) ||
            (owner.preferred.contains(group.id) && workflow.hasNativeImportedKeyboardAction),
          workflow.applicationActivationBundleID == nil,
          workflow.applicationCompanionActivation == nil else { return nil }

    return options
  }

  @inline(never) func compileOrdinaryRoute(_ options: KeyboardTriggers.ClaimOptions) {
    let dispatchesRepeat =
      ((replacement != nil || playback != nil || pair != nil || resize != nil || timedMenu || passthroughMenu ||
          sharedMenuLeaf) && options.allowRepeat != false) ||
      (keyboardSequence != nil && repeatGeneratedSequence)
    route = ImportedKeyboardRoute(
      keys: zip(shortcuts, signatures).map { shortcut, signature in
        .init(
          display: (shortcut.modifiers.map(\.rawValue) + [shortcut.key]).joined(separator: " "),
          code: signature.keyCode,
          flags: signature.flags,
        )
      },
      bundleIdentifier: scope.bundle,
      additionalBundleIdentifiers: scope.claims.count > 1 ? scope.claims.dropFirst().compactMap(\.self) : nil,
      excludedBundleIdentifiers: scope.excluded,
      replacement: replacement,
      keyTap: keyTap,
      generatedKeyboardSequence: keyboardSequence ?? playback ?? newWindow?.0,
      newWindowTiling: newWindow?.1,
      dispatchesRepeat: dispatchesRepeat ? true : nil,
      switchSpaceBundleIdentifier: (spaceOpen ?? webAppOpen)?.application.bundleIdentifier,
      application: hide,
      applicationMenu: applicationMenu,
      systemAction: systemAction,
    )
    route?.applicationScript = applicationScript
    route?.textDigest = text
    route?.relocatedOpen = relocation
    if functionBridge || webBridge { route?.wrapperOpen = wrapper }
    route?.menuNoticeDigest = noticeDigest
    route?.navigationMacro = macro
    route?.reviewedButton = button
    if button?.role == .staticText, buttonPair == nil {
      route?.reviewedButton?.searchScope = workflow.importedKeyboardRoute?.reviewedButton?.searchScope
      route?.reviewedButton?.preferredSidebarRow = workflow.importedKeyboardRoute?.reviewedButton?
        .preferredSidebarRow
    }
    route?.buttonPredicate = predicate
    if predicate != nil { route?.buttonPredicateDigest = workflow.commands.first?.buttonPredicateDigest }
    route?.sheetHandoff = sheet
    route?.followUpButton = buttonPair?.1
    route?.reviewedResize = resize
    route?.remainingResizes = chain.map { Array($0.dropFirst()) }
    applyHandoff()
  }

  private func applyHandoff() {
    route?.keyboardPairDigest = pair ?? searchKey
    if searchKey != nil { route?.serialSelectionSearch = true }
    if pair != nil { applyPair() }
    if passthroughMenu { route?.menuPassthrough = true }
    if sharedMenuLeaf { route?.sharedMenuLeaf = true }
    // Queued taps without an ordinary app scope still need an exact prior review.
    if keyTap != nil, !ordinaryScopedChord, workflow.importedKeyboardRoute != route { route = nil }
    guard let kind = savedFocus?.kind else { return }

    // Only archived global cycles predate the selector review field.
    if workflow.commands.first?.legacyPayload != nil,
       kind == .moveFocusToNextWindowGlobal || kind == .moveFocusToPreviousWindowGlobal { return }

    route?.windowFocusKind = kind
  }

  private func applyPair() {
    if workflow.execution == "concurrent" {
      if workflow.commands.first(where: \.isEffectivelyEnabled)?.isKeyboardClaim == true {
        route?.concurrentKeys = true
      } else if workflow.commands.last(where: \.isEffectivelyEnabled)?.isKeyboardClaim == true {
        route?.concurrentMenuKey = true
      } else if workflow.commands.last(where: \.isEffectivelyEnabled)?.kind == "textCommand" {
        route?.concurrentSelection = true
        route?.dispatchesRepeat = nil
      } else { route?.concurrentMenus = true }
    }
    let first = workflow.commands.first(where: \.isEffectivelyEnabled)
    let last = workflow.commands.last(where: \.isEffectivelyEnabled)
    if case let .application(open) = first?.content { route?.reopenPath = open.application.path }
    if case let .windowTiling(tile) = last?.content { route?.newWindowTiling = tile.kind }
    guard first?.kind == "menuBarCommand",
          let row = workflow.commands.last(where: { $0.isEffectivelyEnabled && $0.kind == "textCommand" }),
          case let .text(command) = row.content, case let .insertText(insertion) = command.kind else { return }

    route?.searchFieldText = insertion.input
  }
}
