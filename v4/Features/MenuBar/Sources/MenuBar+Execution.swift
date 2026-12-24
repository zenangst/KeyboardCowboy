import AccessibilitySystem
import AppKit
import Carbon
import Commands

public enum MenuBar {
  public typealias Token = Command.MenuBar.Token

  public enum ExecutionError: Error, Equatable {
    case emptyTokens, menuBarUnavailable, invalidTraversalBudget, traversalLimitReached
  }

  /// Picks the first matching menu path in the supplied application's AX menu
  /// bar. Returns false when no path matches. The caller resolves the PID and
  /// handles any launch or activation needed by the target application.
  @discardableResult
  public static func execute(
    _ tokens: [Token], processIdentifier: Int32,
    using accessibility: AccessibilitySystem.Client = .init(),
    budget: AccessibilitySystem.TraversalBudget = .init(),
  ) async throws -> Bool {
    do {
      return try await executeAttempt(
        tokens,
        processIdentifier: processIdentifier,
        using: accessibility,
        budget: budget,
      )
    } catch let failure as StartupReadFailure {
      throw failure.underlying
    }
  }

  /// Only emitted by menu reads, never by the action or by session teardown.
  struct StartupReadFailure: Error {
    let underlying: any Error
  }

  /// Select in the original application, optionally pinned to its focused window.
  public static func pickOriginal(
    _ tokens: [Token], in application: NSRunningApplication, expectedWindowID: CGWindowID? = nil,
    using accessibility: AccessibilitySystem.Client,
  ) async throws -> Bool {
    let target = ManualTarget(application)
    guard target.isVerifiable else { throw ManualSelectionError.frontmostTargetChanged }

    try target.verify(frontmost: ManualTarget.frontmost())

    return try await accessibility.withApplication(processIdentifier: target.processIdentifier) { session in
      try execute(tokens, in: session, budget: .init(), firstChildFallbackOnly: true, verifyMiss: {
        try target.verify(frontmost: ManualTarget.frontmost())
      }, select: {
        if let expectedWindowID {
          guard expectedWindowID != 0, let window = try session.focusedWindow(),
                try session.windowIDCandidate(for: window) == expectedWindowID
          else { throw ManualSelectionError.frontmostTargetChanged }

          try Task.checkCancellation()
        }
        try target.verify(frontmost: ManualTarget.frontmost())
        guard !IsSecureEventInputEnabled() else { throw ManualSelectionError.frontmostTargetChanged }

        try session.perform(.pick, on: $0)
      })
    }
  }

  static func executeAttempt(
    _ tokens: [Token], processIdentifier: Int32,
    using accessibility: AccessibilitySystem.Client,
    budget: AccessibilitySystem.TraversalBudget,
  ) async throws -> Bool {
    guard !tokens.isEmpty else { throw ExecutionError.emptyTokens }

    return try await accessibility.withApplication(processIdentifier: processIdentifier) { session in
      try execute(
        tokens, in: session, budget: budget,
        select: { try session.perform(.pick, on: $0) },
        mapReadError: { error in
          guard let failure = error as? AccessibilitySystem.Failure, failure.kind == .cannotComplete else {
            return error
          }

          return StartupReadFailure(underlying: failure)
        },
      )
    }
  }

  static func execute(
    _ tokens: [Token], in session: AccessibilitySystem.Session, budget: AccessibilitySystem.TraversalBudget,
    firstChildFallbackOnly: Bool = false,
    verifyMiss: () throws -> Void = {},
    select: (AccessibilitySystem.Element) throws -> Void,
    mapReadError: @escaping (any Error) -> any Error = { $0 },
  ) throws -> Bool {
    try execute(
      tokens, budget: budget, firstChildFallbackOnly: firstChildFallbackOnly, tree: .init(root: session.menuBar,
                                                                                          children: { element in
                                                                                            try optional {
                                                                                              try session
                                                                                                .children(of: element)
                                                                                            } ??
                                                                                              []
                                                                                          },
                                                                                          enabled: { element in
                                                                                            try optional {
                                                                                              try session.read(
                                                                                                .enabled,
                                                                                                of: element,
                                                                                              )
                                                                                            } ?? false
                                                                                          },
                                                                                          title: { element in
                                                                                            try optional {
                                                                                              try session.read(
                                                                                                .title,
                                                                                                of: element,
                                                                                              )
                                                                                            }
                                                                                          }),
      checkpoint: session.checkpoint, verifyMiss: verifyMiss, pick: select, mapReadError: mapReadError,
    )
  }

  struct Tree<Node: Hashable> {
    let root: () throws -> Node?
    let children: (Node) throws -> [Node]
    let enabled: (Node) throws -> Bool
    let title: (Node) throws -> String?
  }

  static func execute<Node: Hashable>(
    _ tokens: [Token],
    budget: AccessibilitySystem.TraversalBudget = .init(),
    firstChildFallbackOnly: Bool = false,
    tree: Tree<Node>,
    checkpoint: @escaping () throws -> Void, verifyMiss: () throws -> Void = {}, pick: (Node) throws -> Void,
    mapReadError: @escaping (any Error) -> any Error = { $0 },
  ) throws -> Bool {
    guard !tokens.isEmpty else { throw ExecutionError.emptyTokens }
    guard budget.maximumNodes > 0, budget.maximumDepth >= 0, budget.elapsedLimit > .zero else {
      throw ExecutionError.invalidTraversalBudget
    }

    let deadline = ContinuousClock.now + budget.elapsedLimit
    func check() throws {
      try checkpoint()
      guard ContinuousClock.now < deadline else { throw ExecutionError.traversalLimitReached }
    }
    let search = Search(tree: tree, budget: budget, firstChildFallbackOnly: firstChildFallbackOnly,
                        preferExact: firstChildFallbackOnly && tokens.count > 1, check: check,
                        mapReadError: mapReadError)
    try check()
    guard var current = try search.read(tree.root) else {
      try verifyMiss()
      throw ExecutionError.menuBarUnavailable
    }

    var path: Set<Node> = []
    var examined = 1

    for token in tokens {
      guard let match = try search.firstMatch(token, from: current, path: path, examined: &examined) else {
        try verifyMiss()
        return false
      }

      // Once a token matches, commit to that branch for the remaining tokens.
      (current, path) = match
    }
    try check()
    guard let last = tokens.last, try search.matchingTitle(current, token: last) != nil else { return false }

    try check()
    try pick(current)
    return true
  }

  private struct Search<Node: Hashable> {
    let tree: Tree<Node>
    let budget: AccessibilitySystem.TraversalBudget
    let firstChildFallbackOnly: Bool
    let preferExact: Bool
    let check: () throws -> Void
    let mapReadError: (any Error) -> any Error

    func read<Value>(_ operation: () throws -> Value) throws -> Value {
      do {
        return try operation()
      } catch {
        throw mapReadError(error)
      }
    }

    func matchingTitle(_ item: Node, token: Token) throws -> String? {
      let isEnabled = try read { try tree.enabled(item) }
      try check()
      guard isEnabled else { return nil }

      let value = try read { try tree.title(item) }
      try check()
      guard let value, token.matches(value) else { return nil }

      return value
    }

    func firstMatch(
      _ token: Token, from current: Node, path: Set<Node>, examined: inout Int,
    ) throws -> (Node, Set<Node>)? {
      var stack = [([current][...], path)]
      var visited = path.union([current])
      while let (parents, ancestors) = stack.popLast() {
        var remaining = parents
        guard let parent = remaining.popFirst() else { continue }

        if !remaining.isEmpty { stack.append((remaining, ancestors)) }

        try check()
        let items = try read { try tree.children(parent) }
        try check()
        var fallback: [Node] = []
        var firstPrefix: Node?
        // Scan siblings before descending, so a direct match beats any fallback.
        for item in items where visited.insert(item).inserted {
          try check()
          guard examined < budget.maximumNodes, ancestors.count < budget.maximumDepth else {
            throw ExecutionError.traversalLimitReached
          }

          examined += 1
          if let value = try matchingTitle(item, token: token) {
            if preferExact, ancestors.isEmpty, token.isPrefixOnly(value) {
              firstPrefix = firstPrefix ?? item
              continue
            }
            return (item, ancestors.union([parent]))
          }
          if !firstChildFallbackOnly || fallback.isEmpty { fallback.append(item) }
        }
        if let firstPrefix { return (firstPrefix, ancestors.union([parent])) }
        if !fallback.isEmpty { stack.append((fallback[...], ancestors.union([parent]))) }
      }
      return nil
    }
  }

  static func optional<Value>(_ read: () throws -> Value) throws -> Value? {
    do {
      return try read()
    } catch let failure as AccessibilitySystem.Failure {
      guard failure.kind == .noValue || failure.kind == .attributeUnsupported else { throw failure }

      return nil
    }
  }
}

private extension MenuBar.Token {
  /// An app menu can start with the complete name of a later top-level menu.
  func isPrefixOnly(_ title: String) -> Bool {
    guard case let .menuItem(name) = self else { return false }

    return title != name
  }

  func matches(_ title: String) -> Bool {
    switch self {
    case let .menuItem(name): title.hasPrefix(name)
    case let .menuItems(name, fallbackName): title.hasPrefix(name) || title.hasPrefix(fallbackName)
    }
  }
}
