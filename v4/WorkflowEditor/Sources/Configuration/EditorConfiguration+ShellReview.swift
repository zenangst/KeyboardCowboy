import Configuration
import FileSystem
import Foundation
import KeyCodeSystem

extension EditorConfiguration {
  struct ShellApprovalContext: Equatable {
    let manualStore: Data?
    let keyboardStore: Data?
    private let layout: Data?

    static func manualURL(at location: ConfigurationLocation) -> URL {
      location.url.deletingLastPathComponent().appending(path: "inline-shell-approvals.json")
    }

    @MainActor init(at location: ConfigurationLocation) throws {
      try self.init(at: location, layout: (try? KeyCodeSystem.Layout.ShortcutLookup.current())?.fingerprint)
    }

    init(at location: ConfigurationLocation, layout: Data?) throws {
      manualStore = try FileSystem.RevisionedFile.read(at: Self.manualURL(at: location))
      keyboardStore = try FileSystem.RevisionedFile.read(at: InlineShellApproval.keyboardApprovalURL(at: location))
      self.layout = layout
    }
  }

  struct ShellReviewDraft: Identifiable {
    let id = UUID()
    let revision: RenameDraft
    let detailRevision: Int
    let context: ShellApprovalContext
    let name: String
    let review: InlineShellApproval.Review
    let keyboardReview: InlineShellApproval.Review?
    let isManuallyApproved: Bool
    let isKeyboardApproved: Bool
    let hasNarrowerKeyboardApproval: Bool
    let keyboardRevocationPreview: InlineShellApproval.RevocationPreview?

    var hasManualReview: Bool { review.binding == nil }

    var needsReview: Bool {
      keyboardReview != nil ? !isKeyboardApproved : !isManuallyApproved
    }
  }

  enum ShellReviewError: Error {
    case unconfirmedChange
  }

  func waitForShellApprovalChange(_ draft: ShellReviewDraft) async -> Bool {
    guard let location,
          let manual = try? FileSystem.FileObserver(at: ShellApprovalContext.manualURL(at: location)),
          let keyboard = try? FileSystem.FileObserver(at: InlineShellApproval.keyboardApprovalURL(at: location)),
          (try? ShellApprovalContext(at: location)) == draft.context else { return true }

    return await withTaskGroup(of: Bool.self) { group in
      for observer in [manual, keyboard] {
        group.addTask { await observer.changes.first { _ in true } != nil }
      }
      let changed = await group.next() == true
      group.cancelAll()
      return changed
    }
  }

  func shellReviewDraft(_ revision: RenameDraft, commandID: String) -> ShellReviewDraft? {
    guard !WorkflowEditorMain.isPrivateAcceptance, matches(revision), let location,
          let context = try? ShellApprovalContext(at: location),
          let row = selectedWorkflow?.commands.first(where: { $0.id == commandID }),
          let reviews = CommandApprovalProbe.reviews(
            in: revision.snapshot, at: location, workflow: revision.address, commandID: commandID,
          ) else { return nil }

    let (review, keyboard) = reviews
    let approved = keyboard.map { InlineShellApproval.isApproved($0, at: location) } ?? false
    let narrower = !approved && keyboard?.binding?.scopedScriptPrefixes != nil &&
      InlineShellApproval
      .approvedKeyboardReviews(in: revision.snapshot, at: location)[revision.address.workflowID] != nil
    let impact = keyboard.flatMap {
      InlineShellApproval.keyboardRevocationPreview($0, in: revision.snapshot, at: location)
    }
    let isManuallyApproved = review.binding == nil && InlineShellApproval.isApproved(review, at: location)
    guard (try? ShellApprovalContext(at: location)) == context,
          (try? FileSystem.RevisionedFile.read(at: location.url)) == revision.snapshot.source else { return nil }

    return ShellReviewDraft(
      revision: revision, detailRevision: detailRevision, context: context,
      name: row.editorDisplayName, review: review, keyboardReview: keyboard, isManuallyApproved: isManuallyApproved,
      isKeyboardApproved: approved, hasNarrowerKeyboardApproval: narrower, keyboardRevocationPreview: impact,
    )
  }

  func setShellApproval(_ approve: Bool, for draft: ShellReviewDraft, keyboard: Bool = false) throws {
    guard !WorkflowEditorMain.isPrivateAcceptance, draft.detailRevision == detailRevision, matches(draft.revision),
          let location, (try? ShellApprovalContext(at: location)) == draft.context
    else {
      throw ConfigurationWriter.SaveError.conflict
    }
    guard let review = keyboard ? draft.keyboardReview : draft.review,
          keyboard || review.binding == nil else { throw ShellReviewError.unconfirmedChange }

    do {
      try InlineShellApproval.setApproval(
        approve, for: review, at: location,
        expectedStoreRevision: keyboard ? draft.context.keyboardStore : draft.context.manualStore,
      )
    } catch FileSystem.RevisionedFile.Failure.conflict {
      throw ConfigurationWriter.SaveError.conflict
    }
    let isApproved = InlineShellApproval.isApproved(review, at: location)
    guard isApproved == approve else { throw ShellReviewError.unconfirmedChange }

    detailRevision &+= 1
  }
}
