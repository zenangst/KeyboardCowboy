import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.WorkflowCall) -> some View {
    Text("Run Workflow with ID “\(command.workflowID)” (Manual Only)")
  }

  func repeatLastWorkflowDetails() -> some View {
    Text(
      """
      Repeats the last eligible workflow. Must be the only saved command. Run it from the command line or with an \
      ordinary keyboard shortcut.
      """,
    )
  }

  func activateLastApplicationDetails() -> some View {
    Text("""
    Activates the previous distinct application observed by the Service if it is still running. It does not relaunch \
    an app.
    Run the saved workflow with `kc workflow run`. The Editor’s Run Workflow button and automatic triggers cannot run \
    this command.
    """)
  }

  func legacyWorkspaceDetails() -> some View {
    Text("Workspace commands are no longer supported. Use macOS Spaces to switch desktops.")
  }
}
