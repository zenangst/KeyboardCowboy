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
  @ObservationIgnored private let baseline = ConfigurationReader.Baseline()
  @ObservationIgnored private let arguments = Array(CommandLine.arguments.dropFirst())
  @ObservationIgnored private var isShowingSample = false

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
    guard location?.isDefault == true, hasUserSnapshot, case let .loaded(snapshot) = state else { return false }

    return snapshot.file != nil && selectedWorkflow != nil
  }

  var canImportLegacy: Bool {
    location?.isDefault == true
  }

  private var activationSnapshot: ConfigurationDocument? {
    guard location?.isDefault == true, hasUserSnapshot, reloadError == nil else { return nil }

    switch state {
    case .loaded(let document), .empty(let document):
      return document.file?.requiresActivationReview == true ? document : nil
    default:
      return nil
    }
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

  func importLegacy(_ preview: ConfigurationWriter.LegacyImport) throws {
    guard let location, location.isDefault else { throw ConfigurationWriter.SaveError.readOnlyLocation }

    try ConfigurationWriter.saveImport(preview, at: location)
    hasUserSnapshot = true
    isShowingSample = false
    acceptSave(preview.document)
  }

  func renameDraft() -> RenameDraft? {
    guard canRenameWorkflow, let address = workflowAddress, case let .loaded(snapshot) = state else { return nil }

    return RenameDraft(address: address, snapshot: snapshot)
  }

  func saveRename(_ draft: RenameDraft, name: String) async throws {
    guard let location, location.isDefault else { throw ConfigurationWriter.SaveError.readOnlyLocation }

    let edit = try await ConfigurationWriter.prepareEdit(in: draft.snapshot) { file in
      try file.editWorkflow(at: draft.address) { $0.name = name }
    }
    try Task.checkCancellation()
    guard workflowAddress == draft.address, case let .loaded(current) = state,
          current.source == draft.snapshot.source else { throw ConfigurationWriter.SaveError.conflict }

    // Commit and advance the baseline without yielding to the watch task.
    try ConfigurationWriter.save(edit, at: location)
    acceptSave(edit.document)
  }

  private func acceptSave(_ document: ConfigurationDocument) {
    baseline.acceptLocalSave(document)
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
      apply(try ConfigurationReader.load(from: url))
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
    if case let .loaded(current) = state, current.source == document.source { return }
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
      if case .failed(let previous) = state, previous == message { return }
      state = .failed(message)
    case .loaded, .empty:
      if reloadError != message { reloadError = message }
    }
  }
}
