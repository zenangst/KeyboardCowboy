@testable import Configuration
import Foundation
import KeyCodeSystem
import Testing

@MainActor
struct NativePublicationTests {
  typealias Publication = ConfigurationWriter.NativePublication

  private let original = Data(#"""
  [{"id":"c","name":"Fixture","groups":[{"id":"g","name":"Group","workflows":[
    {"id":"blocked","name":"Mixed","trigger":{"keyboardShortcuts":{"shortcuts":[{"key":"p"}]}},
     "commands":[{"windowTilingCommand":{"kind":"fill","meta":{"id":"first","name":"Fill","enabled":true}}},
                 {"bundledCommand":{"kind":{"appFocus":{}},"meta":{"id":"old","name":"Private","enabled":false}}}]},
    {"id":"kept","name":"Before","commands":[
      {"windowTilingCommand":{"kind":"fill","meta":{"id":"step","name":"Fill","enabled":true}}}
    ]}
  ]}]}]

  """#.utf8)

  @Test(arguments: [false, true])
  func `publication pairs exact recovery with pending native bytes without overwriting`(fresh: Bool) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: home) }
    let url = home.appending(path: "input")
    let bundle = home.appending(path: "published")
    let restored = home.appending(path: "restored")
    try original.write(to: url)
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let plan: Publication
    if fresh {
      plan = try Publication(importing: draft, layout: layout)
    } else {
      var saved = try #require(draft.document.file)
      saved.configurations[0].groups[0].workflows[1].name = "Edited"
      saved.requiresActivationReview = false
      try (saved.encoded() + Data("\n  ".utf8)).write(to: url)
      plan = try await Publication(upgrading: url, layout: layout)
    }
    let source = try Data(contentsOf: url)
    try plan.publish(at: bundle)
    try checkPublication(plan, at: bundle, fresh: fresh)
    let snapshot = try ConfigurationReader.parse(plan.candidate)
    let edit = try await ConfigurationWriter.prepareEdit(in: snapshot) { file in
      file.configurations[0].groups[0].workflows[0].name = "New name"
    }
    let edited = try #require(ConfigurationReader.parse(edit.document.source).file)
    #expect(edited.schemaVersion == 2 && edited.requiresActivationReview)
    #expect(edited.configurations[0].groups[0].shortcutReservations?.map(\.id) == ["blocked"])
    #expect(throws: ConfigurationWriter.SaveError.importDestinationExists) { try plan.publish(at: bundle) }
    #expect(try Data(contentsOf: url) == source)
    try Data("damaged".utf8).write(to: bundle.appending(path: "workflows.json"))
    try Publication.restore(from: bundle, matching: plan.receipt, to: restored)
    #expect(try Data(contentsOf: restored) == source)
    #expect(throws: ConfigurationWriter.SaveError.importDestinationExists) {
      try Publication.restore(from: bundle, matching: plan.receipt, to: restored)
    }
    try checkTampering(plan, at: bundle)
  }

  private func checkPublication(_ plan: Publication, at bundle: URL, fresh: Bool) throws {
    let document = try ConfigurationReader.load(from: bundle.appending(path: "workflows.json"))
    let file = try #require(document.file)
    #expect(document.source == plan.candidate && document.upgradedSource == nil)
    #expect(file.schemaVersion == 2 && file.requiresActivationReview)
    let group = file.configurations[0].groups[0]
    #expect(group.workflows.map(\.name) == [fresh ? "Before" : "Edited"])
    #expect(group.shortcutReservations?.map(\.id) == ["blocked"])
    #expect(plan.report.workflows.map(\.withheld) == [true, false])
    #expect(plan.report.workflows[0].commandIDs == ["first", "old"])
    #expect(plan.report.workflows[0].retiredCommandIDs == ["old"])
    let report = try Data(contentsOf: bundle.appending(path: "report.json"))
    #expect(report.range(of: Data("Private".utf8)) == nil)
    for version in [1, 3] {
      var invalid = file
      invalid.schemaVersion = version
      #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(invalid.encoded()) }
    }
    var archived = file
    archived.configurations[0].groups[0].workflows[0].commands[0].legacyPayload = .init("{}")
    #expect(throws: ConfigurationReader.ReadError.self) { try ConfigurationReader.parse(archived.encoded()) }
  }

  private func checkTampering(_ plan: Publication, at bundle: URL) throws {
    let destination = bundle.appending(path: "invalid")
    #expect(throws: ConfigurationWriter.SaveError.conflict) {
      try Publication.restore(from: bundle, matching: Data(), to: destination)
    }
    for name in ["source.bin", "report.json"] {
      let url = bundle.appending(path: name)
      let saved = try Data(contentsOf: url)
      try (saved + Data([32])).write(to: url)
      #expect(throws: ConfigurationWriter.SaveError.conflict) {
        try Publication.restore(from: bundle, matching: plan.receipt, to: destination)
      }
      try saved.write(to: url)
    }
    #expect(!FileManager.default.fileExists(atPath: destination.path))
  }

  @Test(arguments: [false, true])
  func `cancellation and stale source leave no publication or staging files`(fresh: Bool) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: home) }
    let url = home.appending(path: "input")
    let bundle = home.appending(path: "published")
    try original.write(to: url)
    let draft = try await ConfigurationWriter.prepareLegacyImport(from: url)
    let plan: Publication
    if fresh {
      plan = try Publication(importing: draft, layout: .current())
    } else {
      try draft.document.source.write(to: url)
      plan = try await Publication(upgrading: url, layout: .current())
    }
    let interrupted = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      try plan.publish(at: bundle)
    }
    await #expect(throws: CancellationError.self) { try await interrupted.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: home.path) == ["input"])
    let newer = try Data(contentsOf: url) + Data([32])
    try newer.write(to: url, options: .atomic)
    #expect(throws: ConfigurationWriter.SaveError.conflict) { try plan.publish(at: bundle) }
    #expect(try Data(contentsOf: url) == newer)
    #expect(try FileManager.default.contentsOfDirectory(atPath: home.path) == ["input"])
  }
}
