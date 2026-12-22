import Configuration
import SwiftUI

extension SidebarSplit.ActivationWorkflowRow {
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
      KeyboardPairReview(route: route)
    } else {
      buttonDetails(route)
    }
  }
}
