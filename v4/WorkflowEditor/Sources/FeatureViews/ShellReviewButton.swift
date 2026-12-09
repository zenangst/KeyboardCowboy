import Configuration
import SwiftUI

struct ShellReviewButton: View {
  @Environment(EditorConfiguration.self) private var configuration
  @State private var draft: EditorConfiguration.ShellReviewDraft?
  @State private var reviewUnavailable = false

  let revision: EditorConfiguration.RenameDraft
  let command: ConfigurationDocument.CommandRow

  var body: some View {
    Button("Review Shell Script…") {
      draft = configuration.shellReviewDraft(revision, commandID: command.id)
      reviewUnavailable = draft == nil
    }
    .accessibilityLabel("Review shell script for \(command.name)")
    .sheet(item: $draft) { draft in
      ShellReviewSheet(draft: draft)
    }
    .alert("Shell Script Review Unavailable", isPresented: $reviewUnavailable) {} message: {
      Text("Only a uniquely identified inline shell script in the current saved configuration can be reviewed.")
    }
  }
}

private struct ShellReviewSheet: View {
  @Environment(EditorConfiguration.self) private var configuration
  @Environment(\.dismiss) private var dismiss
  @FocusState private var closeFocused: Bool
  @State private var updateFailed = false
  @State private var becameStale = false

  let draft: EditorConfiguration.ShellReviewDraft

  var body: some View {
    let isCurrent = configuration.matches(draft.revision)
    let isStale = becameStale || !isCurrent
    VStack(alignment: .leading, spacing: 12) {
      Text("Review Inline Shell Script")
        .font(.headline)
        .accessibilityHeading(.h1)
      Text(draft.name).font(.subheadline)
      Text("Approval applies only to the exact source below for this command. It does not run the script or approve configuration activation.")
      ScrollView([.horizontal, .vertical]) {
        Text(verbatim: draft.review.source)
          .font(.body.monospaced())
          .textSelection(.enabled)
          .padding(8)
      }
      .frame(height: 240)
      .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
      if isStale {
        Text("The configuration changed. Close and reopen this review to see the current saved script.")
          .foregroundStyle(.secondary)
      } else if updateFailed {
        Text("The approval change could not be confirmed. Close and reopen this review before trying again.")
          .foregroundStyle(.red)
      }
      HStack {
        Spacer()
        Button("Close", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
          .focused($closeFocused)
        Button("Revoke Approval") { updateApproval(false) }
          .disabled(isStale || updateFailed)
        Button("Approve Script") { updateApproval(true) }
          .disabled(isStale || updateFailed)
      }
    }
    .padding(20)
    .frame(width: 560)
    .defaultFocus($closeFocused, true)
    .onChange(of: isCurrent) { _, isCurrent in
      if !isCurrent { becameStale = true }
    }
  }

  private func updateApproval(_ approve: Bool) {
    guard !becameStale, !updateFailed else { return }

    do {
      try configuration.setShellApproval(approve, for: draft)
      dismiss()
    } catch ConfigurationWriter.SaveError.conflict {
      becameStale = true
    } catch {
      updateFailed = true
    }
  }
}
