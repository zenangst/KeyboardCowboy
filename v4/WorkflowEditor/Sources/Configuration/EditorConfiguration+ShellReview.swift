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
    enum ApprovalState: Equatable {
      case notApproved, revisionOnly, followsEditorEdits, staleOptIn
    }

    let id = UUID()
    let revision: RenameDraft
    let detailRevision: Int
    let context: ShellApprovalContext
    let name: String
    let review: InlineShellApproval.Review
    let keyboardReview: InlineShellApproval.Review?
    let keyboardRevocationReview: InlineShellApproval.Review
    let isManuallyApproved: Bool
    let isKeyboardApproved: Bool
    let manualFollowsEditorEdits: Bool
    let keyboardFollowsEditorEdits: Bool
    let manualApplicationRule: ConfigurationFile.GroupApplicationRule?
    let manualRouteAvailable: Bool
    let keyboardRouteAvailable: Bool
    let hasNarrowerKeyboardApproval: Bool
    let keyboardRevocationPreview: InlineShellApproval.RevocationPreview?

    var hasManualReview: Bool { review.binding == nil }

    func approvalState(keyboard: Bool) -> ApprovalState {
      let follows = keyboard ? keyboardFollowsEditorEdits : manualFollowsEditorEdits
      let approved = keyboard ? isKeyboardApproved || hasNarrowerKeyboardApproval : isManuallyApproved
      if follows { return approved ? .followsEditorEdits : .staleOptIn }
      return approved ? .revisionOnly : .notApproved
    }

    func canFollowEditorEdits(keyboard: Bool) -> Bool {
      if keyboard {
        guard !hasNarrowerKeyboardApproval, !keyboardFollowsEditorEdits || isKeyboardApproved,
              let keyboardReview else { return false }

        return InlineShellApproval.canFollowEditorEdits(keyboardReview)
      }
      return hasManualReview && InlineShellApproval.canFollowEditorEdits(review)
    }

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
          let workflow = selectedWorkflow, let row = workflow.commands.first(where: { $0.id == commandID }),
          let reviews = CommandApprovalProbe.reviews(
            in: revision.snapshot, at: location, workflow: revision.address, commandID: commandID,
          ) else { return nil }

    let (review, keyboard) = reviews
    let revocationReview = keyboard ?? InlineShellApproval.keyboardRevocationReview(review)
    let keyboardFollows = InlineShellApproval.followsEditorEdits(revocationReview, at: location)
    let approved = keyboard.map { InlineShellApproval.isApproved($0, at: location) } ?? false
    let runnableKeyboard = keyboard.flatMap { _ in
      InlineShellApproval.approvedKeyboardReviews(in: revision.snapshot, at: location)[revision.address.workflowID]
    }
    let keyboardAvailable = runnableKeyboard?.commandID == commandID
    let narrower = !approved && keyboardAvailable
    let impact = (narrower ? runnableKeyboard : keyboard).flatMap {
      InlineShellApproval.keyboardRevocationPreview($0, in: revision.snapshot, at: location)
    }
    let isManuallyApproved = review.binding == nil && InlineShellApproval.isApproved(review, at: location)
    let manualFollows = review.binding == nil && InlineShellApproval.followsEditorEdits(review, at: location)
    let manualAvailable = revision.snapshot.file?.requiresActivationReview == false &&
      selectedGroup?.isEnabled == true && workflow.isEnabled && workflow.preventsManualExecution != true &&
      (try? revision.snapshot.file?.workflowForRun(workflow.id)) != nil && row.isEnabled != false
    guard (try? ShellApprovalContext(at: location)) == context,
          (try? FileSystem.RevisionedFile.read(at: location.url)) == revision.snapshot.source else { return nil }

    return ShellReviewDraft(
      revision: revision, detailRevision: detailRevision, context: context,
      name: row.editorDisplayName, review: review, keyboardReview: keyboard, keyboardRevocationReview: revocationReview,
      isManuallyApproved: isManuallyApproved, isKeyboardApproved: approved,
      manualFollowsEditorEdits: manualFollows, keyboardFollowsEditorEdits: keyboardFollows,
      manualApplicationRule: selectedGroup?.applicationRule,
      manualRouteAvailable: manualAvailable, keyboardRouteAvailable: keyboardAvailable,
      hasNarrowerKeyboardApproval: narrower, keyboardRevocationPreview: impact,
    )
  }

  func setShellApproval(
    _ approve: Bool, for draft: ShellReviewDraft, keyboard: Bool = false, followsEditorEdits: Bool = false,
  ) throws {
    guard !WorkflowEditorMain.isPrivateAcceptance, draft.detailRevision == detailRevision, matches(draft.revision),
          let location, (try? ShellApprovalContext(at: location)) == draft.context
    else {
      throw ConfigurationWriter.SaveError.conflict
    }

    let keyboardReview = approve || !draft.keyboardFollowsEditorEdits
      ? draft.keyboardReview : draft.keyboardRevocationReview
    guard let review = keyboard ? keyboardReview : draft.review,
          keyboard || draft.hasManualReview,
          !followsEditorEdits || (approve && draft.canFollowEditorEdits(keyboard: keyboard))
    else { throw ShellReviewError.unconfirmedChange }

    do {
      try InlineShellApproval.setApproval(
        approve, for: review, at: location,
        expectedStoreRevision: keyboard ? draft.context.keyboardStore : draft.context.manualStore,
        followsEditorEdits: followsEditorEdits,
      )
    } catch FileSystem.RevisionedFile.Failure.conflict {
      throw ConfigurationWriter.SaveError.conflict
    }
    let isApproved = InlineShellApproval.isApproved(review, at: location)
    let follows = InlineShellApproval.followsEditorEdits(review, at: location)
    guard isApproved == approve, follows == followsEditorEdits else { throw ShellReviewError.unconfirmedChange }

    detailRevision &+= 1
  }
}
