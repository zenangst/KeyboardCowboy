import ServiceIPC
import Spaces

enum InventoryQuery {
  static func displays(_ displays: [Spaces.Display]?) throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    guard let displays else { throw .displayQueryFailed }

    return .init(displays: displays.map { display in
      let frame = display.frame
      return .init(id: display.id, uuid: display.uuid, frame: .init(
        x: frame.origin.x, y: frame.origin.y, width: frame.size.width, height: frame.size.height,
      ))
    })
  }

  static func spaces(_ groups: [Spaces.SpaceGroup]?) throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    guard let groups else { throw .spaceQueryUnavailable }

    return .init(groups: groups.map { group in project(group, spaces: group.spaces) })
  }

  static func display(
    _ id: UInt32, in displays: [Spaces.Display]?,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    guard let displays else { throw .displayQueryFailed }

    let matches = displays.filter { $0.id == id }
    guard !matches.isEmpty else { throw .queryTargetNotFound }
    guard matches.count == 1 else { throw .queryMembershipUnavailable }

    return try self.displays(matches)
  }

  static func currentDisplay(
    _ id: UInt32?, in inventory: Spaces.Inventory,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    guard let id, id != 0, let selection = try? display(id, in: inventory.displays) else {
      throw .queryCurrentUnavailable
    }

    return selection
  }

  static func currentSpace(
    _ id: UInt64?, in inventory: Spaces.Inventory,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    guard let id, id != 0, let selection = try? spaces(.id(id), in: inventory) else {
      throw .queryCurrentUnavailable
    }

    return selection
  }

  static func displayAtIndex(
    _ index: UInt32, in snapshot: Spaces.OrderedInventory,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    let displays = snapshot.inventory.displays
    // The managed-display order can exclude online displays (for example, a mirror).
    let id = try orderedID(
      at: index, order: snapshot.displayIDs, inventoryIDs: displays?.map(\.id), requireFullCoverage: false,
    )
    return try display(id, in: displays)
  }

  static func spaceAtIndex(
    _ index: UInt32, in snapshot: Spaces.OrderedInventory,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    let inventory = snapshot.inventory
    let ids = inventory.spaceGroups?.flatMap { $0.spaces.map(\.id) }
    let id = try orderedID(at: index, order: snapshot.spaceIDs, inventoryIDs: ids)
    return try spaces(.id(id), in: inventory)
  }

  static func displayOrdered(
    _ selector: ServiceIPC.OrderedSelector, in snapshot: Spaces.OrderedInventory, currentID: UInt32? = nil,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    let displays = snapshot.inventory.displays
    let order = try verifiedOrder(snapshot.displayIDs, inventoryIDs: displays?.map(\.id), requireFullCoverage: false)
    return try display(orderedID(selector, in: order, currentID: currentID), in: displays)
  }

  static func spaceOrdered(
    _ selector: ServiceIPC.OrderedSelector, in snapshot: Spaces.OrderedInventory, currentID: UInt64? = nil,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    let inventory = snapshot.inventory
    let ids = inventory.spaceGroups?.flatMap { $0.spaces.map(\.id) }
    let order = try verifiedOrder(snapshot.spaceIDs, inventoryIDs: ids)
    return try spaces(.id(orderedID(selector, in: order, currentID: currentID)), in: inventory)
  }

  private static func orderedID<ID: UnsignedInteger>(
    at index: UInt32, order: [ID]?, inventoryIDs: [ID]?, requireFullCoverage: Bool = true,
  ) throws(ServiceIPC.Failure) -> ID {
    guard index > 0 else { throw .invalidRequest }
    let order = try verifiedOrder(order, inventoryIDs: inventoryIDs, requireFullCoverage: requireFullCoverage)
    let offset = Int(index - 1)
    guard order.indices.contains(offset) else { throw .queryTargetNotFound }
    return order[offset]
  }

  private static func orderedID<ID: UnsignedInteger>(
    _ selector: ServiceIPC.OrderedSelector, in order: [ID], currentID: ID?,
  ) throws(ServiceIPC.Failure) -> ID {
    switch selector {
    case .first:
      guard let first = order.first else { throw .queryTargetNotFound }

      return first
    case .last:
      guard let last = order.last else { throw .queryTargetNotFound }

      return last
    case .prev, .next:
      guard let currentID, let index = order.firstIndex(of: currentID) else { throw .queryCurrentUnavailable }

      let offset = selector == .prev ? index - 1 : index + 1
      guard order.indices.contains(offset) else { throw .queryTargetNotFound }
      return order[offset]
    }
  }

  private static func verifiedOrder<ID: UnsignedInteger>(
    _ order: [ID]?, inventoryIDs: [ID]?, requireFullCoverage: Bool = true,
  ) throws(ServiceIPC.Failure) -> [ID] {
    guard let order, let inventoryIDs else { throw .queryOrderUnavailable }

    let orderedIDs = Set(order)
    let knownIDs = Set(inventoryIDs)
    guard !knownIDs.contains(0), knownIDs.count == inventoryIDs.count,
          orderedIDs.count == order.count, orderedIDs.isSubset(of: knownIDs),
          !requireFullCoverage || orderedIDs == knownIDs else {
      throw .queryOrderUnavailable
    }

    return order
  }

  static func spaces(
    _ selector: ServiceIPC.SpaceSelector, in inventory: Spaces.Inventory,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    switch selector {
    case .id(let id):
      guard let groups = inventory.spaceGroups else { throw .queryMembershipUnavailable }

      let matches = groups.flatMap { group in
        group.spaces.filter { $0.id == id }.map { (group, $0) }
      }
      guard let (group, space) = matches.first else { throw .queryTargetNotFound }
      guard matches.count == 1 else { throw .queryMembershipUnavailable }

      return .init(groups: [project(group, spaces: [space])])
    case .display(let id):
      guard let displays = inventory.displays else { throw .queryMembershipUnavailable }

      let online = displays.filter { $0.id == id }
      guard !online.isEmpty else { throw .queryTargetNotFound }
      guard online.count == 1, let groups = inventory.spaceGroups else { throw .queryMembershipUnavailable }

      let matches = groups.filter { $0.displayID == id }
      guard let group = matches.first, matches.count == 1 else { throw .queryMembershipUnavailable }

      return .init(groups: [project(group, spaces: group.spaces)])
    }
  }

  @MainActor
  static func displayOwner(
    _ selector: ServiceIPC.DisplayOwnerSelector, using sources: WindowDetailsQuery.Sources = .live,
    inventory: @MainActor () -> Spaces.Inventory = Spaces.inventory,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    switch selector {
    case .space(let id):
      let topology = inventory()
      let selection = try spaces(.id(id), in: topology)
      return try displayOwner(of: selection, in: topology)
    case .window(let id):
      let membership = try await windowMembership(id, using: sources)
      guard !membership.spaceIDs.isEmpty else { throw .queryMembershipUnavailable }

      let topology = inventory()
      try await verify(membership, forWindow: id, using: sources)
      let selection = try spaces(matching: membership.spaceIDs, in: topology)
      return try displayOwner(of: selection, in: topology)
    }
  }

  @MainActor
  static func spaces(
    forWindow id: UInt32, using sources: WindowDetailsQuery.Sources = .live,
    inventory: @MainActor () -> Spaces.Inventory = Spaces.inventory,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    let membership = try await windowMembership(id, using: sources)
    guard !membership.spaceIDs.isEmpty else { return .init(groups: []) }

    let topology = inventory()
    try await verify(membership, forWindow: id, using: sources)
    return try spaces(matching: membership.spaceIDs, in: topology)
  }

  private struct WindowMembership: Equatable {
    let ownerPID: Int64
    let spaceIDs: Set<UInt64>
  }

  @MainActor
  private static func windowMembership(
    _ id: UInt32, using sources: WindowDetailsQuery.Sources,
  ) async throws(ServiceIPC.Failure) -> WindowMembership {
    let details = try await WindowDetailsQuery.query(id, fields: [.pid, .spaceIDs], using: sources)
    guard case .integer(let pid) = details.fields[ServiceIPC.WindowField.pid.rawValue],
          case .spaceIDs(let ids) = details.fields[ServiceIPC.WindowField.spaceIDs.rawValue] else {
      throw .queryMembershipUnavailable
    }

    return .init(ownerPID: pid, spaceIDs: Set(ids))
  }

  @MainActor
  private static func verify(
    _ membership: WindowMembership, forWindow id: UInt32, using sources: WindowDetailsQuery.Sources,
  ) async throws(ServiceIPC.Failure) {
    // Verify that the owner and memberships still agree after the topology read.
    guard (try? await windowMembership(id, using: sources)) == membership else {
      throw .queryMembershipUnavailable
    }
  }

  private static func spaces(
    matching ids: Set<UInt64>, in inventory: Spaces.Inventory,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    guard let groups = inventory.spaceGroups else { throw .queryMembershipUnavailable }

    let selection: [ServiceIPC.SpaceList.Group] = groups.compactMap { group in
      let matches = group.spaces.filter { ids.contains($0.id) }
      return matches.isEmpty ? nil : project(group, spaces: matches)
    }
    let matchedIDs = selection.flatMap { $0.spaces.map(\.id) }
    // A reported membership that disappeared or is no longer unique cannot be reconciled.
    guard matchedIDs.count == ids.count, Set(matchedIDs) == ids else { throw .queryMembershipUnavailable }

    return .init(groups: selection)
  }

  private static func displayOwner(
    of selection: ServiceIPC.SpaceList, in inventory: Spaces.Inventory,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    guard let id = selection.groups.first?.displayID, let displays = inventory.displays else {
      throw .queryMembershipUnavailable
    }

    let online = displays.filter { $0.id == id }
    guard let display = online.first, online.count == 1, selection.groups.allSatisfy({ group in
      group.displayID == id && (group.displayUUID == nil || group.displayUUID == display.uuid)
    }) else { throw .queryMembershipUnavailable }

    return try self.displays(online)
  }

  private static func project(_ group: Spaces.SpaceGroup, spaces: [Spaces.Space]) -> ServiceIPC.SpaceList.Group {
    .init(
      displayIdentifier: group.displayIdentifier, displayID: group.displayID, displayUUID: group.displayUUID,
      currentSpaceID: group.currentSpaceID, spaces: spaces.map { space in
        .init(
          id: space.id, uuid: space.uuid, type: space.type, desktopNumber: space.desktopNumber,
          isFullscreen: space.isFullscreen, isVisible: space.isVisible,
        )
      },
    )
  }
}
