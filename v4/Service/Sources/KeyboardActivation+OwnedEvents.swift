import AppKit
import ApplicationServices
import Carbon
import Commands
import Configuration
import HostInput
import KeyboardTriggers
import KeyCodeSystem
import MachPortSystem
import OSLog

extension KeyboardActivation {
  func ownedCode(_ event: Input) -> UInt16? {
    // Passthrough menus own repeats, but never the physical release.
    let menuRepeat = event.type == .keyDown && event.isRepeat && PeekKey(event).map { heldRepeats[$0] != nil } == true
    guard let code = UInt16(exactly: event.keyCode) else { return nil }

    let suppressed = leader.suppressPairEvent(
      event.type,
      keyCode: code,
      isRepeat: event.isRepeat,
      keyboardType: event.event.getIntegerValueField(.keyboardEventKeyboardType),
      sourcePID: event.event.getIntegerValueField(.eventSourceUnixProcessID),
    )
    return suppressed || menuRepeat ? code : nil
  }

  func handleOwned(_ event: Input, code: UInt16, context: EventContext, remap: RemapEvent) {
    if let key = PeekKey(event), let repeatBinding = heldRepeats[key] {
      if event.type == .keyUp || frontmost() != repeatBinding.target || secureInput() {
        heldRepeats.removeValue(forKey: key)
      } else if event.isRepeat, let run = binding?.run {
        let guarded = repeatableInputIDs.contains(repeatBinding.id)
        guard acceptsRepeat(event, binding: repeatBinding, guarded: guarded, context: context, remap: remap)
        else { return }

        matchedForDiagnostics = repeatBinding.id
        dispatchRepeat(repeatBinding, key: key, guarded: guarded, event: event, run: run)
      }
    }
    if event.type == .keyUp, let pressedLeader, pressedLeader == PeekKey(event) {
      abandonSequence(replay: !secureInput())
    }
    // The remapper already observed the down before the leader claimed it.
    if event.type == .keyUp { releaseOwned(event, code: code, context: context, forwards: remap(event)) }
    if !leader.isDraining, binding?.intercepts != true, !isRemapping {
      // Reconfigure after returning the last suppressed key-up to this tap.
      Task { [weak self] in self?.refreshTap() }
    }
  }

  private func acceptsRepeat(
    _ event: Input, binding repeatBinding: HeldRepeat, guarded: Bool, context: EventContext, remap: RemapEvent,
  ) -> Bool {
    // Owned repeats arrive before the normal remap pass. Recheck the current modifier layer.
    if guarded {
      guard remap(event), Self.trustedModifiers(context.physicalFlags, mapped: event.event.flags),
            !context.forwardsContinuation(), !context.requiresRemapping || isRemapping else { return false }
    }
    guard Self.signature(for: event)?.flags == repeatBinding.flags else { return false }

    if let route = sharedDestinations[repeatBinding.id]?.importedKeyboardRoute, route.menuHoldDuration != nil,
       route.keys.last?.flags != event.event.flags.rawValue { return false }
    return true
  }

  private func dispatchRepeat(
    _ repeatBinding: HeldRepeat, key: PeekKey, guarded: Bool, event: Input,
    run: @escaping @MainActor (String, pid_t) async -> Void,
  ) {
    if guarded || sharedDestinations[repeatBinding.id]?.importedKeyboardRoute?.dispatchesRepeat == true {
      // Busy repeats are dropped, not queued past key-up.
      let available = guarded ? pending == nil && canPost() : canRunSharedDestination(repeatBinding.id)
      if available, isPhysicalPrefixEvent(event, app: repeatBinding.target) {
        enqueue(repeatBinding.id, pid: repeatBinding.target.processIdentifier) { [weak self] id, pid in
          guard let self, heldRepeats[key]?.id == id, frontmost() == repeatBinding.target,
                !repeatBinding.target.isTerminated else { return }

          if let window = repeatBinding.window {
            guard heldRepeats[key]?.window == window else { return }

            await binding?.runWindow?(id, repeatBinding.target, window)
          } else if guarded {
            await binding?.runMatchedMenu?(id, repeatBinding.target)
          } else { await run(id, pid) }
        }
      }
    } else if pending == nil || runningHeldWorkflow {
      dispatchHeld(repeatBinding.id, to: repeatBinding.target, run: run)
    }
  }

  private func releaseOwned(_ event: Input, code: UInt16, context: EventContext, forwards: Bool) {
    guard let prefix = sharedSession?.heldPrefixSignature, prefix.keyCode == code,
          context.incomingTarget?.keyboardType == event.event.getIntegerValueField(.keyboardEventKeyboardType)
    else { return }

    let release = sharedSession?.releaseDecision(keyCode: code, at: startedAt.duration(to: .now))
    sharedShellTarget = nil
    guard forwards, !context.forwardsContinuation(), !context.requiresRemapping || isRemapping,
          let target = context.incomingTarget?.app, let release, hasAccess(), isPhysicalHoldEvent(event, app: target),
          Self.trustedModifiers(context.physicalFlags, mapped: event.event.flags),
          event.event.flags.rawValue == prefix.flags else { return }

    replay(release.replayTaps, to: target)
  }
}
