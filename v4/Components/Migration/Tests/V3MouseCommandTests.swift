import Commands
import Foundation
import Migration
import Testing

@Test(arguments: [
  Command.Mouse.Kind.click(.focused(.topLeading)),
  .rightClick(.focused(.bottomTrailing)),
  .doubleClick(.focused(.leading)),
])
func `Mouse conversion preserves focused action and rejects unrepresented options`(_ kind: Command.Mouse.Kind) throws {
  let command = Command.Mouse(
    kind: kind, meta: .init(delay: 15, id: "mouse", name: "Click", isEnabled: false, variableName: "result"),
  )
  let data = try JSONEncoder().encode(command)
  var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  #expect(try V3MouseCommand.convert(fields) == command)
  fields["future"] = true
  #expect(try V3MouseCommand.convert(fields) == nil)
}
