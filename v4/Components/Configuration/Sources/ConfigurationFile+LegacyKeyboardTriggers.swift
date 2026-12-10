import Commands
import Foundation
import KeyboardTriggers
import KeyCodeSystem

public extension ConfigurationFile {
  /// Review snapshot. The Service reconstructs it from the archived trigger and current layout before use.
  struct ImportedKeyboardRoute: Codable, Equatable, Sendable {
    public struct Key: Codable, Equatable, Sendable {
      public let display: String
      public let code: UInt16
      public let flags: UInt64

      public var signature: KeyboardTriggers.Signature { .init(keyCode: code, flags: flags) }
    }

    public let keys: [Key]
    public let bundleIdentifier: String?
  }

  var hasImportedKeyboardRoutes: Bool {
    configurations.contains { $0.groups.contains { $0.workflows.contains { $0.importedKeyboardRoute != nil } } }
  }

  func approvedImportedKeyboardRoutes(layout: KeyCodeSystem.Layout.LegacyShortcutLookup) -> [String: ImportedKeyboardRoute] {
    guard !requiresActivationReview, hasImportedKeyboardRoutes else { return [:] }

    return legacyKeyboardRoutes(layout: layout, requireMarker: true)
  }
}

extension ConfigurationFile {
  func importedKeyboardRootIsReserved(_ code: UInt16) -> Bool {
    configurations.contains { $0.groups.contains { group in
      group.isEnabled && group.workflows.contains { $0.isEnabled && $0.importedKeyboardRoute?.keys.first?.code == code }
    } }
  }

  mutating func migrateLegacyKeyboardTriggers() async {
    guard let layout = try? await KeyCodeSystem.Layout.LegacyShortcutLookup.current() else { return }

    let routes = legacyKeyboardRoutes(layout: layout, requireMarker: false)
    guard !routes.isEmpty else { return }

    for g in configurations[0].groups.indices {
      for w in configurations[0].groups[g].workflows.indices {
        let id = configurations[0].groups[g].workflows[w].id
        configurations[0].groups[g].workflows[w].importedKeyboardRoute = routes[id]
      }
    }
  }

  private func legacyKeyboardRoutes(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup, requireMarker: Bool,
  ) -> [String: ImportedKeyboardRoute] {
    guard configurations.count == 1, let configuration = configurations.first, configuration.legacyFields == nil else { return [:] }

    struct Claim {
      let id: String
      let bundle: String?
      let route: ImportedKeyboardRoute?
    }
    let counts = workflowIDCounts
    let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
    var claims: [KeyboardTriggers.Signature: [Claim]] = [:]
    var reservedCodes: Set<UInt16> = []
    let decoder = JSONDecoder()
    for group in configuration.groups where group.isEnabled {
      let scope = group.originalKeyboardScope
      for workflow in group.workflows where workflow.isEnabled {
        reservedCodes.formUnion([workflow.keyboardActivation?.keyCode, workflow.keyboardModeActivation?.keyCode,
                                 workflow.keyboardSequenceActivation?.chords.first?.keyCode, workflow.reviewedOriginalKeyCode].compactMap(\.self))
        guard let trigger = workflow.trigger else { continue }

        let data = Data(trigger.source.utf8)
        guard let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let value = envelope["keyboardShortcuts"] else { continue }

        let fields = value as? [String: Any]
        guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
              let raw = fields?["shortcuts"] as? [[String: Any]] ?? value as? [[String: Any]],
              let shortcuts = try? decoder.decode([KeyboardTriggers.SavedShortcut].self, from: JSONSerialization.data(withJSONObject: raw))
        else { return [:] }

        // v3 skips unresolved keys while building the cache. Reserve the first resolved root,
        // even when the incomplete route itself cannot migrate.
        let signatures = shortcuts.compactMap(compiler.signature)
        guard let root = signatures.first else { continue }

        if workflow.commands.contains(where: \.mayCreateWorkspaceBindings) {
          reservedCodes.insert(root.keyCode)
        }
        var route: ImportedKeyboardRoute?
        if envelope.count == 1, let fields, Set(fields.keys).isSubset(of: ["shortcuts", "allowRepeat"]),
           fields["allowRepeat"].map({ CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() }) ?? true,
           signatures.count == shortcuts.count, (1 ... 32).contains(signatures.count),
           signatures.allSatisfy({ $0.keyCode <= 50 }), raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) }),
           scope.supported, counts[workflow.id] == 1, !workflow.id.isEmpty, workflow.isOrdinaryOriginalKeyboardAction,
           workflow.applicationActivationBundleID == nil
        {
          let candidate = ImportedKeyboardRoute(keys: zip(shortcuts, signatures).map { shortcut, signature in
            .init(display: (shortcut.modifiers.map(\.rawValue) + [shortcut.key]).joined(separator: " "),
                  code: signature.keyCode, flags: signature.flags)
          }, bundleIdentifier: scope.bundle)
          if !requireMarker || workflow.importedKeyboardRoute == candidate { route = candidate }
        }
        claims[root, default: []].append(.init(id: workflow.id, bundle: scope.bundle, route: route))
      }
    }
    var result: [String: ImportedKeyboardRoute] = [:]
    for (root, family) in claims where !reservedCodes.contains(root.keyCode) {
      let scopes = Dictionary(grouping: family, by: \.bundle)
      guard scopes[nil] == nil || scopes.count == 1 else { continue }

      for overlapping in scopes.values {
        // Do not consume a prefix without every overlapping branch. Reject a whole family on
        // duplicate/terminal-prefix conflicts, including aliases that resolve to the same physical key.
        let paths = Set(overlapping.compactMap { $0.route?.keys.map(\.signature) })
        guard paths.count == overlapping.count,
              !paths.contains(where: { path in
                (1 ..< path.count).contains { paths.contains(Array(path.prefix($0))) }
              }) else { continue }

        for claim in overlapping { result[claim.id] = claim.route }
      }
    }
    return result
  }
}

private extension ConfigurationDocument.Group {
  var originalKeyboardScope: (supported: Bool, bundle: String?) {
    guard userModes == nil, legacyFields == nil else { return (false, nil) }
    guard let rule else { return (true, nil) }

    let data = Data(rule.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          [["allowedBundleIdentifiers"], ["bundleIdentifiers"]].contains(Set(fields.keys).subtracting(["id"])),
          let ids = (fields["allowedBundleIdentifiers"] ?? fields["bundleIdentifiers"]) as? [String],
          ids.count == 1, let id = ids.first, ConfigurationFile.isExactBundleID(id) else { return (false, nil) }

    return (true, id)
  }
}

private extension ConfigurationDocument.CommandRow {
  var mayCreateWorkspaceBindings: Bool {
    guard kind == "bundledCommand", let legacyPayload,
          let envelope = (try? JSONSerialization.jsonObject(with: Data(legacyPayload.source.utf8))) as? [String: Any],
          let body = envelope["bundledCommand"] as? [String: Any], let kinds = body["kind"] as? [String: Any] else { return false }

    return kinds["workspace"] != nil
  }
}

public extension ConfigurationDocument.Workflow {
  var importedOriginalWindowFocus: Command.WindowFocus? {
    guard commands.count == 1, let row = commands.first, row.isEffectivelyEnabled, row.legacyPayload != nil,
          let focus = row.editableWindowFocus,
          focus.kind == .moveFocusToNextWindowGlobal || focus.kind == .moveFocusToPreviousWindowGlobal,
          focus.meta.delay == nil, focus.meta.notification == nil, focus.meta.variableName == nil else { return nil }

    return focus
  }
}

private extension ConfigurationDocument.Workflow {
  var isOrdinaryOriginalKeyboardAction: Bool {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let command = commands.first, command.isEffectivelyEnabled, let payload = command.legacyPayload,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(payload.source.utf8)) else { return false }

    switch executionSupport {
    case .steps:
      if importedOriginalWindowFocus != nil { return true }
      guard let open = reviewedOriginalOpen, command.editableOpenAppCommand != nil else { return false }

      return open.command.meta.delay == nil && open.command.meta.notification == nil && open.command.meta.variableName == nil
    case .repeatLastWorkflow:
      guard case let .repeatLastWorkflow(meta) = command.content,
            let envelope = (try? JSONSerialization.jsonObject(with: Data(payload.source.utf8))) as? [String: Any],
            envelope.count == 1, let body = envelope["builtInCommand"] as? [String: Any], Set(body.keys) == ["kind", "meta"],
            let metadata = body["meta"] as? [String: Any], Set(metadata.keys).isSubset(of: ["id", "name", "enabled"]) else { return false }

      return meta.delay == nil && meta.notification == nil && meta.variableName == nil
    default: return false
    }
  }
}
