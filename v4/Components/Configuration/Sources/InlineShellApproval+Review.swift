import Commands
import CryptoKit
import FileSystem
import Foundation
import KeyCodeSystem
import ScriptingFeature

public extension InlineShellApproval {
  struct CopyHandoff: Sendable {
    public let start: Command.Script
    public let copy: Command.KeyboardSequence
    public let finish: Command.Script
    public let arguments: [String]
    public let finalSource: String
    public let layout: KeyCodeSystem.Layout.LegacyShortcutLookup
  }

  enum Failure: Error {
    case wrongLocation, invalidStore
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

public extension InlineShellApproval.Review {
  var requiresPinnedKeyboardTarget: Bool {
    binding != nil &&
      (shortcutID != nil || compiledAppleScript != nil || binding?.prefixHoldMilliseconds != nil || binding?
        .isolatedShellContinuations != nil)
  }
}
