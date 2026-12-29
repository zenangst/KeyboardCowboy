import SwiftUI

extension DetailSplit.CommandsSection.Editing {
  func editShell(
    _ source: String = "", commandID: String? = nil, kind: DetailSplit.CommandsSection.Draft.Kind = .inlineShell,
  ) {
    guard let revision = configuration.renameDraft() else { return }

    do {
      let shellEdit: EditorConfiguration.ShellEditDraft? = if case .inlineShell = kind, let commandID {
        try configuration.beginShellEdit(revision, commandID: commandID)
      } else {
        nil
      }
      values.input = source
      error = nil
      draft = .init(revision: revision, commandID: commandID, kind: kind, shellEdit: shellEdit)
    } catch {
      self.error = error.localizedDescription
    }
  }
}

extension DetailSplit.CommandsSection {
  struct ShellSaveConfirmation: ViewModifier {
    @Binding var preview: EditorConfiguration.ShellSavePreview?
    let save: (EditorConfiguration.ShellSavePreview, Bool) -> Void

    func body(content: Content) -> some View {
      content.alert("Save Script Changes?", isPresented: Binding(
        get: { preview != nil },
        set: { if !$0 { preview = nil } },
      ), presenting: preview) { preview in
        Button("Cancel", role: .cancel) {}
        Button("Save Without Renewal") { save(preview, false) }
        if preview.renewsManual || preview.renewsKeyboard {
          Button("Save and Keep Approval") { save(preview, true) }
        }
      } message: { preview in
        let manual = preview.renewsManual ? "Keeps approval" : "Needs review to run"
        let keyboard = preview.renewsKeyboard ? "Keeps approval" : "Needs review to run"
        let noRenewal = preview.renewsManual || preview.renewsKeyboard
          ? "\n\nWithout renewal, neither approval carries over for this edit." : ""
        Text("Manual: \(manual)\nKeyboard: \(keyboard)\(noRenewal)")
      }
    }
  }
}
