import Foundation
import KeyboardTriggers
import ScriptingFeature

extension MigrationPermissionPreview {
  struct Family {
    let reviews: [String: InlineShellApproval.Review]
    let dependencies: Set<ExternalRevision>
  }
}

extension MigrationPermissionPreview.Snapshot {
  typealias Family = MigrationPermissionPreview.Family
  typealias ExternalRevision = MigrationPermissionPreview.ExternalRevision

  func projectedFamilies(for subjectIDs: Set<String>) throws -> [String: Family] {
    guard !subjectIDs.isEmpty else { return [:] }

    let routes = context.routes.filter { $0.value.keys.count == 4 }
    let groups = Dictionary(grouping: routes.keys) { id in
      routes[id]?.keys.dropLast().map(\.signature) ?? []
    }
    let relevant = groups.values.filter { !subjectIDs.isDisjoint(with: $0) }
    guard !relevant.isEmpty else { return [:] }

    let leaves = compiledLeaves(for: Set(relevant.joined()))
    var result: [String: Family] = [:]
    for ids in relevant {
      var reviews: [String: InlineShellApproval.Review] = [:]
      var dependencies: Set<ExternalRevision> = []
      for id in ids {
        try Task.checkCancellation()
        guard let leaf = leaves[id] else { continue }

        let review = keyboardReview(leaf.address, commandID: leaf.commandID)
        let snapshot = review?.compiledAppleScript ?? (try? AppleScript.CompiledFileSnapshot(at: leaf.path))
        dependencies.insert(ExternalRevision(path: leaf.path, snapshot: snapshot))
        reviews[id] = review
      }
      // Resolve the full family from proposals, including leaves with no stored receipt.
      let family = Family(reviews: InlineShellApproval.completeFamilies(in: reviews), dependencies: dependencies)
      for id in ids where leaves[id] != nil { result[id] = family }
    }
    return result
  }

  private struct Leaf {
    let address: ConfigurationWriter.WorkflowAddress
    let commandID: String
    let path: String
  }

  private func compiledLeaves(for ids: Set<String>) -> [String: Leaf] {
    var leaves: [String: Leaf] = [:]
    for configuration in file.configurations {
      for group in configuration.groups {
        for workflow in group.workflows where ids.contains(workflow.id) && workflowCounts[workflow.id] == 1 {
          guard let command = workflow.commands.first, let path = command.permissionCompiledPath else { continue }

          let address = ConfigurationWriter.WorkflowAddress(
            configurationID: configuration.id, groupID: group.id, workflowID: workflow.id,
          )
          leaves[workflow.id] = Leaf(address: address, commandID: command.id, path: path)
        }
      }
    }
    return leaves
  }
}

extension ConfigurationDocument.CommandRow {
  var permissionCompiledPath: String? {
    guard let command = reviewedAppleScriptFile, case let .path(path) = command.source else { return nil }

    return path.hasPrefix("~/") ? NSHomeDirectory() + path.dropFirst() : path
  }
}
