import Configuration
import CryptoKit
import Foundation

struct MigrationReviewPresentation: Sendable {
  let preservedWorkflows: Int
  let withheldWorkflows: Int
  let keyboard: [Row]
  let manual: [Row]

  init(preservedWorkflows: Int, withheldWorkflows: Int, permissions: MigrationPermissionPreview) {
    self.preservedWorkflows = preservedWorkflows
    self.withheldWorkflows = withheldWorkflows
    let rows = permissions.rows.map(Row.init)
    keyboard = rows.filter { $0.id.kind == .keyboard }
    manual = rows.filter { $0.id.kind == .manual }
  }

  struct Row: Identifiable, Sendable {
    let id: MigrationPermissionPreview.Address
    let name: String
    let location: String
    let classification: MigrationPermissionPreview.Classification
    let requiresActivationProjection: Bool
    let projectedReceiptMatches: Bool?
    let before: [String]
    let after: [String]?

    var isIncluded: Bool { classification == .equivalent }

    init(_ row: MigrationPermissionPreview.Row) {
      id = row.id
      name = row.original.commandName
      location = [row.original.configurationName, row.original.groupName, row.original.workflowName]
        .joined(separator: " › ")
      classification = row.classification
      requiresActivationProjection = row.pending == nil && row.projected != nil
      projectedReceiptMatches = row.projected?.existingReceiptMatches
      before = Self.details(row.original)
      after = row.projected.map(Self.details)
    }

    private static func details(_ disclosure: MigrationPermissionPreview.Disclosure) -> [String] {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      let effects = try? encoder.encode(disclosure.orderedEffects)
      var details = ["Source:\n\(disclosure.source)", "Permission policy: \(disclosure.policy)"]
      if let execution = disclosure.execution { details.append("Workflow execution: \(execution)") }
      if let shortcut = disclosure.shortcutID { details.append("Apple Shortcut UUID: \(shortcut.uuidString)") }
      if let arguments = disclosure.executableShellArguments {
        details.append("Executable and literal arguments:\n\(argumentList(arguments))")
      }
      if let script = disclosure.compiledAppleScript {
        let digest = SHA256.hash(data: script.bytes).map { String(format: "%02x", $0) }.joined()
        details.append("Compiled AppleScript: \(script.path)\nSHA-256: \(digest)")
      }
      if let binding = disclosure.binding {
        details += keyboardDetails(binding, disclosure: disclosure, encoder: encoder)
      }
      if let scope = disclosure.keyboardScopeID { details.append("Keyboard scope ID: \(scope)") }
      if let binding = disclosure.savedKeyboardBinding,
         let data = try? encoder.encode(binding), let text = String(bytes: data, encoding: .utf8) {
        details.append("Saved keyboard binding:\n\(text)")
      }
      if let handoff = disclosure.copyHandoff {
        details.append(
          """
          Copy handoff: the first command produces a number. ⌘C copies the selection, then the shortcut waits \
          \(handoff.copy.meta.delay ?? 0) ms before passing that number to the final command. The helper can read \
          the clipboard.
          """,
        )
        details.append("Copy handoff arguments:\n\(argumentList(handoff.arguments))")
        details.append("Final template:\n\(handoff.finalSource)")
      }
      if disclosure.preventsReplay { details.append("Replay is blocked.") }
      if let effects, let text = String(bytes: effects, encoding: .utf8) {
        details.append("Ordered effects:\n\(text)")
      }
      return details
    }

    private static func argumentList(_ arguments: [String]) -> String {
      arguments.map(\.debugDescription).joined(separator: "\n")
    }

    private static func keyboardDetails(
      _ binding: ConfigurationFile.ImportedKeyboardRoute,
      disclosure: MigrationPermissionPreview.Disclosure,
      encoder: JSONEncoder,
    ) -> [String] {
      let keys = binding.keys.map { "\($0.display) (key code \($0.code), flags \($0.flags))" }.joined(separator: " → ")
      let scope = binding.allowedBundles.isEmpty ? "All applications" : binding.allowedBundles.joined(separator: ", ")
      var details = ["Shortcut: \(keys)", "Applies to: \(scope)"]
      if let excluded = binding.excludedBundleIdentifiers, !excluded.isEmpty {
        details.append("Except: \(excluded.joined(separator: ", "))")
      }
      if !disclosure.reservedLeaves.isEmpty {
        let leaves = disclosure.reservedLeaves.map(\.display).joined(separator: ", ")
        details.append("Family endings: \(leaves). A family may require separate permissions for its other endings.")
      }
      if binding.claimsSharedPrefix == true {
        details.append("Uses a shared prefix. This review gives no permission to activate that prefix.")
      }
      if let route = try? encoder.encode(binding), let text = String(bytes: route, encoding: .utf8) {
        details.append("Route and input rules:\n\(text)")
      }
      return details
    }
  }
}
