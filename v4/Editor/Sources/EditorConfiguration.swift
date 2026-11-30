import Configuration
import Foundation
import Observation

@MainActor
@Observable
final class EditorConfiguration {
  enum State {
    case loading
    case loaded(ConfigurationDocument)
    case empty
    case failed(String)
  }

  private(set) var state = State.loading
  private(set) var selectedConfigurationID: String?
  private(set) var selectedGroupID: String?
  private(set) var selectedWorkflowID: String?
  private(set) var reloadError: String?
  @ObservationIgnored private let arguments = Array(CommandLine.arguments.dropFirst())
  @ObservationIgnored private var hasUserSnapshot = false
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
    await ConfigurationReader.observe(from: location.url) { update in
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
    state = document.configurations.isEmpty ? .empty : .loaded(document)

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
