import Configuration
import FileSystem
import Foundation

extension EditorConfiguration {
  struct ShellReviewDraft: Identifiable {
    let id = UUID()
    let revision: RenameDraft
    let name: String
    let review: InlineShellApproval.Review
    let keyboardReview: InlineShellApproval.Review?
    let isManuallyApproved: Bool
    let isKeyboardApproved: Bool
    let hasNarrowerKeyboardApproval: Bool
    let keyboardRevocationPreview: InlineShellApproval.RevocationPreview?

    var needsReview: Bool {
      keyboardReview != nil ? !isKeyboardApproved : !isManuallyApproved
    }
  }

  enum ShellReviewError: Error {
    case unconfirmedChange
  }

  func shellReviewDraft(_ revision: RenameDraft, commandID: String) -> ShellReviewDraft? {
    guard !WorkflowEditorMain.isPrivateAcceptance, matches(revision), let location,
          let row = selectedWorkflow?.commands.first(where: { $0.id == commandID })
    else { return nil }

    let keyboard = InlineShellApproval.keyboardReview(
      in: revision.snapshot,
      at: location,
      workflow: revision.address,
      commandID: commandID,
    )
    guard let review = InlineShellApproval.review(
      in: revision.snapshot,
      at: location,
      workflow: revision.address,
      commandID: commandID,
    ) ?? keyboard else { return nil }

    if let keyboard, keyboard.compiledAppleScript?.bytes != review.compiledAppleScript?.bytes { return nil }

    let approved = keyboard.map { InlineShellApproval.isApproved($0, at: location) } ?? false
    let narrower = !approved && keyboard?.binding?.scopedScriptPrefixes != nil &&
      InlineShellApproval
      .approvedKeyboardReviews(in: revision.snapshot, at: location)[revision.address.workflowID] != nil
    let impact = keyboard.flatMap {
      InlineShellApproval.keyboardRevocationPreview($0, in: revision.snapshot, at: location)
    }
    return ShellReviewDraft(
      revision: revision, name: row.name, review: review, keyboardReview: keyboard,
      isManuallyApproved: InlineShellApproval.approvedSource(for: review, at: location) != nil,
      isKeyboardApproved: approved, hasNarrowerKeyboardApproval: narrower, keyboardRevocationPreview: impact,
    )
  }

  func setShellApproval(_ approve: Bool, for draft: ShellReviewDraft, keyboard: Bool = false) throws {
    guard !WorkflowEditorMain.isPrivateAcceptance, matches(draft.revision), let location else {
      throw ConfigurationWriter.SaveError.conflict
    }
    guard let review = keyboard ? draft.keyboardReview : draft.review,
          keyboard || review.binding == nil else { throw ShellReviewError.unconfirmedChange }

    do {
      if approve {
        try InlineShellApproval.approve(review, at: location)
      } else {
        try InlineShellApproval.revoke(review, at: location)
      }
    } catch FileSystem.RevisionedFile.Failure.conflict {
      throw ConfigurationWriter.SaveError.conflict
    }
    let isApproved = InlineShellApproval.isApproved(review, at: location)
    guard isApproved == approve else { throw ShellReviewError.unconfirmedChange }
  }
}
