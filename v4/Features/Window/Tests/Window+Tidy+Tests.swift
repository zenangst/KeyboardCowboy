import Testing
import WindowFeature

@Test func `tidy is available through window feature`() {
  let rule = Window.Tidy.Rule(bundleIdentifier: "com.example.app", tiling: .left)
  let request = Window.Tidy.Request(id: "tidy", rules: [rule])
  #expect(request.rules.first?.tiling == Window.Tiling.Action.left)
}
