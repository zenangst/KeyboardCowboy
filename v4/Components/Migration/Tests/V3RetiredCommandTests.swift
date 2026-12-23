import Migration
import Testing

@Test(arguments: [
  #"{"bundledCommand":{"kind":{"tidy":{}}}}"#,
  #"{"bundledCommand":{"kind":{"appFocus":{},"workspace":{}}}}"#,
  #"{"bundledCommand":{"kind":{"workspace":{}}},"keyboardCommand":{}}"#,
  #"{"bundledCommand":{"kind":{"unknown":{}}}}"#,
  "not JSON",
])
func `unknown or ambiguous commands are not classified as retired`(_ source: String) {
  #expect(V3RetiredCommand(source: source) == nil)
}

@Test func `a retired workspace reserves its root even when toggle details are incomplete`() {
  let full = #"{"bundledCommand":{"kind":{"workspace":{"command":{"appToggleModifiers":["@","r@"]}}}}}"#
  let incomplete = #"{"bundledCommand":{"kind":{"workspace":null,"future":{}}}}"#
  let unrelated = #"{"bundledCommand":{"kind":{"appFocus":{}}}}"#
  #expect(V3RetiredCommand.reservedToggleModifiers(in: full) == ["@", "r@"])
  #expect(V3RetiredCommand.reservedToggleModifiers(in: incomplete) == [])
  #expect(V3RetiredCommand(source: incomplete) == nil)
  #expect(V3RetiredCommand.reservedToggleModifiers(in: unrelated) == nil)
}
