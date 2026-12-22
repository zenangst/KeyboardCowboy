import Configuration
import SwiftUI

extension DetailSplit {
  @Injectable
  struct WorkflowName: View {
    @Environment(EditorConfiguration.self) private var configuration
    @Environment(\.dismiss) private var dismiss
    @State private var draft: EditorConfiguration.RenameDraft
    @State private var name: String
    @State private var isBusy = false
    @State private var saveConflict = false
    @State private var error: String?

    init(draft: EditorConfiguration.RenameDraft) {
      _draft = State(initialValue: draft)
      _name = State(initialValue: draft.name)
    }

    var content: some View {
      let isStale = saveConflict || !configuration.matches(draft)
      VStack(alignment: .leading, spacing: \.sectionGap) {
        Text("Rename Workflow").font(.headline)
        Text("Name in reviewed revision: \(draft.name)")
          .foregroundStyle(.secondary)
        TextField("Workflow name", text: $name)
        if isStale {
          Text("The configuration changed on disk. Your draft has been kept.")
          if configuration.canRenameWorkflow, configuration.workflowAddress == draft.address {
            Button("Reload Current Revision") { reload() }
          } else {
            Text(configuration.reloadError ?? "This workflow is unavailable for editing in the current revision.")
              .foregroundStyle(.secondary)
          }
        }
        if let error {
          Text(error).foregroundStyle(.red)
        }
        HStack {
          Spacer()
          Button("Cancel", role: .cancel) { dismiss() }
            .keyboardShortcut(.cancelAction)
          Button("Save") { save() }
            .disabled(isStale || name == draft.name || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .keyboardShortcut(.defaultAction)
        }
      }
      .padding()
      .frame(width: 420)
      .disabled(isBusy)
      .interactiveDismissDisabled(isBusy)
    }

    private func reload() {
      isBusy = true
      error = nil
      Task {
        defer { isBusy = false }
        do {
          draft = try await configuration.reloadRenameDraft(draft)
          saveConflict = false
        } catch {
          self.error = error.localizedDescription
        }
      }
    }

    private func save() {
      isBusy = true
      error = nil
      Task {
        defer { isBusy = false }
        do {
          try await configuration.saveRename(draft, name: name)
          dismiss()
        } catch ConfigurationWriter.SaveError.conflict {
          saveConflict = true
        } catch {
          self.error = error.localizedDescription
        }
      }
    }
  }
}
