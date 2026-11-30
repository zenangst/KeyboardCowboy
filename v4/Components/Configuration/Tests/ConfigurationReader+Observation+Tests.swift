import Configuration
import Foundation
import Testing

@Test @MainActor func observationPublishesNewSnapshotsAndRecoversWithoutRepublishingUnchangedBytes() async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let file = directory.appendingPathComponent("workflows.json")
  let first = Data("""
    [{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[
      {"id":"first","name":"First","commands":[{"futureCommand":{"meta":{"id":"unsupported"}}}]},
      {"id":"second","name":"Second","commands":[null]}
    ]}]}]
    """.utf8)
  try first.write(to: file)
  var updates: [ConfigurationReader.Update] = []
  let watch = Task {
    await ConfigurationReader.observe(from: file) { updates.append($0) }
  }
  defer { watch.cancel() }

  func waitForUpdates(_ count: Int) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(3)
    while updates.count < count && clock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(updates.count == count)
  }

  try await waitForUpdates(1)
  guard case let .snapshot(document) = updates[0] else {
    Issue.record("Expected the initial snapshot")
    return
  }
  let workflows = try #require(document.configurations.first?.groups.first?.workflows)
  #expect(workflows.map(\.id) == ["first", "second"])
  #expect(workflows.first?.commands.first?.id == "unsupported")
  guard case .unsupported? = workflows.first?.commands.first?.content,
        case .invalid? = workflows.last?.commands.first?.content else {
    Issue.record("Expected both unsupported and invalid commands")
    return
  }

  try first.write(to: file, options: .atomic)
  try await Task.sleep(for: .milliseconds(300))
  #expect(updates.count == 1)

  try Data("{".utf8).write(to: file, options: .atomic)
  try await waitForUpdates(2)
  if case let .failure(message) = updates[1] {
    #expect(message.hasPrefix("Invalid workflow configuration:"))
  } else {
    Issue.record("Invalid JSON should leave the previous snapshot current")
  }

  try first.write(to: file, options: .atomic)
  try await waitForUpdates(3)
  if case .recovered = updates[2] {} else {
    Issue.record("Restoring identical bytes should report recovery without republishing")
  }

  try Data("[]".utf8).write(to: file, options: .atomic)
  try await waitForUpdates(4)
  if case let .snapshot(empty) = updates[3] {
    #expect(empty.configurations.isEmpty)
  } else {
    Issue.record("A valid empty document should replace the prior snapshot")
  }

  watch.cancel()
  await watch.value
  #expect(updates.count == 4)
}

@Test func configurationOverrideIsExplicitAndPreservesSpaces() throws {
  #expect(try ConfigurationReader.overrideURL(in: []) == nil)
  let path = "/tmp/Test Workflows.json"
  #expect(try ConfigurationReader.overrideURL(in: ["--configuration", path])?.path == path)
  #expect(throws: ConfigurationReader.MissingOverridePath.self) {
    try ConfigurationReader.overrideURL(in: ["--configuration", "--other"])
  }
}
