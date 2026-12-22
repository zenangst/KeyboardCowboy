import Configuration
import Foundation

extension EditorConfiguration {
  struct WorkflowSearchResult: Identifiable {
    let id: ConfigurationWriter.WorkflowAddress
    let workflow: ConfigurationDocument.Workflow
    let configurationName: String
    let groupName: String
    var name: String { workflow.name }
    fileprivate let source: Data
  }

  func workflowSearchResults(matching query: String) -> [WorkflowSearchResult] {
    guard !query.isEmpty, let document else { return [] }

    var results: [WorkflowSearchResult] = []
    // Each ID must be unique in its selection scope, even among siblings that do not match the query.
    for configuration in uniquelyAddressable(document.configurations) {
      for group in uniquelyAddressable(configuration.groups) {
        for workflow in uniquelyAddressable(group.workflows) where workflow.name.localizedStandardContains(query) {
          results.append(WorkflowSearchResult(
            id: .init(configurationID: configuration.id, groupID: group.id, workflowID: workflow.id),
            workflow: workflow, configurationName: configuration.name, groupName: group.name,
            source: document.source,
          ))
        }
      }
    }
    return results
  }

  func selectWorkflowSearchResult(_ result: WorkflowSearchResult) -> Bool {
    guard document?.source == result.source else { return false }

    selectConfiguration(result.id.configurationID)
    selectGroup(result.id.groupID)
    selectWorkflow(result.id.workflowID)
    return true
  }

  private func uniquelyAddressable<Item: Identifiable>(_ items: [Item]) -> [Item] {
    let siblings = Dictionary(grouping: items, by: \.id)
    return items.filter { siblings[$0.id]?.count == 1 }
  }
}
