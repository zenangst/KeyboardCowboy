import Configuration
import SwiftUI

extension SidebarSplit.ActivationWorkflowRow {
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
}
