public extension Command {
  /// An explicit v4 reference to a saved workflow by exact ID.
  struct WorkflowCall: MetaDataProviding {
    public let workflowID: String
    public var meta: Metadata

    public init(workflowID: String, meta: Metadata = .init()) {
      self.workflowID = workflowID
      self.meta = meta
    }

    public var isValid: Bool {
      !workflowID.isEmpty && workflowID.utf8.count <= 2048 && !workflowID.utf8.contains(0)
    }
  }
}
