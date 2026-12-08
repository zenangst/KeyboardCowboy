import Commands
import Testing
@testable import WorkflowEditor

private typealias Draft = WindowManagementFields.Draft
private typealias Kind = Command.WindowManagement.Kind

@Test(arguments: [
  Kind.center,
  .moveToNextDisplay(mode: .center),
  .moveToNextDisplay(mode: .relative),
  .move(by: Int.max, direction: .bottomLeading, padding: 8, constrainedToScreen: false),
  .increaseSize(by: 16, direction: .topLeading, padding: 12, constrainedToScreen: true),
  .decreaseSize(by: 9, direction: .topTrailing, constrainedToScreen: true),
  .anchor(position: .bottom, padding: 0),
  .fullscreen(padding: 12),
])
private func `window management draft preserves saved values`(kind: Kind) {
  #expect(Draft(kind).kind == kind)
}

@Test(arguments: ["", "-1", "4.5", "not a number", "\(Int.max)0"])
private func `window management draft rejects invalid active inputs`(value: String) {
  var draft = Draft(.move(by: 12, direction: .trailing, padding: 0, constrainedToScreen: false))
  draft.distance = value
  #expect(draft.kind == nil)
  draft.distance = "0"
  draft.padding = value
  #expect(draft.kind == nil)
  draft.action = .shrink
  #expect(draft.kind == .decreaseSize(by: 0, direction: .trailing, constrainedToScreen: false))
}
