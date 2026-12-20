import Commands
import CryptoKit
import FileSystem
import Foundation
import KeyCodeSystem
import ScriptingFeature

public enum InlineShellApproval {
  public struct CopyHandoff: Sendable {
    public let start: Command.Script
    public let copy: Command.KeyboardSequence
    public let finish: Command.Script
    public let arguments: [String]
    public let finalSource: String
    public let layout: KeyCodeSystem.Layout.LegacyShortcutLookup
  }

  public enum Failure: Error {
    case wrongLocation, invalidStore
  }

  /// Preview this exact source before asking for consent. Saving requires the reviewed file revision.
  public struct Review: Sendable {
    public let source: String
    public let usesLegacyDirectShell: Bool
    public let executableShellArguments: [String]?
    public fileprivate(set) var compiledAppleScript: AppleScript.CompiledFileSnapshot?
    public fileprivate(set) var binding: ConfigurationFile.ImportedKeyboardRoute?
    public fileprivate(set) var copyHandoff: CopyHandoff?
    public fileprivate(set) var shortcutID: UUID?
    public fileprivate(set) var shortcutLayout: KeyCodeSystem.Layout.LegacyShortcutLookup?
    public fileprivate(set) var reservedLeaves: [ConfigurationFile.ImportedKeyboardRoute.Key] = []
    fileprivate var siblingFiles: [AppleScript.CompiledFileSnapshot] = []
    fileprivate let revision: Data
    fileprivate var grant: Grant
    fileprivate var keyboardStoreRevision: Data?

    public var isKeyboardAppleScript: Bool { binding != nil && grant.nonce == nil && shortcutID == nil }
    public var requiresPinnedKeyboardTarget: Bool {
      binding != nil &&
        (shortcutID != nil || compiledAppleScript != nil || binding?.prefixHoldMilliseconds != nil || binding?
          .isolatedShellContinuations != nil) }

    public func authorizesKeyboardCommand(
      _ command: String,
      workflow: String,
      in document: ConfigurationDocument
    ) -> Bool {
      keyboardStoreRevision != nil && binding != nil && grant.key.command == command && grant.key
        .workflow == workflow && revision == document.source
    }

    public var commandID: String { grant.key.command }
    public var workflowID: String { grant.key.workflow }
  }

  public struct RevocationPreview: Sendable {
    public let commandID: String
    public let route: String
    public let scope: String
    public let affectedRoutes: [String]
  }

  @MainActor public static func keyboardReview(
    in document: ConfigurationDocument, at location: ConfigurationLocation,
    workflow address: ConfigurationWriter.WorkflowAddress, commandID: String,
  ) -> Review? {
    guard let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current(),
          let routes = document.file?.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true),
          let route = routes[address.workflowID],
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: document.source),
          let manual = makeReview(in: document, at: location, workflow: address, commandID: commandID, keyboard: true)
    else { return nil }

    return keyboardReview(manual, route: route, routes: routes, document: document, address: address)
  }

  @MainActor private static func keyboardReview(
    _ manual: Review, route: ConfigurationFile.ImportedKeyboardRoute,
    routes: [String: ConfigurationFile.ImportedKeyboardRoute], document: ConfigurationDocument,
    address: ConfigurationWriter.WorkflowAddress,
  ) -> Review? {
    guard route.keys
      .count == 1 || (manual.grant.nonce != nil && (route.keys.count == 2 || route.claimsSharedPrefix == true)) ||
      (manual.shortcutID != nil && route.keys.count == 2) ||
      ((manual.shortcutID != nil || manual.compiledAppleScript != nil) && route.claimsSharedPrefix == true && route.keys
        .count == 3) ||
      (manual.compiledAppleScript != nil && route.claimsSharedPrefix == true && route.keys.count == 4)
    else { return nil }

    var review = manual
    review.binding = route
    let hasContextVariables = !review.usesLegacyDirectShell && review.executableShellArguments == nil &&
      !Command.ContextVariable.referenced(inShell: review.source).isEmpty
    let language = if review.shortcutID != nil { "shortcut-uuid/once" }
    else if review.compiledAppleScript != nil { "compiled-applescript/no-origin/once" }
    else if review.isKeyboardAppleScript { "regular-inline-applescript" }
    else if review.executableShellArguments != nil { "executable-shell-path" }
    else if review.usesLegacyDirectShell { "legacy-direct-inline-shell" }
    else if hasContextVariables { "literal-inline-shell/context-environment" }
    else { "literal-inline-shell" }
    guard let policy = keyboardPolicy(language: language, keys: route.keys) else { return nil }

    review.grant.policy = policy
    review.grant.allowedBundles = route.allowedBundles.sorted()
    review.grant.excludedBundles = (route.excludedBundleIdentifiers ?? []).sorted()
    guard let file = document.file, let workflow = try? file.workflow(at: address),
          let row = workflow.commands.first(where: { $0.id == manual.grant.key.command }),
          let configuration = file.configurations.first(where: { $0.id == address.configurationID }),
          let group = configuration.groups.first(where: { $0.id == address.groupID }) else { return nil }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    if workflow.commands.count != 1 {
      guard workflow.commands.first?.id == row.id, manual.usesLegacyDirectShell,
            let policy = keyboardPolicy(language: "copy-handoff/decimal-argv/v1", keys: route.keys),
            let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current(),
            let handoff = workflow.originalCopyHandoff(layout: layout), route.keys.count == 1,
            !route.allowedBundles.isEmpty else { return nil }

      review.copyHandoff = handoff
      review.grant.policy = policy
    }
    if route.keys.count == 4, review.compiledAppleScript != nil {
      let siblings = routes.values.filter { $0.keys.count == 4 && $0.keys.dropLast() == route.keys.dropLast() }
      guard siblings.count > 1,
            siblings.allSatisfy({ $0.excludedBundleIdentifiers == route.excludedBundleIdentifiers }) else { return nil }

      review.reservedLeaves = siblings.compactMap(\.keys.last).sorted { $0.code < $1.code }
    } else if route.keys.count == 2, route.claimsSharedPrefix != true {
      review.reservedLeaves = routes.values
        .compactMap { sibling in
          sibling.keys.first?.signature == route.keys.first?.signature ? sibling.keys.last : nil
        }
        .sorted { ($0.code, $0.flags) < ($1.code, $1.flags) }
    }
    struct Fingerprint: Encodable {
      let execution: String?
      let trigger: LegacyJSON?
      let row: ConfigurationDocument.CommandRow
      let handoff: [ConfigurationDocument.CommandRow]?
      let route: ConfigurationFile.ImportedKeyboardRoute
      let groupRule: LegacyJSON?
      let groupEnabled: Bool
      let reserved: [ConfigurationFile.ImportedKeyboardRoute.Key]
    }
    guard let fingerprintInput = try? encoder.encode(Fingerprint(
      execution: workflow.execution, trigger: workflow.trigger, row: row,
      handoff: review.copyHandoff == nil ? nil : workflow.commands, route: route,
      groupRule: group.rule, groupEnabled: group.isEnabled, reserved: review.reservedLeaves,
    )) else { return nil }

    review.grant.fingerprint = Data(SHA256.hash(data: fingerprintInput))
    return review
  }

  static func keyboardPolicy(language: String, keys: [ConfigurationFile.ImportedKeyboardRoute.Key]) -> String? {
    guard let first = keys.first else { return nil }

    if keys.count == 1 { return "physical-keyboard/\(language)/v2/\(first.code)/\(first.flags)" }

    let ordered = keys.map { "\($0.code)/\($0.flags)" }.joined(separator: "/")
    return "physical-keyboard/\(language)/v3/\(keys.count)/\(ordered)"
  }

  public static func keyboardApprovalURL(at location: ConfigurationLocation) -> URL {
    location.url.deletingLastPathComponent().appending(path: "keyboard-inline-shell-approvals.json")
  }

  @MainActor public static func approvedKeyboardReviews(
    in document: ConfigurationDocument, at location: ConfigurationLocation,
  ) -> [String: Review] {
    completeFamilies(in: keyboardGrants(in: document, at: location))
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
    in document: ConfigurationDocument, at location: ConfigurationLocation,
  ) -> [String: Review] {
    guard location.isDefault, let bytes = try? FileSystem.RevisionedFile.read(at: keyboardApprovalURL(at: location)),
          let entries = try? grants(from: bytes), !entries.isEmpty, let file = document.file,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: document.source),
          (try? FileSystem.RevisionedFile.read(at: location.url)) == document.source,
          let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current() else { return [:] }

    let routes = file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    let digest = Data(SHA256.hash(data: document.source))
    var result: [String: Review] = [:]
    for entry in entries {
      let key = entry.key
      let address = ConfigurationWriter.WorkflowAddress(
        configurationID: key.configuration,
        groupID: key.group,
        workflowID: key.workflow
      )
      guard var route = routes[key.workflow], let manual = makeReview(
        in: document,
        at: location,
        workflow: address,
        commandID: key.command,
        keyboard: true
      ) else { continue }

      // A newly guardable continuation may expand eligibility, never an existing grant.
      if let prefixes = route.scopedScriptPrefixes, let excluded = entry.excludedBundles,
         Set(excluded) == Set(route.excludedBundleIdentifiers ?? []).union(prefixes.keys) {
        route.scopedScriptPrefixes = nil
        route.excludedBundleIdentifiers = excluded
      }
      if entry.fingerprint != nil, route.allowedBundles.isEmpty, route.guardedPrecedingKeys != nil,
         let excluded = entry.excludedBundles,
         Set(excluded).isStrictSuperset(of: route.excludedBundleIdentifiers ?? []) {
        route.excludedBundleIdentifiers = excluded
      }
      guard var review = keyboardReview(manual, route: route, routes: routes, document: document, address: address)
      else { continue }

      if review.requiresPinnedKeyboardTarget {
        guard entry.fingerprint != nil else { continue }

        review.shortcutLayout = layout
      } else if entry.fingerprint == nil {
        review.grant.fingerprint = nil
        review.grant.documentDigest = digest
      }
      guard entry == review.grant else { continue }

      review.keyboardStoreRevision = bytes
      result[key.workflow] = review
    }
    return result
  }

  /// Keep partial grants individually revocable in the editor, but never arm a partial family.
  private static func completeFamilies(in result: [String: Review]) -> [String: Review] {
    return result.compactMapValues { review in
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

  public static func review(
    in document: ConfigurationDocument, at location: ConfigurationLocation,
    workflow address: ConfigurationWriter.WorkflowAddress, commandID: String,
  ) -> Review? {
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: document.source) else { return nil }

    return makeReview(in: document, at: location, workflow: address, commandID: commandID)
  }

  private static func makeReview(
    in document: ConfigurationDocument, at location: ConfigurationLocation,
    workflow address: ConfigurationWriter.WorkflowAddress, commandID: String, keyboard: Bool = false,
  ) -> Review? {
    guard location.isDefault, let file = document.file,
          !address.configurationID.isEmpty, !address.groupID.isEmpty, !address.workflowID.isEmpty, !commandID.isEmpty,
          let workflow = try? file.workflow(at: address),
          !workflow.commands.contains(where: \.hasConflictingIdentity),
          let index = ConfigurationFile.uniqueIndex(commandID, in: workflow.commands)
    else { return nil }

    let row = workflow.commands[index]
    let shortcutID = keyboard ? row.keyboardShortcutTarget : nil
    let source: String
    var compiled: AppleScript.CompiledFileSnapshot?
    let nonce: UUID?
    let usesLegacyDirectShell: Bool
    var executableShellArguments: [String]?
    if let shell = row.editableLiteralInlineShell, let revision = row.inlineShellRevision {
      source = shell.source
      nonce = revision
      if case let .path(path) = shell.command.source {
        usesLegacyDirectShell = false
        executableShellArguments = [path]
      } else if let payload = row.legacyPayload,
                let archived = ConfigurationDocument.CommandRow.retainedLiteralInlineShell(payload),
                case let .inline(archivedSource) = archived.source, archivedSource.utf8.elementsEqual(source.utf8) {
        usesLegacyDirectShell = Command.Script.legacyDirectInlineArguments(source) != nil
      } else {
        usesLegacyDirectShell = false
      }
    } else if workflow.commands.count == 1, let script = row.reviewedAppleScriptFile,
              case let .path(path) = script.source, let snapshot = try? AppleScript.CompiledFileSnapshot(at: path) {
      compiled = snapshot
      source = snapshot.path
      nonce = nil
      usesLegacyDirectShell = false
    } else if let shortcutID {
      source = shortcutID.uuidString
      nonce = nil
      usesLegacyDirectShell = false
    } else if keyboard, let script = row.originalInlineAppleScript, case let .inline(original) = script.source {
      source = original
      nonce = nil
      usesLegacyDirectShell = false
    } else { return nil }

    let key = Key(
      location: location.snapshotDigest(for: Data()), configuration: address.configurationID,
      group: address.groupID, workflow: address.workflowID, command: workflow.commands[index].id,
    )
    let hasContextVariables = !usesLegacyDirectShell && executableShellArguments == nil &&
      !Command.ContextVariable.referenced(inShell: source).isEmpty
    if let compiled {
      let digest = SHA256.hash(data: Data((source + "\0").utf8) + compiled.bytes)
      return Review(
        source: source,
        usesLegacyDirectShell: false,
        executableShellArguments: nil,
        compiledAppleScript: compiled,
        revision: document.source,
        grant: Grant(
          key: key,
          nonce: nil,
          sourceDigest: Data(digest),
          policy: "manual/compiled-applescript/no-origin/v1",
          documentDigest: Data(SHA256.hash(data: document.source))
        )
      )
    }
    let policy = executableShellArguments != nil ? "shell-file/headless/path-trust/inherited-environment/v1" :
      hasContextVariables ? "literal-inline-shell/context-environment/v1" :
      usesLegacyDirectShell
      ? "legacy-direct-inline-shell/inherited-environment/v1"
      : "literal-inline-shell/no-host-interpolation/v1"
    let digestInput = usesLegacyDirectShell || executableShellArguments != nil ? Data((policy + "\0" + source).utf8) :
      Data(source.utf8)
    return Review(
      source: source,
      usesLegacyDirectShell: usesLegacyDirectShell,
      executableShellArguments: executableShellArguments,
      shortcutID: shortcutID,
      revision: document.source,
      grant: Grant(
        key: key, nonce: nonce, sourceDigest: Data(SHA256.hash(data: digestInput)), policy: policy,
      )
    )
  }

  public static func approve(_ review: Review, at location: ConfigurationLocation) throws {
    try update(review, at: location, approve: true)
  }

  public static func revoke(_ review: Review, at location: ConfigurationLocation) throws {
    try update(review, at: location, approve: false)
  }

  /// Resolve from the current document and check again at use time. Execute only the returned source as literal
  /// inline shell.
  public static func approvedSource(for review: Review, at location: ConfigurationLocation) -> String? {
    guard review.shortcutID == nil, isApproved(review, at: location) else { return nil }

    return review.source
  }

  public static func isApproved(_ review: Review, at location: ConfigurationLocation) -> Bool {
    guard matches(review, location),
          let bytes = try? FileSystem.RevisionedFile.read(at: sidecar(for: location, review: review)),
          review.keyboardStoreRevision.map({ $0 == bytes }) ?? true,
          let grants = try? grants(from: bytes),
          let current = try? FileSystem.RevisionedFile.read(at: location.url), current == review.revision
    else { return false }

    if !grants.contains(review.grant) {
      // The editor reconstructs a fresh review even for a document-bound legacy grant.
      guard !review.requiresPinnedKeyboardTarget, review.binding != nil,
            review.keyboardStoreRevision == nil else { return false }

      var legacy = review.grant
      legacy.fingerprint = nil
      legacy.documentDigest = Data(SHA256.hash(data: current))
      guard grants.contains(legacy) else { return false }
    }
    if let snapshot = review.compiledAppleScript,
       (try? AppleScript.CompiledFileSnapshot(at: snapshot.path).bytes) != snapshot.bytes { return false }
    for sibling in review.siblingFiles {
      guard (try? AppleScript.CompiledFileSnapshot(at: sibling.path).bytes) == sibling.bytes else { return false }
    }
    return true
  }

  private static func update(_ review: Review, at location: ConfigurationLocation, approve: Bool) throws {
    guard matches(review, location) else { throw Failure.wrongLocation }

    if approve, let snapshot = review.compiledAppleScript,
       (try? AppleScript.CompiledFileSnapshot(at: snapshot.path).bytes) != snapshot.bytes { throw Failure.invalidStore }

    try FileSystem.RevisionedFile.update(
      at: sidecar(for: location, review: review),
      checking: review.revision,
      of: location.url
    ) { bytes in
      var entries = try grants(from: bytes)
      entries.removeAll { $0.key == review.grant.key }
      if approve { entries.append(review.grant) }
      if bytes == nil, entries.isEmpty { return nil }

      return try JSONEncoder().encode(Store(entries: entries, revision: review.binding == nil ? nil : UUID()))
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

  private static func sidecar(for location: ConfigurationLocation, review: Review) -> URL {
    review.binding == nil ? location.url.deletingLastPathComponent()
      .appending(path: "inline-shell-approvals.json") : keyboardApprovalURL(at: location)
  }

  private struct Store: Codable {
    let entries: [Grant]
    let revision: UUID?
  }

  fileprivate struct Grant: Codable, Equatable, Sendable {
    let key: Key
    let nonce: UUID?
    let sourceDigest: Data
    var policy: String
    var documentDigest: Data?
    var fingerprint: Data?
    var allowedBundles: [String]?
    var excludedBundles: [String]?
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
    switch command.source {
    case .inline: command.source = .inline(source)
    case .path:
      guard Command.Script.isAbsoluteExecutablePath(source)
      else { throw ConfigurationWriter.SaveError.unsupportedSource }

      command.source = .path(source)
    }
    try editWorkflow(at: address) {
      $0.commands[index] = .init(
        id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .script(command),
        legacyPayload: row.legacyPayload, inlineShellRevision: UUID(),
      )
    }
  }
}
