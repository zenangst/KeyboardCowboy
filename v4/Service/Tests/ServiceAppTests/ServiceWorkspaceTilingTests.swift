import CoreGraphics
@testable import ServiceApp
import Testing

@Test @MainActor func workspaceLayoutUsesLegacyCountsAndDynamicSide() {
  let display = CGRect(x: 0, y: 0, width: 1000, height: 800)
  let left = CGRect(x: 8, y: 8, width: 488, height: 784)
  let untiled = CGRect(x: 120, y: 140, width: 410, height: 300)
  #expect(ServiceWindowCommands.workspaceLayout(
    .arrangeQuarters, count: 1, frame: untiled, visible: display, preferredMargin: 0,
  ) == .fill)
  #expect(ServiceWindowCommands.workspaceLayout(
    .arrangeQuarters, count: 2, frame: untiled, visible: display, preferredMargin: 0,
  ) == .arrangeLeftRight)
  #expect(ServiceWindowCommands.workspaceLayout(
    .arrangeDynamicQuarters, count: 3, frame: left, visible: display, preferredMargin: 0,
  ) == .arrangeLeftQuarters)
  #expect(ServiceWindowCommands.workspaceLayout(
    .arrangeDynamicQuarters, count: 2, frame: untiled, visible: display, preferredMargin: 8,
  ) == .arrangeRightLeft)
}
