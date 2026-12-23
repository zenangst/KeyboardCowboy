import Foundation
import Migration
import Testing

private func panel(_ kind: String, extra: String = "") throws -> V3KeyboardPanel? {
  try V3KeyboardPanel.convert(Data(#"""
  {"builtInCommand":{"kind":{\#(kind)},"meta":{"id":"row","name":"Panel","enabled":true\#(extra)}}}
  """#.utf8))
}

@Test(arguments: ["record", "remove"])
func `panel migration retains separate macro identity`(_ operation: String) throws {
  let kind = #""macro":{"action":{"id":"slot","kind":{"\#(operation)":{}}}}"#
  let saved = try #require(try panel(kind))
  guard case let .macro(action) = saved.kind else { Issue.record("Expected macro"); return }

  #expect(saved.meta.id == "row" && action.id == "slot")
  #expect(action.kind == (operation == "record" ? .record : .remove))
  #expect(try panel(kind.replacingOccurrences(of: "slot", with: "")) == nil)
  #expect(try panel(kind, extra: #","delay":1"#) == nil)
}

@Test func `switcher accepts no options and command line is never a keyboard panel`() throws {
  let saved = try #require(try panel(#""windowSwitcher":{}"#))
  guard case .windowSwitcher = saved.kind else { Issue.record("Expected switcher"); return }

  #expect(try panel(#""windowSwitcher":{"future":true}"#) == nil)
  #expect(try panel(#""commandLine":{"action":{"argument":{"contents":"inert"}}}"#) == nil)
}
