import Configuration
import KeyCodeSystem
import SwiftUI

extension ContentSplit {
  @Injectable
  struct WorkflowRows: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var layout: KeyCodeSystem.Layout?
    @State private var isMoving = false
    @FocusState private var listFocused: Bool
    let group: ConfigurationDocument.Group
    @Binding var moveError: String?

    var content: some View {
      let draft = configuration.renameGroupDraft()
      let selection = Binding(get: { configuration.selectedWorkflowIDs }, set: configuration.selectWorkflows)
      List(selection: selection) {
        ForEach(group.workflows) { workflow in
          WorkflowRow(workflow: workflow, layout: layout, status: configuration.keyboardShortcutStatus(for: workflow))
            .editorListRow(selected: configuration.selectedWorkflowIDs.contains(workflow.id), focused: listFocused)
            .tag(workflow.id)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .moveDisabled(draft == nil || isMoving)
        }
        .onMove { offsets, destination in
          guard let draft, !isMoving else { return }

          isMoving = true
          Task {
            defer { isMoving = false }
            do {
              try await configuration.moveWorkflows(draft, fromOffsets: offsets, toOffset: destination)
            } catch { moveError = error.localizedDescription }
          }
        }
      }
      .focused($listFocused)
      .listStyle(.plain)
      .contentMargins(.horizontal, 0, for: .scrollContent)
      .scrollContentBackground(.hidden)
      .onAppear { layout = try? KeyCodeSystem.Layout.current() }
      .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
        layout = try? KeyCodeSystem.Layout.current()
      }
    }
  }
}
