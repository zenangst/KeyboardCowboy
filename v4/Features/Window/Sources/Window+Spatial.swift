import CoreGraphics
import Darwin

public enum Window {
  public struct ExecutionContext: Sendable {
    public let processIdentifier: pid_t
    public let expectedWindowID: CGWindowID?

    public init(processIdentifier: pid_t, expectedWindowID: CGWindowID? = nil) {
      self.processIdentifier = processIdentifier
      self.expectedWindowID = expectedWindowID
    }

    public func accepts(_ windowID: CGWindowID) -> Bool {
      expectedWindowID == nil || expectedWindowID == windowID
    }
  }

  public enum Spatial {
    public typealias Window = WindowFocus.SpatialWindow
    public typealias Focus = WindowFocus.SpatialFocus
  }
}
