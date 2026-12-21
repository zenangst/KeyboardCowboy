import ApplicationServices
import Dispatch
import Foundation

extension AccessibilitySystem.Session {
  public func menuBar() throws -> AccessibilitySystem.Element? {
    try relatedElement(kAXMenuBarAttribute, of: application)
  }

  public func parent(of element: AccessibilitySystem.Element) throws -> AccessibilitySystem.Element? {
    try relatedElement(kAXParentAttribute, of: element)
  }

  func relatedElement(_ name: String, of source: AccessibilitySystem.Element) throws -> AccessibilitySystem.Element? {
    let handle = try handle(for: source)
    let value = try toleratingMissing(.skipNoValueOrUnsupported) { try transport.read(name, from: handle) }
    try checkpoint()
    guard let value else { return nil }
    guard case let .element(related) = value else {
      throw AccessibilitySystem.Failure(.malformedValue, operation: name)
    }

    return try element(related)
  }

  public func read<Value>(
    _ attribute: AccessibilitySystem.Attribute<Value>,
    of element: AccessibilitySystem.Element,
  ) throws -> Value {
    let handle = try handle(for: element)
    let value = try transport.read(attribute.name, from: handle)
    try checkpoint()
    return try attribute.decode(value)
  }

  /// Queries whether the element allows setting the attribute. AX errors are thrown.
  public func isSettable(
    _ attribute: AccessibilitySystem.WritableAttribute<some Any>,
    of element: AccessibilitySystem.Element,
  ) throws -> Bool {
    let settable = try transport.isSettable(attribute.name, on: handle(for: element))
    try checkpoint()
    return settable
  }

  func bounds(for range: NSRange, of element: AccessibilitySystem.Element) throws -> CGRect {
    let handle = try handle(for: element)
    let bounds = try transport.bounds(for: range, from: handle)
    try checkpoint()
    return bounds
  }

  public func actionNames(on element: AccessibilitySystem.Element) throws -> [String] {
    let names = try transport.actionNames(on: handle(for: element))
    try checkpoint()
    return names
  }

  public func perform(_ action: AccessibilitySystem.Action, on element: AccessibilitySystem.Element) throws {
    let handle = try handle(for: element)
    try transport.perform(action, on: handle)
    try checkpoint()
  }

  public func write(
    _ attribute: AccessibilitySystem.WritableAttribute<Bool>,
    value: Bool,
    to element: AccessibilitySystem.Element,
  ) throws {
    let handle = try handle(for: element)
    try transport.write(attribute.name, value: value, to: handle)
    try checkpoint()
  }

  public func write(
    _ attribute: AccessibilitySystem.WritableAttribute<String>,
    value: String,
    to element: AccessibilitySystem.Element,
  ) throws {
    let handle = try handle(for: element)
    try transport.write(attribute.name, value: value, to: handle)
    try checkpoint()
  }

  /// Report the AX acknowledgment before testing cancellation at the next
  /// operation, so frame writes can distinguish which steps completed.
  func transportWrite(_ name: String, position: CGPoint, to element: AccessibilitySystem.Element) throws {
    try transport.write(name, value: position, to: handle(for: element))
  }

  func transportWrite(_ name: String, size: CGSize, to element: AccessibilitySystem.Element) throws {
    try transport.write(name, value: size, to: handle(for: element))
  }

  /// Depth-first pre-order, retaining source child order. Matched roles prune
  /// their descendants even when the requested value is missing (legacy policy).
  /// Missing role and leaf children may be skipped only under the skip policy.
  /// Budget exhaustion is an error, never a successful no-match result.
  public func firstValue<Value>(
    of attribute: AccessibilitySystem.Attribute<Value>, atRole role: AccessibilitySystem.Role,
    under root: AccessibilitySystem.Element,
    includingRoot: Bool, missingValue: AccessibilitySystem.MissingValuePolicy,
    budget: AccessibilitySystem.TraversalBudget = .init(),
  ) throws -> Value? {
    try traverse(under: root, includingRoot: includingRoot, missingValue: missingValue, budget: budget) { node, _ in
      let nodeRole = try toleratingMissing(missingValue) { try read(.role, of: node) }
      try checkpoint()
      guard nodeRole == role else { return .descend }

      if let value = try toleratingMissing(missingValue, { try read(attribute, of: node) }) {
        return .match(value)
      }
      return .prune
    }
  }

  /// Searches in depth-first pre-order. The caller owns matching and pruning
  /// policy; the session enforces the traversal budget and element lifetime.
  public func firstElement(
    under root: AccessibilitySystem.Element, includingRoot: Bool,
    missingChildren: AccessibilitySystem.MissingValuePolicy,
    budget: AccessibilitySystem.TraversalBudget = .init(),
    visit: (AccessibilitySystem.Element) throws -> SearchDecision,
  ) throws -> AccessibilitySystem.Element? {
    try traverse(
      under: root,
      includingRoot: includingRoot,
      missingValue: missingChildren,
      budget: budget,
    ) { node, _ in
      switch try visit(node) {
      case .match: .match(node)
      case .descend: .descend
      case .prune: .prune
      }
    }
  }

  public enum SearchDecision {
    case match, descend, prune
  }

  func firstElementWithReadableChildren(
    under root: AccessibilitySystem.Element, budget: AccessibilitySystem.TraversalBudget,
    matches: (AccessibilitySystem.Element) throws -> Bool,
  ) throws -> AccessibilitySystem.Element? {
    try traverse(
      under: root,
      includingRoot: true,
      missingValue: .fail,
      budget: budget,
      readChildrenBeforeVisit: .skipUnreadable,
    ) { node, _ in
      try matches(node) ? .match(node) : .descend
    }
  }

  func firstLeaf(
    under root: AccessibilitySystem.Element,
    budget: AccessibilitySystem.TraversalBudget,
    matches: (AccessibilitySystem.Element) throws -> Bool,
  ) throws -> AccessibilitySystem.Element? {
    try traverse(
      under: root,
      includingRoot: true,
      missingValue: .fail,
      budget: budget,
      readChildrenBeforeVisit: .fail,
    ) { node, isLeaf in
      try isLeaf && matches(node) ? .match(node) : .descend
    }
  }

  enum EarlyChildRead {
    case skipUnreadable, fail
  }

  enum Visit<Value> {
    case match(Value), descend, prune
    case children([AccessibilitySystem.Handle])
  }

  func traverse<Value>(
    under root: AccessibilitySystem.Element, includingRoot: Bool, missingValue: AccessibilitySystem.MissingValuePolicy,
    budget: AccessibilitySystem.TraversalBudget, readChildrenBeforeVisit: EarlyChildRead? = nil,
    visit: (AccessibilitySystem.Element, Bool) throws -> Visit<Value>,
  ) throws -> Value? {
    let rootHandle = try handle(for: root)
    guard budget.maximumNodes > 0, budget.maximumDepth >= 0, budget.elapsedLimit > .zero else {
      throw AccessibilitySystem.Failure(.invalidConfiguration, operation: "traversalBudget")
    }

    let deadline = ContinuousClock.now.advanced(by: budget.elapsedLimit)
    let previousDeadline = traversalDeadline
    traversalDeadline = min(previousDeadline ?? deadline, deadline)
    defer { traversalDeadline = previousDeadline }
    var cursor = TraversalCursor(root: rootHandle)
    while let (handle, depth) = try cursor.next(in: self, budget: budget) {
      let node = try element(handle)
      var prefetched: [AccessibilitySystem.Handle]?
      if let readChildrenBeforeVisit {
        guard let handles = try earlyChildren(of: node, policy: readChildrenBeforeVisit) else { continue }

        prefetched = handles
      } else {
        prefetched = nil
      }
      if includingRoot || depth > 0 {
        let decision = try visit(node, prefetched?.isEmpty == true)
        try checkpoint()
        switch decision {
        case let .match(value): return value
        case .prune: continue
        case .descend: break
        case let .children(handles): prefetched = handles
        }
      }
      let children = try prefetched ?? toleratingMissing(missingValue) { try elementHandles(
        kAXChildrenAttribute,
        of: node,
      ) } ?? []
      try checkpoint()
      cursor.descend(children, depth: depth + 1)
    }
    return nil
  }

  private struct TraversalCursor {
    typealias Handle = AccessibilitySystem.Handle
    var visited: Set<Handle> = []
    var stack: [(ArraySlice<Handle>, Int)]

    init(root: Handle) { stack = [([root][...], 0)] }

    mutating func descend(_ children: [Handle], depth: Int) {
      if !children.isEmpty { stack.append((children[...], depth)) }
    }

    mutating func next(
      in session: AccessibilitySystem.Session, budget: AccessibilitySystem.TraversalBudget,
    ) throws -> (Handle, Int)? {
      while let (siblings, depth) = stack.popLast() {
        try session.checkpoint()
        var remaining = siblings
        guard let handle = remaining.popFirst() else { continue }

        if !remaining.isEmpty { stack.append((remaining, depth)) }
        guard visited.insert(handle).inserted else { continue }

        try session.checkTraversal(count: visited.count, depth: depth, budget: budget)
        return (handle, depth)
      }
      return nil
    }
  }

  private func checkTraversal(count: Int, depth: Int, budget: AccessibilitySystem.TraversalBudget) throws {
    guard count <= budget.maximumNodes else { throw AccessibilitySystem.Failure(
      .traversalLimitReached,
      operation: "traversalNodes",
    ) }
    guard depth <= budget.maximumDepth else { throw AccessibilitySystem.Failure(
      .traversalLimitReached,
      operation: "traversalDepth",
    ) }
  }

  private func earlyChildren(
    of node: AccessibilitySystem.Element, policy: EarlyChildRead,
  ) throws -> [AccessibilitySystem.Handle]? {
    do {
      return try elementHandles(kAXChildrenAttribute, of: node)
    } catch let failure as AccessibilitySystem.Failure {
      guard policy == .skipUnreadable, failure.kind != .traversalLimitReached, failure.kind != .expiredScope else {
        throw failure
      }

      try checkpoint()
      return nil
    }
  }

  func toleratingMissing<T>(
    _ policy: AccessibilitySystem.MissingValuePolicy,
    _ operation: () throws -> T,
  ) throws -> T? {
    do {
      return try operation()
    } catch let failure as AccessibilitySystem.Failure {
      guard policy == .skipNoValueOrUnsupported,
            failure.kind == .noValue || failure.kind == .attributeUnsupported else { throw failure }

      return nil
    }
  }

  func handle(for element: AccessibilitySystem.Element) throws -> AccessibilitySystem.Handle {
    try checkpoint()
    guard element.scope == scope, let handle = handles[element.key] else {
      throw AccessibilitySystem.Failure(.expiredScope, operation: "element")
    }

    return handle
  }

  func element(_ handle: AccessibilitySystem.Handle) throws -> AccessibilitySystem.Element {
    try checkpoint()

    if let key = identities[handle] {
      return AccessibilitySystem.Element(key: key, scope: scope)
    }

    try transport.setTimeout(timeout, on: handle)
    try checkpoint()
    let key = UUID()
    identities[handle] = key
    handles[key] = handle
    return AccessibilitySystem.Element(key: key, scope: scope)
  }

  func elements(_ name: String, of parent: AccessibilitySystem.Element) throws -> [AccessibilitySystem.Element] {
    try elementHandles(name, of: parent).map { try element($0) }
  }

  func elementHandles(_ name: String, of parent: AccessibilitySystem.Element) throws -> [AccessibilitySystem.Handle] {
    let handle = try handle(for: parent)
    let value = try transport.read(name, from: handle)

    try checkpoint()

    guard case let .elements(handles) = value else {
      throw AccessibilitySystem.Failure(.malformedValue, operation: name)
    }

    return handles
  }
}
