import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

public extension KeyboardTriggers.Signature {
  init(keyCode: UInt16, workflowModifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier]) {
    let flags = workflowModifiers.reduce(into: CGEventFlags()) { flags, modifier in
      switch modifier {
      case .command: flags.insert(.maskCommand)
      case .control: flags.insert(.maskControl)
      case .option: flags.insert(.maskAlternate)
      case .shift: flags.insert(.maskShift)
      case .function: flags.insert(.maskSecondaryFn)
      }
    }
    self.init(keyCode: keyCode, flags: flags.rawValue)
  }
}

public extension ConfigurationFile {
  var hasImportedKeyboardRoutes: Bool {
    configurations.contains { $0.groups.contains { $0.workflows.contains { $0.importedKeyboardRoute != nil } } }
  }

  func approvedImportedKeyboardRoutes(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    sharedRule: ((KeyboardTriggers.Rule) -> Void)? = nil,
  ) -> [String: ImportedKeyboardRoute] {
    guard !requiresActivationReview, hasImportedKeyboardRoutes else { return [:] }

    return legacyKeyboardRoutes(layout: layout, requireMarker: true, sharedRule: sharedRule)
  }

  /// Runtime only. Never turn an inactive fallback into an unconditional import or shell proposal.
  func inactiveModeFallbacks(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    approved: [String: ImportedKeyboardRoute],
  ) -> [String: (route: ImportedKeyboardRoute, mode: String)] {
    guard !requiresActivationReview, configurations.count == 1,
          let configuration = configurations.first else { return [:] }

    let candidates = fallbackCandidates(in: configuration, approved: approved)
    guard !candidates.isEmpty else { return [:] }

    let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
    let counts = workflowIDCounts
    var owners: [KeyboardTriggers.Signature: [String]] = [:]
    var view = self
    for (g, group) in configuration.groups.enumerated() {
      guard group.isEnabled, group.rule == nil, group.userModes != nil,
            let mode = singleLegacyMode(group, configurationID: configuration.id),
            configuration.preferredImportedKeyboardGroupIDs?.contains(group.id) != true else { continue }

      for (w, row) in group.workflows.enumerated() where row.isEnabled && row.importedKeyboardRoute == nil {
        guard !row.id.isEmpty, counts[row.id] == 1, let trigger = row.trigger, row.legacyFields == nil,
              row.keyboardActivation == nil, row.keyboardSequenceActivation == nil,
              row.keyboardModeActivation == nil, row.reviewedOriginalKeyCode == nil,
              row.reviewedLayoutConversion == nil,
              !row.commands.contains(where: \.mayCreateWorkspaceBindings),
              let root = fallbackRoot(trigger, compiler: compiler), candidates.values.contains(root) else { continue }

        owners[root, default: []].append(mode)
        view.configurations[0].groups[g].workflows[w].isEnabled = false
      }
    }
    guard !owners.isEmpty else { return [:] }

    let projected = view.approvedImportedKeyboardRoutes(layout: layout)
    guard approved.allSatisfy({ projected[$0.key] == $0.value }) else { return [:] }

    var result: [String: (route: ImportedKeyboardRoute, mode: String)] = [:]
    for (id, route) in projected where approved[id] == nil {
      guard let root = candidates[id], let modes = owners[root], modes.count == 1 else { return [:] }

      result[id] = (route, modes[0])
    }
    return result
  }

  private func fallbackCandidates(
    in configuration: ConfigurationDocument.Configuration, approved: [String: ImportedKeyboardRoute],
  ) -> [String: KeyboardTriggers.Signature] {
    var candidates: [String: KeyboardTriggers.Signature] = [:]
    for row in configuration.groups.filter({ $0.isEnabled && $0.userModes == nil }).flatMap(\.workflows) {
      guard row.isEnabled, !row.commands.contains(where: \.hasConflictingIdentity), approved[row.id] == nil,
            let route = row.importedKeyboardRoute, route.keys.count == 1,
            route.claimsSharedPrefix != true, route.leaderKey != true, route.dispatchesRepeat != true,
            route.guardedIncomingPaths == nil, route.prefixHoldMilliseconds == nil, route.menuHoldDuration == nil,
            !route.peeksLastApplication,
            route.systemAction != nil || route.menuPassthrough == true || route.suppressForwardedRepeats == true
      else { continue }

      candidates[row.id] = route.keys.first?.signature
    }
    return candidates
  }

  private func fallbackRoot(
    _ trigger: LegacyJSON, compiler: KeyboardTriggers.Compiler,
  ) -> KeyboardTriggers.Signature? {
    let data = Data(trigger.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any], envelope.count == 1,
          let fields = envelope["keyboardShortcuts"] as? [String: Any], Set(fields.keys).isSubset(of: [
            "shortcuts",
            "allowRepeat",
            "passthrough",
          ]),
          fields.filter({ $0.key != "shortcuts" })
            .allSatisfy({ CFGetTypeID($0.value as CFTypeRef) == CFBooleanGetTypeID() }),
          let keys = fields["shortcuts"] as? [[String: Any]], keys.count == 1, Set(keys[0].keys).isSubset(of: [
            "id",
            "key",
            "modifiers",
          ]),
          let shortcut = try? JSONDecoder().decode(
            KeyboardTriggers.SavedShortcut.self,
            from: JSONSerialization.data(withJSONObject: keys[0]),
          ),
          let root = compiler.signature(for: shortcut) else { return nil }

    return root
  }

  /// Suggest a separately saved shortcut, never substitute a selection for script output.
  func selectionSearchAlternative(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) -> String? {
    guard let workflow = try? workflow(at: address), workflow.isEnabled, workflow.trigger != nil,
          workflow.execution == "serial", workflow.importedKeyboardRoute == nil,
          let group = configurations.first(where: { $0.id == address.configurationID })?
            .groups
            .first(where: { $0.id == address.groupID }),
          group.isEnabled, group.originalKeyboardScope.supported,
          group.originalKeyboardScope.bundle != nil else { return nil }

    let rows = workflow.commands.filter(\.isEffectivelyEnabled)
    guard rows.count == 3, rows[0].kind == "scriptCommand", case .unsupported = rows[0].content,
          case let .menuBar(menu) = rows[1].content, menu.application == nil, let path = menu.namedPath,
          case let .text(text) = rows[2].content, case let .insertText(insertion) = text.kind,
          insertion.mode == .instant, insertion.actions.isEmpty, insertion.input.hasPrefix("$"),
          let source = rows[0].legacyPayload?.source, let data = source.data(using: .utf8),
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let archive = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let script = archive["scriptCommand"] as? [String: Any], let meta = script["meta"] as? [String: Any],
          let variable = meta["variableName"] as? String, !variable.isEmpty,
          insertion.input == "$" + variable else { return nil }

    let peers = group.workflows.filter { peer in
      guard peer.isEnabled, peer.execution == "concurrent", peer.importedKeyboardRoute == nil,
            let first = peer.commands.first(where: \.isEffectivelyEnabled),
            case let .menuBar(other) = first.content else { return false }

      return other.namedPath == path
    }
    guard peers.count == 1, let peer = peers.first else { return nil }

    var preview = self
    let candidate = ConfigurationWriter.WorkflowAddress(
      configurationID: address.configurationID,
      groupID: group.id,
      workflowID: peer.id,
    )
    guard (try? preview.importOriginalKeyboardTrigger(at: candidate, layout: layout)) != nil,
          let route = try? preview.workflow(at: candidate).importedKeyboardRoute,
          route.concurrentSelection == true else { return nil }

    return """
    Review “\(peer.name)” (\(route.keys.map(\.display).joined(separator: " → "))) separately. It uses the same menu \
    and reads the current selection instead of script output. It does not replace or authorize this workflow.
    """
  }

  /// A newly imported prefix can make another group's saved shortcuts eligible for review.
  @concurrent func newlyAvailableKeyboardGroups(
    since previous: ConfigurationFile, layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) async -> (triggers: [String], scripts: [String]) {
    guard configurations.count == 1 else { return ([], []) }

    let before = previous.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    let after = legacyKeyboardRoutes(layout: layout, requireMarker: false)
    func sharedScripts(_ file: ConfigurationFile) -> Set<String> {
      // Compare post-review eligibility on copies only. This neither reads nor creates grants.
      var preview = file
      preview.requiresActivationReview = false
      let routes = preview.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
      return Set(routes.compactMap { $0.value.claimsSharedPrefix == true ? $0.key : nil })
    }
    let addedScripts = sharedScripts(self).subtracting(sharedScripts(previous))
    var triggers: [String] = []
    var scripts: [String] = []
    for group in configurations[0].groups {
      let added = group.workflows.contains { row in
        row.importedKeyboardRoute == nil && before[row.id] == nil && after[row.id] != nil
      }
      if added { triggers.append(group.name) }
      if group.workflows.contains(where: { addedScripts.contains($0.id) }) { scripts.append(group.name) }
    }
    return (triggers, scripts)
  }
}

extension ConfigurationFile {
  struct WorkflowRoot {
    let signature: KeyboardTriggers.Signature
    let bundle: String?
    let acceptsFnAlias: Bool

    init(
      code: UInt16,
      modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier],
      bundle: String?,
      acceptsFnAlias: Bool,
    ) {
      signature = .init(keyCode: code, workflowModifiers: modifiers)
      self.bundle = bundle
      self.acceptsFnAlias = acceptsFnAlias
    }

    func overlaps(_ route: ImportedKeyboardRoute) -> Bool {
      guard let root = route.keys.first?.signature.workflowSignature,
            root.keyCode == signature.keyCode else { return false }

      if let bundle,
         route.excludedBundleIdentifiers?
           .contains(bundle) == true ||
           (!route.allowedBundles.isEmpty && !route.allowedBundles.contains(bundle)) { return false }
      if route.replacement != nil, root.functionKeyFallbacks.contains(signature) { return true }
      return root.flags == signature
        .flags || (acceptsFnAlias && root.flags == (signature.flags | CGEventFlags.maskSecondaryFn.rawValue))
    }
  }

  func importedKeyboardRootIsReserved(_ root: WorkflowRoot) -> Bool {
    configurations.contains { $0.groups.contains { group in
      group.isEnabled && group.workflows
        .contains { $0.isEnabled && $0.importedKeyboardRoute.map(root.overlaps) == true }
    } }
  }

  mutating func migrateLegacyKeyboardTriggers() async {
    guard let layout = try? await KeyCodeSystem.Layout.LegacyShortcutLookup.current() else { return }

    let routes = legacyKeyboardRoutes(layout: layout, requireMarker: false).filter {
      !$0.value.isStandaloneHide && $0.value.menuNoticeDigest == nil && $0.value.modeLaunch == nil && $0.value
        .navigationMacro == nil && $0.value.desktopFallback == nil && !$0.value.peeksLastApplication && $0.value
        .claimsSharedPrefix != true && $0.value.overridesFunctionPrefix != true && $0.value
        .keyboardPairDigest == nil && $0.value.menuHoldDuration == nil &&
        $0.value.menuPassthrough == nil && $0.value.reviewedButton == nil && $0.value.buttonPredicate == nil && $0.value
        .sheetHandoff == nil && $0.value.reviewedResize == nil && $0.value.disableModeID == nil &&
        $0.value.focusBridge == nil && $0.value.spaceBridge == nil && !$0.value.isStandalonePlayback && $0.value
        .replacementNotification == nil && $0.value
        .suppressForwardedRepeats != true && !($0.value.replacement != nil && $0.value.guardedIncomingPaths != nil)
    }
    let held = legacyKeyboardRoutes(layout: layout, requireMarker: false, heldOnly: true)
    guard !routes.isEmpty || !held.isEmpty else { return }

    for g in configurations[0].groups.indices {
      for w in configurations[0].groups[g].workflows.indices {
        let id = configurations[0].groups[g].workflows[w].id
        if let route = routes[id], route.guardedIncomingPaths != nil,
           (route.windowFocusKind != nil && route.allowedBundles.isEmpty) || configurations[0].groups[g].workflows[w]
             .originalMenuBar != nil { continue }
        if routes[id]?.replacement != nil, configurations[0].groups[g].workflows[w].commands.count > 1 { continue }
        configurations[0].groups[g].workflows[w].importedKeyboardRoute = routes[id]
        if let route = held[id], let delay = configurations[0].groups[g].workflows[w].legacyLeaderDelay {
          configurations[0].groups[g].workflows[w].keyboardSequenceActivation = Self.heldSequence(route, delay: delay)
        }
      }
    }
  }

  static func heldSequence(
    _ route: ImportedKeyboardRoute, delay: Int,
  ) -> ConfigurationDocument.Workflow.KeyboardSequenceActivation {
    .init(
      chords: route.keys.map { .init(keyCode: $0.code, modifiers: []) },
      heldLeader: true,
      minimumHoldMilliseconds: delay,
    )
  }

  func legacyKeyboardRoutes(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup, requireMarker: Bool, heldOnly: Bool = false,
    shellOnly: Bool = false,
    sharedRule: ((KeyboardTriggers.Rule) -> Void)? = nil,
  ) -> [String: ImportedKeyboardRoute] {
    // Resolve script reservations before entering the large compiler stack frame.
    var reservations: [KeyboardTriggers.Rule] = []
    let installed = shellOnly ? approvedImportedKeyboardRoutes(layout: layout) { reservations.append($0) } : [:]
    let installedRoots = Set(
      installed.values
        .filter { $0.claimsSharedPrefix == true && !$0.isApplicationBridgeLeaf }
        .compactMap { $0.keys.first?.signature },
    )
    let file = applyingLayoutConversions(layout)
    guard file.configurations.count == 1, let configuration = file.configurations.first,
          configuration.legacyFields == nil else { return [:] }

    return LegacyKeyboardCompiler(
      file: file, configuration: configuration,
      layout: layout,
      requireMarker: requireMarker,
      heldOnly: heldOnly,
      shellOnly: shellOnly,
      installedRoots: installedRoots,
      reservations: reservations,
      sharedRule: sharedRule,
    ).compile()
  }
}
