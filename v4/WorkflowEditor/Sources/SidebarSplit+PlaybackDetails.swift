import Configuration
import SwiftUI

extension SidebarSplit.ActivationReviewSheet {
  @ViewBuilder func buttonDetails(_ route: Route) -> some View {
    if let predicate = route.buttonPredicate {
      switch predicate {
      case let .menuDescriptionSuffix(value):
        Text(
          """
          Presses the unique menu button whose description ends with “\(value)” once in the original focused \
          window of \(route.scopeDescription).
          """,
        )
        .font(.caption)
      case let .anyTitle(values):
        Text(
          """
          Presses one button in the original focused window of \(route.scopeDescription) only if exactly one \
          element matches any of these titles: \(values.joined(separator: ", ")).
          """,
        )
        .font(.caption)
      }
    } else if let target = route.reviewedButton, target.role == .staticText {
      Text(
        """
        Clicks the center of the unique text “\(target.value)” once in the original focused window of \
        \(route.scopeDescription). The shortcut is consumed even if the text is missing, obscured or ambiguous.
        """,
      )
      .font(.caption)
    } else {
      reviewedButtonDetails(route)
    }
  }

  @ViewBuilder private func reviewedButtonDetails(_ route: Route) -> some View {
    if let button = route.reviewedButton {
      if route.claimsSharedPrefix == true, let first = route.keys.first {
        Text(
          """
          Consumes \(first.display) as a prefix. Unavailable mapped continuations stay blocked. Switching \
          windows cancels the press.
          """,
        )
        .font(.caption)
      }
      let role = button.role == .wildcard ? "any pressable button role" : button.role.rawValue
      Text(
        """
        Presses one unique match (\(role), \(button.property.rawValue): \(button.value)) once in the original \
        focused window of \(route.scopeDescription).
        """,
      )
      .font(.caption)
      if let next = route.followUpButton, let delay = button.meta.delay {
        Text(
          """
          After success, waits \(delay.formatted()) ms and presses the unique button with identifier \
          \(next.value) in that same window. Stops on focus change or failure.
          """,
        )
        .font(.caption)
      }
      Text("The shortcut is consumed even if the button is missing, disabled or ambiguous.").font(.caption)
    } else {
      bridgeDetails(route)
    }
  }

  @ViewBuilder func bridgeDetails(_ route: Route) -> some View {
    if route.menuNoticeDigest != nil {
      Text(
        """
        Selects the menu item once in \(route.scopeDescription). Shows the saved literal message as a \
        Notification only on success. The script is preserved, not run or approved.
        """,
      )
      .font(.caption)
    } else if let bridge = route.spaceBridge {
      switch bridge.action {
      case .nextSpace: Text("Switches to the next Space, wrapping at the end.").font(.caption)
      case .previousSpace: Text("Switches to the previous Space, wrapping at the start.").font(.caption)
      case .backSpace: Text("Returns to the last visited Space.").font(.caption)
      case let .desktop(number): Text("Switches to Desktop \(number).").font(.caption)
      case let .moveWindowToDesktop(number): Text("Moves the focused window to Desktop \(number) and follows it.")
        .font(.caption)
      default: EmptyView()
      }
      Text("Uses native navigation once per press. The saved script is preserved, not run or approved.")
        .font(.caption)
    } else {
      focusBridgeDetails(route)
    }
  }

  @ViewBuilder private func focusBridgeDetails(_ route: Route) -> some View {
    if route.focusBridge != nil, let kind = route.windowFocusKind {
      Text(
        """
        \(String(localized: kind.focusLabel)) once per press in \(route.scopeDescription). Uses native window \
        focus. The saved script is preserved, not run or approved.
        """,
      )
      .font(.caption)
    } else if route.sharedDismissal != nil {
      Text(
        """
        Dismisses one notification or expands a collapsed stack, only after another reviewed shortcut claims the \
        prefix in \(route.scopeDescription).
        """,
      )
      .font(.caption)
      if route.dismissalBridgeDigest != nil {
        Text("Uses native dismissal. The saved script is preserved, not run or approved.").font(.caption)
      }
    } else {
      systemDetails(route)
    }
  }

  @ViewBuilder func systemDetails(_ route: Route) -> some View {
    if let tidy = route.reviewedTidy {
      Text(
        """
        Arranges visible windows once on the display focused at the last key press, using \(tidy.rules.count) \
        saved rules in order. Requires an existing prefix in \(route.scopeDescription).
        """,
      )
      .font(.caption)
    } else if route.overridesFunctionPrefix == true {
      Text("Runs once on press in \(route.scopeDescription), instead of waiting for a global Fn sequence.")
        .font(.caption)
    } else if route.peeksLastApplication {
      Text(
        """
        Switches to the last application on press in \(route.scopeDescription). Hold the final key longer than \
        500 ms to return on release if the same two apps are still current.
        """,
      )
      .font(.caption)
    } else if let action = route.systemAction, route.claimsSharedPrefix == true {
      let effect = action == "fillAllOpenWindows" ? "Fills all open windows" : "Minimizes all open windows"
      Text("\(effect) once, only after another reviewed shortcut claims the prefix in \(route.scopeDescription).")
        .font(.caption)
    } else {
      playbackDetails(route)
    }
  }

  @ViewBuilder func playbackDetails(_ route: Route) -> some View {
    let playback = route.isStandalonePlayback || route.guardedSharedPlayback == true
    if playback, let keys = route.generatedKeyboardSequence?.layoutPlayback?.keys {
      let output = keys.map { ($0.modifiers.map(\.rawValue) + [$0.label]).joined(separator: " ") }
        .joined(separator: ", then ")
      let cadence = route.dispatchesRepeat == true
        ? "on press and repeat, releasing the keys on key-up"
        : "once on press"
      Text("Sends \(output) \(cadence) in \(route.scopeDescription) while the original app stays focused.")
        .font(.caption)
      if route.generatedKeyboardSequence?.meta.notification != nil {
        Text("Shows a Notification for this command.").font(.caption)
      }
      if route.guardedSharedPlayback == true, let first = route.keys.first {
        if route.playbackHoldDuration != nil {
          Text("A later saved shortcut makes this prefix immediate despite the saved hold duration.")
            .font(.caption)
        }
        if route.keys.count == 2, route.keys.last?.signature == first.signature {
          Text("Consumes the first \(first.display) in this app. Press it again to send the saved shortcut.")
            .font(.caption)
        } else if route.usesPlaybackEdges || route.keys.count >= 3 {
          Text("Only runs after another reviewed shortcut claims \(first.display).").font(.caption)
        } else {
          Text("Consumes \(first.display) as a prefix. Unavailable mapped continuations stay blocked.")
            .font(.caption)
        }
      }
    } else {
      menuDetails(route)
    }
  }

  @ViewBuilder func menuDetails(_ route: Route) -> some View {
    if route.sharedMenuLeaf == true {
      let cadence = route.dispatchesRepeat == true ? "repeats while held" : "runs once"
      if let delay = route.prefixHoldMilliseconds {
        Text(
          """
          Requires another reviewed shortcut in \(route.scopeDescription). Hold the first key for \(delay) ms \
          and keep it down through both following keys. Unlike v3, the second key does not start another hold or \
          replay either prefix. The menu action \(cadence).
          """,
        )
        .font(.caption)
      } else if route.keys.count == 2, let first = route.keys.first {
        Text(
          """
          Consumes \(first.display) as a prefix in \(route.scopeDescription). Unavailable mapped continuations \
          stay blocked. The menu action \(cadence).
          """,
        )
        .font(.caption)
      } else {
        Text(
          """
          Selects the menu item in \(route.scopeDescription) only after another shortcut has claimed the prefix. \
          The final key \(cadence).
          """,
        )
        .font(.caption)
      }
    } else if route.menuPassthrough == true {
      let cadence = route.dispatchesRepeat == true ? "repeats while held" : "runs once"
      Text(
        """
        Passes the key press and release through to \(route.scopeDescription). The menu action \(cadence); key \
        repeats are consumed.
        """,
      )
      .font(.caption)
    } else {
      holdDetails(route)
    }
  }

  @ViewBuilder func holdDetails(_ route: Route) -> some View {
    if route.menuHoldDuration != nil {
      if let delay = route.prefixHoldMilliseconds, route.claimsSharedPrefix == true {
        let cadence = route.dispatchesRepeat == true ? "repeats while held" : "runs once"
        Text(
          """
          Hold the first key for \(delay) ms before changing modifiers in \(route.scopeDescription). Early taps \
          replay; other saved branches stay reserved. The menu action \(cadence).
          """,
        )
        .font(.caption)
      } else if let delay = route.prefixHoldMilliseconds {
        Text(
          """
          Hold the first key for \(delay) ms, then press the second key to select the menu item in \
          \(route.scopeDescription).
          """,
        )
        .font(.caption)
      } else {
        let cadence = route.dispatchesRepeat == true ? "repeats while held" : "does not repeat"
        Text("Selects the menu item immediately in \(route.scopeDescription), as in v3; \(cadence).")
          .font(.caption)
      }
    } else if route.guardedIncomingPaths != nil, route.dispatchesRepeat == true {
      Text(
        """
        Selects the menu item immediately in \(route.scopeDescription) and repeats while held. Requires a \
        reviewed Control prefix.
        """,
      )
      .font(.caption)
    } else {
      Text("Consumes matching key-downs in \(route.scopeDescription).")
        .font(.caption)
    }
  }
}
