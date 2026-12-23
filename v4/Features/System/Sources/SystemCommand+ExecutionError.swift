public extension SystemCommand {
  enum ExecutionError: Error, Equatable {
    case dockUnavailable
    case unverifiedHideTarget
    case unsupportedPodcastsHide
    case scriptExecutorUnavailable
    case missingPreviousApplicationBundleURL(String)
  }
}
