import ApplicationServices
import Dispatch
import Foundation
import OSLog

extension AccessibilitySystem.Session {
  /// Batch the first required attribute with children. Never request AXValue on unrelated roles.
  public func scanLabels(
    under root: AccessibilitySystem.Element,
    includingRoot: Bool = false,
    role: AccessibilitySystem.Role?,
    attribute: AccessibilitySystem.Attribute<String>,
    budget: AccessibilitySystem.TraversalBudget,
    visibleRowsOnly: Bool = false,
    visit: (AccessibilitySystem.Element, String) throws -> Void,
  ) throws {
    let started = ContinuousClock.now
    var count = 0
    defer {
      let elapsed = started.duration(to: .now)
      let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "UIElement")
      log.info("AX scan: \(count) candidates in \(String(describing: elapsed), privacy: .public)")
    }
    var snapshot: [AccessibilitySystem.Handle]?
    var batchSupported = true
    let _: Void? = try traverse(
      under: root,
      includingRoot: includingRoot || visibleRowsOnly,
      missingValue: .skipNoValueOrUnsupported,
      budget: budget,
    ) { node, _ in
      if visibleRowsOnly, node == root {
        guard !includingRoot else { throw AccessibilitySystem.Failure(
          .invalidConfiguration,
          operation: kAXVisibleRowsAttribute,
        ) }

        let rows = try visibleRows(under: root, budget: budget)
        snapshot = rows
        return .children(rows)
      }
      count += 1
      return try scanLabel(node, role: role, attribute: attribute, batchSupported: &batchSupported, visit: visit)
    }
    if let snapshot {
      guard try visibleRows(under: root, budget: budget) == snapshot else { throw AccessibilitySystem.Failure(
        .invalidElement,
        operation: kAXVisibleRowsAttribute,
      ) }

      try checkpoint()
      guard started.duration(to: .now) < budget.elapsedLimit else { throw AccessibilitySystem.Failure(
        .traversalLimitReached,
        operation: "traversalDeadline",
      ) }
    }
  }

  private func visibleRows(
    under root: AccessibilitySystem.Element, budget: AccessibilitySystem.TraversalBudget,
  ) throws -> [AccessibilitySystem.Handle] {
    let handle = try handle(for: root)
    let rows = try transport.readElements(kAXVisibleRowsAttribute, from: handle, limit: budget.maximumNodes)
    try checkpoint()
    let children = try transport.readElements(kAXChildrenAttribute, from: handle, limit: budget.maximumNodes)
    guard Set(rows).isSubset(of: Set(children)), Set(rows).count == rows.count else {
      throw AccessibilitySystem.Failure(.invalidElement, operation: kAXVisibleRowsAttribute)
    }

    return rows
  }

  private func scanLabel(
    _ node: AccessibilitySystem.Element, role: AccessibilitySystem.Role?,
    attribute: AccessibilitySystem.Attribute<String>,
    batchSupported: inout Bool, visit: (AccessibilitySystem.Element, String) throws -> Void,
  ) throws -> Visit<Void> {
    let name = role == nil ? attribute.name : kAXRoleAttribute
    let pair: (AccessibilitySystem.ReadValue?, [AccessibilitySystem.Handle])?
    do {
      pair = batchSupported ? try transport.readWithChildren(name, from: handle(for: node)) : nil
      // A nil result means not implemented. An illegal argument is local to this node.
      batchSupported = pair != nil
    } catch let failure as AccessibilitySystem.Failure where failure.rawAXStatus == AXError.illegalArgument.rawValue {
      // A batch can fail as a whole or return a boxed error for either attribute.
      pair = nil
    }
    try checkpoint()
    let next: Visit<Void> = pair.map { .children($0.1) } ?? .descend
    if let role {
      let actual: AccessibilitySystem.Role
      if let pair {
        guard let raw = pair.0 else { throw AccessibilitySystem.Failure(.noValue, operation: name) }

        actual = try AccessibilitySystem.Attribute<AccessibilitySystem.Role>.role.decode(raw)
      } else {
        actual = try read(.role, of: node)
      }
      guard actual == role else { return next }
    }
    let label: String? = if role == nil, let pair {
      try pair.0.map(attribute.decode)
    } else {
      try toleratingMissing(.skipNoValueOrUnsupported) { try read(attribute, of: node) }
    }
    if let label { try visit(node, label) }
    return next
  }
}
