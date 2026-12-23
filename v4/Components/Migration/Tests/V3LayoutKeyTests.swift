import Foundation
import Migration
import Testing

@Test(arguments: [false, true])
func `layout projection requires one exact label and preserves nested identities`(_ playback: Bool) throws {
  let path: V3LayoutKey = playback ? .playback : .trigger
  let chord = #"{"id":"e\u0301 ","key":"o\u0308","modifiers":["r@","^"]}"#
  func archive(_ keys: String) -> Data {
    let source = playback
      ? #"{"keyboardCommand":{"kind":{"key":{"command":{"keyboardShortcuts":[\#(keys)]}}}}}"#
      : #"{"keyboardShortcuts":{"shortcuts":[\#(keys)]}}"#
    return Data(source.utf8)
  }
  let data = archive(chord)
  #expect(path.replacing("ö", with: ";", in: data) == nil)
  #expect(path.replacing("o\u{308}", with: ";", in: archive(chord + "," + chord)) == nil)
  let projected = try #require(path.replacing("o\u{308}", with: ";", in: data))
  let expected = archive(chord.replacingOccurrences(of: #"o\u0308"#, with: ";"))
  func sorted(_ data: Data) throws -> Data {
    try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: data), options: .sortedKeys)
  }
  #expect(try sorted(Data(projected.utf8)) == sorted(expected))
}
