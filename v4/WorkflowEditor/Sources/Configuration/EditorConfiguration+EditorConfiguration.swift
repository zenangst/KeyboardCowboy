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
  private(set) var selectedWorkflowIDs: Set<String> = []
  private(set) var reloadError: String?
  private(set) var isRunningWorkflow = false
  private struct RunStatus {
    let address: ConfigurationWriter.WorkflowAddress
    let source: Data
    let message: String
  }

  private var runStatus: RunStatus?
  private(set) var location: ConfigurationLocation?
  private var hasUserSnapshot = false
  private var hasEditableSnapshot = false
  private var effectiveKeyboardShortcutIDs: Set<String> = []
  @ObservationIgnored private let baseline = ConfigurationReader.Baseline()
  @ObservationIgnored private let arguments = Array(CommandLine.arguments.dropFirst())
  private var isShowingSample = false
  private let selectionDefaults: UserDefaults?
  private static let lastWorkflowKey = "lastSelectedWorkflow"

  init(selectionDefaults: UserDefaults? = nil) {
    self.selectionDefaults = selectionDefaults
  }
}

extension EditorConfiguration {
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
    runStatus = RunStatus(address: address, source: source, message: "Running workflow…")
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
      runStatus = RunStatus(address: address, source: source, message: message)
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

  func keyboardShortcutStatus(for workflow: ConfigurationDocument.Workflow) -> ShortcutStatus? {
    if workflow.keyboardModeActivation != nil || workflow.keyboardActivation?.modeID != nil {
      return .readOnly
    }
    guard workflow.keyboardActivation != nil || workflow.keyboardSequenceActivation != nil else { return nil }
    guard effectiveKeyboardShortcutIDs.contains(workflow.id) else {
      return workflow.keyboardSequenceActivation == nil ? .unavailableShortcut : .unavailableSequence
    }

    return document?.file?.requiresActivationReview == true ? .pendingReview : nil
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
}

extension EditorConfiguration {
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
    selectedWorkflowIDs = []
  }

  func selectGroup(_ id: String) {
    guard id != selectedGroupID,
          selectedConfiguration?.groups.contains(where: { $0.id == id }) == true else { return }

    selectedGroupID = id
    selectedWorkflowIDs = []
  }

  func selectWorkflows(_ ids: Set<String>) {
    let selection = ids.intersection(selectedGroup?.workflows.map(\.id) ?? [])
    guard selection != selectedWorkflowIDs else { return }

    selectedWorkflowIDs = selection
    guard hasUserSnapshot, location?.isDefault == true, let address = workflowAddress else { return }

    selectionDefaults?.set(
      [address.configurationID, address.groupID, address.workflowID], forKey: Self.lastWorkflowKey,
    )
  }

  private func restoreWorkflowSelection() {
    guard location?.isDefault == true,
          let ids = selectionDefaults?.stringArray(forKey: Self.lastWorkflowKey), ids.count == 3,
          let file = document?.file else { return }

    let address = ConfigurationWriter.WorkflowAddress(configurationID: ids[0], groupID: ids[1], workflowID: ids[2])
    guard (try? file.workflow(at: address)) != nil else {
      selectionDefaults?.removeObject(forKey: Self.lastWorkflowKey)
      return
    }

    selectedConfigurationID = address.configurationID
    selectedGroupID = address.groupID
    selectedWorkflowIDs = [address.workflowID]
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
        let firstSnapshot = !hasUserSnapshot
        hasUserSnapshot = true
        isShowingSample = false
        if reloadError != nil { reloadError = nil }
        apply(document)
        if firstSnapshot { restoreWorkflowSelection() }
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
      selectedWorkflowIDs = []
    }
    if selectedGroup == nil {
      selectedGroupID = selectedConfiguration?.groups.first?.id
      selectedWorkflowIDs = []
    }
    selectWorkflows(selectedWorkflowIDs)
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
