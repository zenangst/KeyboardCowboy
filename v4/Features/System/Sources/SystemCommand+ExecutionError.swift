public extension SystemCommand {
  enum ExecutionError: Error, Equatable {
    case dockUnavailable
    case scriptExecutorUnavailable
    case missingPreviousApplicationBundleURL(String)
  }
}
