import CoreGraphics
@testable import ServiceApp
import Testing

@MainActor
@Test func `dynamic quarters recognizes native tiles with and without margins`() {
  let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
  let topLeftWithMargins = CGRect(x: 8, y: 8, width: 1268, height: 708)
  let topRightWithoutMargins = CGRect(x: 1280, y: 0, width: 1280, height: 720)
  let untiled = CGRect(x: 100, y: 150, width: 400, height: 300)
  #expect(ServiceWindowCommands.nativeTilingMargin(for: topLeftWithMargins, in: display, preferred: 1) == 8)
  #expect(ServiceWindowCommands.nativeTilingMargin(for: topRightWithoutMargins, in: display, preferred: 8) == 0)
  #expect(ServiceWindowCommands.nativeTilingMargin(for: untiled, in: display, preferred: 8) == nil)
}
