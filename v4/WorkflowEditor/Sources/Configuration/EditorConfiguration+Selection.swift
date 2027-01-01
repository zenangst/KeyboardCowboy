import Configuration
import Foundation

extension EditorConfiguration {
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

  func selectLaunchWorkflow(arguments: [String]) {
    guard !WorkflowEditorMain.isDevelopmentEditor, !WorkflowEditorMain.isPrivateAcceptance else { return }

    let prefix = "--edit-workflow="
    let requests = arguments.filter { $0.hasPrefix(prefix) }
    guard requests.count == 1, let request = requests.first,
          let bytes = Data(base64Encoded: String(request.dropFirst(prefix.count))),
          let id = String(data: bytes, encoding: .utf8), !id.isEmpty,
          let address = launchWorkflowAddress(for: id) else { return }

    selectConfiguration(address.configurationID)
    selectGroup(address.groupID)
    selectWorkflow(address.workflowID)
  }

  private func launchWorkflowAddress(for id: String) -> ConfigurationWriter.WorkflowAddress? {
    guard let file = document?.file else { return nil }

    let addresses = configurations.flatMap { configuration in
      configuration.groups.flatMap { group in
        group.workflows.filter { $0.id == id }.map {
          ConfigurationWriter.WorkflowAddress(configurationID: configuration.id, groupID: group.id, workflowID: $0.id)
        }
      }
    }
    guard addresses.count == 1, let address = addresses.first, (try? file.workflow(at: address)) != nil else {
      return nil
    }

    return address
  }
}
