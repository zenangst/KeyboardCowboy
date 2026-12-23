import Foundation
import Migration
import Testing

@Test func `single trigger decoding distinguishes inspection from ownership`() throws {
  struct Key: Decodable { let key: String }
  func decode(_ purpose: V3KeyboardTrigger, _ source: String) throws -> Key? {
    try purpose.singleShortcut(from: Data(source.utf8))
  }
  let valid = #"{"keyboardShortcuts":{"shortcuts":[{"key":"a","id":"saved"}],"allowRepeat":true}}"#
  #expect(try decode(.inactiveModeFallback, valid)?.key == "a")
  for flag in ["1", "0", "null", #""true""#] {
    let source = valid.replacingOccurrences(of: "true", with: flag)
    #expect(try decode(.layoutInspection, source)?.key == "a")
    #expect(try decode(.inactiveModeFallback, source) == nil)
  }
  for purpose in [V3KeyboardTrigger.layoutInspection, .inactiveModeFallback] {
    #expect(try decode(purpose, #"{"keyboardShortcuts":{"shortcuts":[]}}"#) == nil)
    #expect(try decode(purpose, #"{"keyboardShortcuts":{"shortcuts":[{},{}]}}"#) == nil)
    #expect(throws: DecodingError.self) { try decode(purpose, #"{"keyboardShortcuts":{"shortcuts":[{}]}}"#) }
  }
}
