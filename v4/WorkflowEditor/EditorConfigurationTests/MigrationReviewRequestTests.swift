import Configuration
import Foundation
import Testing
@testable import WorkflowEditor

struct MigrationReviewRequestTests {
  @Test(.timeLimit(.minutes(1)), arguments: [
    "workflows.json", "inline-shell-approvals.json", "keyboard-inline-shell-approvals.json",
  ])
  func `migration review watches the source and both consent stores`(filename: String) async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let location = try ConfigurationLocation.resolve(in: [], homeDirectory: home)
    try location.prepareForObservation()

    let directory = location.url.deletingLastPathComponent()
    let source = Data(#"{"schemaVersion":1,"configurations":[],"requiresActivationReview":false}"#.utf8)
    try source.write(to: location.url)
    let request = try MigrationReviewRequest(snapshot: ConfigurationReader.parse(source), location: location)
    let observers = try await request.observeChanges()
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [location.url.lastPathComponent])

    let change = directory.appending(path: filename)
    try Data().write(to: change, options: .atomic)
    await MigrationReviewRequest.waitForChange(observers)
    #expect(!Task.isCancelled)
  }

  @Test func `a script replaced before observation prevents publication of a stale preview`() async throws {
    let files = try ScriptFiles()
    defer { files.remove() }

    try Data("FasdUAS replacement".utf8).write(to: files.sibling, options: .atomic)

    await #expect(throws: MigrationPermissionPreview.Failure.conflict) {
      try await MigrationReviewRequest.observeDependencies(at: files.urls, validating: files.validate)
    }
  }

  enum ScriptChange: CaseIterable {
    case replacement, deletion, rename, creation
  }

  @Test(.timeLimit(.minutes(1)), arguments: ScriptChange.allCases)
  func `an observed sibling script change invalidates the preview`(change: ScriptChange) async throws {
    let files = try ScriptFiles(siblingExists: change != .creation)
    defer { files.remove() }
    let observers = try await MigrationReviewRequest.observeDependencies(at: files.urls, validating: files.validate)

    switch change {
    case .replacement:
      try Data("FasdUAS replacement".utf8).write(to: files.sibling, options: .atomic)
    case .deletion:
      try FileManager.default.removeItem(at: files.sibling)
    case .rename:
      try FileManager.default.moveItem(at: files.sibling, to: files.sibling.appendingPathExtension("old"))
    case .creation:
      try files.source.write(to: files.sibling)
    }

    await MigrationReviewRequest.waitForChange(observers)
    #expect(!Task.isCancelled)
    #expect(throws: MigrationPermissionPreview.Failure.conflict) { try files.validate() }
  }

  @Test(.timeLimit(.minutes(1)))
  func `cancelling observation closes all script watches`() async throws {
    let files = try ScriptFiles()
    defer { files.remove() }
    let observers = try await MigrationReviewRequest.observeDependencies(at: files.urls, validating: files.validate)
    let watch = Task { await MigrationReviewRequest.waitForChange(observers) }

    watch.cancel()
    await watch.value

    for observer in observers {
      var events = observer.changes.makeAsyncIterator()
      #expect(await events.next() == nil)
    }
  }

  private struct ScriptFiles: Sendable {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let source = Data("FasdUAS fixture".utf8)
    let siblingExists: Bool

    var primary: URL { directory.appending(path: "primary.scpt") }
    var sibling: URL { directory.appending(path: "sibling.scpt") }
    var urls: Set<URL> { [primary, sibling] }

    init(siblingExists: Bool = true) throws {
      self.siblingExists = siblingExists
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
      try source.write(to: primary)
      if siblingExists { try source.write(to: sibling) }
    }

    func validate() throws {
      let expectedSibling = siblingExists ? source : nil
      guard try Data(contentsOf: primary) == source, (try? Data(contentsOf: sibling)) == expectedSibling else {
        throw MigrationPermissionPreview.Failure.conflict
      }
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
  }
}
