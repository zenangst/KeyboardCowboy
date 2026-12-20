import ApplicationCatalog
import Commands
import Configuration
import FileSystem
import Foundation
import Observation
import ServiceIPC

@MainActor
@Observable
final class EditorConfiguration {
  struct RenameDraft: Identifiable {
    let address: ConfigurationWriter.WorkflowAddress
    let snapshot: ConfigurationDocument
    let name: String

    var id: ConfigurationWriter.WorkflowAddress { address }
  }

  struct ActivationDraft: Identifiable {
    let id = UUID()
    let snapshot: ConfigurationDocument
    let review: ConfigurationFile.ActivationReview
  }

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
  }

  enum ShellReviewError: Error {
    case unconfirmedChange
  }

  enum State {
    case loading
    case loaded(ConfigurationDocument)
    case empty(ConfigurationDocument)
    case failed(String)
  }

  private(set) var state = State.loading
  private(set) var selectedConfigurationID: String?
  private(set) var selectedGroupID: String?
  private(set) var selectedWorkflowID: String?
  private(set) var reloadError: String?
  private(set) var isRunningWorkflow = false
  private var runStatus: (address: ConfigurationWriter.WorkflowAddress, source: Data, message: String)?
  private var location: ConfigurationLocation?
  private var hasUserSnapshot = false
  private var hasEditableSnapshot = false
  private var effectiveKeyboardShortcutIDs: Set<String> = []
  @ObservationIgnored private let baseline = ConfigurationReader.Baseline()
  @ObservationIgnored private let arguments = Array(CommandLine.arguments.dropFirst())
  private var isShowingSample = false

  var configurations: [ConfigurationDocument.Configuration] {
    guard case let .loaded(document) = state else { return [] }

    return document.configurations
  }

  var selectedConfiguration: ConfigurationDocument.Configuration? {
    configurations.first { $0.id == selectedConfigurationID }
  }

  var selectedGroup: ConfigurationDocument.Group? {
    selectedConfiguration?.groups.first { $0.id == selectedGroupID }
  }

  var selectedWorkflow: ConfigurationDocument.Workflow? {
    selectedGroup?.workflows.first { $0.id == selectedWorkflowID }
  }

  var workflowAddress: ConfigurationWriter.WorkflowAddress? {
    guard let configurationID = selectedConfigurationID,
          let groupID = selectedGroupID,
          let workflowID = selectedWorkflowID else { return nil }

    return .init(configurationID: configurationID, groupID: groupID, workflowID: workflowID)
  }

  var canRenameWorkflow: Bool {
    location?
      .isDefault == true && hasUserSnapshot && hasEditableSnapshot && reloadError == nil && selectedWorkflow != nil
  }

  var workflowRunBlocker: String? {
    guard let workflow = selectedWorkflow else { return nil }
    guard !WorkflowEditorMain.isDevelopmentEditor
    else { return "Running workflows is unavailable in the development Editor." }
    guard reloadError == nil else { return ServiceIPC.Failure.staleConfiguration.localizedDescription }
    guard location?.isDefault == true, hasUserSnapshot, !isShowingSample, let file = document?.file else {
      return "Run requires a saved v4 workflow in the default configuration."
    }
    guard !workflow.id.isEmpty else { return "This workflow is missing a saved ID." }

    let blocker: ConfigurationFile.RunBlocker?
    do {
      let saved = try file.workflowForRun(workflow.id)
      blocker = file.executionSupport(for: saved).editorRunBlocker
    } catch {
      blocker = error
    }

    switch blocker {
    case nil: return nil
    case .pendingReview:
      return canReviewActivation
        ? "Pending approval. Use Review Activation before running this workflow."
        : "Pending activation review."
    case .notFound: return ServiceIPC.Failure.workflowNotFound.localizedDescription
    case .ambiguousID: return ServiceIPC.Failure.ambiguousWorkflowID.localizedDescription
    case .disabled: return ServiceIPC.Failure.workflowDisabled.localizedDescription
    case .unsupported: return ServiceIPC.Failure.unsupportedWorkflow.localizedDescription
    case .requiresExternalContext:
      if effectiveKeyboardShortcutIDs.contains(workflow.id) {
        return """
        This workflow needs context the Editor can’t provide. Use its shortcut or kc workflow run with the intended \
        app frontmost.
        """
      }
      return ServiceIPC.Failure.editorWorkflowRequiresExternalContext.localizedDescription
    }
  }

  var workflowRunStatus: String? {
    guard let runStatus, workflowAddress == runStatus.address, document?.source == runStatus.source else { return nil }

    return runStatus.message
  }

  func runSelectedWorkflow() {
    guard !isRunningWorkflow, selectedWorkflow != nil, workflowRunBlocker == nil, let address = workflowAddress,
          let location,
          let source = document?.source else { return }

    isRunningWorkflow = true
    runStatus = (address, source, "Running workflow…")
    Task {
      defer { isRunningWorkflow = false }
      let message: String
      do {
        let outcome = try await Task.detached {
          try ServiceIPC.runEditorWorkflow(
            address.workflowID, configurationDigest: location.snapshotDigest(for: source), at: .local(),
          )
        }
        .value
        message = switch outcome {
        case .succeeded: "Workflow completed."
        case .noOp: "Workflow made no changes."
        }
      } catch ServiceIPC.Failure.activationReviewRequired {
        message = "Pending approval. Use Review Activation before running this workflow."
      } catch {
        message = error.localizedDescription
      }
      runStatus = (address, source, message)
    }
  }

  var canAddWorkflow: Bool {
    location?.isDefault == true && reloadError == nil && (isShowingSample || hasEditableSnapshot)
  }

  var groupEditingSnapshot: ConfigurationDocument? {
    guard location?.isDefault == true, hasUserSnapshot, hasEditableSnapshot, !isShowingSample,
          reloadError == nil else { return nil }

    return document
  }

  var canEditKeyboardShortcut: Bool {
    guard let draft = renameDraft(), let file = draft.snapshot.file else { return false }

    return (try? file.checkKeyboardShortcutEligibility(at: draft.address)) != nil
  }

  var canClearKeyboardShortcut: Bool {
    guard let draft = renameDraft() else { return false }

    return draft.snapshot.file?.canClearKeyboardShortcut(at: draft.address) == true
  }

  var canEditKeyboardSequence: Bool {
    guard let draft = renameDraft(), let file = draft.snapshot.file else { return false }

    return (try? file.checkKeyboardSequenceEligibility(at: draft.address)) != nil
  }

  var canClearKeyboardSequence: Bool {
    guard let draft = renameDraft() else { return false }

    return draft.snapshot.file?.canClearKeyboardSequence(at: draft.address) == true
  }

  func keyboardShortcutStatus(for workflow: ConfigurationDocument.Workflow) -> String? {
    if workflow.keyboardModeActivation != nil || workflow.keyboardActivation?.modeID != nil {
      return "Keyboard mode shortcuts are read-only."
    }
    guard workflow.keyboardActivation != nil || workflow.keyboardSequenceActivation != nil else { return nil }
    guard effectiveKeyboardShortcutIDs.contains(workflow.id) else {
      return workflow.keyboardSequenceActivation == nil
        ? "This shortcut is unavailable in the saved configuration."
        : "This chord chain is unavailable in the saved configuration."
    }

    return document?.file?.requiresActivationReview == true ? "Pending activation review." : nil
  }

  var canImportLegacy: Bool {
    !WorkflowEditorMain.isDevelopmentEditor && location?.isDefault == true
  }

  private var activationSnapshot: ConfigurationDocument? {
    guard location?.isDefault == true, hasUserSnapshot, hasEditableSnapshot, reloadError == nil,
          let document, document.file?.requiresActivationReview == true else { return nil }

    return document
  }

  var canReviewActivation: Bool { activationSnapshot != nil }

  func activationDraft() -> ActivationDraft? {
    guard let snapshot = activationSnapshot, let file = snapshot.file else { return nil }

    return ActivationDraft(snapshot: snapshot, review: file.activationReview())
  }

  func approveActivation(_ draft: ActivationDraft) async throws {
    guard let location, location.isDefault else { throw ConfigurationWriter.SaveError.readOnlyLocation }

    let edit = try await ConfigurationWriter.prepareActivationApproval(in: draft.snapshot)
    try Task.checkCancellation()
    guard activationSnapshot?.source == draft.snapshot.source else { throw ConfigurationWriter.SaveError.conflict }

    try ConfigurationWriter.save(edit, at: location)
    acceptSave(edit.document)
  }

  func importLegacy(_ preview: ConfigurationWriter.LegacyImport, approveAll: Bool) throws {
    guard let location, location.isDefault else { throw ConfigurationWriter.SaveError.readOnlyLocation }

    try acceptSave(ConfigurationWriter.saveImport(preview, at: location, approveAll: approveAll))
  }

  func renameDraft() -> RenameDraft? {
    guard canRenameWorkflow, let address = workflowAddress, let workflow = selectedWorkflow,
          case let .loaded(snapshot) = state else { return nil }

    return RenameDraft(address: address, snapshot: snapshot, name: workflow.name)
  }

  func shellReviewDraft(_ revision: RenameDraft, commandID: String) -> ShellReviewDraft? {
    guard matches(revision), let location,
          let row = selectedWorkflow?.commands.first(where: { $0.id == commandID })
    else { return nil }

    let keyboard = InlineShellApproval.keyboardReview(
      in: revision.snapshot,
      at: location,
      workflow: revision.address,
      commandID: commandID
    )
    guard let review = InlineShellApproval.review(
      in: revision.snapshot,
      at: location,
      workflow: revision.address,
      commandID: commandID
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
    guard matches(draft.revision), let location else { throw ConfigurationWriter.SaveError.conflict }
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

  func reloadRenameDraft(_ draft: RenameDraft) async throws -> RenameDraft {
    guard let location, let current = renameDraft(), current.address == draft.address else {
      throw ConfigurationWriter.SaveError.conflict
    }

    // A save can detect a newer revision before the observer publishes it.
    async let bytes = ConfigurationReader.read(from: location.url)
    guard try await bytes == current.snapshot.source, matches(current) else {
      throw ConfigurationWriter.SaveError.conflict
    }

    return current
  }

  func saveRename(_ draft: RenameDraft, name: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.editWorkflow(at: draft.address) { $0.name = name }
    }
  }

  func duplicateWorkflow(_ draft: RenameDraft) async throws {
    let id = UUID().uuidString
    try await saveWorkflow(draft) { file in
      try file.duplicateWorkflow(at: draft.address, withID: id)
    }
    selectWorkflow(id)
  }

  func saveWorkflowEnabled(_ draft: RenameDraft, isEnabled: Bool) async throws {
    try await saveWorkflow(draft) { file in
      try file.setWorkflowEnabled(isEnabled, at: draft.address)
    }
  }

  func removeWorkflow(_ draft: RenameDraft) async throws {
    try await saveWorkflow(draft) { file in
      try file.removeWorkflow(at: draft.address)
    }
  }

  func removeCommand(_ draft: RenameDraft, commandID: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.removeCommand(commandID, at: draft.address)
    }
  }

  func saveCommandEnabled(_ draft: RenameDraft, commandID: String, isEnabled: Bool) async throws {
    try await saveWorkflow(draft) { file in
      try file.setCommandEnabled(isEnabled, commandID: commandID, at: draft.address)
    }
  }

  func moveCommand(
    _ draft: RenameDraft,
    commandID: String,
    direction: ConfigurationFile.CommandMoveDirection
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.moveCommand(commandID, direction: direction, at: draft.address)
    }
  }

  func clearKeyboardShortcut(_ draft: RenameDraft) async throws {
    try await saveWorkflow(draft) { file in
      try file.clearKeyboardShortcut(at: draft.address)
    }
  }

  func saveWindowFocus(_ draft: RenameDraft, commandID: String?, kind: Command.WindowFocus.Kind) async throws {
    try await saveWorkflow(draft) { file in
      try file.setWindowFocus(at: draft.address, commandID: commandID, kind: kind)
    }
  }

  func saveWindowTiling(_ draft: RenameDraft, commandID: String?, kind: Command.WindowTiling.Kind) async throws {
    try await saveWorkflow(draft) { file in
      try file.setWindowTiling(at: draft.address, commandID: commandID, kind: kind)
    }
  }

  func saveWindowTidy(_ draft: RenameDraft, commandID: String?, rules: [Command.WindowTidy.Rule]) async throws {
    try await saveWorkflow(draft) { file in
      try file.setWindowTidy(at: draft.address, commandID: commandID, rules: rules)
    }
  }

  func saveCommandText(
    _ draft: RenameDraft, commandID: String?, input: String,
    mode: Command.Text.Insertion.Mode? = nil, actions: Set<Command.Text.Insertion.Action>? = nil,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setCommandText(at: draft.address, commandID: commandID, input: input, mode: mode, actions: actions)
    }
  }

  func saveInputSource(_ draft: RenameDraft, commandID: String?, inputSourceID: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.setInputSource(at: draft.address, commandID: commandID, inputSourceID: inputSourceID)
    }
  }

  func saveOpenCommand(
    _ draft: RenameDraft, commandID: String?, path: String, application: ApplicationCatalog.Application?,
    reuseBrowserTab: Bool? = nil,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setOpenCommand(
        at: draft.address, commandID: commandID, path: path, application: application, reuseBrowserTab: reuseBrowserTab,
      )
    }
  }

  func saveApplicationCommand(
    _ draft: RenameDraft, commandID: String?, action: Command.Application.Action,
    application: ApplicationCatalog.Application,
    modifiers: Set<Command.Application.Modifier>,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setApplicationCommand(
        at: draft.address, commandID: commandID, action: action, application: application, modifiers: modifiers,
      )
    }
  }

  func saveKeyboardPeek(
    _ draft: RenameDraft, commandID: String, application: ApplicationCatalog.Application,
    modifiers: Set<Command.Application.Modifier>,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setKeyboardPeek(at: draft.address, commandID: commandID, application: application, modifiers: modifiers)
    }
  }

  func addNotification(_ draft: RenameDraft, action: ConfigurationFile.NotificationAction) async throws {
    try await saveWorkflow(draft) { file in
      try file.appendNotification(at: draft.address, action: action)
    }
  }

  func saveInlineAppleScript(_ draft: RenameDraft, commandID: String?, source: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.setInlineAppleScript(at: draft.address, commandID: commandID, source: source)
    }
  }

  func saveMenuBar(
    _ draft: RenameDraft, commandID: String?, tokens: [Command.MenuBar.Token],
    application: ApplicationCatalog.Application?,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setMenuBar(at: draft.address, commandID: commandID, tokens: tokens, application: application)
    }
  }

  func addActivateLastApplication(_ draft: RenameDraft) async throws {
    try await saveWorkflow(draft) { file in
      try file.appendActivateLastApplication(at: draft.address)
    }
  }

  func saveMouseClick(_ draft: RenameDraft, commandID: String?, anchor: Command.Mouse.Anchor) async throws {
    try await saveWorkflow(draft) { file in
      try file.setMouseClick(at: draft.address, commandID: commandID, kind: .click(.focused(anchor)))
    }
  }

  func saveUIElementButton(
    _ draft: RenameDraft, commandID: String?, property: Command.UIElement.Property, value: String,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setUIElementButton(at: draft.address, commandID: commandID, property: property, value: value)
    }
  }

  func saveWorkflowCall(_ draft: RenameDraft, commandID: String?, workflowID: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.setWorkflowCall(at: draft.address, commandID: commandID, workflowID: workflowID)
    }
  }

  func addRepeatLastWorkflow(_ draft: RenameDraft) async throws {
    try await saveWorkflow(draft) { file in
      try file.appendRepeatLastWorkflow(at: draft.address)
    }
  }

  func saveSentKeystrokes(_ draft: RenameDraft, commandID: String?, keys: [Command.KeyboardSequence.Key]) async throws {
    try await saveWorkflow(draft) { file in
      try file.setSentKeystrokes(at: draft.address, commandID: commandID, keys: keys)
    }
  }

  func saveRunShortcut(
    _ draft: RenameDraft, commandID: String?, shortcutIdentifier: String, variableName: String,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setRunShortcut(
        at: draft.address, commandID: commandID, shortcutIdentifier: shortcutIdentifier, variableName: variableName,
      )
    }
  }

  func saveKeyboardShortcut(
    _ draft: RenameDraft, keyCode: UInt16, modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setKeyboardShortcut(at: draft.address, keyCode: keyCode, modifiers: modifiers)
    }
  }

  func saveKeyboardSequence(
    _ draft: RenameDraft, sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation,
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setKeyboardSequence(at: draft.address, sequence: sequence)
    }
  }

  func clearKeyboardSequence(_ draft: RenameDraft) async throws {
    try await saveWorkflow(draft) { file in
      try file.clearKeyboardSequence(at: draft.address)
    }
  }

  func keyboardSequenceIssue(
    _ draft: RenameDraft,
    sequence: ConfigurationDocument.Workflow.KeyboardSequenceActivation
  ) -> String? {
    guard matches(draft), var file = draft.snapshot.file else {
      return ConfigurationWriter.SaveError.conflict.localizedDescription
    }

    do {
      try file.setKeyboardSequence(at: draft.address, sequence: sequence)
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  func keyboardShortcutIssue(
    _ draft: RenameDraft, keyCode: UInt16, modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
  ) -> String? {
    guard matches(draft), var file = draft.snapshot.file else {
      return ConfigurationWriter.SaveError.conflict.localizedDescription
    }

    do {
      try file.setKeyboardShortcut(at: draft.address, keyCode: keyCode, modifiers: modifiers)
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  func addNextWindowWorkflow() async throws {
    guard let location, location.isDefault else { throw ConfigurationWriter.SaveError.readOnlyLocation }
    guard canAddWorkflow, let current = document else { throw ConfigurationWriter.SaveError.unsupportedSource }

    let showingSample = isShowingSample
    let configurationID = selectedConfigurationID
    let groupID = selectedGroupID
    let addition = try await ConfigurationWriter.prepareNextWindowWorkflow(
      in: showingSample ? nil : current, configurationID: configurationID, groupID: groupID,
    )
    try Task.checkCancellation()
    guard canAddWorkflow, isShowingSample == showingSample, document?.source == current.source,
          selectedConfigurationID == configurationID, selectedGroupID == groupID
    else {
      throw ConfigurationWriter.SaveError.conflict
    }

    try ConfigurationWriter.save(addition.edit, at: location)
    acceptSave(addition.edit.document)
    selectConfiguration(addition.address.configurationID)
    selectGroup(addition.address.groupID)
    selectWorkflow(addition.address.workflowID)
  }

  var document: ConfigurationDocument? {
    switch state {
    case let .loaded(document), let .empty(document): document
    default: nil
    }
  }

  func matches(_ draft: RenameDraft) -> Bool {
    canRenameWorkflow && workflowAddress == draft.address && document?.source == draft.snapshot.source
  }

  private func saveWorkflow(
    _ draft: RenameDraft, update: @Sendable (inout ConfigurationFile) throws -> Void,
  ) async throws {
    try await saveRevision(draft.snapshot, while: { matches(draft) }, update: update)
  }

  func saveRevision(
    _ snapshot: ConfigurationDocument, while isCurrent: () -> Bool,
    update: @Sendable (inout ConfigurationFile) throws -> Void,
  ) async throws {
    guard let location, location.isDefault else { throw ConfigurationWriter.SaveError.readOnlyLocation }
    guard isCurrent() else { throw ConfigurationWriter.SaveError.conflict }

    let edit = try await ConfigurationWriter.prepareEdit(in: snapshot, update: update)
    try Task.checkCancellation()
    guard isCurrent() else { throw ConfigurationWriter.SaveError.conflict }

    // Commit and advance the baseline without yielding to the watch task.
    try ConfigurationWriter.save(edit, at: location)
    acceptSave(edit.document)
  }

  private func acceptSave(_ document: ConfigurationDocument) {
    baseline.acceptLocalSave(document)
    hasUserSnapshot = true
    isShowingSample = false
    if reloadError != nil { reloadError = nil }
    apply(document)
  }

  func selectConfiguration(_ id: String) {
    guard id != selectedConfigurationID,
          let configuration = configurations.first(where: { $0.id == id }) else { return }

    selectedConfigurationID = id
    selectedGroupID = configuration.groups.first?.id
    selectedWorkflowID = nil
  }

  func selectGroup(_ id: String) {
    guard id != selectedGroupID,
          selectedConfiguration?.groups.contains(where: { $0.id == id }) == true else { return }

    selectedGroupID = id
    selectedWorkflowID = nil
  }

  func selectWorkflow(_ id: String) {
    guard selectedGroup?.workflows.contains(where: { $0.id == id }) == true else { return }

    selectedWorkflowID = id
  }

  private func loadSampleIfNeeded() {
    if reloadError != nil { reloadError = nil }
    guard !isShowingSample else { return }
    guard let url = Bundle.module.url(forResource: "WorkflowSample", withExtension: "json") else {
      state = .failed("The bundled workflow sample is missing.")
      return
    }

    do {
      try apply(ConfigurationReader.load(from: url))
      isShowingSample = true
    } catch {
      reportError(error.localizedDescription)
    }
  }

  func watchConfiguration(at customLocation: ConfigurationLocation? = nil) async {
    let location: ConfigurationLocation
    do {
      if WorkflowEditorMain.isDevelopmentEditor {
        let home = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "editor-home")
        location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
      } else {
        location = try customLocation ?? ConfigurationLocation.resolve(in: arguments)
      }
      try location.prepareForObservation()
    } catch {
      reportError(error.localizedDescription)
      return
    }
    self.location = location
    await ConfigurationReader.observe(from: location.url, baseline: baseline) { update in
      switch update {
      case let .snapshot(document):
        hasUserSnapshot = true
        isShowingSample = false
        if reloadError != nil { reloadError = nil }
        apply(document)
      case .failure(.missingFile) where location.isDefault && !hasUserSnapshot:
        loadSampleIfNeeded()
      case let .failure(error):
        reportError(error.localizedDescription)
      case .recovered:
        if reloadError != nil { reloadError = nil }
      }
    }
  }

  private func apply(_ document: ConfigurationDocument) {
    if self.document?.source == document.source { return }
    hasEditableSnapshot = location?.isDefault == true && ConfigurationWriter.isEditable(document)
    effectiveKeyboardShortcutIDs = Set(document.file?.keyboardActivations().map(\.workflowID) ?? [])
      .union(document.file?.keyboardSequenceActivations().map(\.workflowID) ?? [])
    state = document.configurations.isEmpty ? .empty(document) : .loaded(document)

    if selectedConfiguration == nil {
      selectedConfigurationID = configurations.first?.id
      selectedGroupID = nil
      selectedWorkflowID = nil
    }
    if selectedGroup == nil {
      selectedGroupID = selectedConfiguration?.groups.first?.id
      selectedWorkflowID = nil
    }
    if selectedWorkflow == nil { selectedWorkflowID = nil }
  }

  private func reportError(_ message: String) {
    switch state {
    case .loading, .failed:
      if case let .failed(previous) = state, previous == message { return }
      state = .failed(message)
    case .loaded, .empty:
      if reloadError != message { reloadError = message }
    }
  }
}
