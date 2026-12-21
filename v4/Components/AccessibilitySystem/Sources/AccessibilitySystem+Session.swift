import ApplicationServices
import Dispatch
import Foundation
import OSLog

public extension AccessibilitySystem {
  /// Worker-confined. Never retain a session beyond its transaction closure.
  final class Session {
    let transport: any Transport
    let timeout: Float
    let queue: DispatchQueue
    let request: Request
    let scope = UUID()
    var active = true
    var traversalDeadline: ContinuousClock.Instant?
    var identities: [Handle: UUID] = [:]
    var handles: [UUID: Handle] = [:]
    public let application: Element

    convenience init(
      pid: Int32,
      transport: any Transport,
      timeout: Float,
      queue: DispatchQueue,
      request: Request,
    ) throws {
      try self.init(
        root: transport.application(pid),
        transport: transport,
        timeout: timeout,
        queue: queue,
        request: request,
      )
    }

    init(
      root handle: Handle,
      transport: any Transport,
      timeout: Float,
      queue: DispatchQueue,
      request: Request,
    ) throws {
      self.transport = transport
      self.timeout = timeout
      self.queue = queue
      self.request = request
      let key = UUID()
      application = Element(key: key, scope: scope)
      try checkpoint()
      try transport.setTimeout(timeout, on: handle)
      try checkpoint()
      identities[handle] = key
      handles[key] = handle
    }

    func invalidate() {
      active = false
      identities.removeAll()
      handles.removeAll()
    }

    public func checkpoint() throws {
      dispatchPrecondition(condition: .onQueue(queue))
      guard active else { throw Failure(.expiredScope, operation: "session") }

      try request.check()
      if let traversalDeadline, ContinuousClock.now >= traversalDeadline {
        throw Failure(.traversalLimitReached, operation: "traversalDeadline")
      }
    }
  }
}
