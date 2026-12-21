import AppKit
import Carbon
@testable import Configuration
import Foundation
import KeyCodeSystem
@testable import MachPortSystem
@testable import ServiceApp
import Testing

@MainActor
struct OriginalRebindingTests {
  let bundle = "org.example.Source"
  let sourceFlags = CGEventFlags([.maskNonCoalesced, .maskSecondaryFn])
  let targetFlags = CGEventFlags(rawValue: 0x0010_0108)

  /// The same event instance crosses both stages. A forwarded replacement must never reach the ordinary workflow queue.
  @MainActor
  struct Input {
    var rebind = KeyboardActivation.OriginalRebinding()
    let router = MachPortSystem.EventRouter(syntheticSignature: KeyboardActivation.syntheticSignature)
    var ordinaryDowns = 0
    var repeats: [CGEvent] = []
    var notifications: [String] = []
    var modifier = SystemFunctionInput()

    mutating func edge(
      _ type: CGEventType,
      physical: UInt16,
      flags: CGEventFlags,
      bundle: String?,
      repeatKey: Bool = false,
      secure: Bool = false,
      mayBegin: Bool = true,
      pid: Int64 = 0,
      transform: (CGEvent) -> Void = { _ in },
    ) throws -> CGEvent? {
      let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: physical, keyDown: type == .keyDown))
      event.flags = flags
      event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
      event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
      let result = router.route(event, type: type) { input in
        KeyboardActivation.route(input, remap: { raw in
          transform(raw.event)
          guard modifier.rule != nil else { return true }

          do { return try modifier.route(raw, eligible: true, emit: { _, _, _, _ in
          }) ?? true } catch { Issue.record(error); return false }
        }, afterRemap: { input in
          switch rebind.receive(input, bundle: bundle, secure: secure, mayBegin: mayBegin) {
          case let .dispatchRepeat(down):
            #expect(down !== event && down.type == .keyDown && down.getIntegerValueField(.keyboardEventAutorepeat) == 1)
            #expect(down.getIntegerValueField(.eventSourceUserData) == KeyboardActivation.syntheticSignature)
            repeats.append(down)
            return false
          case let .forward(notification):
            if let notification { notifications.append(notification.id) }
            if modifier.rule != nil, input.type == .keyDown {
              do { return try modifier.finishMatch(input, forwards: true, emit: { _, _, _, _ in
              }) } catch { Issue.record(error); return false }
            }
            return true
          case .suppress: return false
          case .unhandled: return nil
          }
        }, match: { _ in ordinaryDowns += 1 }) ? .passThrough : .suppress
      }
      #expect(result == nil || result === event)
      return result
    }
  }
}
