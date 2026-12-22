import Configuration
import SwiftUI

extension SidebarSplit.ActivationWorkflowRow {
  @Injectable
  struct KeyboardPairReview: View {
    let route: Route

    var content: some View {
      VStack(alignment: .leading) {
        if let path = route.reopenPath {
          Text("Reopens \(path). Sends the saved key only if the same process and window remain focused.")
        }
        if route.concurrentSelection == true {
          Text(
            """
            Reads the current single-line selection in \(route.scopeDescription) before the menu runs. Inserts it \
            once only into a different, empty search field in the same window. Never pastes or submits.
            """,
          )
        } else if let text = route.searchFieldText {
          Text(
            """
            Inserts “\(text)” only if the menu moves focus from a text editor to a different, empty search field \
            in the same window. Never pastes or submits.
            """,
          )
        }
        if let tiling = route.newWindowTiling {
          Text(
            """
            After the menu succeeds, applies \(tiling.rawValue) only if one new window has focus. This arrangement \
            can move other windows.
            """,
          )
        }
        if let mode = route.requiredModeID {
          Text("Only intercepts the shortcut while session mode \(mode) is enabled.")
        }
        if route.menuHoldDuration != nil, route.prefixHoldMilliseconds == nil {
          Text("Starts immediately on press, as in v3, despite the saved hold duration.")
        }
        execution
      }
      .font(.caption)
    }

    private var execution: Text {
      let cadence = route.dispatchesRepeat == true ? "Repeats while held." : "Runs once."
      if route.serialSelectionSearch == true, let delay = route.prefixHoldMilliseconds {
        return Text(
          """
          Hold the first key for \(delay) ms. Tries all three menus in order in \(route.scopeDescription), \
          skipping missing items. Sends the final key once only after a successful menu focuses a different \
          search field containing the original selection in the same window.
          """,
        )
      }
      if route.concurrentMenuKey == true {
        return Text(
          """
          Sends the saved key once only if the menu succeeds and the same window in \(route.scopeDescription) \
          stays focused.
          """,
        )
      }
      if route.concurrentMenus == true {
        return Text(
          """
          Tries every menu in saved order in \(route.scopeDescription), even after a match or missing item. \
          Stops on errors or focus loss. \
          \(route.dispatchesRepeat == true ? "Checks every path again while held." : "Runs once.")
          """,
        )
      }
      if route.concurrentKeys == true {
        return Text(
          """
          Sends each keyboard command as complete taps in \(route.scopeDescription), with 1 ms between commands. \
          Stops on failure or focus loss. \(cadence)
          """,
        )
      }
      return Text(
        """
        Runs the saved commands in order in \(route.scopeDescription) while the original app stays focused. \
        Stops if a step fails or does nothing. \(cadence)
        """,
      )
    }
  }
}
