import Commands
import Foundation
import Migration
import Testing

@Test(arguments: Command.WindowFocus.Kind.allCases)
func `focus preserves the exact persisted selector`(_ kind: Command.WindowFocus.Kind) throws {
  let command = Command.WindowFocus(kind: kind, meta: .init(id: "focus", name: "Focus"))
  #expect(try V3WindowCommand.focus(fields(command)) == command)
}

@Test(arguments: Command.WindowTiling.Kind.allCases)
func `tiling preserves the exact persisted arrangement`(_ kind: Command.WindowTiling.Kind) throws {
  let command = Command.WindowTiling(kind: kind, meta: .init(delay: 12, id: "tile", name: "Tile"))
  #expect(try V3WindowCommand.tiling(fields(command)) == command)
}

@Test(arguments: [
  Command.WindowManagement.Kind.center, .fullscreen(padding: 10), .anchor(position: .bottomTrailing, padding: 3),
  .move(by: 2, direction: .leading, padding: 12, constrainedToScreen: false),
  .increaseSize(by: 7, direction: .top, padding: 4, constrainedToScreen: true),
  .decreaseSize(by: 12, direction: .bottom, constrainedToScreen: false),
  .moveToNextDisplay(mode: .center), .moveToNextDisplay(mode: .relative),
])
func `window operations retain every geometry setting`(_ kind: Command.WindowManagement.Kind) throws {
  let command = Command.WindowManagement(kind: kind, meta: .init(id: "geometry", name: "Geometry"))
  var payload = try fields(command)
  payload["animationDuration"] = 0
  #expect(try V3WindowCommand.management(payload) == command)
  payload["future"] = true
  #expect(try V3WindowCommand.management(payload) == nil)
}

private func fields(_ command: some Encodable) throws -> [String: Any] {
  let bytes = try JSONEncoder().encode(command)
  return try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
}

@Test(arguments: ["0", "0.0", "-0", "false", "true", "null", "\"0\"", "-1", "0.001"])
func `only numeric zero is an instantaneous legacy window move`(_ value: String) throws {
  let source = """
  {"animationDuration":\(value),"kind":{"move":{"by":8,"direction":"top","constrainedToScreen":true}},
  "meta":{"id":"move","name":"Move","enabled":false}}
  """
  let fields = try #require(try JSONSerialization.jsonObject(with: Data(source.utf8)) as? [String: Any])
  let command = try V3WindowCommand.management(fields)
  if ["0", "0.0", "-0"].contains(value) {
    #expect(command?.kind == .move(by: 8, direction: .top, padding: 0, constrainedToScreen: true))
    #expect(command?.meta.isEnabled == false)
  } else {
    #expect(command == nil)
  }
}
