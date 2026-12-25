import Foundation
import KeyCodeSystem

extension InlineShellApproval {
  static func supportsKeyboardRoute(
    _ manual: Review, route: ConfigurationFile.ImportedKeyboardRoute,
  ) -> Bool {
    route.keys.count == 1 ||
      (manual.grant.nonce != nil && (route.keys.count == 2 || route.claimsSharedPrefix == true)) ||
      (manual.shortcutID != nil && route.keys.count == 2) ||
      ((manual.shortcutID != nil || manual.compiledAppleScript != nil) &&
        route.claimsSharedPrefix == true && route.keys.count == 3) ||
      (manual.compiledAppleScript != nil && route.claimsSharedPrefix == true && route.keys.count == 4) ||
      (manual.grant.nonce == nil && manual.shortcutID == nil && manual.compiledAppleScript == nil &&
        route.applicationScript?.script.meta.id == manual.commandID && route.keys.count == 2)
  }

  @MainActor static func reviewMultiCommandWorkflow(
    _ review: inout Review, manual: Review, workflow: ConfigurationDocument.Workflow,
    route: ConfigurationFile.ImportedKeyboardRoute,
  ) -> Bool {
    guard workflow.commands.count != 1 else { return true }

    if let applicationScript = workflow.originalApplicationScript, route.applicationScript == applicationScript,
       applicationScript.script.meta.id == manual.commandID, manual.grant.nonce == nil,
       manual.shortcutID == nil, manual.compiledAppleScript == nil {
      return route.keys.count == 2 && route.claimsSharedPrefix == true
    }
    guard workflow.commands.first?.id == manual.commandID, manual.usesLegacyDirectShell,
          let policy = keyboardPolicy(language: "copy-handoff/decimal-argv/v1", keys: route.keys),
          let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current(),
          let handoff = workflow.originalCopyHandoff(layout: layout), route.keys.count == 1,
          !route.allowedBundles.isEmpty else { return false }

    review.copyHandoff = handoff
    review.grant.policy = policy
    return true
  }
}
