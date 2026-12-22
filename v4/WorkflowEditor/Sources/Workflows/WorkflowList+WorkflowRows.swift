import Configuration
import KeyCodeSystem
import SwiftUI

extension ContentSplit {
  @Injectable
  struct WorkflowRows: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var layout: KeyCodeSystem.Layout?
    @State private var isSaving = false
    @State private var removal: Removal?
    @FocusState private var listFocused: Bool
    let group: ConfigurationDocument.Group
    @Binding var editError: String?

    private struct Removal {
      let draft: EditorConfiguration.GroupNameDraft
      let ids: Set<String>
      let label: String
    }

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
            .moveDisabled(draft == nil || isSaving)
        }
        .onMove { offsets, destination in
          guard let draft else { return }

          save {
            try await configuration.moveWorkflows(draft, fromOffsets: offsets, toOffset: destination)
          }
        }
      }
      .contextMenu(forSelectionType: String.self) { ids in
        if let draft, !ids.isEmpty, !isSaving {
          let workflows = group.workflows.filter { ids.contains($0.id) }
          WorkflowSelectionMenu(
            workflows: workflows, destinations: configuration.selectedConfiguration?.groups.filter {
              $0.id != group.id
            } ?? [],
          ) { edit in
            if case .delete = edit {
              let label = workflows.count == 1 ? "“\(workflows[0].name)”" : "\(workflows.count) workflows"
              removal = Removal(draft: draft, ids: ids, label: label)
            } else {
              save { try await configuration.editWorkflows(ids, in: draft, edit: edit) }
            }
          }
        }
      }
      .alert("Delete Workflows?", isPresented: Binding(
        get: { removal != nil }, set: { if !$0 { removal = nil } },
      ), presenting: removal) { removal in
        Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        Button("Delete", role: .destructive) {
          save { try await configuration.editWorkflows(removal.ids, in: removal.draft, edit: .delete) }
        }
      } message: { removal in
        Text("\(removal.label) will be permanently deleted from “\(removal.draft.name)”.")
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

    private func save(_ action: @escaping @MainActor () async throws -> Void) {
      guard !isSaving else { return }

      isSaving = true
      Task {
        defer { isSaving = false }
        do {
          try await action()
        } catch { editError = error.localizedDescription }
      }
    }
  }
}
