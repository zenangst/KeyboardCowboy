import SwiftUI

extension ContentSplit {
  struct AddWorkflow: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var isAdding = false
    @State private var error: String?

    var body: some View {
      VStack {
        HStack {
          Text("Workflows").font(.headline)
          Spacer()
          Menu {
            Button("Next Window") { add() }
          } label: {
            Label("Add Workflow", systemImage: "plus")
          }
          .disabled(!configuration.canAddWorkflow || isAdding)
        }
        if let error {
          Text(error).font(.caption).foregroundStyle(.red)
        }
      }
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
