import Configuration
import SwiftUI

@Injectable
struct ShellReviewButton: View {
  @Environment(EditorConfiguration.self) private var configuration
  @State private var needsReview = false

  let revision: EditorConfiguration.RenameDraft
  let command: ConfigurationDocument.CommandRow
  let isPresented: Bool
  let review: () -> Void

  private var language: String {
    if command.editableRunShortcut != nil { return "Shortcut Keyboard Access" }
    if command.editableInlineJXA != nil { return "Inline JavaScript for Automation (JXA)" }
    if command.originalInlineAppleScript != nil || command.reviewedAppleScriptFile != nil { return "AppleScript" }
    return "Shell Script"
  }

  var content: some View {
    HStack {
      if needsReview {
        Button("Review \(language)…", action: review)
          .accessibilityLabel("Review \(language) for \(command.name)")
      }
    }
    .task(id: revision.snapshot.source) { refresh() }
    .onChange(of: isPresented) {
      if !isPresented { refresh() }
    }
  }

  private func refresh() {
    needsReview = configuration.shellReviewDraft(revision, commandID: command.id)?.needsReview == true
  }
}
