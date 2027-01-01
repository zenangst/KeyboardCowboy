import CryptoKit
import Darwin
import FileSystem
import Foundation
import KeyCodeSystem

extension ConfigurationWriter {
  /// A new, private publication directory only. Never replace a running configuration or its approval stores.
  struct NativePublication: Sendable {
    struct Report: Codable, Sendable {
      struct Workflow: Codable, Sendable {
        let configurationID: String
        let groupID: String
        let workflowID: String
        let commandIDs: [String]
        let retiredCommandIDs: [String]
        // Older recovery reports predate command-level reconciliation.
        let blockingCommandIDs: [String]?
        let withheld: Bool
      }

      let sourceSHA256: Data
      let candidateSHA256: Data
      let workflows: [Workflow]
    }

    private let sourceURL: URL
    private let source: Data
    private let ledger: Data
    let document: ConfigurationDocument
    var candidate: Data { document.source }
    let report: Report
    var receipt: Data { Data(SHA256.hash(data: ledger)) }

    init(upgrading url: URL, layout: KeyCodeSystem.Layout.ShortcutLookup) async throws {
      let bytes = try ConfigurationReader.read(from: url)
      let upgraded = try await ConfigurationWriter.prepareNativeUpgrade(bytes, layout: layout)
      try self.init(url: url, source: bytes, upgraded: upgraded, layout: layout,
                    stored: ConfigurationReader.parse(bytes).file)
    }

    init(importing draft: LegacyImport, layout: KeyCodeSystem.Layout.ShortcutLookup) throws {
      guard var file = draft.document.file else { throw SaveError.importRequired }

      // Import preserves trigger authority; it does not authorize a new workflow-ID entry point.
      for configuration in file.configurations.indices {
        for group in file.configurations[configuration].groups.indices {
          for workflow in file.configurations[configuration].groups[group].workflows.indices {
            file.configurations[configuration].groups[group].workflows[workflow].requiresTriggerForRun = true
          }
        }
      }
      try self.init(url: draft.sourceURL, source: draft.originalSource, upgraded: file.encoded(), layout: layout)
    }

    fileprivate init(
      url: URL, source: Data, upgraded: Data, layout: KeyCodeSystem.Layout.ShortcutLookup,
      stored: ConfigurationFile? = nil,
    ) throws {
      var file = try JSONDecoder().decode(ConfigurationFile.self, from: upgraded)
      file.migrateGuardedPeeks(layout: layout)
      if let stored { file.retainWorkspaceEvidence(from: stored, layout: layout) }
      let withheld = file.incompleteMigrationWorkflowIDs
      var native = try file.withholdingIncompleteWorkflows(layout: layout)
      native.schemaVersion = ConfigurationFile.nativeVersion
      native.requiresActivationReview = true
      let bytes = try native.encoded()
      document = try ConfigurationReader.parse(bytes)
      guard let reloaded = document.file, reloaded.requiresActivationReview,
            try reloaded.encoded() == bytes else { throw SaveError.unsupportedSource }

      sourceURL = url
      self.source = source
      let modes = file.legacyUserModeIDs
      let counts = file.workflowIDCounts
      let unavailable = file.fileInterpreterWorkflowIDs
      report = Report(
        sourceSHA256: Data(SHA256.hash(data: source)), candidateSHA256: Data(SHA256.hash(data: bytes)),
        workflows: file.configurations.flatMap { configuration in
          configuration.groups.flatMap { group in
            group.workflows.map { row in
              Report.Workflow(
                configurationID: configuration.id, groupID: group.id, workflowID: row.id,
                commandIDs: row.commands.map(\.id),
                retiredCommandIDs: row.commands.filter { $0.retiredCommandName != nil }.map(\.id),
                blockingCommandIDs: row.blockingCommandIDs(
                  modeIDs: modes[configuration.id], counts: counts, withheld: withheld, unavailable: unavailable,
                ),
                withheld: withheld.contains(row.id),
              )
            }
          }
        },
      )
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      ledger = try encoder.encode(report)
    }

    func publish(
      at destination: URL, firstImport: URL? = nil, verifyReader: (@Sendable () throws -> Void)? = nil,
    ) throws {
      let parent = destination.deletingLastPathComponent()
      let staging = parent.appending(path: ".migration-\(UUID().uuidString)")
      guard mkdir(staging.path, 0o700) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }

      defer { try? FileManager.default.removeItem(at: staging) }
      try Self.write(source, to: staging.appending(path: "source.bin"))
      try Self.write(ledger, to: staging.appending(path: "report.json"))
      try Self.write(candidate, to: staging.appending(path: "workflows.json"))
      try Self.syncDirectory(staging)
      try Task.checkCancellation()

      var error: NSError?
      var result: Result<Void, any Error>?
      NSFileCoordinator().coordinate(readingItemAt: sourceURL, options: [], error: &error) { url in
        result = Result {
          guard try FileSystem.RevisionedFile.read(at: url) == source else { throw SaveError.conflict }

          try verifyReader?()
          try Task.checkCancellation()
          try Self.commit(staging, to: destination)
          if let firstImport {
            try Task.checkCancellation()
            try Self.writeNew(candidate, to: firstImport)
          }
        }
      }
      if let error { throw error }
      guard let result else { throw SaveError.coordinationFailed }

      try result.get()
    }

    private static func commit(_ staging: URL, to destination: URL) throws {
      guard renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
        if errno == EEXIST { throw SaveError.importDestinationExists }
        throw POSIXError(.init(rawValue: errno) ?? .EIO)
      }

      try syncDirectory(destination.deletingLastPathComponent())
    }

    private static func syncDirectory(_ directory: URL) throws {
      let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY)
      guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }

      defer { close(descriptor) }
      guard fsync(descriptor) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    private static func write(_ data: Data, to url: URL) throws {
      let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
      guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }

      let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      try handle.write(contentsOf: data)
      try handle.synchronize()
      try handle.close()
      guard try FileSystem.RevisionedFile.read(at: url) == data else { throw SaveError.conflict }
    }

    /// Recover into a new file, even if the candidate was subsequently edited or damaged.
    static func restore(from directory: URL, matching receipt: Data, to destination: URL) throws {
      guard let ledger = try FileSystem.RevisionedFile.read(at: directory.appending(path: "report.json")),
            Data(SHA256.hash(data: ledger)) == receipt,
            let bytes = try FileSystem.RevisionedFile.read(at: directory.appending(path: "source.bin")),
            try JSONDecoder().decode(Report.self, from: ledger).sourceSHA256 == Data(SHA256.hash(data: bytes))
      else { throw SaveError.conflict }

      try writeNew(bytes, to: destination)
    }

    private static func writeNew(_ bytes: Data, to destination: URL) throws {
      let staging = destination.deletingLastPathComponent().appending(path: ".migration-\(UUID().uuidString)")
      defer { try? FileManager.default.removeItem(at: staging) }
      try write(bytes, to: staging)
      try commit(staging, to: destination)
    }

    func saveRecovery(
      at location: ConfigurationLocation, importing: Bool, verifyReader: (@Sendable () throws -> Void)? = nil,
    ) throws -> URL {
      let parent = location.url.deletingLastPathComponent()
      let directory = parent.appending(path: "Recovery-\(UUID().uuidString)")
      let proof = directory.appendingPathExtension("receipt")
      try Self.writeNew(receipt, to: proof)
      do {
        try publish(at: directory, firstImport: importing ? location.url : nil, verifyReader: verifyReader)
      } catch {
        // A destination conflict can happen after the recovery bundle has already committed.
        if !FileManager.default.fileExists(atPath: directory.path) { try? FileManager.default.removeItem(at: proof) }
        throw error
      }
      return directory
    }
  }
}

public extension ConfigurationWriter {
  struct NativeMigrationReview: Sendable {
    public let preservedWorkflowCount: Int
    public let withheldWorkflowCount: Int
    public let permissions: MigrationPermissionPreview
  }

  /// Compare the same in-memory pending publication used by native export, without saving it.
  @concurrent static func prepareNativeMigrationReview(
    _ snapshot: ConfigurationDocument, at location: ConfigurationLocation,
  ) async throws -> NativeMigrationReview {
    guard location.isDefault, let file = snapshot.file, file.schemaVersion == ConfigurationFile.currentVersion
    else { throw MigrationPermissionPreview.Failure.invalidMigration }

    let layout = try await KeyCodeSystem.Layout.ShortcutLookup.current()
    let upgraded = try await prepareNativeUpgrade(snapshot.source, layout: layout)
    let plan = try NativePublication(url: location.url, source: snapshot.source, upgraded: upgraded, layout: layout,
                                     stored: file)
    try Task.checkCancellation()
    let permissions = try await MigrationPermissionPreview.prepare(
      original: snapshot, pending: plan.document, at: location, layout: layout,
    )
    guard await layout.isCurrent else { throw MigrationPermissionPreview.Failure.conflict }

    let withheld = plan.report.workflows.count(where: \.withheld)
    return NativeMigrationReview(preservedWorkflowCount: plan.report.workflows.count - withheld,
                                 withheldWorkflowCount: withheld, permissions: permissions)
  }

  @concurrent static func importNative(
    _ draft: LegacyImport, at location: ConfigurationLocation,
    verifyReader: @escaping @Sendable (ConfigurationLocation) throws -> Void,
  ) async throws -> (document: ConfigurationDocument, recovery: URL) {
    guard location.isDefault else { throw SaveError.readOnlyLocation }
    guard try FileSystem.RevisionedFile.read(at: location.url) == nil else { throw SaveError.importDestinationExists }

    let scoped = draft.sourceURL.startAccessingSecurityScopedResource()
    defer { if scoped { draft.sourceURL.stopAccessingSecurityScopedResource() } }
    let layout = try await KeyCodeSystem.Layout.ShortcutLookup.current()
    let plan = try NativePublication(importing: draft, layout: layout)
    try Task.checkCancellation()
    return try (plan.document, plan.saveRecovery(at: location, importing: true) { try verifyReader(location) })
  }

  /// Existing v4 is authoritative. Export a pending copy only, never replace it from an import.
  @concurrent static func exportNative(
    _ snapshot: ConfigurationDocument, at location: ConfigurationLocation,
  ) async throws -> URL {
    guard location.isDefault else { throw SaveError.readOnlyLocation }
    guard let file = snapshot.file, file.schemaVersion == ConfigurationFile.currentVersion else {
      throw SaveError.unsupportedSource
    }

    let layout = try await KeyCodeSystem.Layout.ShortcutLookup.current()
    let upgraded = try await prepareNativeUpgrade(snapshot.source, layout: layout)
    let plan = try NativePublication(url: location.url, source: snapshot.source, upgraded: upgraded, layout: layout,
                                     stored: file)
    return try plan.saveRecovery(at: location, importing: false)
  }

  @concurrent static func restoreNativeSource(from directory: URL, to destination: URL) async throws {
    guard let receipt = try FileSystem.RevisionedFile.read(at: directory.appendingPathExtension("receipt")) else {
      throw SaveError.conflict
    }

    try NativePublication.restore(from: directory, matching: receipt, to: destination)
  }
}
