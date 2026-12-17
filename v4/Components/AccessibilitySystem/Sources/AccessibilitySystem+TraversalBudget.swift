public extension AccessibilitySystem {
  struct TraversalBudget: Sendable {
    /// Large control trees still have the same two-second deadline per scan.
    public static let controlSearch = Self(maximumNodes: 4096, maximumDepth: 128)
    /// Large outlines can take over two seconds to check even when the desired row is first.
    public static let sidebarSearch = Self(maximumNodes: controlSearch.maximumNodes, maximumDepth: controlSearch.maximumDepth,
                                           elapsedLimit: .seconds(4))

    public var maximumNodes: Int
    public var maximumDepth: Int
    public var elapsedLimit: Duration

    public init(maximumNodes: Int = 1000, maximumDepth: Int = 64,
                elapsedLimit: Duration = .seconds(2)) {
      self.maximumNodes = maximumNodes
      self.maximumDepth = maximumDepth
      self.elapsedLimit = elapsedLimit
    }
  }
}
