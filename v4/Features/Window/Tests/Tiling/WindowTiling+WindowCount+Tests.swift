import Testing
import WindowFeature

private struct Fallback {
  let action: WindowTiling.Action
  let two: WindowTiling.Action
  let three: WindowTiling.Action
}

private let fallbackCases: [Fallback] = [
  .init(action: .arrangeLeftRight, two: .arrangeLeftRight, three: .arrangeLeftRight),
  .init(action: .arrangeRightLeft, two: .arrangeRightLeft, three: .arrangeRightLeft),
  .init(action: .arrangeTopBottom, two: .arrangeTopBottom, three: .arrangeTopBottom),
  .init(action: .arrangeBottomTop, two: .arrangeBottomTop, three: .arrangeBottomTop),
  .init(action: .arrangeLeftQuarters, two: .arrangeLeftRight, three: .arrangeLeftQuarters),
  .init(action: .arrangeRightQuarters, two: .arrangeRightLeft, three: .arrangeRightQuarters),
  .init(action: .arrangeTopQuarters, two: .arrangeTopBottom, three: .arrangeTopQuarters),
  .init(action: .arrangeBottomQuarters, two: .arrangeBottomTop, three: .arrangeBottomQuarters),
  .init(action: .arrangeQuarters, two: .arrangeLeftRight, three: .arrangeLeftQuarters),
]

@Test(arguments: fallbackCases)
private func `fixed arrangement fallbacks`(_ fixture: Fallback) {
  let action = fixture.action
  let expected: [WindowTiling.Action?] = [nil, .fill, fixture.two, fixture.three, action, action]
  for (count, result) in expected.enumerated() {
    #expect(WindowTiling.resolvedAction(action, eligibleWindowCount: count) == result)
  }
}

@Test func `dynamic arrangement uses the supplied side`() {
  let expected: [(WindowTiling.Action?, WindowTiling.Action?)] = [
    (nil, nil), (.fill, .fill), (.arrangeLeftRight, .arrangeRightLeft),
    (.arrangeLeftQuarters, .arrangeRightQuarters), (.arrangeLeftQuarters, .arrangeRightQuarters),
    (.arrangeLeftQuarters, .arrangeRightQuarters),
  ]
  for (count, (left, right)) in expected.enumerated() {
    #expect(WindowTiling
      .resolvedAction(.arrangeDynamicQuarters, eligibleWindowCount: count, dynamicSide: .left) == left)
    #expect(WindowTiling
      .resolvedAction(.arrangeDynamicQuarters, eligibleWindowCount: count, dynamicSide: .right) == right)
    #expect(WindowTiling
      .resolvedAction(.arrangeDynamicQuarters, eligibleWindowCount: count) == (count == 1 ? .fill : nil))
  }
}

@Test func `count resolution leaves single window actions unchanged and skips unavailable layouts`() async throws {
  #expect(WindowTiling.resolvedAction(.left, eligibleWindowCount: 1) == .left)
  #expect(WindowTiling.resolvedAction(.previousSize, eligibleWindowCount: 5) == .previousSize)
  #expect(WindowTiling.resolvedAction(.left, eligibleWindowCount: -1) == nil)
  let accepted = try await WindowTiling.execute(.arrangeQuarters, in: 123, eligibleWindowCount: 0)
  #expect(!accepted)
}
