import SwiftUI

extension ContentSplit {
  @Injectable
  struct AddWorkflow: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var isAdding = false
    @State private var error: String?

    var content: some View {
      Button(action: add) {
        SwiftUI.Label("Add Workflow", systemImage: "plus")
      }
      .buttonStyle(EditorButtonStyle(toolbar: true))
      .labelStyle(.iconOnly)
      .help("Add Workflow")
      .disabled(!configuration.canAddWorkflow || isAdding)
      .alert("Couldn’t add workflow", isPresented: Binding(
        get: { error != nil }, set: { if !$0 { error = nil } },
      )) {
        Button("OK") {}
      } message: { Text(error ?? "") }
    }

    private func add() {
      let configurationID = configuration.selectedConfigurationID
      let groupID = configuration.selectedGroupID
      isAdding = true
      error = nil
      Task {
        defer { isAdding = false }
        guard configuration.selectedConfigurationID == configurationID,
              configuration.selectedGroupID == groupID else { return }

        do {
          try await configuration.addNextWindowWorkflow()
        } catch {
          self.error = error.localizedDescription
        }
      }
    }
  }
}
