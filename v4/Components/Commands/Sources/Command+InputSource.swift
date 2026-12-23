public extension Command {
  struct InputSource: MetaDataProviding {
    public let inputSourceID: String
    public let sourceCommandID: String?
    public let sourceName: String?
    public var meta: Metadata

    public init(
      inputSourceID: String, meta: Metadata = .init(), sourceCommandID: String? = nil, sourceName: String? = nil,
    ) {
      self.inputSourceID = inputSourceID
      self.sourceCommandID = sourceCommandID
      self.sourceName = sourceName
      self.meta = meta
    }

    public var isValid: Bool {
      !inputSourceID.isEmpty && !inputSourceID.utf8.contains(0) && sourceCommandID != ""
        && (sourceName == nil || sourceCommandID != nil)
    }
  }
}
