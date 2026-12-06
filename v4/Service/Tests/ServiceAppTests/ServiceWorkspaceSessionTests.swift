@testable import ServiceApp
import Testing

@Test @MainActor func approvedDefaultSeedsVisibleAppsWithoutReplacingWorkspaceHistory() {
  let session = ServiceWorkspaceSession()
  let workspace = "default"
  let visible = ["com.apple.finder", "com.example.front", "com.example.peer", "com.example.peer"]
  session.seedDefault(.init(id: workspace), visibleAppIDs: visible, frontmostID: "com.example.front")
  #expect(session.history.current == nil)

  session.allowsAutomaticMembership = true
  session.seedDefault(.init(id: workspace), visibleAppIDs: visible, frontmostID: "com.example.front")
  #expect(session.history.current?.id == workspace)
  #expect(session.history.previous == nil)
  #expect(session.membership.bundleIdentifiers(for: workspace) == ["com.example.peer", "com.example.front"])

  session.seedDefault(.init(id: "new"), visibleAppIDs: ["com.example.other"], frontmostID: nil)
  #expect(session.history.current?.id == workspace)
  #expect(session.membership.bundleIdentifiers(for: "new").isEmpty)
}

@Test(arguments: [false, true], [false, true])
@MainActor func launchAutoassignsOnlyForApprovedDynamicWorkspaces(approved: Bool, isDynamic: Bool) {
  let session = ServiceWorkspaceSession()
  session.allowsAutomaticMembership = approved
  session.history.seedCurrent(.init(id: "workspace", applications: isDynamic ? [] : [.init("com.example.static")],
                                   appToggleModifiers: ["~"]))
  session.recordLaunch("com.example.launched")
  session.recordLaunch("com.example.launched")
  #expect(session.membership.bundleIdentifiers(for: "workspace") == (approved && isDynamic ? ["com.example.launched"] : []))
}

@Test @MainActor func workspaceWithoutToggleModifiersDoesNotAutoassign() {
  let session = ServiceWorkspaceSession()
  session.allowsAutomaticMembership = true
  session.history.seedCurrent(.init(id: "workspace"))
  session.recordLaunch("com.example.launched")
  #expect(session.membership.bundleIdentifiers(for: "workspace").isEmpty)
}
