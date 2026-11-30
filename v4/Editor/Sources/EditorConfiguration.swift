import Configuration
import FileSystem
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
  @ObservationIgnored private var lastSource: Data?
  @ObservationIgnored private let arguments = Array(CommandLine.arguments.dropFirst())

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

  func loadSampleIfNeeded() {
    guard !arguments.contains("--configuration"), case .loading = state else { return }
    guard let url = Bundle.module.url(forResource: "WorkflowSample", withExtension: "json") else {
      state = .failed("The bundled workflow sample is missing.")
      return
    }
    do {
      apply(try ConfigurationReader.load(from: url))
    } catch {
      reportError(error.localizedDescription)
    }
  }

  func watchConfigurationOverride() async {
    guard let flag = arguments.firstIndex(of: "--configuration") else { return }
    let index = arguments.index(after: flag)
    guard index < arguments.endIndex, !arguments[index].isEmpty, !arguments[index].hasPrefix("--") else {
      reportError("Usage: --configuration <path>")
      return
    }
    let path = (arguments[index] as NSString).expandingTildeInPath
    let url = URL(fileURLWithPath: path)
    let observer: FileSystem.FileObserver
    do {
      observer = try .init(at: url)
    } catch {
      reportError("Could not watch configuration: \(error.localizedDescription)")
      return
    }
    defer { observer.cancel() }

    await reload(from: url)
    for await _ in observer.changes {
      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        return
      }
      await reload(from: url)
    }
  }

  private func reload(from url: URL) async {
    let result = await Self.read(from: url, ignoring: lastSource)
    guard !Task.isCancelled else { return }
    switch result {
    case let .failure(error):
      reportError(error.localizedDescription)
    case let .success(document):
      if reloadError != nil { reloadError = nil }
      if let document { apply(document) }
    }
  }

  @concurrent private nonisolated static func read(
    from url: URL, ignoring lastSource: Data?,
  ) async -> Result<ConfigurationDocument?, any Error> {
    Result {
      let data = try ConfigurationReader.read(from: url)
      return data == lastSource ? nil : try ConfigurationReader.parse(data)
    }
  }

  private func apply(_ document: ConfigurationDocument) {
    lastSource = document.source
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
    if lastSource == nil {
      if case .failed(let previous) = state, previous == message { return }
      state = .failed(message)
    } else if reloadError != message {
      reloadError = message
    }
  }
}
