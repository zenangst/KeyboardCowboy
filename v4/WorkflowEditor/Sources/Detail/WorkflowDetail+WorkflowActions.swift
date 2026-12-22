import SwiftUI

extension DetailSplit {
  @Injectable
  struct WorkflowActions: View {
    @Environment(EditorConfiguration.self) private var configuration

    let runBlocker: String?
    let onRename: () -> Void
    let onDelete: () -> Void
    let onDuplicate: () -> Void
    let isSaving: Bool

    var content: some View {
      ViewThatFits(in: .horizontal) {
        HStack { actions }
        VStack(alignment: .leading) { actions }
      }
      .buttonStyle(EditorButtonStyle(toolbar: true))
    }

    @ViewBuilder private var actions: some View {
      Button("Run Workflow", action: configuration.runSelectedWorkflow)
        .disabled(runBlocker != nil || configuration.isRunningWorkflow)
        .help(runBlocker ?? "Run the selected workflow from the current saved default configuration")

      if configuration.canRenameWorkflow {
        Menu {
          Button("Rename…", action: onRename)
          Button("Duplicate Workflow", action: onDuplicate)
          Divider()
          Button("Delete Workflow…", role: .destructive, action: onDelete)
        } label: {
          Label("Workflow Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
        .help("Workflow Actions")
        .disabled(isSaving)
      }
    }
  }
}
