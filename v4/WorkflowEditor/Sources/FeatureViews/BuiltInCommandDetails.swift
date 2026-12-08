import Commands
import SwiftUI

extension DetailSplit.CommandsSection {
  func commandDetails(_ command: Command.WorkflowCall) -> some View {
    Text("Run Workflow with ID “\(command.workflowID)” (Manual Only)")
  }

  func repeatLastWorkflowDetails() -> some View {
    Text("Repeats the last eligible workflow. Must be the only command in the workflow.")
  }

  func activateLastApplicationDetails() -> some View {
    Text("Activates the previously active application if it is still running (Manual Only).")
  }

  func legacyWorkspaceDetails() -> some View {
    Text("Workspace commands are no longer supported. Use macOS Spaces to switch desktops.")
  }
}
