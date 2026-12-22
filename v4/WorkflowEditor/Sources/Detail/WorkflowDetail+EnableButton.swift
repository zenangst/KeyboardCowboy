import SwiftUI

extension DetailSplit {
  @Injectable
  struct EnableButton: View {
    @Environment(EditorConfiguration.self) private var configuration
    @State private var isSaving = false
    @State private var error: String?

    var content: some View {
      if let workflow = configuration.selectedWorkflow {
        let status = workflow.isEnabled ? "Enabled" : "Disabled"
        VStack(alignment: .trailing) {
          if configuration.canRenameWorkflow {
            Toggle(status, isOn: Binding(
              get: { workflow.isEnabled },
              set: save,
            ))
            .toggleStyle(.switch)
            .fixedSize()
            .accessibilityLabel("Workflow enabled")
            .disabled(isSaving)
          } else {
            Text(status)
              .font(.caption.weight(.medium))
              .padding(.horizontal, \.large)
              .padding(.vertical, \.medium)
              .background(.quaternary, in: Capsule())
              .accessibilityLabel("Workflow status: \(status)")
          }
        }
        .alert("Couldn’t update workflow", isPresented: Binding(
          get: { error != nil }, set: { if !$0 { error = nil } },
        )) {
          Button("OK") {}
        } message: { Text(error ?? "") }
      }
    }

    private func save(_ isEnabled: Bool) {
      guard !isSaving, configuration.selectedWorkflow?.isEnabled != isEnabled,
            let draft = configuration.renameDraft() else { return }

      isSaving = true
      error = nil
      Task {
        defer { isSaving = false }
        do {
          try await configuration.saveWorkflowEnabled(draft, isEnabled: isEnabled)
        } catch {
          self.error = error.localizedDescription
        }
      }
    }
  }
}
