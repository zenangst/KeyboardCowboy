import Commands
import CryptoKit
import FileSystem
import Foundation
import KeyCodeSystem
import ScriptingFeature

public extension InlineShellApproval {
  @MainActor static func keyboardReview(
    in document: ConfigurationDocument, at location: ConfigurationLocation,
    workflow address: ConfigurationWriter.WorkflowAddress, commandID: String,
  ) -> Review? {
    guard let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current(),
          let context = ReviewContext(document: document, layout: layout) else { return nil }

    return keyboardReview(at: location, workflow: address, commandID: commandID, context: context)
  }

  struct CopyHandoff: Sendable {
    public let start: Command.Script
    public let copy: Command.KeyboardSequence
    public let finish: Command.Script
    public let arguments: [String]
    public let finalSource: String
    public let layout: KeyCodeSystem.Layout.LegacyShortcutLookup
  }

  enum Failure: Error {
    case wrongLocation, invalidStore, ineligibleDurableApproval
  }

  struct RevocationPreview: Sendable {
    public let commandID: String
    public let route: String
    public let scope: String
    public let affectedRoutes: [String]
  }

  internal static let jxaPolicy = "manual/inline-jxa/no-origin/v1"

  internal static func policy(for value: Source) -> String {
    if value.isInlineJXA { return jxaPolicy }
    let source = value.source
    let usesLegacyDirectShell = value.usesLegacyDirectShell
    let executableShellArguments = value.executableShellArguments
    let hasContextVariables = !usesLegacyDirectShell && executableShellArguments == nil &&
      !Command.ContextVariable.referenced(inShell: source).isEmpty
    return executableShellArguments != nil ? "shell-file/headless/path-trust/inherited-environment/v1" :
      hasContextVariables ? "literal-inline-shell/context-environment/v1" :
      usesLegacyDirectShell
      ? "legacy-direct-inline-shell/inherited-environment/v1"
      : "literal-inline-shell/no-host-interpolation/v1"
  }
}

extension InlineShellApproval {
  struct ReviewContext {
    let document: ConfigurationDocument
    let documentDigest: Data
    let layout: KeyCodeSystem.Layout.ShortcutLookup
    let layoutDigest: Data
    let routes: [String: ConfigurationFile.ImportedKeyboardRoute]

    init?(
      document: ConfigurationDocument, layout: KeyCodeSystem.Layout.ShortcutLookup, includeKeyboard: Bool = true,
    ) {
      guard let file = document.file, ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: document.source)
      else { return nil }

      self.document = document
      documentDigest = Data(SHA256.hash(data: document.source))
      self.layout = layout
      layoutDigest = layout.fingerprint
      routes = includeKeyboard && !file.requiresActivationReview
        ? file.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true) : [:]
    }
  }

  static func keyboardReview(
    at location: ConfigurationLocation,
    workflow address: ConfigurationWriter.WorkflowAddress, commandID: String, context: ReviewContext,
  ) -> Review? {
    guard let route = context.routes[address.workflowID],
          let manual = makeReview(
            in: context.document, at: location, workflow: address, commandID: commandID,
            keyboard: true, documentDigest: context.documentDigest,
          )
    else { return nil }

    return keyboardReview(manual, route: route, context: context, address: address)
  }

  static func externalFilesAreCurrent(_ review: Review) -> Bool {
    ([review.compiledAppleScript].compactMap(\.self) + review.siblingFiles).allSatisfy {
      (try? AppleScript.CompiledFileSnapshot(at: $0.path).bytes) == $0.bytes
    }
  }

  static func storedGrantMatches(_ stored: Grant?, review: Review, documentDigest: @autoclosure () -> Data) -> Bool {
    guard let stored, receiptMatchesSchema(stored, of: review.document) else { return false }

    if let id = stored.durableID {
      let digest = documentDigest()
      guard stored.documentDigest == digest, review.grant.durableID.map({ $0 == id }) ?? true else { return false }

      return stored == (try? durableGrant(for: review, id: id, documentDigest: digest))
    }
    guard review.grant.durableID == nil else { return false }

    if stored == schemaBoundGrant(for: review) { return true }

    // The editor reconstructs a fresh review even for a document-bound legacy grant.
    guard review.document.file?.schemaVersion == ConfigurationFile.currentVersion,
          review.permitsLegacyReceiptFallback else { return false }

    var legacy = review.grant
    legacy.fingerprint = nil
    legacy.documentDigest = documentDigest()
    return stored == legacy
  }
}

public extension InlineShellApproval.Review {
  var requiresPinnedKeyboardTarget: Bool {
    binding != nil &&
      (shortcutID != nil || compiledAppleScript != nil || binding?.prefixHoldMilliseconds != nil || binding?
        .isolatedShellContinuations != nil)
  }
}
