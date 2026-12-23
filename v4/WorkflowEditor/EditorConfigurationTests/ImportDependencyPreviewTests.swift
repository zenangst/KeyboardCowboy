import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

@MainActor
@Test func `preview separates incomplete workflows and identifies disabled retired steps`() async throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let source = Data(#"""
  [{"id":"config","name":"Fixture","groups":[{"id":"group","name":"Group","workflows":[
    {"id":"partial","name":"Mixed","commands":[
      {"windowTilingCommand":{"kind":"fill","meta":{"id":"fill","name":"Fill","enabled":true}}},
      {"bundledCommand":{"kind":{"appFocus":{}},"meta":{"id":"retired","name":"Old","enabled":false}}}
    ]},
    {"id":"complete","name":"Native","commands":[
      {"windowTilingCommand":{"kind":"fill","meta":{"id":"other","name":"Fill","enabled":true}}}
    ]}
  ]}]}]
  """#.utf8)
  try source.write(to: url, options: .withoutOverwriting)
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let preview = try SidebarSplit.ImportLegacyConfiguration.Preview(draft, native: nil)
  #expect(preview.incompleteWorkflowCount == 1)
  #expect(preview.runnableWorkflows.map(\.id) == ["complete"])
  #expect(preview.issues.contains { $0.location.hasSuffix("› partial") })
  #expect(preview.issues.contains { $0.location.hasSuffix("› retired") && $0.reason.contains("App Focus") })
  #expect(try Data(contentsOf: url) == source)
}

@MainActor
@Test func `preview preserves each ambiguous source without offering review`() async throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let commands = ["9007199254740993", "1.2300"].map { number in
    #"{"future":{"meta":{"id":"same","name":"Café","enabled":false}, "value":\#(number)}}"#
  }
  let source = #"""
  [{"id":"c","name":"C","groups":[{"id":"g","name":"G","workflows":[
    {"id":"w","name":"W","commands":[\#(commands.joined(separator: ","))]}
  ]}]}]
  """#
  try Data(source.utf8).write(to: url, options: .withoutOverwriting)
  let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
  let preview = try SidebarSplit.ImportLegacyConfiguration.Preview(draft, native: nil)
  let reviews = preview.commandReviews
  #expect(reviews.map { Data($0.source.utf8) } == commands.map { Data($0.utf8) })
  #expect(Set(reviews.map(\.id)).count == 2)
  #expect(Set(reviews.map(\.workflowOccurrence)).count == 1)
  #expect(reviews.allSatisfy { !$0.isReviewable && !$0.accepted && $0.status == nil && $0.evidence.isEmpty })
}
