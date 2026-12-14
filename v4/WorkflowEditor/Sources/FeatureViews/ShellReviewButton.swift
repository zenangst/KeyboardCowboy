import Configuration
import SwiftUI

struct ShellReviewButton: View {
  @Environment(EditorConfiguration.self) private var configuration
  @State private var draft: EditorConfiguration.ShellReviewDraft?
  @State private var reviewUnavailable = false

  let revision: EditorConfiguration.RenameDraft
  let command: ConfigurationDocument.CommandRow

  var body: some View {
    let language = command.originalInlineAppleScript == nil ? "Shell Script" : "AppleScript"
    Button("Review \(language)…") {
      draft = configuration.shellReviewDraft(revision, commandID: command.id)
      reviewUnavailable = draft == nil
    }
    .accessibilityLabel("Review \(language) for \(command.name)")
    .sheet(item: $draft) { draft in
      ShellReviewSheet(draft: draft)
    }
    .alert("Script Review Unavailable", isPresented: $reviewUnavailable) {} message: {
      Text("This saved command does not have an eligible script review.")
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
      Text(draft.review.isKeyboardAppleScript ? "Review Inline AppleScript" : "Review Inline Shell Script")
        .font(.headline)
        .accessibilityHeading(.h1)
      Text(draft.name).font(.subheadline)
      Text("Approval applies only to the exact source below for this command. It does not run the script or approve configuration activation.")
      if draft.review.executableShellArguments != nil {
        Text("Launch the saved executable path directly using its shebang. Editing the file at that path does not require new approval.")
      } else if draft.review.usesLegacyDirectShell {
        Text("Launch mode: run the saved executable paths directly with literal arguments. Changes to an executable at the same path do not require a new review.")
      }
      ScrollView([.horizontal, .vertical]) {
        Text(verbatim: draft.review.source)
          .font(.body.monospaced())
          .textSelection(.enabled)
          .padding(8)
      }
      .frame(height: 240)
      .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
      if let binding = draft.keyboardReview?.binding, !binding.keys.isEmpty {
        Text("Keyboard shortcut: \(binding.keys.map(\.display).joined(separator: " → "))")
        ScrollView {
          Text(verbatim: binding.allowedBundles.isEmpty ? "All applications" : "Only: \(binding.allowedBundles.joined(separator: ", "))")
          if let excluded = binding.excludedBundleIdentifiers {
            Text(verbatim: "Except: \(excluded.joined(separator: ", "))")
          }
        }
        .frame(maxHeight: 84)
        .textSelection(.enabled)
        HStack {
          Button("Revoke Keyboard Shortcut") { updateApproval(false, keyboard: true) }
          Button("Approve Keyboard Shortcut") { updateApproval(true, keyboard: true) }
        }
        .disabled(isStale || updateFailed)
      }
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
        if draft.review.binding == nil {
          Button("Revoke Manual Approval") { updateApproval(false) }
            .disabled(isStale || updateFailed)
          Button("Approve Manual Run") { updateApproval(true) }
            .disabled(isStale || updateFailed)
        }
      }
    }
    .padding(20)
    .frame(width: 560)
    .defaultFocus($closeFocused, true)
    .onChange(of: isCurrent) { _, isCurrent in
      if !isCurrent { becameStale = true }
    }
  }

  private func updateApproval(_ approve: Bool, keyboard: Bool = false) {
    guard !becameStale, !updateFailed else { return }

    do {
      try configuration.setShellApproval(approve, for: draft, keyboard: keyboard)
      dismiss()
    } catch ConfigurationWriter.SaveError.conflict {
      becameStale = true
    } catch {
      updateFailed = true
    }
  }
}
