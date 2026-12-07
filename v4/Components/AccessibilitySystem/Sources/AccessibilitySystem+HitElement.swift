import ApplicationServices

public extension AccessibilitySystem {
  struct HitElement {
    fileprivate let session: Session

    init(in session: Session) {
      self.session = session
    }

    public func read<Value>(_ attribute: Attribute<Value>) throws -> Value {
      try session.read(attribute, of: session.application)
    }

    /// Reads position and size separately in AX global screen coordinates.
    public func frame() throws -> CGRect {
      try session.frame(of: session.application)
    }

    /// The hit window's owner and unverified ID, or nil when the hit has no window.
    public func windowIdentity() throws -> (id: CGWindowID?, pid: pid_t)? {
      guard let window = try session.window(containing: session.application) else { return nil }

      return try (session.windowIDCandidate(for: window), session.processIdentifier(of: window))
    }
  }
}
