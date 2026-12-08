import Commands
import Configuration
import Foundation
import Observation

@MainActor
@Observable
final class EditorConfiguration {
  struct RenameDraft {
    let address: ConfigurationWriter.WorkflowAddress
    let snapshot: ConfigurationDocument
  }

  struct ActivationDraft: Identifiable {
    let id = UUID()
    let snapshot: ConfigurationDocument
    let review: ConfigurationFile.ActivationReview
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
    location?.isDefault == true && hasUserSnapshot && hasEditableSnapshot && reloadError == nil && selectedWorkflow != nil
  }

  var canAddWorkflow: Bool {
    location?.isDefault == true && reloadError == nil && (isShowingSample || hasEditableSnapshot)
  }

  var canEditKeyboardShortcut: Bool {
    guard let draft = renameDraft(), let file = draft.snapshot.file else { return false }

    return (try? file.checkKeyboardShortcutEligibility(at: draft.address)) != nil
  }

  var canClearKeyboardShortcut: Bool {
    guard let draft = renameDraft() else { return false }

    return draft.snapshot.file?.canClearKeyboardShortcut(at: draft.address) == true
  }

  func keyboardShortcutStatus(for workflow: ConfigurationDocument.Workflow) -> String? {
    if workflow.keyboardModeActivation != nil || workflow.keyboardActivation?.modeID != nil {
      return "Keyboard mode shortcuts are read-only."
    }
    if workflow.keyboardSequenceActivation != nil { return "Keyboard sequences are read-only." }
    guard workflow.keyboardActivation != nil else { return nil }
    guard effectiveKeyboardShortcutIDs.contains(workflow.id) else {
      return "This shortcut is unavailable in the saved configuration."
    }

    return document?.file?.requiresActivationReview == true ? "Pending activation review." : nil
  }

  var canImportLegacy: Bool {
    location?.isDefault == true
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
    guard canRenameWorkflow, let address = workflowAddress, case let .loaded(snapshot) = state else { return nil }

    return RenameDraft(address: address, snapshot: snapshot)
  }

  func saveRename(_ draft: RenameDraft, name: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.editWorkflow(at: draft.address) { $0.name = name }
    }
  }

  func saveWorkflowEnabled(_ draft: RenameDraft, isEnabled: Bool) async throws {
    try await saveWorkflow(draft) { file in
      try file.setWorkflowEnabled(isEnabled, at: draft.address)
    }
  }

  func removeCommand(_ draft: RenameDraft, commandID: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.removeCommand(commandID, at: draft.address)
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

  func saveCommandText(_ draft: RenameDraft, commandID: String?, input: String) async throws {
    try await saveWorkflow(draft) { file in
      try file.setCommandText(at: draft.address, commandID: commandID, input: input)
    }
  }

  func saveKeyboardShortcut(
    _ draft: RenameDraft, keyCode: UInt16, modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
  ) async throws {
    try await saveWorkflow(draft) { file in
      try file.setKeyboardShortcut(at: draft.address, keyCode: keyCode, modifiers: modifiers)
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

  private var document: ConfigurationDocument? {
    switch state {
    case let .loaded(document), let .empty(document): document
    default: nil
    }
  }

  private func matches(_ draft: RenameDraft) -> Bool {
    canRenameWorkflow && workflowAddress == draft.address && document?.source == draft.snapshot.source
  }

  private func saveWorkflow(
    _ draft: RenameDraft, update: @Sendable (inout ConfigurationFile) throws -> Void,
  ) async throws {
    guard let location, location.isDefault else { throw ConfigurationWriter.SaveError.readOnlyLocation }
    guard matches(draft) else { throw ConfigurationWriter.SaveError.conflict }

    let edit = try await ConfigurationWriter.prepareEdit(in: draft.snapshot, update: update)
    try Task.checkCancellation()
    guard matches(draft) else { throw ConfigurationWriter.SaveError.conflict }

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

  func watchConfiguration() async {
    let location: ConfigurationLocation
    do {
      location = try ConfigurationLocation.resolve(in: arguments)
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
