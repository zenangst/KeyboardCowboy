public extension ProcessSystem.Process {
  enum LaunchStyle: Equatable {
    case shell(String)
    case headless(String)

    public var source: String {
      switch self {
      case let .shell(string): string
      case let .headless(string): string
      }
    }
  }
}
