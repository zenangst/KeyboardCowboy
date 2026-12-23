import Migration
import Testing

@Test func `Menu migration keeps exact fallback title bytes and rejects unrepresented options`() throws {
  let fallback = "Cafe\u{301}"
  var fields: [String: Any] = [
    "tokens": [["menuItems": ["name": "Coffee", "fallbackName": fallback]]],
    "meta": ["id": "item", "name": "Choose", "enabled": false, "delay": 12],
  ]
  let menu = try #require(try V3MenuBarCommand.convert(fields))
  guard case let .menuItems(primary, alternate) = menu.tokens.first else {
    Issue.record("Expected a fallback token")
    return
  }

  #expect(primary == "Coffee" && alternate.utf8.elementsEqual(fallback.utf8))
  #expect(menu.meta.id == "item" && !menu.meta.isEnabled && menu.meta.delay == 12)
  fields["tokens"] = [["menuItem": ["name": "Coffee", "future": true]]]
  #expect(try V3MenuBarCommand.convert(fields) == nil)
}
