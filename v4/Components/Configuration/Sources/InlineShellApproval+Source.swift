import Commands
import CryptoKit
import FileSystem
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import ScriptingFeature

extension InlineShellApproval {
  struct Source {
    let source: String
    let compiled: AppleScript.CompiledFileSnapshot?
    let nonce: UUID?
    let usesLegacyDirectShell: Bool
    let executableShellArguments: [String]?
    let shortcutID: UUID?
    let isInlineJXA: Bool
  }

  static func reviewedSource(
    _ row: ConfigurationDocument.CommandRow, single: Bool, keyboard: Bool,
  ) -> Source? {
    guard !keyboard || row.editableInlineJXA == nil else { return nil }

    let shortcutID = keyboard ? row.keyboardShortcutTarget : nil
    let source: String
    var compiled: AppleScript.CompiledFileSnapshot?
    let nonce: UUID?
    let usesLegacyDirectShell: Bool
    var executableShellArguments: [String]?
    let isInlineJXA: Bool
    if !keyboard, let jxa = row.editableInlineJXA, let revision = row.inlineShellRevision {
      source = jxa
      nonce = revision
      usesLegacyDirectShell = false
      executableShellArguments = nil
      isInlineJXA = true
    } else if let shell = row.editableLiteralInlineShell, let revision = row.inlineShellRevision {
      source = shell.source
      nonce = revision
      isInlineJXA = false
      if case let .path(path) = shell.command.source {
        usesLegacyDirectShell = false
        executableShellArguments = [path]
      } else {
        usesLegacyDirectShell = row.nativeShell?.shellExecution == .direct || isDirect(row, source: source)
      }
    } else if single || (!keyboard && row.legacyPayload == nil), let snapshot = compiledFile(row) {
      compiled = snapshot
      source = snapshot.path
      nonce = nil
      usesLegacyDirectShell = false
      isInlineJXA = false
    } else if let shortcutID {
      source = shortcutID.uuidString
      nonce = nil
      usesLegacyDirectShell = false
      isInlineJXA = false
    } else if keyboard, let script = row.originalInlineAppleScript, case let .inline(original) = script.source {
      source = original
      nonce = nil
      usesLegacyDirectShell = false
      isInlineJXA = false
    } else { return nil }
    return Source(source: source, compiled: compiled, nonce: nonce, usesLegacyDirectShell: usesLegacyDirectShell,
                  executableShellArguments: executableShellArguments, shortcutID: shortcutID, isInlineJXA: isInlineJXA)
  }

  private static func isDirect(_ row: ConfigurationDocument.CommandRow, source: String) -> Bool {
    guard let payload = row.legacyPayload,
          let archived = ConfigurationDocument.CommandRow.retainedLiteralInlineShell(payload),
          case let .inline(original) = archived.source, original.utf8.elementsEqual(source.utf8) else { return false }

    return Command.Script.legacyDirectInlineArguments(source) != nil
  }

  private static func compiledFile(_ row: ConfigurationDocument.CommandRow) -> AppleScript.CompiledFileSnapshot? {
    guard let script = row.reviewedAppleScriptFile, case let .path(path) = script.source else { return nil }

    return try? AppleScript.CompiledFileSnapshot(at: path)
  }

  static func keyboardLanguage(_ review: Review) -> String {
    let hasContextVariables = !review.usesLegacyDirectShell && review.executableShellArguments == nil &&
      !Command.ContextVariable.referenced(inShell: review.source).isEmpty
    return if review.shortcutID != nil {
      "shortcut-uuid/once"
    } else if review.compiledAppleScript != nil {
      "compiled-applescript/no-origin/once"
    } else if review.isKeyboardAppleScript {
      "regular-inline-applescript"
    } else if review.executableShellArguments != nil {
      "executable-shell-path"
    } else if review.usesLegacyDirectShell {
      "legacy-direct-inline-shell"
    } else if hasContextVariables {
      "literal-inline-shell/context-environment"
    } else { "literal-inline-shell" }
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

  struct Fingerprint: Encodable {
    let execution: String?
    let trigger: LegacyJSON?
    let keyboardBinding: KeyboardTriggers.Binding?
    let row: ConfigurationDocument.CommandRow
    let handoff: [ConfigurationDocument.CommandRow]?
    let route: ConfigurationFile.ImportedKeyboardRoute
    let groupRule: LegacyJSON?
    let applicationScope: ConfigurationDocument.Group.ApplicationScope?
    let groupEnabled: Bool
    let reserved: [ConfigurationFile.ImportedKeyboardRoute.Key]
  }

  static func fingerprint(_ input: Fingerprint) -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let bytes = try? encoder.encode(input) else { return nil }

    return Data(SHA256.hash(data: bytes))
  }
}
