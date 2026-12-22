import Configuration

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
}
