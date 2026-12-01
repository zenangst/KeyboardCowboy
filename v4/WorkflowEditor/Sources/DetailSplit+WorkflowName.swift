import SwiftUI

extension DetailSplit {
  struct WorkflowName: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var draft: EditorConfiguration.RenameDraft?
    @State private var name = ""
    @State private var isSaving = false
    @State private var error: String?
    let title: String

    var body: some View {
      VStack(alignment: .leading) {
        if let draft {
          TextField("Workflow name", text: $name)
            .disabled(isSaving)
          HStack {
            Button("Save") { save(draft) }
              .disabled(isSaving || name == title || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel") {
              self.draft = nil
              error = nil
            }
            .disabled(isSaving)
          }
          if let error {
            Text(error).foregroundStyle(.secondary)
          }
        } else {
          Text(title).font(.title2)
          if configuration.canRenameWorkflow {
            Button("Rename…") {
              name = title
              draft = configuration.renameDraft()
            }
          }
        }
      }
    }

    private func save(_ draft: EditorConfiguration.RenameDraft) {
      isSaving = true
      error = nil
      Task {
        defer { isSaving = false }
        do {
          try await configuration.saveRename(draft, name: name)
          self.draft = nil
        } catch {
          self.error = error.localizedDescription
        }
      }
    }
  }
}
