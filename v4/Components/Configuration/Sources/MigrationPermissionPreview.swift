import Commands
import FileSystem
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import ScriptingFeature

/// Offline comparison of former permissions. Its disclosures carry no approval token.
public struct MigrationPermissionPreview: Sendable {
  public enum Kind: String, Hashable, Sendable { case keyboard, manual }

  public struct Address: Hashable, Sendable {
    public let location: URL
    public let workflow: ConfigurationWriter.WorkflowAddress
    public let commandID: String
    public let kind: Kind
  }

  public enum Classification: Equatable, Sendable {
    case equivalent
    case changed
    case unavailable(Unavailability)
  }

  public enum Unavailability: Equatable, Sendable {
    case noProjectedReview
    case unprovenBehavior
  }

  public enum Failure: Error, Equatable {
    case invalidMigration
    case conflict
  }

  public struct Row: Identifiable, Sendable {
    public let id: Address
    public let original: Disclosure
    public let pending: Disclosure?
    public let projected: Disclosure?
    public let classification: Classification
    /// Includes unavailable compiled-file dependencies and other leaves required by a keyboard family.
    public var externalFileURLs: Set<URL> { Set(dependencies.map(\.url)) }

    let dependencies: Set<ExternalRevision>
  }

  public struct Disclosure: Sendable {
    public let configurationName: String
    public let groupName: String
    public let workflowName: String
    public let commandName: String
    public let source: String
    public let usesLegacyDirectShell: Bool
    public let executableShellArguments: [String]?
    public let isInlineJXA: Bool
    public let shortcutID: UUID?
    public let compiledAppleScript: AppleScript.CompiledFileSnapshot?
    public let binding: ConfigurationFile.ImportedKeyboardRoute?
    public let savedKeyboardBinding: KeyboardTriggers.Binding?
    public let keyboardScopeID: String?
    public let copyHandoff: InlineShellApproval.CopyHandoff?
    public let reservedLeaves: [ConfigurationFile.ImportedKeyboardRoute.Key]
    public let orderedEffects: [ConfigurationDocument.CommandRow.Content]
    public let execution: String?
    public let preventsReplay: Bool
    /// The existing sidecar matches this exact disclosure. This is not an activation or effective-route check.
    public let existingReceiptMatches: Bool
    public var nonce: UUID? { receipt.nonce }
    public var policy: String { receipt.policy }
    public var sourceDigest: Data { receipt.sourceDigest }
    public var fingerprint: Data? { receipt.fingerprint }
    public var documentDigest: Data? { receipt.documentDigest }

    let receipt: InlineShellApproval.Grant
    let behavior: Behavior?
    let files: [AppleScript.CompiledFileSnapshot]
  }

  public let rows: [Row]
  public let pendingSource: Data
  public let projectedSource: Data
  public var layoutFingerprint: Data { revisions.layout }
  public var externalFileURLs: Set<URL> { Set(rows.flatMap(\.externalFileURLs)) }

  private let original: ConfigurationDocument
  private let location: ConfigurationLocation
  private let revisions: Revisions

  /// Read the original and both stores at their canonical location. The pending document stays in memory.
  @MainActor public static func prepare(
    original: ConfigurationDocument, pending: ConfigurationDocument, at location: ConfigurationLocation,
  ) async throws -> Self {
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    let preview = try await prepare(original: original, pending: pending, at: location, layout: layout)
    guard layout.isCurrent else { throw Failure.conflict }

    return preview
  }

  /// Re-resolve this offline preview while the original revision is still saved.
  @MainActor public func validate(
    pending: ConfigurationDocument, at location: ConfigurationLocation,
  ) async throws {
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    try await validate(pending: pending, at: location, layout: layout)
    guard layout.isCurrent else { throw Failure.conflict }
  }

  /// Recheck the captured revisions after installing observers, without rebuilding the comparison.
  @MainActor public func validateRevisions(at location: ConfigurationLocation) async throws {
    let layout = try KeyCodeSystem.Layout.ShortcutLookup.current()
    try await validateRevisions(at: location, layout: layout)
    guard layout.isCurrent else { throw Failure.conflict }
  }

  @concurrent func validateRevisions(
    at location: ConfigurationLocation, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) async throws {
    guard location.isDefault, location.url.standardizedFileURL == self.location.url.standardizedFileURL,
          layout.fingerprint == layoutFingerprint else { throw Failure.conflict }

    try Self.validateExternalRevisions(in: rows)
    guard try Revisions(at: location, checking: original.source, layout: layout) == revisions else {
      throw Failure.conflict
    }
  }

  @concurrent static func prepare(
    original: ConfigurationDocument, pending: ConfigurationDocument, at location: ConfigurationLocation,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) async throws -> Self {
    guard location.isDefault, let originalFile = original.file,
          originalFile.schemaVersion == ConfigurationFile.currentVersion,
          pending.file?.schemaVersion == ConfigurationFile.nativeVersion,
          pending.file?.requiresActivationReview == true
    else { throw Failure.invalidMigration }

    let revisions = try Revisions(at: location, checking: original.source, layout: layout)
    let stores = try Stores(manual: revisions.manual, keyboard: revisions.keyboard)
    let projected = try await ConfigurationWriter.prepareActivationApproval(in: pending).document
    try Task.checkCancellation()
    let originalSnapshot = try Snapshot(
      original, at: location, layout: layout, includeKeyboard: !stores.keyboard.isEmpty,
    )
    let subjects = try originalSnapshot.subjects(stores, keyboardBytes: revisions.keyboard)
    let keyboardIDs = Set(subjects.filter { $0.id.kind == .keyboard }.map(\.id.workflow.workflowID))
    try Task.checkCancellation()
    let pendingSnapshot = try Snapshot(pending, at: location, layout: layout, includeKeyboard: false)
    let projectedSnapshot = try Snapshot(projected, at: location, layout: layout, includeKeyboard: !keyboardIDs.isEmpty)
    let families = try projectedSnapshot.projectedFamilies(for: keyboardIDs)
    let rows = try subjects.map { subject in
      try Task.checkCancellation()
      let family = subject.id.kind == .keyboard ? families[subject.id.workflow.workflowID] : nil
      let pending = pendingSnapshot.disclosure(for: subject.id, stores: stores, family: nil)
      let projected = projectedSnapshot.disclosure(for: subject.id, stores: stores, family: family)
      let snapshots = [subject.disclosure, pending, projected].compactMap(\.self).flatMap(\.files)
      var dependencies = Set(snapshots.map(ExternalRevision.init)).union(family?.dependencies ?? [])
      if projected == nil, family == nil, let dependency = projectedSnapshot.compiledDependency(for: subject.id) {
        dependencies.insert(dependency)
      }
      return Row(
        id: subject.id, original: subject.disclosure, pending: pending, projected: projected,
        classification: classify(original: subject.disclosure, projected: projected), dependencies: dependencies,
      )
    }
    try validateExternalRevisions(in: rows)
    guard try Revisions(at: location, checking: original.source, layout: layout) == revisions else {
      throw Failure.conflict
    }

    return Self(rows: rows, pendingSource: pending.source, projectedSource: projected.source,
                original: original, location: location, revisions: revisions)
  }

  @concurrent func validate(
    pending: ConfigurationDocument, at location: ConfigurationLocation,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) async throws {
    guard location.isDefault, location.url.standardizedFileURL == self.location.url.standardizedFileURL,
          pending.source == pendingSource,
          try Revisions(at: location, checking: original.source, layout: layout) == revisions
    else { throw Failure.conflict }

    let fresh = try await Self.prepare(original: original, pending: pending, at: location, layout: layout)
    guard fresh.projectedSource == projectedSource, fresh.revisions == revisions, rows.count == fresh.rows.count,
          zip(rows, fresh.rows).allSatisfy({ $0.matches($1) }) else { throw Failure.conflict }
  }

  private static func classify(original: Disclosure, projected: Disclosure?) -> Classification {
    guard let projected else { return .unavailable(.noProjectedReview) }
    guard let old = original.behavior, let new = projected.behavior else { return .unavailable(.unprovenBehavior) }

    return old == new ? .equivalent : .changed
  }

  private static func validateExternalRevisions(in rows: [Row]) throws {
    try Task.checkCancellation()
    for dependency in Set(rows.flatMap(\.dependencies)) {
      try Task.checkCancellation()
      guard dependency.isCurrent else { throw Failure.conflict }
    }
  }

  private struct Revisions: Equatable, Sendable {
    let manual: Data?
    let keyboard: Data?
    let layout: Data

    init(at location: ConfigurationLocation, checking source: Data, layout: KeyCodeSystem.Layout.ShortcutLookup)
      throws {
      guard try FileSystem.RevisionedFile.read(at: location.url) == source else { throw Failure.conflict }

      manual = try FileSystem.RevisionedFile.read(at: InlineShellApproval.manualApprovalURL(at: location))
      keyboard = try FileSystem.RevisionedFile.read(at: InlineShellApproval.keyboardApprovalURL(at: location))
      self.layout = layout.fingerprint
    }
  }
}
