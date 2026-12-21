import CoreGraphics
import Foundation
import MachPortSystem
import ScriptingFeature

@MainActor enum CallbackProbe {
  private static let router = MachPortSystem.EventRouter(syntheticSignature: 1)

  /// Route a synthetic modifier pair in memory. Never install a tap or post events.
  private static func callback() throws -> ContinuousClock.Instant {
    let delivered = ContinuousClock.now
    var edges: [Bool] = []
    for pressed in [true, false] {
      guard let event = CGEvent(source: nil) else { throw CocoaError(.executableLoad) }

      event.type = .flagsChanged
      event.flags = pressed ? .maskShift : []
      _ = router.route(event, type: .flagsChanged) { input in
        edges.append(input.event.flags.contains(.maskShift))
        return .passThrough
      }
    }
    guard edges == [true, false] else { throw CocoaError(.executableLoad) }

    return delivered
  }

  static func measure<T>(_ label: String, run: @MainActor () async throws -> T) async throws -> T {
    let start = ContinuousClock.now
    let queued = Task { try callback() }
    let value = try await run()
    let elapsed = start.duration(to: .now)
    let delay = try await start.duration(to: queued.value)
    print(label, "elapsed:", elapsed, "callback:", delay)
    return value
  }

  static func compare(run: @MainActor () async throws -> Bool) async throws {
    let idle = try await sample("Idle", for: .seconds(1))
    let deadline = ContinuousClock.now + .seconds(5)
    let loaded = Task { try await sample("Loaded", for: .seconds(5)) }
    var calls = 0
    repeat {
      guard try await run() else { throw CocoaError(.executableLoad) }

      calls += 1
    } while ContinuousClock.now < deadline
    let overhead = try await loaded.value - idle
    print("Serial replies:", calls, "extra p95:", overhead)
    guard overhead < .milliseconds(5) else { throw CocoaError(.executableLoad) }
  }

  private static let stalledSource = """
  set n to 0
  repeat 300000000 times
    set n to n + 1
  end repeat
  return n
  """

  static func verifyStall(_ dispatcher: ScriptCommandDispatcher) async throws {
    let start = ContinuousClock.now
    async let latency = sample("Stalled helper", for: .seconds(5))
    do {
      _ = try await dispatcher.executeReviewedAppleScript(id: "stall") { stalledSource }
      throw CocoaError(.executableLoad)
    } catch AppleScript.XPC.Failure.unconfirmed {
      let elapsed = start.duration(to: .now)
      guard elapsed >= .milliseconds(4900), elapsed < .seconds(7), try await latency < .milliseconds(5)
      else { throw CocoaError(.executableLoad) }

      print("Executor outcome unconfirmed after", elapsed)
    }
    try await verifyFreshRequest(dispatcher)
  }

  static func verifyCancellation(_ dispatcher: ScriptCommandDispatcher) async throws {
    var authorizations = 0
    var tails = 0
    let cancelled = Task {
      try await dispatcher.executeReviewedAppleScript(id: "pre-cancelled") {
        authorizations += 1
        return "return 1"
      }
    }
    cancelled.cancel()
    do {
      _ = try await cancelled.value
      throw CocoaError(.executableLoad)
    } catch is CancellationError {
      guard authorizations == 0 else { throw CocoaError(.executableLoad) }

      print("Pre-cancelled: zero authorizations")
    }
    let task = Task {
      _ = try await dispatcher.executeReviewedAppleScript(id: "cancel") {
        authorizations += 1
        return stalledSource
      }
      tails += 1
    }
    try await Task.sleep(for: .milliseconds(250))
    do {
      _ = try await dispatcher.executeReviewedAppleScript(id: "overlap") { "return 13" }
      throw CocoaError(.executableLoad)
    } catch AppleScript.XPC.Failure.busy {}
    let start = ContinuousClock.now
    task.cancel()
    do {
      try await task.value
      throw CocoaError(.executableLoad)
    } catch is CancellationError {
      let elapsed = start.duration(to: .now)
      guard elapsed < .seconds(1), authorizations == 1, tails == 0 else { throw CocoaError(.executableLoad) }

      print("Overlap rejected; cancellation:", elapsed, "authorizations:", authorizations, "tails:", tails)
    }
    try await verifyFreshRequest(dispatcher)
  }

  private static func verifyFreshRequest(_ dispatcher: ScriptCommandDispatcher) async throws {
    let output = try await measure("Fresh executor request") {
      try await dispatcher.executeReviewedAppleScript(id: "fresh") { "return 73" }
    }
    guard output == "73" else { throw CocoaError(.executableLoad) }
  }

  private nonisolated static func sample(_ label: String, for duration: Duration) async throws -> Duration {
    let deadline = ContinuousClock.now + duration
    var delays: [Duration] = []
    repeat {
      let start = ContinuousClock.now
      let delivered = try await callback()
      delays.append(start.duration(to: delivered))
      try await Task.sleep(for: .milliseconds(5))
    } while ContinuousClock.now < deadline
    delays.sort()
    guard delays.count >= 100, let maximum = delays.last, maximum < .milliseconds(50)
    else { throw CocoaError(.executableLoad) }

    let p95 = delays[(delays.count - 1) * 95 / 100]
    print(label, "edges:", delays.count * 2, "p50:", delays[delays.count / 2], "p95:", p95, "max:", maximum)
    return p95
  }
}
