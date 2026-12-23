@testable import AccessibilitySystem
import ApplicationServices
import Foundation
import Testing

// Test-only alternative to the v3 Podcasts activation and global Command-H.
private func targetedHide(_ session: AXS.Session, pid: Int32, isCurrent: () -> Bool) throws -> Bool {
  let app = session.application
  let hidden = AXS.Attribute<Bool>(name: kAXHiddenAttribute) { value in
    guard case let .bool(flag) = value else { throw AXS.Failure(.malformedValue, operation: kAXHiddenAttribute) }

    return flag
  }
  let write = AXS.WritableAttribute<Bool>(name: kAXHiddenAttribute)
  func matches() throws -> Bool {
    try session.processIdentifier(of: app) == pid && isCurrent()
  }
  guard try matches(), try session.isSettable(write, of: app),
        try !session.read(hidden, of: app), try matches() else { return false }

  try session.write(write, value: true, to: app)
  return try matches() && session.read(hidden, of: app) && matches()
}

@Test(arguments: [
  "confirmed", "readOnly", "wrongOwner", "alreadyHidden", "relaunch", "cancel",
  "ackOnly", "revoked", "changedAfterWrite", "changedDuringReadback", "malformed", "cancelAfterWrite",
])
func `targeted Podcasts hide requires a stable process and observed transition`(_ scenario: String) throws {
  let queue = DispatchQueue(label: "TargetedHide")
  try queue.sync {
    let fixture = Fixture()
    let request = AXS.Request()
    let session = try AXS.Session(pid: 42, transport: fixture, timeout: 1, queue: queue, request: request)
    defer { session.invalidate() }
    fixture.settableAttributes[kAXHiddenAttribute] = scenario != "readOnly"
    if scenario == "wrongOwner" { fixture.owners[fixture.app] = 43 }
    var current = true
    var writes = 0
    let target = fixture.app
    fixture.attributeOverride = { name, handle in
      #expect(handle == target && name == kAXHiddenAttribute)
      if scenario == "malformed" { return .string("true") }
      if scenario == "cancel" { request.cancel() }
      if scenario == "relaunch" || (scenario == "changedDuringReadback" && writes > 0) { current = false }
      return .bool(scenario == "alreadyHidden" || (writes > 0 && scenario != "ackOnly"))
    }
    fixture.onHiddenWrite = { handle, value in
      #expect(handle == target && value)
      writes += 1
      if scenario == "cancelAfterWrite" { request.cancel() }
      if scenario == "revoked" { throw AXS.Failure(.cannotComplete, operation: kAXHiddenAttribute) }
      if scenario == "changedAfterWrite" { current = false }
    }
    func run() throws -> Bool { try targetedHide(session, pid: 42) { current } }
    switch scenario {
    case "cancel", "cancelAfterWrite": #expect(throws: CancellationError.self) { try run() }
    case "revoked", "malformed": #expect(throws: AXS.Failure.self) { try run() }
    default: #expect(try run() == (scenario == "confirmed"))
    }
    let attempts = ["confirmed", "ackOnly", "revoked", "changedAfterWrite", "changedDuringReadback", "cancelAfterWrite"]
    #expect(writes == (attempts.contains(scenario) ? 1 : 0))
    #expect(fixture.pressedHandles.isEmpty && fixture.raisedHandles.isEmpty)
  }
}
