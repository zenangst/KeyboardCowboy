import Foundation
import Migration
import Testing

@Test func `archived scopes distinguish aliases and preserve ordered bundles and opaque identities`() throws {
  let bytes = Data(#"{"id":17,"bundleIdentifiers":["example.z","example.a"]}"#.utf8)
  let original = try #require(V3GroupScope(bytes))
  #expect(original.list == .bundleIdentifiers && original.id == nil)
  #expect(original.bundles == ["example.z", "example.a"])
  let edit = try V3GroupScope.encode(original.bundles, excluding: true, preserving: bytes)
  let expected = #"{"disallowedBundleIdentifiers":["example.z","example.a"],"id":17}"#
  #expect(edit.elementsEqual(expected.utf8))
  #expect(V3GroupScope(edit)?.list == .disallowedBundleIdentifiers)
  for source in [
    #"{"allowedBundleIdentifiers":["example.a"],"bundleIdentifiers":["example.b"]}"#,
    #"{"allowedBundleIdentifiers":[],"disallowedBundleIdentifiers":[]}"#,
    #"{"allowedBundleIdentifiers":["example.a"],"future":false}"#,
    #"{"allowedBundleIdentifiers":[null]}"#,
  ] {
    #expect(V3GroupScope(Data(source.utf8)) == nil)
  }
}

@Test func `archived modes retain order exact names and Boolean flags`() throws {
  let input = #"""
  [{"id":"b","name":"Cafe\u0301","isEnabled":false},{"id":"a","name":"Caf\u00e9","isEnabled":true}]
  """#
  let modes = try V3UserMode.decode(Data(input.utf8))
  #expect(modes.map(\.id) == ["b", "a"] && modes.map(\.isEnabled) == [false, true])
  #expect(modes[0].name.utf8.elementsEqual("Cafe\u{301}".utf8))
  #expect(modes[1].name.utf8.elementsEqual("Café".utf8))
  let numeric = input.replacingOccurrences(of: "false", with: "0")
  #expect(throws: DecodingError.self) { try V3UserMode.decode(Data(numeric.utf8)) }
}
