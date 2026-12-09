import Commands
import CryptoKit
import FileSystem
import Foundation

public enum InlineShellApproval {
  public enum Failure: Error {
    case wrongLocation, invalidStore
  }

  /// Preview this exact source before asking for consent. Saving requires the reviewed file revision.
  public struct Review: Sendable {
    public let source: String
    fileprivate let revision: Data
    fileprivate let grant: Grant
  }

  public static func review(
    in document: ConfigurationDocument, at location: ConfigurationLocation,
    workflow address: ConfigurationWriter.WorkflowAddress, commandID: String,
  ) -> Review? {
    guard location.isDefault, let file = document.file,
          !address.configurationID.isEmpty, !address.groupID.isEmpty, !address.workflowID.isEmpty, !commandID.isEmpty,
          let workflow = try? file.workflow(at: address),
          let index = ConfigurationFile.uniqueIndex(commandID, in: workflow.commands),
          let shell = workflow.commands[index].editableLiteralInlineShell,
          let nonce = workflow.commands[index].inlineShellRevision,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: document.source)
    else { return nil }

    let key = Key(
      location: location.snapshotDigest(for: Data()), configuration: address.configurationID,
      group: address.groupID, workflow: address.workflowID, command: workflow.commands[index].id,
    )
    return Review(source: shell.source, revision: document.source, grant: Grant(
      key: key, nonce: nonce, sourceDigest: Data(SHA256.hash(data: Data(shell.source.utf8))),
      policy: "literal-inline-shell/no-host-interpolation/v1",
    ))
  }

  public static func approve(_ review: Review, at location: ConfigurationLocation) throws {
    try update(review, at: location, approve: true)
  }

  public static func revoke(_ review: Review, at location: ConfigurationLocation) throws {
    try update(review, at: location, approve: false)
  }

  /// Resolve from the current document and check again at use time. Execute only the returned source as literal inline shell.
  public static func approvedSource(for review: Review, at location: ConfigurationLocation) -> String? {
    guard matches(review, location),
          let grants = try? grants(from: FileSystem.RevisionedFile.read(at: sidecar(for: location))),
          grants.contains(review.grant),
          let current = try? FileSystem.RevisionedFile.read(at: location.url), current == review.revision
    else { return nil }

    return review.source
  }

  private static func update(_ review: Review, at location: ConfigurationLocation, approve: Bool) throws {
    guard matches(review, location) else { throw Failure.wrongLocation }

    try FileSystem.RevisionedFile.update(at: sidecar(for: location), checking: review.revision, of: location.url) { bytes in
      var entries = try grants(from: bytes)
      entries.removeAll { $0.key == review.grant.key }
      if approve { entries.append(review.grant) }
      if bytes == nil, entries.isEmpty { return nil }

      return try JSONEncoder().encode(Store(entries: entries))
    }
  }

  private static func grants(from bytes: Data?) throws -> [Grant] {
    guard let bytes else { return [] }
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let entries = try? JSONDecoder().decode(Store.self, from: bytes).entries,
          Set(entries.map(\.key)).count == entries.count
    else { throw Failure.invalidStore }

    return entries
  }

  private static func matches(_ review: Review, _ location: ConfigurationLocation) -> Bool {
    location.isDefault && location.snapshotDigest(for: Data()) == review.grant.key.location
  }

  private static func sidecar(for location: ConfigurationLocation) -> URL {
    location.url.deletingLastPathComponent().appending(path: "inline-shell-approvals.json")
  }

  private struct Store: Codable {
    let entries: [Grant]
  }

  fileprivate struct Grant: Codable, Equatable, Sendable {
    let key: Key
    let nonce: UUID
    let sourceDigest: Data
    let policy: String
  }

  fileprivate struct Key: Codable, Hashable, Sendable {
    let location: Data
    let configuration: String
    let group: String
    let workflow: String
    let command: String
  }
}

public extension ConfigurationFile {
  /// Initialize an eligible row's identity or replace its source. This never grants consent.
  mutating func setLiteralInlineShellSource(
    _ source: String, commandID: String, at address: ConfigurationWriter.WorkflowAddress,
  ) throws {
    let workflow = try workflow(at: address)
    guard Self.isValidLiteralInlineShellSource(source),
          let index = Self.uniqueIndex(commandID, in: workflow.commands),
          let shell = workflow.commands[index].editableLiteralInlineShell
    else { throw ConfigurationWriter.SaveError.unsupportedSource }

    let row = workflow.commands[index]
    guard row.inlineShellRevision == nil || !source.utf8.elementsEqual(shell.source.utf8) else { return }

    var command = shell.command
    command.source = .inline(source)
    try editWorkflow(at: address) {
      $0.commands[index] = .init(
        id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .script(command),
        legacyPayload: row.legacyPayload, inlineShellRevision: UUID(),
      )
    }
  }
}
