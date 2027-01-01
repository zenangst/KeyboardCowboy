import CryptoKit
import FileSystem
import Foundation

public extension InlineShellApproval {
  static func canFollowEditorEdits(_ review: Review) -> Bool {
    guard !review.keyboardRevocationOnly, let nonce = review.grant.nonce,
          !review.isInlineJXA, !review.usesLegacyDirectShell,
          review.executableShellArguments == nil, review.copyHandoff == nil,
          review.compiledAppleScript == nil, review.shortcutID == nil, !review.requiresPinnedKeyboardTarget,
          let file = review.document.file,
          let workflow = try? file.workflowForRun(review.workflowID, throughTrigger: review.binding != nil),
          hasUniqueShellRevision(nonce, in: file), Set(workflow.commands.map(\.id)).count == workflow.commands.count,
          let index = ConfigurationFile.uniqueIndex(review.commandID, in: workflow.commands),
          !workflow.hasPinnedUIChain else { return false }

    let row = workflow.commands[index]
    guard row.isEffectivelyEnabled, row.legacyPayload == nil, row.migrationReview == nil,
          row.migratedShellClaimDigest == nil,
          let shell = row.editableLiteralInlineShell, case .inline = shell.command.source else { return false }

    // Authored version-one single shortcuts can re-pin their literal source. Native files add no such pin.
    guard row.keyboardScriptDigest == nil ||
      (file.schemaVersion == ConfigurationFile.currentVersion && review.binding?.claimsSharedPrefix != true)
    else { return false }

    if review.binding != nil {
      return review.grant.fingerprint != nil && review.keyboardLayoutDigest != nil
    }
    return file.executionSupport(for: workflow).literalInlineShellCommandIDsRequiringApproval.contains(row.id)
  }

  /// Address the keyboard sidecar when the command no longer resolves to a keyboard route.
  static func keyboardRevocationReview(_ review: Review) -> Review {
    var removal = review
    removal.keyboardRevocationOnly = true
    return removal
  }

  /// The stored opt-in can outlive its current receipt. Check `isApproved` separately.
  static func followsEditorEdits(_ review: Review, at location: ConfigurationLocation) -> Bool {
    guard matches(review, location),
          let bytes = try? FileSystem.RevisionedFile.read(at: sidecar(for: location, review: review)),
          let stored = try? grants(from: bytes).first(where: { $0.key == review.grant.key })
    else { return false }

    return stored.durableID != nil && stored.policy.hasPrefix(durablePolicy)
  }
}

extension InlineShellApproval {
  /// Old readers ignore unknown fields but still require an exact policy match.
  private static let durablePolicy = "follows-editor-edits/v1/"
  private static let nativeSchemaPolicy = "schema-2/"

  static func receiptMatchesSchema(_ grant: Grant, of document: ConfigurationDocument) -> Bool {
    let policy = grant.policy.hasPrefix(durablePolicy) ? grant.policy.dropFirst(durablePolicy.count)
      : grant.policy[...]
    return policy.hasPrefix(nativeSchemaPolicy) == (document.file?.schemaVersion == ConfigurationFile.nativeVersion)
  }

  static func manualApprovalURL(at location: ConfigurationLocation) -> URL {
    location.url.deletingLastPathComponent().appending(path: "inline-shell-approvals.json")
  }

  static func hasUniqueShellRevision(_ revision: UUID, in file: ConfigurationFile) -> Bool {
    file.configurations
      .lazy
      .flatMap(\.groups)
      .flatMap(\.workflows)
      .flatMap(\.commands)
      .filter { $0.inlineShellRevision == revision }
      .prefix(2)
      .count == 1
  }

  static func durableGrant(for review: Review, id: UUID) throws -> Grant {
    try durableGrant(for: review, id: id, documentDigest: Data(SHA256.hash(data: review.revision)))
  }

  static func durableGrant(for review: Review, id: UUID, documentDigest: Data) throws -> Grant {
    guard canFollowEditorEdits(review) else { throw Failure.ineligibleDurableApproval }

    var grant = schemaBoundGrant(for: review)
    grant.policy = durablePolicy + grant.policy
    grant.documentDigest = documentDigest
    grant.durableID = id
    grant.durableLayout = review.keyboardLayoutDigest
    return grant
  }

  static func ordinaryGrant(for review: Review) -> Grant {
    var grant = review.grant
    if grant.durableID != nil {
      grant.policy = String(grant.policy.dropFirst(durablePolicy.count))
      grant.documentDigest = nil
      grant.durableID = nil
      grant.durableLayout = nil
    }
    return grant
  }

  static func schemaBoundGrant(for review: Review) -> Grant {
    var grant = ordinaryGrant(for: review)
    // Old readers also compare the exact policy, so they cannot accept this tag.
    let native = review.document.file?.schemaVersion == ConfigurationFile.nativeVersion
    if native, !grant.policy.hasPrefix(nativeSchemaPolicy) { grant.policy = nativeSchemaPolicy + grant.policy }
    return grant
  }
}
