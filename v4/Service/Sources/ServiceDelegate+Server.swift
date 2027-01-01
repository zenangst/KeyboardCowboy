import AppKit
import Configuration
import ServiceIPC
import Spaces

extension ServiceDelegate {
  static let allowsFreshV3Import = CommandLine.arguments.contains("--allow-fresh-v3-import")

  static func triggerOnlyImportDigest(
    at location: ConfigurationLocation?, state: ServiceIPC.Status.Configuration, rolloutEnabled: Bool,
  ) -> Data? {
    guard rolloutEnabled, state == .missing, let location, location.isDefault else { return nil }

    return location.snapshotDigest(for: Data())
  }

  func makeServer() throws -> ServiceIPC.Server {
    try ServiceIPC.Server(
      at: .local(), workflowList: workflowListHandler,
      runWorkflow: runWorkflowHandler, runEditorWorkflow: runEditorWorkflowHandler, runCommand: runCommandHandler,
      listWindows: { scope async throws(ServiceIPC.Failure) in
        try await WindowQuery.list(scope)
      }, listDisplays: { () async throws(ServiceIPC.Failure) in
        try await InventoryQuery.displays(Spaces.onlineDisplays())
      }, listSpaces: { () async throws(ServiceIPC.Failure) in
        let inventory = await Spaces.inventory()
        return try InventoryQuery.spaces(inventory.spaceGroups)
      }, queryDisplay: { id async throws(ServiceIPC.Failure) in
        try await InventoryQuery.display(id, in: Spaces.onlineDisplays())
      }, querySpaces: { selector async throws(ServiceIPC.Failure) in
        try await InventoryQuery.spaces(selector, in: Spaces.inventory())
      }, queryWindows: { selector async throws(ServiceIPC.Failure) in
        try await WindowQuery.query(selector)
      }, queryWindowDetails: { id, fields async throws(ServiceIPC.Failure) in
        try await WindowDetailsQuery.query(id, fields: fields)
      }, queryDisplayOwner: { selector async throws(ServiceIPC.Failure) in
        try await InventoryQuery.displayOwner(selector)
      }, querySpacesForWindow: { id async throws(ServiceIPC.Failure) in
        try await InventoryQuery.spaces(forWindow: id)
      }, projectInventory: { query, fields async throws(ServiceIPC.Failure) in
        try await InventoryProjectionQuery.project(query, fields: fields)
      }, currentDisplay: { () async throws(ServiceIPC.Failure) in
        let current = await Spaces.currentInventory()
        return try InventoryQuery.currentDisplay(current.displayID, in: current.inventory)
      }, currentSpace: { () async throws(ServiceIPC.Failure) in
        let current = await Spaces.currentInventory()
        return try InventoryQuery.currentSpace(current.spaceID, in: current.inventory)
      }, currentWindow: { () async throws(ServiceIPC.Failure) in
        try await WindowQuery.current()
      }, displayAtIndex: { index async throws(ServiceIPC.Failure) in
        try await InventoryQuery.displayAtIndex(index, in: Spaces.orderedInventory())
      }, spaceAtIndex: { index async throws(ServiceIPC.Failure) in
        try await InventoryQuery.spaceAtIndex(index, in: Spaces.orderedInventory())
      }, displayOrdered: Self.displayOrderedHandler, spaceOrdered: Self.spaceOrderedHandler,
      displayPosition: { position async throws(ServiceIPC.Failure) in
        try await InventoryQuery.display(position)
      }, spaceMouse: { () async throws(ServiceIPC.Failure) in
        try await InventoryQuery.mouseSpace()
      }, windowMouse: { () async throws(ServiceIPC.Failure) in
        try await WindowQuery.mouse()
      }, status: statusHandler,
    )
  }

  private var workflowListHandler: @Sendable () -> ServiceIPC.WorkflowList? {
    let state = ipcState
    return {
      state.withLock {
        guard let workflows = $0.workflows else { return nil }

        return ServiceIPC.WorkflowList(workflows: workflows, isStale: $0.status.configuration == .reloadError)
      }
    }
  }

  private var statusHandler: @Sendable () -> ServiceIPC.Status {
    let state = ipcState
    return { [modifierRemaps, preferences] in
      DispatchQueue.main.sync {
        var status = state.withLock { $0.status }
        status.remapping = modifierRemaps.runtimeStatus(requested: preferences.remappingRequested)
        return status
      }
    }
  }

  private var runWorkflowHandler: ServiceIPC.Server.RunWorkflow {
    { [weak self] id async throws(ServiceIPC.Failure) in
      guard let self else { throw .unavailable }

      return try await self.runWorkflow(id)
    }
  }

  private var runEditorWorkflowHandler: ServiceIPC.Server.RunEditorWorkflow {
    { [weak self] id, digest async throws(ServiceIPC.Failure) in
      guard let self else { throw .unavailable }

      return try await self.runEditorWorkflow(id, digest: digest)
    }
  }

  private var runCommandHandler: ServiceIPC.Server.RunCommand {
    { [weak self] id, argument, applicationBundleID, includeOutput async throws(ServiceIPC.Failure) in
      guard let self else { throw .unavailable }

      return try await self.runCommand(
        id, argument: argument, applicationBundleID: applicationBundleID, includeOutput: includeOutput,
      )
    }
  }

  private nonisolated static func displayOrderedHandler(
    _ selector: ServiceIPC.OrderedSelector,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    if selector.requiresCurrent {
      let snapshot = await Spaces.relativeInventory()
      return try InventoryQuery.displayOrdered(selector, in: snapshot.ordered, currentID: snapshot.displayID)
    }

    return try await InventoryQuery.displayOrdered(selector, in: Spaces.orderedInventory())
  }

  private nonisolated static func spaceOrderedHandler(
    _ selector: ServiceIPC.OrderedSelector,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    if selector.requiresCurrent {
      let snapshot = await Spaces.relativeInventory()
      return try InventoryQuery.spaceOrdered(selector, in: snapshot.ordered, currentID: snapshot.spaceID)
    }

    return try await InventoryQuery.spaceOrdered(selector, in: Spaces.orderedInventory())
  }
}
