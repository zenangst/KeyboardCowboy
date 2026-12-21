import Configuration
import Foundation
import Testing

@Test @MainActor func `observation publishes new snapshots and recovers without republishing unchanged bytes`(
) async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  let file = directory.appendingPathComponent("workflows.json")
  let first = initialSnapshot
  try first.write(to: file)
  var updates: [ConfigurationReader.Update] = []
  let watch = Task {
    await ConfigurationReader.observe(from: file) { updates.append($0) }
  }
  defer { watch.cancel() }

  func waitForUpdates(_ count: Int) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(3)
    while updates.count < count, clock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(updates.count == count)
  }

  try await waitForUpdates(1)
  guard try checkInitialSnapshot(updates[0]) else { return }

  try first.write(to: file, options: .atomic)
  try await Task.sleep(for: .milliseconds(300))
  #expect(updates.count == 1)

  try Data("{".utf8).write(to: file, options: .atomic)
  try await waitForUpdates(2)
  guard case .failure(.invalidDocument) = updates[1] else {
    Issue.record("Invalid JSON should leave the previous snapshot current")
    return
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

private let initialSnapshot = Data("""
[{"id":"config","name":"Config","groups":[{"id":"group","name":"Group","workflows":[
  {"id":"first","name":"First","commands":[{"futureCommand":{"meta":{"id":"unsupported"}}}]},
  {"id":"second","name":"Second","commands":[null]}
]}]}]
""".utf8)

private func checkInitialSnapshot(_ update: ConfigurationReader.Update) throws -> Bool {
  guard case let .snapshot(document) = update else {
    Issue.record("Expected the initial snapshot")
    return false
  }

  let workflows = try #require(document.configurations.first?.groups.first?.workflows)
  #expect(workflows.map(\.id) == ["first", "second"])
  #expect(workflows.first?.commands.first?.id == "unsupported")
  guard case .unsupported? = workflows.first?.commands.first?.content,
        case .invalid? = workflows.last?.commands.first?.content
  else {
    Issue.record("Expected both unsupported and invalid commands")
    return false
  }

  return true
}

@Test func `configuration override is explicit and preserves spaces`() throws {
  #expect(try ConfigurationReader.overrideURL(in: []) == nil)
  let path = "/tmp/Test Workflows.json"
  #expect(try ConfigurationReader.overrideURL(in: ["--configuration", path])?.path == path)
  #expect(throws: ConfigurationReader.MissingOverridePath.self) {
    try ConfigurationReader.overrideURL(in: ["--configuration", "--other"])
  }
}

@Test func `shared location prepares only its default directory`() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let location = try ConfigurationLocation.resolve(in: [], homeDirectory: root)
  let legacy = root.appendingPathComponent(".config/keyboardcowboy/config.json")
  try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
  let legacyBytes = Data("legacy configuration".utf8)
  try legacyBytes.write(to: legacy)
  #expect(location.isDefault)
  #expect(location.url.path == "\(root.path)/.config/keyboardcowboy/v4/workflows.json")
  try location.prepareForObservation()
  #expect(FileManager.default.fileExists(atPath: location.url.deletingLastPathComponent().path))
  #expect(!FileManager.default.fileExists(atPath: location.url.path))
  #expect(try Data(contentsOf: legacy) == legacyBytes)

  let explicit = root.appendingPathComponent("Other Folder/Test Workflows.json")
  let override = try ConfigurationLocation.resolve(
    in: ["--configuration", explicit.path], homeDirectory: root,
  )
  #expect(!override.isDefault)
  #expect(override.url.path == explicit.path)
  try override.prepareForObservation()
  #expect(!FileManager.default.fileExists(atPath: explicit.deletingLastPathComponent().path))
}
