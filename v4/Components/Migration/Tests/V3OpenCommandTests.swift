import Migration
import Testing

@Test func `Open preserves exact destination bytes and rejects unrepresented target options`() throws {
  let path = "https://example.invalid/Cafe\u{301}/%2F?q=$result"
  var fields: [String: Any] = [
    "path": path, "reuseBrowserTab": false,
    "meta": ["id": "open", "name": "Open", "enabled": false],
  ]
  let command = try #require(try V3OpenCommand.convert(fields))
  #expect(command.path.utf8.elementsEqual(path.utf8))
  #expect(command.reuseBrowserTab == false && !command.meta.isEnabled)
  fields["application"] = [
    "bundleIdentifier": "com.example.App", "bundleName": "App", "displayName": "App", "path": "/App.app",
    "future": "unknown",
  ]
  #expect(try V3OpenCommand.convert(fields) == nil)
}
