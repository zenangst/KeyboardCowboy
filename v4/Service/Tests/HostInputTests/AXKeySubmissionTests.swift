import CoreGraphics
import Foundation
@testable import HostInput
import MachPortSystem
import Testing

@MainActor
@Test(arguments: ["same recipient", "changed recipient", "reused PID"])
func `AX pinned key pair rechecks the recipient before system wide submission`(_ scenario: String) throws {
  let original = HostInput.KeyboardProcess(pid: 3, launchDate: .distantPast)
  var frontmost = original
  var edges: [CGEventType] = []
  func submit() throws {
    try HostInput.submitKeyboardPair(
      0, [], delivery: .systemWide, original: original,
      using: .init(eventSource: nil, syntheticSignature: 42), requireOriginalFocus: true,
      canPost: {
        if scenario == "changed recipient" { frontmost = .init(pid: 4, launchDate: .distantPast) }
        if scenario == "reused PID" { frontmost = .init(pid: 3, launchDate: .distantFuture) }
        return true
      },
      frontmost: { frontmost }, post: { event, _ in edges.append(event.type) },
    )
  }
  if scenario == "same recipient" {
    try submit()
    #expect(edges == [.keyDown, .keyUp])
  } else {
    #expect(throws: HostInput.SequenceFailure.focusChanged) { try submit() }
    #expect(edges.isEmpty)
  }
}

@MainActor
@Test(arguments: [HostInput.KeystrokeDelivery.systemWide, .originalApp], [false, true])
func `a submitted key down keeps its paired release through cancellation and focus changes`(
  delivery: HostInput.KeystrokeDelivery, afterDown: Bool,
) async throws {
  let original = HostInput.KeyboardProcess(pid: 3, launchDate: .distantPast)
  var frontmost = original
  var edges: [CGEventType] = []
  var destinations: [HostInput.KeyboardDestination] = []
  let result = await Task { @MainActor in
    Result {
      try HostInput.submitKeyboardPair(
        0, [], delivery: delivery, original: original,
        using: .init(eventSource: nil, syntheticSignature: 42), requireOriginalFocus: true,
        canPost: {
          if !afterDown { withUnsafeCurrentTask { $0?.cancel() } }
          return true
        },
        frontmost: { frontmost },
        post: { event, destination in
          edges.append(event.type)
          destinations.append(destination)
          if afterDown, event.type == .keyDown {
            frontmost = .init(pid: 4, launchDate: .distantFuture)
            withUnsafeCurrentTask { $0?.cancel() }
          }
        },
      )
    }
  }.value
  if afterDown {
    try result.get()
    #expect(edges == [.keyDown, .keyUp])
    let destination: HostInput.KeyboardDestination = delivery == .systemWide ? .systemWide : .process(original.pid)
    #expect(destinations == [destination, destination])
  } else {
    #expect(throws: CancellationError.self) { try result.get() }
    #expect(edges.isEmpty)
  }
}
