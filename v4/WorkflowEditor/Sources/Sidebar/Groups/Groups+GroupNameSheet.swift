import Configuration
import SwiftUI

extension SidebarSplit {
  @Injectable
  struct GroupNameSheet: View {
    @Environment(EditorConfiguration.self) private var configuration
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var isSaving = false
    @State private var saveConflict = false
    @State private var error: String?
    @FocusState private var isNameFocused: Bool
    let draft: EditorConfiguration.GroupNameDraft

    init(draft: EditorConfiguration.GroupNameDraft) {
      self.draft = draft
      _name = State(initialValue: draft.name)
    }

    var content: some View {
      let isStale = saveConflict || !configuration.matches(draft)
      VStack(alignment: .leading, spacing: \.sectionGap) {
        Text(draft.isRename ? "Rename Group" : "Add Group").font(.headline)
        TextField("Group name", text: $name)
          .focused($isNameFocused)
        if isStale {
          Text("The configuration changed. Cancel and reopen to edit the current revision.")
            .foregroundStyle(.secondary)
        } else if let error {
          Text(error).foregroundStyle(.red)
        }
        HStack {
          Spacer()
          Button("Cancel", role: .cancel) { dismiss() }
            .keyboardShortcut(.cancelAction)
          Button(draft.isRename ? "Save" : "Add") { save() }
            .keyboardShortcut(.defaultAction)
            .disabled(isStale || name == draft.name || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .padding()
      .frame(width: 360)
      .defaultFocus($isNameFocused, true)
      .disabled(isSaving)
      .interactiveDismissDisabled(isSaving)
    }

    private func save() {
      isSaving = true
      error = nil
      Task {
        defer { isSaving = false }
        do {
          try await configuration.saveGroupName(draft, name: name)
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
