import CoreGraphics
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

  @MainActor
  static func display(_ position: ServiceIPC.DisplayPosition) throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    if position == .mouse {
      return try mouseDisplay(at: CGEvent(source: nil)?.location, in: Spaces.onlineDisplays())
    }

    let current = Spaces.currentActiveDisplays()
    return try directionalDisplay(position, from: current.displayID, in: current.inventory.displays)
  }

  @MainActor
  static func mouseSpace() throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    try mouseSpace(at: CGEvent(source: nil)?.location, in: Spaces.inventory())
  }

  static func directionalDisplay(
    _ position: ServiceIPC.DisplayPosition, from currentID: UInt32?, in activeDisplays: [Spaces.Display]?,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    guard position != .mouse else { throw .invalidRequest }
    guard let displays = activeDisplays else { throw .displayQueryFailed }

    let origins = displays.filter { $0.id == currentID }
    guard let source = origins.first?.frame, origins.count == 1 else { throw .queryCurrentUnavailable }

    var best: (display: Spaces.Display, distance: CGFloat)?
    for display in displays where display.id != currentID {
      guard let distance = distance(position, from: source, to: display.frame) else { continue }

      // yabai compares whole-point edge gaps and keeps the first active display on ties.
      let gap = distance.rounded(.towardZero)
      if best.map({ gap < $0.distance }) ?? true { best = (display, gap) }
    }
    guard let best else { throw .queryTargetNotFound }

    return try self.displays([best.display])
  }

  private static func distance(
    _ position: ServiceIPC.DisplayPosition, from source: CGRect, to target: CGRect,
  ) -> CGFloat? {
    let overlapsX = target.maxX > source.minX && target.minX < source.maxX
    let overlapsY = target.maxY > source.minY && target.minY < source.maxY
    switch position {
    case .north where overlapsX && target.minY < source.maxY: return abs(source.minY - target.maxY)
    case .east where overlapsY && target.maxX > source.minX: return abs(target.minX - source.maxX)
    case .south where overlapsX && target.maxY > source.minY: return abs(target.minY - source.maxY)
    case .west where overlapsY && target.minX < source.maxX: return abs(source.minX - target.maxX)
    default: return nil
    }
  }

  static func mouseDisplay(
    at point: CGPoint?, in displays: [Spaces.Display]?,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    try self.displays([pointerDisplay(at: point, in: displays)])
  }

  static func mouseSpace(
    at point: CGPoint?, in inventory: Spaces.Inventory,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    let display = try pointerDisplay(at: point, in: inventory.displays)
    let groups = inventory.spaceGroups?.filter { $0.displayID == display.id }
    guard let group = groups?.first, groups?.count == 1, group.displayUUID == display.uuid,
          let id = group.currentSpaceID, id != 0, let selection = try? spaces(.id(id), in: inventory),
          selection.groups.first?.displayID == display.id else { throw .queryPointerUnavailable }

    return selection
  }

  private static func pointerDisplay(
    at point: CGPoint?, in displays: [Spaces.Display]?,
  ) throws(ServiceIPC.Failure) -> Spaces.Display {
    // Include online mirror members so overlapping bounds cannot silently select one.
    guard let point, point.x.isFinite, point.y.isFinite, let displays else { throw .queryPointerUnavailable }

    let matches = displays.filter { $0.frame.contains(point) }
    guard !matches.isEmpty else { throw .queryTargetNotFound }
    guard let display = matches.first, matches.count == 1, display.id != 0,
          displays.filter({ $0.id == display.id }).count == 1 else { throw .queryPointerUnavailable }

    return display
  }
}

extension InventoryQuery {
  static func displayAtIndex(
    _ index: UInt32, in snapshot: Spaces.OrderedInventory,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    guard index > 0 else { throw .invalidRequest }

    let id = try orderedID(at: index, in: displayOrder(in: snapshot))
    return try display(id, in: snapshot.inventory.displays)
  }

  static func spaceAtIndex(
    _ index: UInt32, in snapshot: Spaces.OrderedInventory,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    guard index > 0 else { throw .invalidRequest }

    let id = try orderedID(at: index, in: spaceOrder(in: snapshot))
    return try spaces(.id(id), in: snapshot.inventory)
  }

  static func displayOrdered(
    _ selector: ServiceIPC.OrderedSelector, in snapshot: Spaces.OrderedInventory, currentID: UInt32? = nil,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.DisplayList {
    let order = try displayOrder(in: snapshot)
    return try display(orderedID(selector, in: order, currentID: currentID), in: snapshot.inventory.displays)
  }

  static func spaceOrdered(
    _ selector: ServiceIPC.OrderedSelector, in snapshot: Spaces.OrderedInventory, currentID: UInt64? = nil,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    let order = try spaceOrder(in: snapshot)
    return try spaces(.id(orderedID(selector, in: order, currentID: currentID)), in: snapshot.inventory)
  }

  static func displayOrder(in snapshot: Spaces.OrderedInventory) throws(ServiceIPC.Failure) -> [UInt32] {
    // The managed-display order can exclude online displays (for example, a mirror).
    try verifiedOrder(
      snapshot.displayIDs, inventoryIDs: snapshot.inventory.displays?.map(\.id), requireFullCoverage: false,
    )
  }

  static func spaceOrder(in snapshot: Spaces.OrderedInventory) throws(ServiceIPC.Failure) -> [UInt64] {
    let ids = snapshot.inventory.spaceGroups?.flatMap { $0.spaces.map(\.id) }
    return try verifiedOrder(snapshot.spaceIDs, inventoryIDs: ids)
  }

  private static func orderedID<ID: UnsignedInteger>(
    at index: UInt32, in order: [ID],
  ) throws(ServiceIPC.Failure) -> ID {
    let offset = Int(index) - 1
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
          !requireFullCoverage || orderedIDs == knownIDs
    else {
      throw .queryOrderUnavailable
    }

    return order
  }

  static func spaces(
    _ selector: ServiceIPC.SpaceSelector, in inventory: Spaces.Inventory,
  ) throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    switch selector {
    case let .id(id):
      guard let groups = inventory.spaceGroups else { throw .queryMembershipUnavailable }

      let matches = groups.flatMap { group in
        group.spaces.filter { $0.id == id }.map { (group, $0) }
      }
      guard let (group, space) = matches.first else { throw .queryTargetNotFound }
      guard matches.count == 1 else { throw .queryMembershipUnavailable }

      return .init(groups: [project(group, spaces: [space])])
    case let .display(id):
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
    case let .space(id):
      let topology = inventory()
      let selection = try spaces(.id(id), in: topology)
      return try displays([owningDisplay(of: selection, in: topology)])
    case let .window(id):
      return try displays([displayOwner(forWindow: id, using: sources, inventory: inventory)])
    }
  }

  @MainActor
  static func displayOwner(
    forWindow id: UInt32, using sources: WindowDetailsQuery.Sources, inventory: @MainActor () -> Spaces.Inventory,
    initialMembership: WindowDetailsQuery.Membership? = nil,
  ) throws(ServiceIPC.Failure) -> Spaces.Display {
    guard let (selection, topology) = try spacesAndTopology(
      forWindow: id, using: sources, inventory: inventory, initialMembership: initialMembership,
    ) else { throw .queryMembershipUnavailable }

    return try owningDisplay(of: selection, in: topology)
  }

  @MainActor
  static func spaces(
    forWindow id: UInt32, using sources: WindowDetailsQuery.Sources = .live,
    inventory: @MainActor () -> Spaces.Inventory = Spaces.inventory,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.SpaceList {
    try spacesAndTopology(forWindow: id, using: sources, inventory: inventory)?.selection ?? .init(groups: [])
  }

  @MainActor
  private static func spacesAndTopology(
    forWindow id: UInt32, using sources: WindowDetailsQuery.Sources,
    inventory: @MainActor () -> Spaces.Inventory,
    initialMembership: WindowDetailsQuery.Membership? = nil,
  ) throws(ServiceIPC.Failure) -> (selection: ServiceIPC.SpaceList, topology: Spaces.Inventory)? {
    let membership = if let initialMembership {
      initialMembership
    } else {
      try WindowDetailsQuery.membership(id, using: sources)
    }
    guard !membership.spaceIDs.isEmpty else { return nil }

    let topology = inventory()
    // Verify that the owner and memberships still agree after the topology read.
    guard (try? WindowDetailsQuery.membership(id, using: sources)) == membership else {
      throw .queryMembershipUnavailable
    }

    return try (spaces(matching: membership.spaceIDs, in: topology), topology)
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

  private static func owningDisplay(
    of selection: ServiceIPC.SpaceList, in inventory: Spaces.Inventory,
  ) throws(ServiceIPC.Failure) -> Spaces.Display {
    guard let id = selection.groups.first?.displayID, let displays = inventory.displays else {
      throw .queryMembershipUnavailable
    }

    let online = displays.filter { $0.id == id }
    guard let display = online.first, online.count == 1, selection.groups.allSatisfy({ group in
      group.displayID == id && (group.displayUUID == nil || group.displayUUID == display.uuid)
    }) else { throw .queryMembershipUnavailable }

    return display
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
