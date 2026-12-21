import Commands
import Foundation
import Testing

private struct WindowFocusEnvelope: Codable {
  let windowFocusCommand: Command.WindowFocus
}

@Test(arguments: [
  "moveFocusToNextWindowOnLeft", "moveFocusToNextWindowOnRight",
  "moveFocusToNextWindowUpwards", "moveFocusToNextWindowDownwards",
  "moveFocusToNextWindowUpperLeftQuarter", "moveFocusToNextWindowUpperRightQuarter",
  "moveFocusToNextWindowLowerLeftQuarter", "moveFocusToNextWindowLowerRightQuarter",
  "moveFocusToNextWindowCenter", "moveFocusToNextWindowFront", "moveFocusToPreviousWindowFront",
  "moveFocusToNextWindow", "moveFocusToPreviousWindow",
  "moveFocusToNextWindowGlobal", "moveFocusToPreviousWindowGlobal",
  "cycleWindowStack", "moveFocusToPreviousWindowInStack",
])
func `window focus round trips persisted kind and metadata`(_ kind: String) throws {
  let fixture = Data("""
  {"windowFocusCommand":{"kind":"\(kind)","meta":{"id":"focus-id","name":"Focus","enabled":false,
    "delay":1.25,"notification":"capsule","variableName":"output"}}}
  """.utf8)
  let decoder = JSONDecoder()
  let envelope = try decoder.decode(WindowFocusEnvelope.self, from: fixture)
  let command = envelope.windowFocusCommand
  #expect(command.kind.rawValue == kind)
  #expect(command.meta == .init(
    delay: 1.25,
    id: "focus-id",
    name: "Focus",
    isEnabled: false,
    notification: .capsule,
    variableName: "output",
  ))
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  let expected = try JSONSerialization.data(
    withJSONObject: JSONSerialization.jsonObject(with: fixture),
    options: .sortedKeys,
  )
  #expect(try encoder.encode(envelope) == expected)
}

@Test func `copying window stack command preserves kind and assigns new ID`() {
  let command = Command.WindowFocus(
    kind: .moveFocusToNextWindowInStack,
    meta: .init(id: "original", name: "Cycle Window Stack"),
  )
  let copy = command.copy()
  #expect(copy.kind == .moveFocusToNextWindowInStack)
  #expect(copy.name == command.name)
  #expect(copy.id != command.id)
}

@Test func `current space cycle uses the legacy global kinds not the stage manager kinds`() {
  typealias Kind = Command.WindowFocus.Kind
  #expect(Kind.moveFocusToNextWindowGlobal.cycleAction == .nextInSpace)
  #expect(Kind.moveFocusToPreviousWindowGlobal.cycleAction == .previousInSpace)
  #expect(Kind.moveFocusToNextWindowInStack.cycleAction == .nextInStack)
  #expect(Kind.moveFocusToPreviousWindowInStack.cycleAction == .previousInStack)
  #expect(Kind.moveFocusToNextWindow.cycleAction == nil)
  #expect(Kind.moveFocusToPreviousWindow.cycleAction == nil)
}
