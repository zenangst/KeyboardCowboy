import Configuration
import FileSystem
import Foundation

struct MigrationReviewRequest: Identifiable, Sendable {
  struct Prepared: Sendable {
    let presentation: MigrationReviewPresentation
    let observers: [FileSystem.FileObserver]
  }

  let id = UUID()
  let snapshot: ConfigurationDocument
  let location: ConfigurationLocation

  @MainActor func matches(_ editor: EditorConfiguration) -> Bool {
    editor.location?.url == location.url && editor.groupEditingSnapshot?.source == snapshot.source
  }

  @concurrent func prepare() async throws -> Prepared {
    try Task.checkCancellation()
    let review = try await ConfigurationWriter.prepareNativeMigrationReview(snapshot, at: location)
    try Task.checkCancellation()
    let presentation = MigrationReviewPresentation(
      preservedWorkflows: review.preservedWorkflowCount,
      withheldWorkflows: review.withheldWorkflowCount,
      permissions: review.permissions,
    )
    let observers = try await Self.observeDependencies(at: review.permissions.externalFileURLs) {
      try await review.permissions.validateRevisions(at: location)
    }
    return Prepared(presentation: presentation, observers: observers)
  }

  @concurrent func observeChanges() async throws -> [FileSystem.FileObserver] {
    try [
      location.url,
      EditorConfiguration.ShellApprovalContext.manualURL(at: location),
      InlineShellApproval.keyboardApprovalURL(at: location),
    ].map(FileSystem.FileObserver.init(at:))
  }

  @concurrent static func observeDependencies(
    at urls: Set<URL>, validating: @Sendable () async throws -> Void,
  ) async throws -> [FileSystem.FileObserver] {
    try Task.checkCancellation()
    let observers = try urls.map(FileSystem.FileObserver.init(at:))
    return try await withTaskCancellationHandler {
      try await validating()
      try Task.checkCancellation()
      return observers
    } onCancel: {
      observers.forEach { $0.cancel() }
    }
  }

  static func waitForChange(_ observers: [FileSystem.FileObserver]) async {
    defer { observers.forEach { $0.cancel() } }
    await withTaskGroup(of: Void.self) { group in
      for observer in observers {
        group.addTask { _ = await observer.changes.first { _ in true } }
      }
      _ = await group.next()
      group.cancelAll()
    }
  }
}
