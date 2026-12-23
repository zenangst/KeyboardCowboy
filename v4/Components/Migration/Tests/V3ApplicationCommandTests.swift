import Commands
import Migration
import Testing

@Test(arguments: ["open", "close", "hide", "unhide", "peek"])
func `application conversion preserves identity and rejects unmodeled settings`(_ action: String) throws {
  var fields: [String: Any] = [
    "action": action,
    "application": ["bundleIdentifier": "org.example.App", "bundleName": "App", "path": "/Saved/App.app"],
    "meta": ["id": "app", "name": "Action", "enabled": false],
  ]
  let command = try #require(try V3ApplicationCommand.convert(fields))
  #expect(command.action.rawValue == action && !command.meta.isEnabled)
  #expect(command.application.bundleIdentifier == "org.example.App" && command.application.path == "/Saved/App.app")
  fields["modifiers"] = ["background", "background"]
  #expect(try V3ApplicationCommand.convert(fields) == nil)
  fields["modifiers"] = ["onlyIfNotRunning", "background"]
  fields["future"] = true
  #expect(try V3ApplicationCommand.convert(fields) == nil)
}
