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
    guard root.flags == CGEventFlags.maskNonCoalesced.rawValue, envelope.count == 1, let fields,
          Set(fields.keys) == [
            "shortcuts",
            "allowRepeat",
            "holdDuration",
            "keepLastPartialMatch",
          ],
          workflow.legacyLeaderDelay != nil,
          let keep = fields["keepLastPartialMatch"], CFGetTypeID(keep as CFTypeRef) == CFBooleanGetTypeID(),
          keep as? Bool == true,
          let repeats = fields["allowRepeat"], CFGetTypeID(repeats as CFTypeRef) == CFBooleanGetTypeID(),
          repeats as? Bool == false,
          raw.count == 2, raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key"]) }), signatures.count == 2,
          let leaf = signatures.last, leaf.flags == root.flags, scope.supported, group.rule == nil,
          group.userModes == nil, owner.counts[workflow.id] == 1,
          let target = workflow.originalReplacement(layout: owner.layout, allowFixed: true),
          target.flags == root.flags else { return }

    route = .init(
      keys: zip(shortcuts, signatures).map { .init(display: $0.key, code: $1.keyCode, flags: $1.flags) },
      bundleIdentifier: nil,
      replacement: target,
    )
  }

  private func compileNotified() -> Bool {
    guard ordinaryChord, envelope.count == 1, fields?.count == 1, group.rule == nil, group.userModes == nil,
          group.legacyFields == nil, owner.counts[workflow.id] == 1, !workflow.id.isEmpty,
          workflow.applicationActivationBundleID == nil, workflow.applicationCompanionActivation == nil,
          Set(raw[0].keys).isSubset(of: ["id", "key", "modifiers"]),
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
    guard envelope.count == 1, let fields,
          Set(fields.keys).isSubset(of: [
            "shortcuts",
            "allowRepeat",
            "holdDuration",
            "keepLastPartialMatch",
          ]) ||
          (Set(fields.keys) == ["shortcuts", "allowRepeat", "leaderKey"] &&
            fields["leaderKey"] as? Bool == true && CFGetTypeID(fields["leaderKey"] as CFTypeRef) ==
            CFBooleanGetTypeID()),
          fields["keepLastPartialMatch"]
            .map({ CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() }) ?? true,
          let repeats = fields["allowRepeat"], CFGetTypeID(repeats as CFTypeRef) == CFBooleanGetTypeID(),
          repeats as? Bool == false,
          scope.supported, let bundle = scope.bundle,
          fields["leaderKey"] != nil || (scope.claims.count == 1 && (workflow.legacyLeaderDelay ?? 0) > 0),
          owner.counts[workflow.id] == 1, !workflow.id.isEmpty, workflow.applicationActivationBundleID == nil,
          workflow.applicationCompanionActivation == nil,
          raw.count == 2, raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) }),
          signatures.count == 2, signatures[0].keyCode != signatures[1].keyCode,
          signatures.allSatisfy({ $0.keyCode <= 50 }),
          (timedMenu && !timedFunctionMenu) || workflow.originalOpenDestination?.literalURL?
            .scheme == "https" ||
            (
              keyboardSequence != nil && fields["leaderKey"] == nil && fields[
                "keepLastPartialMatch",
              ] as? Bool ==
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
      leaderKey: fields["leaderKey"] as? Bool,
    )
    if timedMenu { owner.timedSequences[workflow.id]?.menuHoldDuration = fields["holdDuration"] as? Double }
    return true
  }

  @inline(never) func ordinaryRouteFields() -> [String: Any]? {
    guard envelope.count == 1, let fields,
          keypadText || sheet != nil || searchKey != nil || modeSwitch != nil || Set(fields.keys).isSubset(of: [
            "shortcuts",
            "allowRepeat",
          ]) ||
          passthroughMenu || (timedMenu && signatures.count == 1) || timedFunctionMenu || nestedMenu ||
          (timedPlayback && playback != nil) || timedFunctionTap || timedCycle || (timedSerial && pair != nil) ||
          (keyboardSequence == nil && sharedDestinationSequence && workflow.legacyLeaderDelay != nil &&
            Set(fields.keys).isSubset(of: ["shortcuts", "allowRepeat", "holdDuration"])) ||
          (replacement != nil && workflow.legacyLeaderDelay != nil && scope.supported && scope.claims.count == 1 &&
            Set(fields.keys).isSubset(of: ["shortcuts", "allowRepeat", "holdDuration"])),
          fields["allowRepeat"].map({ CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() }) ?? true,
          signatures.count == shortcuts.count, (1 ... 32).contains(signatures.count),
          keypadText || signatures
            .allSatisfy({ $0.keyCode <= 50 }) || ((timedMenu || passthroughMenu) && root.keyCode == kVK_Escape) ||
            (ordinaryScopedChord && KeyCodeSystem.keypad
              .contains(Int(root.keyCode)) && (replacement != nil || chain != nil)) ||
            ((text != nil || sharedOutput != nil || sharedPair) && signatures.count == 2 && root
              .keyCode == kVK_Escape && signatures[1].keyCode <= 50),
          raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) }),
          scope.supported || (replacement != nil && scope.excluded != nil && group.userModes == nil),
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

    return fields
  }

  @inline(never) func compileOrdinaryRoute(_ fields: [String: Any]) {
    let dispatchesRepeat =
      ((replacement != nil || playback != nil || pair != nil || resize != nil || timedMenu || passthroughMenu ||
          sharedMenuLeaf) && fields["allowRepeat"] as? Bool != false) ||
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
