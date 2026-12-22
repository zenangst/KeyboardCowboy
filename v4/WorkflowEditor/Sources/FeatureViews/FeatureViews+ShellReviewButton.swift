import Configuration
import SwiftUI

@Injectable
struct ShellReviewButton: View {
  @Environment(EditorConfiguration.self) private var configuration
  @State private var draft: EditorConfiguration.ShellReviewDraft?
  @State private var reviewUnavailable = false

  let revision: EditorConfiguration.RenameDraft
  let command: ConfigurationDocument.CommandRow

  private var language: String {
    if command.editableRunShortcut != nil { return "Shortcut Keyboard Access" }
    if command.editableInlineJXA != nil { return "Inline JavaScript for Automation (JXA)" }
    if command.originalInlineAppleScript != nil || command.reviewedAppleScriptFile != nil { return "AppleScript" }
    return "Shell Script"
  }

  var content: some View {
    Button("Review \(language)…") {
      draft = configuration.shellReviewDraft(revision, commandID: command.id)
      reviewUnavailable = draft == nil
    }
    .accessibilityLabel("Review \(language) for \(command.name)")
    .sheet(item: $draft) { draft in
      ShellReviewSheet(draft: draft)
    }
    .alert("Review Unavailable", isPresented: $reviewUnavailable) {} message: {
      Text("This saved command does not have an eligible review.")
    }
  }
}
