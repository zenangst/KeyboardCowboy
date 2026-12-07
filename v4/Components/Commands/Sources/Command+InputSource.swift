public extension Command {
  struct InputSource: MetaDataProviding {
    public let inputSourceID: String
    public var meta: Metadata

    public init(inputSourceID: String, meta: Metadata = .init()) {
      self.inputSourceID = inputSourceID
      self.meta = meta
    }

    public var isValid: Bool {
      !inputSourceID.isEmpty && !inputSourceID.utf8.contains(0)
    }
  }
}
