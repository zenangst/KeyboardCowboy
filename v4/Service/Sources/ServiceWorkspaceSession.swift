import AppKit
import WorkspacesFeature

/// Transient Workspace state for one loaded configuration snapshot.
@MainActor
final class ServiceWorkspaceSession {
  static let memberLimit = 64

  let history = Workspaces.ActivationHistory()
  var membership = Workspaces.Membership()
  var allowsAutomaticMembership = false

  func seedDefault(_ workspace: Workspaces.SavedWorkspace, visibleAppIDs: [String], frontmostID: String?) {
    guard allowsAutomaticMembership, history.current == nil else { return }

    history.seedCurrent(workspace)
    for id in visibleAppIDs where id != "com.apple.finder" {
      assignAutomatically(id, to: workspace.id)
    }
    if let frontmostID { membership.recordFocus(frontmostID, in: workspace.id) }
  }

  func recordLaunch(_ bundleID: String) {
    guard allowsAutomaticMembership, let workspace = history.current, workspace.acceptsLaunchAssignments else { return }

    assignAutomatically(bundleID, to: workspace.id)
  }

  func prune(_ apps: [NSRunningApplication], excluding pid: pid_t? = nil) {
    membership.prune(runningBundleIdentifiers: Set(apps.filter {
      !$0.isTerminated && $0.processIdentifier != pid
    }.compactMap(\.bundleIdentifier)))
  }

  private func assignAutomatically(_ id: String, to workspaceID: String) {
    let current = membership.bundleIdentifiers(for: workspaceID)
    guard current.count < Self.memberLimit, !current.contains(id) else { return }

    membership.assign(id, to: workspaceID, stageManagerEnabled: false)
  }
}
