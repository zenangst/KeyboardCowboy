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

  private static func load(from url: URL) -> State {
    do {
      let document = try ConfigurationReader.load(from: url)
      return document.configurations.isEmpty ? .empty : .loaded(document)
    } catch {
      return .failed(error.localizedDescription)
    }
  }

  func loadSampleIfNeeded() {
    guard case .loading = state else { return }
    guard let url = Bundle.module.url(forResource: "WorkflowSample", withExtension: "json") else {
      state = .failed("The bundled workflow sample is missing.")
      return
    }
    state = Self.load(from: url)
    if let first = configurations.first {
      selectConfiguration(first.id)
    }
  }
}
