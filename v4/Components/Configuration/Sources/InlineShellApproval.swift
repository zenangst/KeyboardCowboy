import Commands
import CryptoKit
import FileSystem
import Foundation
import KeyCodeSystem
import ScriptingFeature

public enum InlineShellApproval {
  /// Preview this exact source before asking for consent. Saving requires the reviewed file revision.
  public struct Review: Sendable {
    public let source: String
    public let usesLegacyDirectShell: Bool
    public let executableShellArguments: [String]?
    public internal(set) var compiledAppleScript: AppleScript.CompiledFileSnapshot?
    public internal(set) var binding: ConfigurationFile.ImportedKeyboardRoute?
    public internal(set) var copyHandoff: CopyHandoff?
    public internal(set) var shortcutID: UUID?
    public fileprivate(set) var shortcutLayout: KeyCodeSystem.Layout.LegacyShortcutLookup?
    public fileprivate(set) var reservedLeaves: [ConfigurationFile.ImportedKeyboardRoute.Key] = []
    fileprivate(set) var siblingFiles: [AppleScript.CompiledFileSnapshot] = []
    let document: ConfigurationDocument
    var revision: Data { document.source }
    var grant: Grant
    var keyboardLayoutDigest: Data?
    var keyboardRevocationOnly = false
    fileprivate var storeRevision: Data?
    var permitsLegacyReceiptFallback: Bool {
      !requiresPinnedKeyboardTarget && binding != nil && storeRevision == nil
    }

    public var isPinnedForExecution: Bool { storeRevision != nil }
    public var isKeyboardAppleScript: Bool { binding != nil && grant.nonce == nil && shortcutID == nil }
    public func authorizesKeyboardCommand(
      _ command: String,
      workflow: String,
      in document: ConfigurationDocument,
    ) -> Bool {
      !keyboardRevocationOnly && isPinnedForExecution && binding != nil &&
        grant.key.command == command && grant.key.workflow == workflow && revision == document.source
    }

    public var commandID: String { grant.key.command }
    public var isInlineJXA: Bool { grant.policy == InlineShellApproval.jxaPolicy }
    public var workflowID: String { grant.key.workflow }
  }

  static func keyboardReview(
    _ manual: Review, route: ConfigurationFile.ImportedKeyboardRoute,
    context: ReviewContext, address: ConfigurationWriter.WorkflowAddress,
  ) -> Review? {
    guard supportsKeyboardRoute(manual, route: route) else { return nil }

    var review = manual
    review.binding = route
    let language = keyboardLanguage(review)
    guard let policy = keyboardPolicy(language: language, keys: route.keys) else { return nil }

    review.grant.policy = policy
    review.grant.allowedBundles = route.allowedBundles.sorted()
    review.grant.excludedBundles = (route.excludedBundleIdentifiers ?? []).sorted()
    guard let file = context.document.file, let workflow = try? file.workflow(at: address),
          let row = workflow.commands.first(where: { $0.id == manual.grant.key.command }),
          let configuration = file.configurations.first(where: { $0.id == address.configurationID }),
          let group = configuration.groups.first(where: { $0.id == address.groupID }),
          reviewMultiCommandWorkflow(
            &review, manual: manual, workflow: workflow, route: route, layout: context.layout,
          ) else { return nil }

    if route.keys.count == 4, review.compiledAppleScript != nil {
      let siblings = context.routes.values.filter { $0.keys.count == 4 && $0.keys.dropLast() == route.keys.dropLast() }
      guard siblings.count > 1,
            siblings.allSatisfy({ $0.excludedBundleIdentifiers == route.excludedBundleIdentifiers }) else { return nil }

      review.reservedLeaves = siblings.compactMap(\.keys.last).sorted { $0.code < $1.code }
    } else if route.keys.count == 2, route.claimsSharedPrefix != true {
      review.reservedLeaves = context.routes
        .values
        .compactMap { sibling in
          sibling.keys.first?.signature == route.keys.first?.signature ? sibling.keys.last : nil
        }
        .sorted { ($0.code, $0.flags) < ($1.code, $1.flags) }
    }
    guard let digest = fingerprint(Fingerprint(
      execution: workflow.execution, trigger: workflow.trigger, keyboardBinding: workflow.keyboardBinding, row: row,
      handoff: review.copyHandoff == nil ? nil : workflow.commands, route: route,
      groupRule: group.rule, applicationScope: group.applicationScope, groupEnabled: group.isEnabled,
      reserved: review.reservedLeaves,
    )) else { return nil }

    review.grant.fingerprint = digest
    review.keyboardLayoutDigest = context.layoutDigest
    return review
  }

  @MainActor public static func approvedKeyboardReviews(
    in document: ConfigurationDocument, at location: ConfigurationLocation, allowAppleScript: Bool = true,
  ) -> [String: Review] {
    completeFamilies(in: keyboardGrants(in: document, at: location, allowAppleScript: allowAppleScript))
  }

  /// Simulate removing one keyboard grant through the same review and route resolution used for live grants.
  @MainActor public static func keyboardRevocationPreview(
    _ review: Review, in document: ConfigurationDocument, at location: ConfigurationLocation,
  ) -> RevocationPreview? {
    guard let binding = review.binding, review.revision == document.source,
          isApproved(review, at: location) else { return nil }

    let grants = keyboardGrants(in: document, at: location)
    let before = completeFamilies(in: grants)
    let after = completeFamilies(in: grants.filter { $0.value.grant.key != review.grant.key })
    let affected: [String] = before.compactMap { id, approved in
      guard id != review.workflowID, after[id] == nil else { return nil }

      return "\(id): \(approved.binding?.keys.map(\.display).joined(separator: " → ") ?? "Keyboard route")"
    }
    var scope = if !binding.allowedBundles.isEmpty {
      "Only \(binding.allowedBundles.joined(separator: ", "))"
    } else {
      "All applications"
    }
    if let excluded = binding.excludedBundleIdentifiers, !excluded.isEmpty {
      scope += " except \(excluded.sorted().joined(separator: ", "))"
    }
    for (bundle, prefix) in (binding.scopedScriptPrefixes ?? [:]).sorted(by: { $0.key < $1.key }) {
      scope += "; \(bundle): not after \(prefix.display)"
    }
    return RevocationPreview(
      commandID: review.commandID,
      route: binding.keys.map(\.display).joined(separator: " → "),
      scope: scope,
      affectedRoutes: affected.sorted(),
    )
  }

  @MainActor private static func keyboardGrants(
    in document: ConfigurationDocument, at location: ConfigurationLocation, allowAppleScript: Bool = true,
  ) -> [String: Review] {
    guard location.isDefault, let bytes = try? FileSystem.RevisionedFile.read(at: keyboardApprovalURL(at: location)),
          let entries = try? grants(from: bytes), !entries.isEmpty,
          (try? FileSystem.RevisionedFile.read(at: location.url)) == document.source,
          let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current(),
          let context = ReviewContext(document: document, layout: layout) else { return [:] }

    return (try? keyboardGrants(
      entries, at: location, bytes: bytes, context: context, allowAppleScript: allowAppleScript,
    )) ?? [:]
  }

  static func keyboardGrants(
    _ entries: [Grant], at location: ConfigurationLocation,
    bytes: Data, context: ReviewContext, allowAppleScript: Bool = true,
  ) throws -> [String: Review] {
    let document = context.document
    var result: [String: Review] = [:]
    for entry in entries {
      try Task.checkCancellation()
      let key = entry.key
      let address = ConfigurationWriter.WorkflowAddress(
        configurationID: key.configuration, groupID: key.group, workflowID: key.workflow,
      )
      guard var route = context.routes[key.workflow], let manual = makeReview(
        in: document, at: location, workflow: address, commandID: key.command,
        keyboard: true, documentDigest: context.documentDigest,
      ) else { continue }

      // A newly guardable continuation may expand eligibility, never an existing grant.
      restrict(&route, to: entry)
      guard var review = keyboardReview(manual, route: route, context: context, address: address),
            allowAppleScript || !review.isKeyboardAppleScript,
            storedGrantMatches(entry, review: review, documentDigest: context.documentDigest) else { continue }

      review.grant = entry
      if review.requiresPinnedKeyboardTarget || review.isKeyboardAppleScript || entry.durableID != nil ||
        (review.executableShellArguments != nil && review.copyHandoff == nil) {
        review.shortcutLayout = context.layout
      }
      review.storeRevision = bytes
      result[key.workflow] = review
    }
    return result
  }

  /// Keep partial grants individually revocable in the editor, but never arm a partial family.
  static func completeFamilies(in result: [String: Review]) -> [String: Review] {
    result.compactMapValues { review in
      guard review.requiresPinnedKeyboardTarget, let keys = review.binding?.keys,
            !review.reservedLeaves.isEmpty else { return review }

      var receipt = review
      for leaf in review.reservedLeaves where leaf != keys.last {
        guard let sibling = result.values.first(where: { $0.binding?.keys == Array(keys.dropLast()) + [leaf] }),
              sibling.requiresPinnedKeyboardTarget, sibling.reservedLeaves == review.reservedLeaves else { return nil }

        if let file = sibling.compiledAppleScript { receipt.siblingFiles.append(file) }
      }
      return receipt
    }
  }

  static func restrict(_ route: inout ConfigurationFile.ImportedKeyboardRoute, to entry: Grant) {
    guard let excluded = entry.excludedBundles else { return }

    let scopes = Set(route.excludedBundleIdentifiers ?? [])
    if let prefixes = route.scopedScriptPrefixes, Set(excluded) == scopes.union(prefixes.keys) {
      route.scopedScriptPrefixes = nil
      route.excludedBundleIdentifiers = excluded
    }
    guard entry.fingerprint != nil, route.allowedBundles.isEmpty, route.guardedPrecedingKeys != nil,
          Set(excluded).isStrictSuperset(of: route.excludedBundleIdentifiers ?? []) else { return }

    route.excludedBundleIdentifiers = excluded
  }

  public static func review(
    in document: ConfigurationDocument, at location: ConfigurationLocation,
    workflow address: ConfigurationWriter.WorkflowAddress, commandID: String,
  ) -> Review? {
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: document.source) else { return nil }

    return makeReview(in: document, at: location, workflow: address, commandID: commandID)
  }

  static func makeReview(
    in document: ConfigurationDocument, at location: ConfigurationLocation,
    workflow address: ConfigurationWriter.WorkflowAddress, commandID: String, keyboard: Bool = false,
    documentDigest: Data? = nil,
  ) -> Review? {
    guard location.isDefault, let file = document.file,
          !address.configurationID.isEmpty, !address.groupID.isEmpty, !address.workflowID.isEmpty, !commandID.isEmpty,
          let workflow = try? file.workflow(at: address),
          !workflow.commands.contains(where: \.hasConflictingIdentity),
          let index = ConfigurationFile.uniqueIndex(commandID, in: workflow.commands)
    else { return nil }

    let row = workflow.commands[index]
    guard let value = reviewedSource(row, single: workflow.commands.count == 1, keyboard: keyboard) else { return nil }

    let source = value.source
    let usesLegacyDirectShell = value.usesLegacyDirectShell
    let executableShellArguments = value.executableShellArguments
    let key = Key(
      location: location.snapshotDigest(for: Data()), configuration: address.configurationID,
      group: address.groupID, workflow: address.workflowID, command: workflow.commands[index].id,
    )
    if let compiled = value.compiled {
      let digest = SHA256.hash(data: Data((source + "\0").utf8) + compiled.bytes)
      return Review(
        source: source, usesLegacyDirectShell: false, executableShellArguments: nil,
        compiledAppleScript: compiled, document: document,
        grant: Grant(
          key: key, nonce: nil, sourceDigest: Data(digest), policy: "manual/compiled-applescript/no-origin/v1",
          documentDigest: documentDigest ?? Data(SHA256.hash(data: document.source)),
        ),
      )
    }
    let policy = (row.nativeShell == nil ? "" : "native/") + policy(for: value)
    let includesPolicy = value.isInlineJXA || usesLegacyDirectShell || executableShellArguments != nil
    let digestInput = includesPolicy ? Data((policy + "\0" + source).utf8) : Data(source.utf8)
    return Review(
      source: source, usesLegacyDirectShell: usesLegacyDirectShell, executableShellArguments: executableShellArguments,
      shortcutID: value.shortcutID, document: document,
      grant: Grant(key: key, nonce: value.nonce, sourceDigest: Data(SHA256.hash(data: digestInput)), policy: policy),
    )
  }
}

public extension InlineShellApproval {
  static func approve(_ review: Review, at location: ConfigurationLocation) throws {
    try update(review, at: location, approve: true)
  }

  static func revoke(_ review: Review, at location: ConfigurationLocation) throws {
    try update(review, at: location, approve: false)
  }

  /// Compare the reviewed sidecar bytes; nil means it was absent.
  static func setApproval(
    _ approve: Bool, for review: Review, at location: ConfigurationLocation, expectedStoreRevision: Data?,
    followsEditorEdits: Bool = false,
  ) throws {
    try update(review, at: location, approve: approve, followsEditorEdits: followsEditorEdits) {
      $0 == expectedStoreRevision
    }
  }

  /// Validate a manual receipt and pin the exact store bytes that authorized it.
  static func pinManualReviewForExecution(_ review: Review, at location: ConfigurationLocation) -> Review? {
    guard review.binding == nil, review.shortcutID == nil,
          let bytes = approvedStoreRevision(for: review, at: location) else { return nil }

    var pinned = review
    pinned.storeRevision = bytes
    return pinned
  }

  /// Resolve from the current document at use time. Dispatch only through the reviewed language's route.
  static func approvedSource(for review: Review, at location: ConfigurationLocation) -> String? {
    guard review.shortcutID == nil, isApproved(review, at: location) else { return nil }

    return review.source
  }

  static func isApproved(_ review: Review, at location: ConfigurationLocation) -> Bool {
    approvedStoreRevision(for: review, at: location) != nil
  }

  private static func approvedStoreRevision(for review: Review, at location: ConfigurationLocation) -> Data? {
    guard !review.keyboardRevocationOnly, matches(review, location),
          let bytes = try? FileSystem.RevisionedFile.read(at: sidecar(for: location, review: review)),
          review.storeRevision.map({ $0 == bytes }) ?? true,
          let grants = try? grants(from: bytes),
          let current = try? FileSystem.RevisionedFile.read(at: location.url), current == review.revision
    else { return nil }

    let stored = grants.first { $0.key == review.grant.key }
    guard storedGrantMatches(stored, review: review, documentDigest: Data(SHA256.hash(data: current))),
          externalFilesAreCurrent(review) else { return nil }

    return bytes
  }

  private static func update(
    _ review: Review, at location: ConfigurationLocation, approve: Bool,
    followsEditorEdits: Bool = false, storeMatches: (Data?) -> Bool = { _ in true },
  ) throws {
    guard matches(review, location) else { throw Failure.wrongLocation }
    guard !approve || !review.keyboardRevocationOnly else { throw Failure.invalidStore }

    if approve, let snapshot = review.compiledAppleScript,
       (try? AppleScript.CompiledFileSnapshot(at: snapshot.path).bytes) != snapshot.bytes { throw Failure.invalidStore }

    let replacement: Grant? = if !approve {
      nil
    } else if followsEditorEdits {
      try durableGrant(for: review, id: UUID())
    } else {
      schemaBoundGrant(for: review)
    }
    try FileSystem.RevisionedFile.update(
      at: sidecar(for: location, review: review),
      checking: review.revision,
      of: location.url,
    ) { bytes in
      guard storeMatches(bytes) else { throw FileSystem.RevisionedFile.Failure.conflict }

      var entries = try grants(from: bytes)
      entries.removeAll { $0.key == review.grant.key }
      if let replacement { entries.append(replacement) }
      if bytes == nil, entries.isEmpty { return nil }

      return try JSONEncoder().encode(Store(entries: entries, revision: UUID()))
    }
  }

  internal static func grants(from bytes: Data?) throws -> [Grant] {
    guard let bytes else { return [] }
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let entries = try? JSONDecoder().decode(Store.self, from: bytes).entries,
          Set(entries.map(\.key)).count == entries.count
    else { throw Failure.invalidStore }

    return entries
  }

  internal static func matches(_ review: Review, _ location: ConfigurationLocation) -> Bool {
    location.isDefault && location.snapshotDigest(for: Data()) == review.grant.key.location
  }

  internal static func sidecar(for location: ConfigurationLocation, review: Review) -> URL {
    review.binding == nil && !review.keyboardRevocationOnly
      ? manualApprovalURL(at: location) : keyboardApprovalURL(at: location)
  }

  internal struct Store: Codable {
    let entries: [Grant]
    let revision: UUID?
  }

  internal struct Grant: Codable, Equatable, Sendable {
    let key: Key
    let nonce: UUID?
    let sourceDigest: Data
    var policy: String
    var documentDigest: Data?
    var fingerprint: Data?
    var allowedBundles: [String]?
    var excludedBundles: [String]?
    var durableID: UUID?
    var durableLayout: Data?
  }

  internal struct Key: Codable, Hashable, Sendable {
    let location: Data
    let configuration: String
    let group: String
    let workflow: String
    let command: String
  }
}
