@testable import MouseFeature
import Testing

@Test(arguments: [false, true])
func `later group replaces earlier match but first selected item wins within group`(collection: Bool) throws {
  var reads: [Int] = []
  let tree = collection ? [0: [1, 2, 3], 1: [10, 11], 2: [20, 21], 3: [30]]
    : [1: [10, 11], 2: [20, 21], 3: [30]]
  let result = try Mouse.selectedItem(
    in: collection ? [0] : [1, 2, 3], collection: collection,
    children: { tree[$0] ?? [] }, state: (focused: { _ in false }, selected: {
      reads.append($0)
      return $0 != 30
    }), checkpoint: {},
  )
  #expect(result == 20)
  #expect(reads == [10, 20, 30])
}

@Test func `focused list leaf stops the search after an earlier selection`() throws {
  enum Failure: Error { case missingChildren }
  let result = try Mouse.selectedItem(
    in: [1, 2, 3], collection: false, children: {
      if $0 == 3 { Issue.record("Unexpected read after focused leaf") }
      if $0 == 2 { throw Failure.missingChildren }
      return [10]
    }, state: (focused: { $0 == 2 }, selected: { $0 == 10 }), checkpoint: {},
  )
  #expect(result == 2)
}

@Test func `collection does not treat focused leaves as selected`() throws {
  let result = try Mouse.selectedItem(
    in: [1], collection: true, children: { _ in [] }, state: (focused: { _ in
      Issue.record("Unexpected focus read")
      return true
    }, selected: { _ in false }), checkpoint: {},
  )
  #expect(result == nil)
}

@Test func `nested cancellation does not trigger focused leaf fallback`() {
  #expect(throws: CancellationError.self) {
    try Mouse.selectedItem(
      in: [1], collection: false, children: { _ in throw CancellationError() },
      state: (focused: { _ in Issue.record("Unexpected focus read"); return true },
              selected: { _ in false }), checkpoint: {},
    )
  }
}
