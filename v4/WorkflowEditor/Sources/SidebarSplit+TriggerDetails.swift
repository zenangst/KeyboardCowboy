import Configuration
import SwiftUI

extension SidebarSplit.ActivationReviewSheet {
  typealias Route = ConfigurationFile.ImportedKeyboardRoute

  @ViewBuilder func triggerDetails(_ workflow: ConfigurationFile.ActivationReview.Workflow, route: Route) -> some View {
    if let mapping = workflow.reviewedLayoutConversion {
      Text("Keyboard trigger: \(route.keys.map(\.display).joined(separator: ", then ")).").font(.caption)
      Text(
        """
        Converted \(mapping.output ? "output" : "trigger") from \(mapping.sourceID): \(mapping.original) → \
        \(mapping.destination) (physical code \(mapping.code)). Only active on the reviewed destination layout.
        """,
      )
      .font(.caption)
      if let fallback = mapping.globalFallback {
        Text("Overrides \(fallback.name) in \(fallback.bundle) only. The global shortcut still runs elsewhere.")
          .font(.caption)
      }
    } else {
      Text("Original keyboard trigger: \(route.keys.map(\.display).joined(separator: ", then ")).")
        .font(.caption)
    }
  }

  @ViewBuilder func launchDetails(_ route: Route) -> some View {
    if let review = route.wrapperOpen {
      if route.isApplicationBridgeLeaf {
        Text("Requires an independently active prefix. Replaces only this shortcut’s automatic script proposal.")
          .font(.caption)
      } else {
        Text("Consumes the first key as a prefix.").font(.caption)
      }
      Text(
        """
        Opens \(review.wrapper.path) with Switch Space once per press in \(route.scopeDescription). No repeat, \
        release action or shell approval.
        """,
      )
      .font(.caption)
      if let path = review.original { Text("Replaces \(path) for this shortcut only.").font(.caption) }
    } else if let review = route.relocatedOpen {
      Text(
        """
        Keyboard only in \(route.scopeDescription): opens \(review.command.application.bundleIdentifier) at \
        \(review.command.application.path) instead of \(review.original). The manual command stays unchanged.
        """,
      )
      .font(.caption)
    } else if let launch = route.modeLaunch, let mode = route.requiredModeID {
      Text(
        """
        Only while session mode \(mode) is active: replaces the Desktop shortcut, sends \(launch.output.display) \
        twice, then opens these apps in order unless already running. No repeat or release action.
        """,
      )
      .font(.caption)
      Text(launch.applications.joined(separator: "\n")).font(.caption)
      Text("Requires the reviewed Desktop owner. When the mode is off, its shortcut is unchanged.").font(.caption)
    } else if let fallback = route.desktopFallback {
      switch fallback.action {
      case let .desktop(number): Text("Switches to Desktop \(number) once.").font(.caption)
      case let .moveWindowToDesktop(number): Text("Moves the focused window to Desktop \(number) and follows it.")
        .font(.caption)
      default: EmptyView()
      }
      Text(
        """
        Uses native navigation, not the saved script. While session mode \(fallback.inactiveModeID) is active, \
        passes through unless a separate mode override is reviewed. No script access is granted.
        """,
      )
      .font(.caption)
    } else {
      replacementDetails(route)
    }
  }

  @ViewBuilder func replacementDetails(_ route: Route) -> some View {
    let sharedDelay = route.claimsSharedPrefix == true ? route.prefixHoldMilliseconds : nil
    if route.suppressForwardedRepeats == true {
      Text(
        "Suppresses repeats of a forwarded key in \(route.scopeDescription). Existing sequences take priority.",
      )
      .font(.caption)
    } else if let replacement = route.replacement {
      let cadence = route.dispatchesRepeat == true ? "dispatches replacement repeats" : "suppresses repeats"
      Text(
        "Rewrites the key press and release to \(replacement.display) in \(route.scopeDescription); \(cadence).",
      )
      .font(.caption)
      if let notification = route.replacementNotification {
        Text("Shows one Notification, “\(notification.name)”, on the initial press only.").font(.caption)
      }
    } else if let tap = route.keyTap {
      Text("Sends \(tap.display) once in \(route.scopeDescription).").font(.caption)
    } else if let delay = sharedDelay, route.textDigest != nil {
      Text(
        """
        Hold the first key for \(delay) ms before changing modifiers. The keypad shortcut inserts literal text \
        once in \(route.scopeDescription). Early taps replay; other saved branches stay reserved.
        """,
      )
      .font(.caption)
    } else if let delay = sharedDelay, route.windowFocusKind != nil {
      Text(
        """
        Hold the first key for \(delay) ms to cycle windows in \(route.scopeDescription). Releasing it earlier \
        replays the original tap.
        """,
      )
      .font(.caption)
    } else {
      navigationDetails(route)
    }
  }

  @ViewBuilder func navigationDetails(_ route: Route) -> some View {
    if let macro = route.navigationMacro {
      Text(
        macro.remove
          ? """
          Opens Delete Navigation Macro. Choose a slot and confirm deletion for the current app. No global slot \
          shortcuts.
          """
          :
          """
          Opens Navigation Macros. Unlike v3, only arrow and Shift-arrow steps entered in the panel can be \
          saved. Play explicitly in the original window. Slots are app-specific, in memory only, and cleared on \
          pause or configuration change.
          """,
      )
      .font(.caption)
    } else if route.windowSwitcherDigest != nil {
      Text(
        """
        Opens Window Switcher under an already active prefix. Only visible standard windows are listed. Use ↑ or \
        ↓ to select, Return to switch, Escape to cancel. Unlike v3, no app search, quit, or tiling.
        """,
      )
      .font(.caption)
    } else if let pair = route.modeSwitch {
      Text(
        """
        In \(route.scopeDescription), toggles session mode \(pair.toggleID), then disables \(pair.disableID). \
        Shows one Notification. Uses an already active prefix without an extra hold. Disabled commands stay off.
        """,
      )
      .font(.caption)
    } else if let mode = route.disableModeID {
      Text("Passes Escape through in \(route.scopeDescription). Disables only the active session mode \(mode).")
        .font(.caption)
    } else {
      resizeDetails(route)
    }
  }

  @ViewBuilder func resizeDetails(_ route: Route) -> some View {
    if let resize = route.reviewedResize {
      let cadence = route.dispatchesRepeat == true ? "repeats while held" : "runs once"
      Text("Resizes only the original focused window in \(route.scopeDescription); \(cadence).").font(.caption)
      if route.remainingResizes != nil {
        Text("Checks all four edges in saved order and applies one final frame.").font(.caption)
      }
      ForEach([resize] + (route.remainingResizes ?? []), id: \.meta.id) { command in
        switch command.kind {
        case let .increaseSize(distance, direction, padding, constrained):
          Text(
            """
            Grows the \(direction.rawValue) edge by \(distance) pt. \
            \(constrained ? "Requires the window to fit within \(padding) pt margins." : "Unconstrained.")
            """,
          )
          .font(.caption)
        case let .decreaseSize(distance, direction, _):
          Text("Shrinks by \(distance) pt using the saved \(direction.rawValue) direction.").font(.caption)
        default: EmptyView()
        }
      }
    } else {
      handoffDetails(route)
    }
  }

  @ViewBuilder func handoffDetails(_ route: Route) -> some View {
    let delay = route.prefixHoldMilliseconds
    if let handoff = route.sheetHandoff, let tab = handoff.tabTitle, let delay {
      Text(
        """
        Hold the first key for \(delay) ms under an independently approved prefix in \(route.scopeDescription). \
        Runs the menu once only if “\(tab)” is inactive. Presses “\(handoff.button.value)” only in the newly \
        selected tab. The tab may remain open if verification fails.
        """,
      )
      .font(.caption)
    } else if let sheet = route.sheetHandoff {
      if let delay = route.prefixHoldMilliseconds {
        Text("Hold the first key for \(delay) ms. The saved prefix can stay active for further choices.")
          .font(.caption)
      }
      Text(
        """
        Runs the menu once in \(route.scopeDescription). After success, presses only the unique \
        \(sheet.button.role.rawValue) “\(sheet.button.value)” in a new sheet attached to the same focused \
        window. A failed handoff may leave the sheet open.
        """,
      )
      .font(.caption)
    } else if route.keyboardPairDigest != nil {
      pairDetails(route)
    } else {
      buttonDetails(route)
    }
  }

  @ViewBuilder private func pairDetails(_ route: Route) -> some View {
    if let path = route.reopenPath {
      Text("Reopens \(path). Sends the saved key only if the same process and window remain focused.")
        .font(.caption)
    }
    if route.concurrentSelection == true {
      Text(
        """
        Reads the current single-line selection in \(route.scopeDescription) before the menu runs. Inserts it \
        once only into a different, empty search field in the same window. Never pastes or submits.
        """,
      )
      .font(.caption)
    } else if let text = route.searchFieldText {
      Text(
        """
        Inserts “\(text)” only if the menu moves focus from a text editor to a different, empty search field \
        in the same window. Never pastes or submits.
        """,
      )
      .font(.caption)
    }
    if let tiling = route.newWindowTiling {
      Text(
        """
        After the menu succeeds, applies \(tiling.rawValue) only if one new window has focus. This arrangement \
        can move other windows.
        """,
      )
      .font(.caption)
    }
    if let mode = route.requiredModeID {
      Text("Only intercepts the shortcut while session mode \(mode) is enabled.").font(.caption)
    }
    if route.menuHoldDuration != nil, route.prefixHoldMilliseconds == nil {
      Text("Starts immediately on press, as in v3, despite the saved hold duration.").font(.caption)
    }
    pairExecution(route)
  }

  @ViewBuilder private func pairExecution(_ route: Route) -> some View {
    let cadence = route.dispatchesRepeat == true ? "Repeats while held." : "Runs once."
    if route.serialSelectionSearch == true, let delay = route.prefixHoldMilliseconds {
      Text(
        """
        Hold the first key for \(delay) ms. Tries all three menus in order in \(route.scopeDescription), \
        skipping missing items. Sends the final key once only after a successful menu focuses a different \
        search field containing the original selection in the same window.
        """,
      )
      .font(.caption)
    } else if route.concurrentMenuKey == true {
      Text(
        """
        Sends the saved key once only if the menu succeeds and the same window in \(route.scopeDescription) \
        stays focused.
        """,
      )
      .font(.caption)
    } else if route.concurrentMenus == true {
      Text(
        """
        Tries every menu in saved order in \(route.scopeDescription), even after a match or missing item. \
        Stops on errors or focus loss. \
        \(route.dispatchesRepeat == true ? "Checks every path again while held." : "Runs once.")
        """,
      )
      .font(.caption)
    } else if route.concurrentKeys == true {
      Text(
        """
        Sends each keyboard command as complete taps in \(route.scopeDescription), with 1 ms between commands. \
        Stops on failure or focus loss. \(cadence)
        """,
      )
      .font(.caption)
    } else {
      Text(
        """
        Runs the saved commands in order in \(route.scopeDescription) while the original app stays focused. \
        Stops if a step fails or does nothing. \(cadence)
        """,
      )
      .font(.caption)
    }
  }
}
