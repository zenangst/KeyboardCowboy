import Configuration
import SwiftUI

extension SidebarSplit.ActivationWorkflowRow {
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
}
