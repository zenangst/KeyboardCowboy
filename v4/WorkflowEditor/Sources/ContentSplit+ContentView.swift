import Configuration
import KeyCodeSystem
import SwiftUI

extension ContentSplit {
  @Injectable
  struct ContentView: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var layout: KeyCodeSystem.Layout?
    @State private var isMoving = false
    @State private var moveError: String?
    @FocusState private var listFocused: Bool

    var content: some View {
      VStack(spacing: \.medium) {
        Text("Workflows")
          .font(.headline)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, \.large)
        if let group = configuration.selectedGroup, !group.workflows.isEmpty {
          workflowList(group)
        } else {
          Text(configuration.selectedGroup == nil ? "Select a group" : "No workflows")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .alert("Couldn’t reorder workflows", isPresented: Binding(
        get: { moveError != nil }, set: { if !$0 { moveError = nil } },
      )) {
        Button("OK") {}
      } message: { Text(moveError ?? "") }
      .frame(maxWidth: .infinity, alignment: .leading)
      .navigationTitle(configuration.selectedGroup?.name ?? "Workflows")
      .toolbar {
        ToolbarItem(placement: .navigation) {
          AddWorkflow()
            .id(GroupSelection(
              configurationID: configuration.selectedConfigurationID,
              groupID: configuration.selectedGroupID,
            ))
            .tint(nil)
        }
        .hideSharedBackground()
      }
      .onAppear { layout = try? KeyCodeSystem.Layout.current() }
      .onReceive(DistributedNotificationCenter.default().publisher(for: EditorShortcutBadge.inputSourceChanged)) { _ in
        layout = try? KeyCodeSystem.Layout.current()
      }
    }

    private struct GroupSelection: Hashable {
      let configurationID: String?
      let groupID: String?
    }

    private func workflowList(_ group: ConfigurationDocument.Group) -> some View {
      let draft = configuration.renameGroupDraft()
      let selection = Binding(get: { configuration.selectedWorkflowIDs }, set: configuration.selectWorkflows)
      return List(selection: selection) {
        ForEach(group.workflows) { workflow in
          workflowRow(workflow)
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
    }

    private func workflowRow(_ workflow: ConfigurationDocument.Workflow) -> some View {
      let activation = workflow.keyboardActivation ?? workflow.keyboardModeActivation
      let status = if activation != nil || workflow.keyboardSequenceActivation != nil {
        configuration.keyboardShortcutStatus(for: workflow)
      } else {
        nil as String?
      }

      return HStack(spacing: \.large) {
        WorkflowIconStack(commands: workflow.commands)
        Text(workflow.name)
        Spacer()
        if status == EditorConfiguration.pendingActivationReview {
          Image(systemName: "clock.badge.exclamationmark")
            .foregroundStyle(.orange)
            .accessibilityLabel(EditorConfiguration.pendingActivationReview)
            .help(EditorConfiguration.pendingActivationReview)
        }
        VStack(alignment: .trailing, spacing: \.small) {
          if let activation {
            EditorShortcutBadge(activation: activation, layout: layout)
          }
          if !workflow.isEnabled {
            Text("Disabled").font(.caption2).foregroundStyle(.secondary)
          }
          if let status, status != EditorConfiguration.pendingActivationReview {
            Status(text: status)
          }
        }
      }
      .padding(.vertical, \.large)
      .padding(.horizontal, \.small)
      .editorListRow(selected: configuration.selectedWorkflowIDs.contains(workflow.id), focused: listFocused)
    }
  }
}
