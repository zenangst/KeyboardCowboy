import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile.LegacyKeyboardCompiler.ClaimCandidate {
  @inline(never) func classifyPrefix(_ options: KeyboardTriggers.ClaimOptions) -> Bool {
    if repeatedChord, hasModifiedKey {
      route?.claimsSharedPrefix = true
      route?.guardedSharedPlayback = true
      route?.dispatchesRepeat = true
      owner.doublePlayback[workflow.id] = route
      route = nil
    } else if lastApp, systemAction != nil, signatures.count == 1 {
      owner.lastAppPresses[workflow.id] = route
      route = nil
    } else if buttonSequence, lastApp, systemAction != nil {
      route?.claimsSharedPrefix = true
      owner.functionLeaves[workflow.id] = route
      route = nil
    } else if buttonSequence, let button {
      if button.role != .staticText {
        route?.claimsSharedPrefix = true
        owner.scopedButtons[workflow.id] = route
      }
      route = nil
    } else if let switcher {
      route?.windowSwitcherDigest = switcher
      owner.globalFunctionPairs[workflow.id] = route
      route = nil
    } else { return classifyMenu(options) }
    return true
  }

  private func classifyMenu(_ options: KeyboardTriggers.ClaimOptions) -> Bool {
    if globalFunctionPair, var candidate = route, isMenu || keyboardSequence != nil {
      if isMenu {
        candidate.sharedMenuLeaf = true
        candidate.dispatchesRepeat = options.allowRepeat == false ? nil : true
        owner.globalFunctionPairs[workflow.id] = candidate
      } else if hasModifiedKey {
        candidate.guardedSharedPlayback = true
        owner.globalFunctionPairs[workflow.id] = candidate
      }
      route = nil
    } else if nestedMenu || sheet?.tabTitle != nil {
      route?.prefixHoldMilliseconds = workflow.legacyLeaderDelay
      route?.menuHoldDuration = options.holdDuration
      route?.claimsSharedPrefix = true
      if nestedMenu { route?.sharedMenuLeaf = true }
      owner.nestedMenus[workflow.id] = route
      route = nil
    } else if keypadText || (radioLeaf && sheet != nil) {
      route?.prefixHoldMilliseconds = controlDelay
      route?.claimsSharedPrefix = true
      owner.timedControlLeaves[workflow.id] = route
      route = nil
    } else if timedCycle || timedFunctionMenu || searchKey != nil {
      if timedFunctionMenu || searchKey != nil { route?.menuHoldDuration = options.holdDuration }
      route?.prefixHoldMilliseconds = workflow.legacyLeaderDelay
      route?.claimsSharedPrefix = true
      owner.functionLeaves[workflow.id] = route
      route = nil
    } else if timedFunctionTap {
      route?.guardedSharedPlayback = true
      route?.playbackHoldDuration = options.holdDuration
      owner.sharedPlayback[workflow.id] = route
      route = nil
    } else if tidy != nil || modeSwitch != nil {
      route?.modeSwitch = modeSwitch
      route?.reviewedTidy = tidy
      owner.functionLeaves[workflow.id] = route
      route = nil
    } else { return false }
    return true
  }

  @inline(never) func classifyPlayback(_ options: KeyboardTriggers.ClaimOptions) {
    if functionLeaf, var leaf = route {
      classifyFunctionLeaf(&leaf)
      route = nil
    } else if playback != nil {
      route?.playbackHoldDuration = options.holdDuration
      owner.standalonePlayback[workflow.id] = route
      route = nil
    } else if let sharedOutput, var shared = route {
      shared.generatedKeyboardSequence = sharedOutput
      shared.guardedSharedPlayback = true
      shared.claimsSharedPrefix = true
      if scope.bundle != nil {
        owner.sharedPlayback[workflow.id] = shared
      } else if isIdentity(sharedOutput) {
        // Only replay a global identity leaf under an independently owned prefix.
        shared.dispatchesRepeat = true
        owner.sharedPlayback[workflow.id] = shared
      }
      if keyboardSequence == nil { route = nil }
    } else { classifyReplacement(options) }
  }

  private func classifyReplacement(_ options: KeyboardTriggers.ClaimOptions) {
    if timedMenu || (timedSerial && pair != nil) {
      route?.menuHoldDuration = options.holdDuration
      // v3 rewrites an exact single-key replacement before consulting the hold scheduler.
    } else if options.present.contains(.holdDuration), !sharedDestinationSequence {
      owner.timedReplacements[workflow.id] = route
      route = nil
    } else if let replacement, workflow.commands.count > 1 {
      if ![kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(replacement.code)) {
        owner.repeatingKeys[workflow.id] = route
      }
      route = nil
    } else {
      guard replacement != nil, case let .keyboardSequence(sequence) = workflow.commands.first?.content,
            root.keyCode > 50 || sequence.meta.delay != nil else { return }

      owner.scopedExactReplacements[workflow.id] = route
      route = nil
    }
  }

  private func classifyFunctionLeaf(_ leaf: inout ImportedKeyboardRoute) {
    if isPlaybackLeaf {
      leaf.guardedSharedPlayback = true
      owner.functionLeaves[workflow.id] = leaf
    } else if bulkLeaf, systemAction != nil {
      owner.functionLeaves[workflow.id] = leaf
    } else if let dismissalBridge, let shell = workflow.commands.first?.editableLiteralInlineShell {
      leaf.sharedDismissal = shell.command.meta
      leaf.dismissalBridgeDigest = dismissalBridge
      owner.functionLeaves[workflow.id] = leaf
    } else {
      guard !plainFunctionPath, workflow.hasNativeImportedKeyboardAction,
            let meta = workflow.sharedNotificationMetadata,
            meta.id == workflow.commands[0].id,
            meta.delay == nil, meta.notification == nil, meta.variableName == nil else { return }

      if case .openNotification = workflow.commands[0].content {
        leaf.sharedOpenNotification = meta
      } else if case .openNotificationDetails = workflow.commands[0].content {
        leaf.sharedOpenNotificationDetails = meta
      } else {
        leaf.sharedDismissal = meta
      }
      owner.functionLeaves[workflow.id] = leaf
    }
  }

  private var hasModifiedKey: Bool {
    guard let sequence = keyboardSequence, let keys = sequence.layoutPlayback?.keys else { return false }

    return keys.count == 1 && !keys[0].modifiers.isEmpty && sequence.meta.id == workflow.commands.first?.id
  }

  private func isIdentity(_ sharedOutput: Command.KeyboardSequence) -> Bool {
    guard let keys = sharedOutput.layoutPlayback?.keys, keys.count == shortcuts.count else { return false }

    return keys.indices.allSatisfy { i in
      let key = keys[i]
      return key.label == shortcuts[i].key && key.modifiers.map(\.rawValue) == shortcuts[i].modifiers.map(\.rawValue) &&
        owner.layout.keyCode(for: key.label, expectedFixedCode: key.expectedKeyCode) == Int(signatures[i].keyCode)
    }
  }

  private var isPlaybackLeaf: Bool {
    guard let keys = keyboardSequence?.layoutPlayback?.keys,
          keyboardSequence?.meta.id == leafBinding.commands[0].id else { return false }

    return !plainFunctionPath || (keys.count == 1 && !keys[0].modifiers.isEmpty)
  }
}
