public extension KeyboardTriggers {
  struct Rule: Sendable {
    public let workflowID: String
    public let signature: Signature
    public let continuation: [Signature]
    public let endsWithAnyKey: Bool
    public let passthrough: Bool
    public let allowRepeat: Bool
    public let holdDuration: Duration?
    public let keepLastPartialMatch: Bool
    /// Optional follow-up after key-down, instead of autorepeat. A scheduled hold takes precedence.
    public let releaseAfter: Duration?
    /// Allows a suppressing prefix to stay active across completed continuations.
    public let leaderKey: Bool
    public let allowedBundleIdentifiers: Set<String>
    public let disallowedBundleIdentifiers: Set<String>
    public let modeIDs: Set<String>
    public let isGroupEnabled: Bool
    public let isWorkflowEnabled: Bool
    /// An unavailable continuation reserves a saved path but cannot dispatch a workflow.
    public let isAvailable: Bool
    /// This leaf can complete an owned path but cannot make its prefix runnable.
    public let requiresOwnedPrefix: Bool
    public let retainWhileModifierHeld: Bool

    static let globalBundleIdentifier = "*"
    var isSingleKey: Bool { continuation.isEmpty && !endsWithAnyKey }

    /// An empty allowed set or `*` permits global matching. Explicit IDs
    /// alongside `*` also qualify for app-specific precedence. A nonempty
    /// mode set matches any listed active mode in the caller's priority order.
    public init(
      workflowID: String,
      signature: Signature,
      allowedBundleIdentifiers: Set<String> = [],
      disallowedBundleIdentifiers: Set<String> = [],
      modeIDs: Set<String> = [],
      isGroupEnabled: Bool = true,
      isWorkflowEnabled: Bool = true,
      continuation: [Signature] = [],
      endsWithAnyKey: Bool = false,
      passthrough: Bool = false,
      allowRepeat: Bool = true,
      holdDuration: Duration? = nil,
      keepLastPartialMatch: Bool = false,
      releaseAfter: Duration? = nil,
      leaderKey: Bool = false,
      isAvailable: Bool = true,
      requiresOwnedPrefix: Bool = false,
      retainWhileModifierHeld: Bool = false,
    ) {
      self.workflowID = workflowID
      self.isAvailable = isAvailable
      self.requiresOwnedPrefix = requiresOwnedPrefix
      self.retainWhileModifierHeld = retainWhileModifierHeld
      self.signature = signature
      self.continuation = continuation
      self.endsWithAnyKey = endsWithAnyKey
      self.passthrough = passthrough
      self.allowRepeat = allowRepeat
      self.holdDuration = holdDuration
      self.keepLastPartialMatch = keepLastPartialMatch
      self.releaseAfter = releaseAfter
      self.leaderKey = leaderKey
      self.allowedBundleIdentifiers = allowedBundleIdentifiers
      self.disallowedBundleIdentifiers = disallowedBundleIdentifiers
      self.modeIDs = modeIDs
      self.isGroupEnabled = isGroupEnabled
      self.isWorkflowEnabled = isWorkflowEnabled
    }
  }
}
