import Commands
import Foundation
import KeyCodeSystem
import Migration

extension ConfigurationWriter {
  /// Upgrade stored v4 rows without persisting unrelated reader projections.
  @concurrent static func prepareNativeUpgrade(
    _ source: Data, layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) async throws -> Data {
    var file = try JSONDecoder().decode(ConfigurationFile.self, from: source)
    guard file.schemaVersion == ConfigurationFile.currentVersion,
          file.hasValidTriggerBindings,
          try canRoundTrip(source, as: file.encoded()) else { throw SaveError.unsupportedSource }

    // Consult only the reader's existing exact projections. Persist a row only if conversion succeeds.
    let projected = try ConfigurationReader.reparseRetainedCommands(in: source).map {
      try JSONDecoder().decode(ConfigurationFile.self, from: $0)
    }
    let before = projected ?? file
    file.migrateNativeCommands(layout: layout, projected: projected)
    try file.reconcileDisabledSiblings(previous: before, layout: layout)
    try file.migratePairedToggles(previous: before, layout: layout)
    return try file.encoded()
  }
}

private extension ConfigurationFile {
  mutating func migratePairedToggles(previous: Self, layout: KeyCodeSystem.Layout.ShortcutLookup) throws {
    guard configurations.count == 1, let ids = legacyUserModeIDs[configurations[0].id] else { return }

    let before = self
    lazy var proposals = previous.legacyKeyboardRoutes(layout: layout, requireMarker: false)
    lazy var counts = previous.workflowIDCounts
    var changed = false
    for g in configurations[0].groups.indices {
      for w in configurations[0].groups[g].workflows.indices {
        var workflow = configurations[0].groups[g].workflows[w]
        guard !workflow.hasExplicitActivation, let row = workflow.commands.first,
              case .unsupported = row.content, row.migrationReview == nil,
              row.inlineShellRevision == nil, row.keyboardScriptDigest == nil,
              let mode = row.validatedMode(in: ids, allowOpaqueToggle: true),
              counts[workflow.id] == 1, proposals[workflow.id]?.modeSwitch != nil else { continue }

        workflow.commands[0] = .init(id: row.id, name: row.name, isEnabled: row.isEnabled,
                                     kind: "userMode", content: mode)
        // The paired shortcut is atomic. Ordinary execution would also expose the two steps separately.
        workflow.preventsManualExecution = true
        configurations[0].groups[g].workflows[w] = workflow
        changed = true
      }
    }
    guard changed else { return }

    requiresActivationReview = true
    try before.verifyClaimPeers(in: self, excluding: [], layout: layout)
  }
}

extension ConfigurationDocument.CommandRow {
  func migratedNativeCommand(
    shortcuts: V3ShortcutCommand? = nil, modeIDs: Set<String> = [], rows: [Self] = [],
  ) -> Self? {
    guard legacyPayload != nil, !hasConflictingIdentity, migrationReview == nil
    else { return nil }

    if kind == "scriptCommand" {
      if let native = migratedShell(allowEditedSingle: rows.count == 1) ?? migratedInlineAppleScript { return native }
      if let file = migratedAppleScriptFile(standalone: rows.count == 1) { return file }
      return rows.count == 1 ? migratedInlineJXA : nil
    }
    guard inlineShellRevision == nil else { return nil }

    // The initial match precedes both right clicks. Neither later menu target is proven.
    if kind == "uiElementCommand", rows.count == 6, rows[0].id == id, Set(rows.map(\.id)).count == rows.count,
       case let .mouse(left) = rows[1].content, case .click = left.kind,
       case let .mouse(first) = rows[2].content, case .rightClick = first.kind,
       case let .mouse(second) = rows[3].content, case .rightClick = second.kind,
       rows.suffix(2).allSatisfy({
         guard case let .uiElement(match) = $0.content else { return false }

         return match.role == .wildcard && match.property == .title
       }), case let .uiElement(match) = content, match.role == .wildcard, match.property == .description {
      return migratedButton()
    }

    return migratedAction(shortcuts: shortcuts, modeIDs: modeIDs)
  }

  private func migratedAction(shortcuts: V3ShortcutCommand?, modeIDs: Set<String>) -> Self? {
    switch kind {
    case "systemCommand" where canMigrateSystemAction,
         "applicationCommand" where canMigrateApplication,
         "textCommand" where canMigrateText,
         "mouseCommand" where editableMouseClick != nil,
         "menuBarCommand" where editableMenuBarCommand != nil:
      break

    case "builtInCommand": return migratedBuiltIn(modeIDs: modeIDs)

    case "bundledCommand": return migratedTidy

    case "openCommand":
      guard let command = editableOpenCommand,
            preservesSavedNotification(command.meta, kind: "openCommand") else { return nil }

    case "runShortcut":
      guard let command = editableRunShortcut else { return nil }

      let target = shortcuts?.resolve(command) ?? command
      return .init(id: id, name: name, isEnabled: isEnabled, kind: kind, content: .shortcut(target))

    default: if !canMigrateWindow { return migratedKeyboardOutput }
    }

    return .init(id: id, name: name, isEnabled: isEnabled, kind: kind, content: content)
  }

  private var migratedTidy: Self? {
    guard case let .windowTidy(current) = content, current.rules.allSatisfy(\.isValid),
          let saved = archivedTidy, saved.meta.id == id,
          current.planID == nil || current.planID == saved.planID else { return nil }

    let tidy = Command.WindowTidy(planID: saved.planID, rules: current.rules, meta: current.meta)
    return .init(id: id, name: name, isEnabled: isEnabled, kind: kind, content: .windowTidy(tidy))
  }

  private func migratedBuiltIn(modeIDs: Set<String>) -> Self? {
    if isPlainRepeatLast {
      return .init(id: id, name: name, isEnabled: isEnabled, kind: "repeatLastWorkflow", content: content)
    }
    if let panel = archivedKeyboardPanel {
      return .init(id: id, name: name, isEnabled: isEnabled, kind: "keyboardPanel", content: panel)
    }
    guard let mode = validatedMode(in: modeIDs) else { return nil }

    return .init(id: id, name: name, isEnabled: isEnabled, kind: "userMode", content: mode)
  }

  private var canMigrateWindow: Bool {
    guard let kind, !id.isEmpty else { return false }

    switch (kind, content) {
    case ("windowFocusCommand", .windowFocus):
      return canRoundTripLegacyPayload(kind, as: Command.WindowFocus.self, accepting: { $0.meta.id == id })
    case ("windowTilingCommand", .windowTiling):
      return canRoundTripLegacyPayload(kind, as: Command.WindowTiling.self, accepting: { $0.meta.id == id })
    case let ("windowManagementCommand", .windowManagement(command)):
      return command.kind.isValid && archivedWindowManagement?.meta.id == id
    default: return false
    }
  }

  private var canMigrateApplication: Bool {
    guard let legacyPayload, case let .application(command) = content, command.meta.id == id else { return false }

    let bytes = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let original = try? V3ApplicationCommand.archivedApplication(from: bytes),
          original.meta.id == id else { return false }

    if command.action == .peek {
      return ConfigurationFile.isKeyboardPeekTarget(command.application.bundleIdentifier)
        && command.modifiers.isSubset(of: ConfigurationFile.keyboardPeekModifiers)
    }
    return command.supportsManualExecution
  }

  private var canMigrateText: Bool {
    guard let legacyPayload, let current = editableTextInsertion,
          current.isValid, !current.input.isEmpty else { return false }

    let bytes = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let original = try? V3TextCommand.archivedText(from: bytes),
          case let .insertText(insertion) = original.kind else { return false }

    return insertion.meta.id == id
  }

  var migratedKeyboardOutput: Self? {
    guard kind == "keyboardCommand" || kind == "keyboardSequence", let legacyPayload,
          !id.isEmpty, !hasConflictingIdentity, migrationReview == nil, inlineShellRevision == nil else { return nil }

    let bytes = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: bytes),
          let original = try? V3KeyboardCommand.nativeOutput(from: bytes) else { return nil }

    let nativeKind: String
    switch (original, content) {
    case let (.keyboardSequence(source), .keyboardSequence(current)):
      // A v4 physical-key edit (including a held-layer remap) supersedes the old output.
      guard source == current || (kind == "keyboardSequence" && editableKeyboardSequence != nil) else { return nil }

      nativeKind = "keyboardSequence"
    case let (.inputSource(source), .inputSource(current)):
      guard source.meta == current.meta, current.isValid else { return nil }

      nativeKind = "inputSourceCommand"
    default: return nil
    }
    return .init(id: id, name: name, isEnabled: isEnabled, kind: nativeKind, content: content)
  }
}

extension ConfigurationFile {
  /// Only an existing unreviewed mode-launch proposal can consume this background Peek.
  mutating func migrateGuardedPeeks(layout: KeyCodeSystem.Layout.ShortcutLookup) {
    guard configurations.count == 1 else { return }

    lazy var proposals = legacyKeyboardRoutes(layout: layout, requireMarker: false)
    lazy var counts = workflowIDCounts
    for g in configurations[0].groups.indices {
      let group = configurations[0].groups[g]
      guard group.hasUserModes else { continue }

      for (w, workflow) in group.workflows.enumerated() {
        guard let index = workflow.commands.lastIndex(where: \.isEffectivelyEnabled),
              let native = workflow.guardedPeek(at: index, layout: layout),
              counts[workflow.id] == 1, proposals[workflow.id]?.modeLaunch != nil else { continue }

        configurations[0].groups[g].workflows[w].commands[index] = native
        requiresActivationReview = true
      }
    }
  }

  /// Explicit upgrade only. A changed snapshot is never ready to activate.
  mutating func migrateNativeCommands(layout: KeyCodeSystem.Layout.ShortcutLookup, projected: Self? = nil) {
    let before = projected ?? self
    let previous = before.approvedImportedKeyboardRoutes(layout: layout)
    let modes = legacyUserModeIDs
    var reviews = Set<String>()
    for c in configurations.indices {
      let modeIDs = modes[configurations[c].id] ?? []
      for g in configurations[c].groups.indices {
        for w in configurations[c].groups[g].workflows.indices {
          let workflow = before.configurations[c].groups[g].workflows[w]
          let rows = workflow.commands
          let marker = workflow.importedKeyboardRoute
          // Never revive a stale marker by removing its original evidence.
          guard Set(rows.map(\.id)).count == rows.count,
                marker?.hasArchiveBoundBridge != true || !rows.contains(where: { $0.kind == "scriptCommand" }),
                marker?.systemAction == nil || workflow.originalSystemAction != nil,
                (marker?.requiresPriorOwner != true && !rows.contains(where: { $0.kind == "uiElementCommand" })) ||
                marker == nil || previous[workflow.id] == marker
          else { continue }

          let buttons = workflow.migratedUIElements
          for index in rows.indices {
            guard let native = buttons?[index] ?? rows[index].migratedNativeCommand(modeIDs: modeIDs, rows: rows)
            else { continue }

            if let marker, marker.windowFocusKind == nil,
               let focus = workflow.importedOriginalWindowFocus {
              guard previous[workflow.id] == marker else { continue }

              configurations[c].groups[g].workflows[w].importedKeyboardRoute?.windowFocusKind = focus.kind
            }
            configurations[c].groups[g].workflows[w].commands[index] = native
            if marker != nil { reviews.insert(workflow.id) }
            requiresActivationReview = true
          }
        }
      }
    }
    guard !reviews.isEmpty, configurations.count == 1 else { return }

    stageRouteReviews(reviews, previous: previous, layout: layout)
  }

  private mutating func stageRouteReviews(
    _ reviews: Set<String>, previous: [String: ImportedKeyboardRoute], layout: KeyCodeSystem.Layout.ShortcutLookup,
  ) {
    // Stage a review only when the previously valid winner differs solely in its command digest.
    let proposed = legacyKeyboardRoutes(layout: layout, requireMarker: false)
    for g in configurations[0].groups.indices {
      for w in configurations[0].groups[g].workflows.indices {
        let workflow = configurations[0].groups[g].workflows[w]
        guard reviews.contains(workflow.id), var old = previous[workflow.id], old == workflow.importedKeyboardRoute,
              let route = proposed[workflow.id], route != old else { continue }

        if old.keyboardPairDigest != nil, let digest = route.keyboardPairDigest { old.keyboardPairDigest = digest }
        if old.menuNoticeDigest != nil, let digest = route.menuNoticeDigest { old.menuNoticeDigest = digest }
        if old.textDigest != nil, let digest = route.textDigest { old.textDigest = digest }
        old.updateReviewedCommands(from: route)
        if let tidy = route.reviewedTidy, old.reviewedTidy?.planID == nil,
           old.reviewedTidy?.rules == tidy.rules, old.reviewedTidy?.meta == tidy.meta {
          old.reviewedTidy = tidy
        }
        guard old == route else { continue }

        configurations[0].groups[g].workflows[w].importedKeyboardRoute = route
      }
    }
  }
}

private extension ConfigurationFile.ImportedKeyboardRoute {
  var hasArchiveBoundBridge: Bool {
    wrapperOpen != nil || focusBridge != nil || spaceBridge != nil || desktopFallback != nil ||
      dismissalBridgeDigest != nil
  }

  var requiresPriorOwner: Bool {
    windowSwitcherDigest != nil || navigationMacro != nil || reviewedTidy != nil || reviewedButton != nil ||
      sheetHandoff != nil || buttonPredicate != nil
  }

  mutating func updateReviewedCommands(from route: Self) {
    if buttonPredicate != nil, buttonPredicateDigest == nil { buttonPredicateDigest = route.buttonPredicateDigest }
    if let sheet = sheetHandoff, sheet.button.predicateID == nil, let id = route.sheetHandoff?.button.predicateID {
      var button = sheet.button
      button.predicateID = id
      sheetHandoff = .init(menu: sheet.menu, button: button)
    }
    if reviewedButton?.predicateID == nil { reviewedButton?.predicateID = route.reviewedButton?.predicateID }
    if followUpButton?.predicateID == nil { followUpButton?.predicateID = route.followUpButton?.predicateID }
    if windowSwitcherDigest != nil, let digest = route.windowSwitcherDigest { windowSwitcherDigest = digest }
    if let macro = route.navigationMacro, navigationMacro?.remove == macro.remove { navigationMacro = macro }
  }
}
