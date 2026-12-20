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
    public internal(set) var additionalBundleIdentifiers: [String]?
    public var allowedBundles: [String] {
      (bundleIdentifier.map { [$0] } ?? []) + (additionalBundleIdentifiers ?? [])
    }

    public func matchesScope(_ bundle: String) -> Bool {
      (allowedBundles.isEmpty || allowedBundles.contains(bundle)) && excludedBundleIdentifiers?.contains(bundle) != true
    }

    public internal(set) var excludedBundleIdentifiers: [String]?
    public internal(set) var replacement: Key?
    public internal(set) var replacementNotification: Command.Metadata?
    public internal(set) var suppressForwardedRepeats: Bool?
    public internal(set) var keyTap: Key?
    public internal(set) var generatedKeyboardSequence: Command.KeyboardSequence?
    public internal(set) var reviewedButton: Command.UIElement?
    public internal(set) var buttonPredicate: Command.UIElement.ButtonPredicate?
    /// Keep the two commands out of each inline route copy on the compiler's worker stack.
    public final class SheetHandoff: Codable, Equatable, Sendable {
      public let menu: Command.MenuBar
      public let button: Command.UIElement
      public var tabTitle: String? { button.role == .wildcard ? menu.namedPath?.last : nil }

      fileprivate init(menu: Command.MenuBar, button: Command.UIElement) {
        self.menu = menu
        self.button = button
      }

      public static func == (lhs: SheetHandoff, rhs: SheetHandoff) -> Bool {
        lhs.menu == rhs.menu && lhs.button == rhs.button
      }
    }

    public internal(set) var sheetHandoff: SheetHandoff?
    public internal(set) var modeSwitch: ModeSwitch?
    public internal(set) var windowSwitcherDigest: Data?
    public struct NavigationMacro: Codable, Equatable, Sendable {
      public let remove: Bool
      let digest: Data
    }

    public internal(set) var navigationMacro: NavigationMacro?
    public internal(set) var reviewedTidy: Command.WindowTidy?
    public internal(set) var followUpButton: Command.UIElement?
    public internal(set) var reviewedResize: Command.WindowManagement?
    public internal(set) var remainingResizes: [Command.WindowManagement]?
    public internal(set) var disableModeID: String?
    public internal(set) var requiredModeID: String?
    /// As with SheetHandoff, keep the payload out of the compiler's worker stack.
    public final class DesktopFallback: Codable, Equatable, Sendable {
      public let action: ConfigurationDocument.CommandRow.NavigationAction
      public let inactiveModeID: String
      let archiveDigest: Data

      init(action: ConfigurationDocument.CommandRow.NavigationAction, inactiveModeID: String, archiveDigest: Data) {
        self.action = action
        self.inactiveModeID = inactiveModeID
        self.archiveDigest = archiveDigest
      }

      public static func == (lhs: DesktopFallback, rhs: DesktopFallback) -> Bool {
        lhs.action == rhs.action && lhs.inactiveModeID == rhs.inactiveModeID && lhs.archiveDigest == rhs.archiveDigest
      }
    }

    public internal(set) var desktopFallback: DesktopFallback?
    public final class ModeLaunch: Codable, Equatable, Sendable {
      public let ownerID: String
      public let action: ConfigurationDocument.CommandRow.NavigationAction
      public let output: Key
      public let applications: [String]
      let digest: Data

      init(
        ownerID: String,
        action: ConfigurationDocument.CommandRow.NavigationAction,
        output: Key,
        applications: [String],
        digest: Data
      ) {
        self.ownerID = ownerID
        self.action = action
        self.output = output
        self.applications = applications
        self.digest = digest
      }

      public static func == (lhs: ModeLaunch, rhs: ModeLaunch) -> Bool {
        lhs.ownerID == rhs.ownerID && lhs.action == rhs.action && lhs.output == rhs.output &&
          lhs.applications == rhs.applications && lhs.digest == rhs.digest
      }
    }

    public internal(set) var modeLaunch: ModeLaunch?
    public var isStandalonePlayback: Bool { keys.count == 1 && generatedKeyboardSequence != nil }
    public internal(set) var playbackHoldDuration: Double?
    public internal(set) var guardedSharedPlayback: Bool?
    public var usesPlaybackEdges: Bool {
      dispatchesRepeat == true && (isStandalonePlayback || guardedSharedPlayback == true) }
    public internal(set) var newWindowTiling: Command.WindowTiling.Kind?
    public internal(set) var newWindowIncomingPath: [Key]?
    public internal(set) var dispatchesRepeat: Bool?
    public internal(set) var menuHoldDuration: Double?
    public internal(set) var menuPassthrough: Bool?
    public internal(set) var sharedMenuLeaf: Bool?
    public internal(set) var switchSpaceBundleIdentifier: String?
    public internal(set) var application: Command.Application?
    public var isStandaloneHide: Bool { keys.count == 1 && application?.action == .hide }
    public internal(set) var relocatedOpen: RelocatedOpen?
    public internal(set) var wrapperOpen: WrapperOpen?
    public var isApplicationBridgeLeaf: Bool { wrapperOpen != nil && keys.count == 3 }
    public internal(set) var applicationMenu: ApplicationMenu?
    public internal(set) var textDigest: Data?
    public internal(set) var keyboardPairDigest: Data?
    public internal(set) var concurrentMenus: Bool?
    public internal(set) var concurrentMenuKey: Bool?
    public internal(set) var concurrentSelection: Bool?
    public internal(set) var serialSelectionSearch: Bool?
    public internal(set) var concurrentKeys: Bool?
    public internal(set) var searchFieldText: String?
    public internal(set) var reopenPath: String?
    /// Retained for round-tripping old review markers; never projected for execution.
    public internal(set) var appFocus: Command.AppFocus?
    public internal(set) var systemAction: String?
    public var peeksLastApplication: Bool { systemAction == "activateLastApplication" }
    public internal(set) var overridesFunctionPrefix: Bool?
    public internal(set) var windowFocusKind: Command.WindowFocus.Kind?
    // Keep bridge payloads off the recursive route compiler's worker stack.
    public final class FocusBridge: Codable, Equatable, Sendable {
      public struct Incoming: Codable, Equatable, Sendable {
        public let prefix: Key
        public let bundle: String?
      }

      public let digest: Data
      public let incoming: [Incoming]

      init(digest: Data, incoming: [Incoming]) {
        self.digest = digest
        self.incoming = incoming
      }

      public static func == (lhs: FocusBridge, rhs: FocusBridge) -> Bool {
        lhs.digest == rhs.digest && lhs.incoming == rhs.incoming
      }
    }

    public internal(set) var focusBridge: FocusBridge?
    public final class SpaceBridge: Codable, Equatable, Sendable {
      public let action: ConfigurationDocument.CommandRow.NavigationAction
      let digest: Data

      init(action: ConfigurationDocument.CommandRow.NavigationAction, digest: Data) {
        self.action = action
        self.digest = digest
      }

      public static func == (lhs: SpaceBridge, rhs: SpaceBridge) -> Bool {
        lhs.action == rhs.action && lhs.digest == rhs.digest
      }
    }

    public internal(set) var spaceBridge: SpaceBridge?
    public internal(set) var prefixHoldMilliseconds: Int?
    public internal(set) var leaderKey: Bool?
    public internal(set) var guardedPrecedingKeys: [Key]?
    public internal(set) var scopedScriptPrefixes: [String: Key]?
    public internal(set) var guardedIncomingPaths: [[Key]]?
    public internal(set) var claimsSharedPrefix: Bool?
    public internal(set) var isolatedShellContinuations: [Key]?

    /// A scoped grant must not make previously unreachable global leaves runnable.
    public func isolatedShellRules(for reservation: KeyboardTriggers.Rule) -> [KeyboardTriggers.Rule] {
      guard let blocked = isolatedShellContinuations, !blocked.isEmpty, let bundleIdentifier, keys.count == 2,
            !reservation.isAvailable, reservation.allowedBundleIdentifiers == [bundleIdentifier],
            reservation.signature == keys[0].signature,
            reservation.continuation == [keys[1].signature] else { return [] }

      return ([keys[1]] + blocked).enumerated().map { index, leaf in
        .init(
          workflowID: reservation.workflowID,
          signature: reservation.signature,
          allowedBundleIdentifiers: [bundleIdentifier],
          continuation: [leaf.signature],
          allowRepeat: false,
          isAvailable: index == 0
        )
      }
    }

    public internal(set) var sharedDismissal: Command.Metadata?
    public internal(set) var sharedOpenNotification: Command.Metadata?
    public internal(set) var sharedOpenNotificationDetails: Command.Metadata?
    public internal(set) var dismissalBridgeDigest: Data?
    public internal(set) var menuNoticeDigest: Data?
    public internal(set) var retainWhileModifierHeld: Bool?
    public internal(set) var requiredSharedContinuations: [String]?
    public internal(set) var requiredSharedPrecedingKey: Key?

    fileprivate func expandsMenuScope(of saved: Self) -> Bool {
      guard sharedMenuLeaf == true,
            Set(excludedBundleIdentifiers ?? []).isStrictSubset(of: Set(saved.excludedBundleIdentifiers ?? []))
      else { return false }

      var previous = self
      previous.excludedBundleIdentifiers = saved.excludedBundleIdentifiers
      return previous == saved
    }
  }

  var hasImportedKeyboardRoutes: Bool {
    configurations.contains { $0.groups.contains { $0.workflows.contains { $0.importedKeyboardRoute != nil } } }
  }

  func approvedImportedKeyboardRoutes(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    sharedRule: ((KeyboardTriggers.Rule) -> Void)? = nil
  )
    -> [String: ImportedKeyboardRoute] {
    guard !requiresActivationReview, hasImportedKeyboardRoutes else { return [:] }

    return legacyKeyboardRoutes(layout: layout, requireMarker: true, sharedRule: sharedRule)
  }

  /// Runtime only. Never turn an inactive fallback into an unconditional import or shell proposal.
  func inactiveModeFallbacks(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    approved: [String: ImportedKeyboardRoute]
  )
    -> [String: (route: ImportedKeyboardRoute, mode: String)] {
    guard !requiresActivationReview, configurations.count == 1,
          let configuration = configurations.first else { return [:] }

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
    guard !candidates.isEmpty else { return [:] }

    let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
    let counts = workflowIDCounts
    var owners: [KeyboardTriggers.Signature: [String]] = [:]
    var view = self
    for (g, group) in configuration.groups.enumerated()
      where group.isEnabled && group.rule == nil && group.userModes != nil {
      guard let mode = singleLegacyMode(group, configurationID: configuration.id),
            configuration.preferredImportedKeyboardGroupIDs?.contains(group.id) != true else { continue }

      for (w, row) in group.workflows.enumerated() where row.isEnabled && row.importedKeyboardRoute == nil {
        guard !row.id.isEmpty, counts[row.id] == 1, let trigger = row.trigger, row.legacyFields == nil,
              row.keyboardActivation == nil, row.keyboardSequenceActivation == nil,
              row.keyboardModeActivation == nil, row.reviewedOriginalKeyCode == nil,
              row.reviewedLayoutConversion == nil,
              !row.commands.contains(where: \.mayCreateWorkspaceBindings) else { continue }

        let data = Data(trigger.source.utf8)
        guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
              let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any], envelope.count == 1,
              let fields = envelope["keyboardShortcuts"] as? [String: Any], Set(fields.keys).isSubset(of: [
                "shortcuts",
                "allowRepeat",
                "passthrough"
              ]),
              fields.filter({ $0.key != "shortcuts" })
                .allSatisfy({ CFGetTypeID($0.value as CFTypeRef) == CFBooleanGetTypeID() }),
              let keys = fields["shortcuts"] as? [[String: Any]], keys.count == 1, Set(keys[0].keys).isSubset(of: [
                "id",
                "key",
                "modifiers"
              ]),
              let shortcut = try? JSONDecoder().decode(
                KeyboardTriggers.SavedShortcut.self,
                from: JSONSerialization.data(withJSONObject: keys[0])
              ),
              let root = compiler.signature(for: shortcut), candidates.values.contains(root) else { continue }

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

  /// Suggest a separately saved shortcut, never substitute a selection for script output.
  func selectionSearchAlternative(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup
  ) -> String? {
    guard let workflow = try? workflow(at: address), workflow.isEnabled, workflow.trigger != nil,
          workflow.execution == "serial", workflow.importedKeyboardRoute == nil,
          let group = configurations.first(where: { $0.id == address.configurationID })?.groups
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
      workflowID: peer.id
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
      if group.workflows
        .contains(where: { $0.importedKeyboardRoute == nil && before[$0.id] == nil && after[$0.id] != nil }) {
        triggers.append(group.name)
      }
      if group.workflows.contains(where: { addedScripts.contains($0.id) }) { scripts.append(group.name) }
    }
    return (triggers, scripts)
  }

  mutating func importOriginalKeyboardTrigger(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup
  ) throws {
    let preview = try previewOriginalKeyboardTrigger(at: address, layout: layout)
    guard preview.newShellProposals.isEmpty else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    self = preview.file
  }

  struct ShellProposal: Equatable, Sendable {
    public let workflowID: String
    public let group: String
    public let name: String
    public let route: ImportedKeyboardRoute
  }

  /// Only the selected marker is staged. Additional proposals need disclosure, not execution grants.
  func previewOriginalKeyboardTrigger(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup
  ) throws -> (file: Self, newShellProposals: [ShellProposal]) {
    var copy = try stagingOriginalKeyboardTrigger(at: address, layout: layout)
    // Compare post-review eligibility, even when the document already has pending edits.
    var baseline = self
    baseline.requiresActivationReview = false
    copy.requiresActivationReview = false
    var shells = baseline.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    let after = copy.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    // A native review may retire its own automatic alternative, never another proposal.
    if !after.keys.contains(address.workflowID) { shells.removeValue(forKey: address.workflowID) }
    guard shells.allSatisfy({ after[$0.key] == $0.value })
    else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    copy.requiresActivationReview = true
    let added = Set(after.keys).subtracting(shells.keys)
    guard !added.isEmpty else { return (copy, []) }

    return try (copy, copy.newShellProposals(added, in: after, for: address))
  }

  @inline(never) private func newShellProposals(
    _ added: Set<String>,
    in after: [String: ImportedKeyboardRoute],
    for address: ConfigurationWriter.WorkflowAddress
  ) throws -> [ShellProposal] {
    guard !added.contains(address.workflowID), let selected = try workflow(at: address).importedKeyboardRoute,
          selected.claimsSharedPrefix == true else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    var proposals = [ShellProposal]()
    for group in configurations[0].groups {
      for peer in group.workflows where added.contains(peer.id) {
        guard let route = after[peer.id], route.claimsSharedPrefix == true,
              route.keys.first?.signature == selected.keys.first?.signature
        else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

        proposals.append(.init(workflowID: peer.id, group: group.name, name: peer.name, route: route))
      }
    }
    guard proposals.count == added.count else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    return proposals
  }

  /// Explicit alternative only. Never narrow a saved group or an existing review.
  func previewUnreservedTextOwner(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup
  ) throws -> Self {
    var copy = try stagingOriginalKeyboardTrigger(at: address, layout: layout, unreservedOnly: true)
    var baseline = self
    baseline.requiresActivationReview = false
    copy.requiresActivationReview = false
    guard copy.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true) ==
      baseline.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    copy.requiresActivationReview = true
    return copy
  }

  @inline(never) private func unreservedTextExclusions(
    for route: ImportedKeyboardRoute,
    in proposals: [String: ImportedKeyboardRoute]
  ) throws -> [String] {
    guard route.textDigest != nil, route.claimsSharedPrefix == true, route.keys.count == 2,
          route.allowedBundles.isEmpty, route.excludedBundleIdentifiers == nil,
          let peer = proposals.values.first(where: {
            $0.usesPlaybackEdges && $0.claimsSharedPrefix == true && $0.allowedBundles.isEmpty &&
              $0.keys.first?.signature == route.keys.first?.signature && $0.excludedBundleIdentifiers?.isEmpty == false
          }),
          let excluded = peer.excludedBundleIdentifiers
    else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    return excluded
  }

  /// Release workflow and route temporaries before compiling shell reservations on a worker stack.
  @inline(never) private func stagingOriginalKeyboardTrigger(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    unreservedOnly: Bool = false
  ) throws -> Self {
    let workflow = try workflow(at: address)
    @inline(never) func selectedRoute(in proposals: [String: ImportedKeyboardRoute]) throws -> ImportedKeyboardRoute {
      guard workflow.isEnabled, workflowIDCounts[workflow.id] == 1, workflow.importedKeyboardRoute == nil,
            workflow.reviewedOriginalKeyCode == nil,
            workflow.keyboardActivation == nil, workflow.keyboardSequenceActivation == nil,
            workflow.keyboardModeActivation == nil,
            var route = proposals[workflow.id]
      else {
        throw ConfigurationWriter.SaveError.unsupportedKeyboardShortcut
      }

      if unreservedOnly {
        route.excludedBundleIdentifiers = try unreservedTextExclusions(for: route, in: proposals)
      }
      return route
    }
    let route = try selectedRoute(in: legacyKeyboardRoutes(layout: layout, requireMarker: false))

    // A shared prefix may need joint review. Never silently arm a dormant sibling.
    var expected = legacyKeyboardRoutes(layout: layout, requireMarker: true)
    @inline(never) func stageSelection() throws -> Self {
      if let fallback = workflow.reviewedLayoutConversion?.globalFallback {
        expected[fallback.id]?.excludedBundleIdentifiers = [fallback.bundle]
      }
      guard expected.updateValue(route, forKey: workflow.id) == nil
      else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

      var copy = self
      try copy.editWorkflow(at: address) { $0.importedKeyboardRoute = route }
      return copy
    }
    let copy = try stageSelection()
    let path = route.keys.map(\.signature)
    var family: [KeyboardTriggers.Rule] = []
    let staged = copy.legacyKeyboardRoutes(layout: layout, requireMarker: true) { rule in
      if rule.signature == path.first { family.append(rule) }
    }
    guard staged == expected else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    if route.claimsSharedPrefix == true {
      let matcher = KeyboardTriggers.Matcher(rules: family)
      var scopes: [String?] = route.allowedBundles
      if scopes.isEmpty {
        let named = Set(family.flatMap { $0.allowedBundleIdentifiers.union($0.disallowedBundleIdentifiers) })
        scopes = [nil] + named.filter(route.matchesScope)
      }
      guard scopes.allSatisfy({ matcher.canReach(workflow.id, path: path, frontmostBundleIdentifier: $0) }) else {
        throw ConfigurationWriter.SaveError.keyboardShortcutConflict
      }
    }

    return copy
  }

  /// Explain a failed individual preview only when both separate reviews succeed in order.
  func keyboardPrefixReviewHint(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.ShortcutLookup
  ) -> String? {
    let proposals = legacyKeyboardRoutes(layout: layout, requireMarker: false)
    guard let selected = proposals[address.workflowID], let config = configurations.first else { return nil }

    var roots = Set((selected.guardedIncomingPaths ?? []).compactMap { $0.first?.signature })
    if selected.claimsSharedPrefix == true, let root = selected.keys.first { roots.insert(root.signature) }
    guard !roots.isEmpty else { return nil }

    for group in config.groups {
      for peer in group.workflows where peer.id != address.workflowID && peer.importedKeyboardRoute == nil {
        guard let route = proposals[peer.id], route.claimsSharedPrefix == true, let root = route.keys.first,
              roots.contains(root.signature) else { continue }

        let owner = ConfigurationWriter.WorkflowAddress(
          configurationID: config.id,
          groupID: group.id,
          workflowID: peer.id
        )
        guard let preview = try? previewOriginalKeyboardTrigger(at: owner, layout: layout),
              (try? preview.file.previewOriginalKeyboardTrigger(at: address, layout: layout)) != nil else { continue }

        return """
        The \(root.display) prefix needs a separate review. One option is “\(peer.name)” in “\(group.name)”. Only \
        import it if you want that workflow, then retry this shortcut. Nothing was imported.
        """
      }
    }
    return nil
  }

  /// Some held prefixes cannot activate until every sibling is reviewed together.
  func previewHeldShortcutFamily(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.ShortcutLookup
  ) throws -> (file: Self, shortcuts: [String]) {
    let selected = try workflow(at: address)
    let proposals = legacyKeyboardRoutes(layout: layout, requireMarker: false)
    guard let group = configurations.first?.groups.first(where: { $0.id == address.groupID }),
          selected.importedKeyboardRoute == nil, let owner = proposals[selected.id],
          owner.claimsSharedPrefix != true, owner.leaderKey == true || owner.prefixHoldMilliseconds != nil,
          !owner.allowedBundles.isEmpty,
          let root = owner.keys.first?.signature else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    var expected = legacyKeyboardRoutes(layout: layout, requireMarker: true)
    var copy = self
    var shortcuts: [String] = []
    for peer in group.workflows {
      guard let route = proposals[peer.id], route.keys.first?.signature == root,
            route.allowedBundles == owner.allowedBundles, route.leaderKey == owner.leaderKey,
            route.prefixHoldMilliseconds == owner.prefixHoldMilliseconds,
            route.claimsSharedPrefix != true else { continue }
      guard peer.isEnabled, peer.importedKeyboardRoute == nil, peer.reviewedOriginalKeyCode == nil,
            peer.keyboardActivation == nil, peer.keyboardModeActivation == nil, peer.keyboardSequenceActivation == nil,
            expected.updateValue(route, forKey: peer.id) == nil
      else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

      try copy.editWorkflow(at: .init(
        configurationID: address.configurationID,
        groupID: group.id,
        workflowID: peer.id
      )) {
        $0.importedKeyboardRoute = route
      }
      shortcuts.append("\(route.keys.map(\.display).joined(separator: " → ")) — \(peer.name)")
    }
    guard shortcuts.count > 1, copy.legacyKeyboardRoutes(layout: layout, requireMarker: true) == expected else {
      throw ConfigurationWriter.SaveError.keyboardShortcutConflict
    }

    copy.requiresActivationReview = true
    return (copy, shortcuts)
  }

  mutating func importOriginalKeyboardTriggers(
    in groupID: String,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup
  ) throws {
    guard configurations.count == 1, let g = Self.uniqueIndex(groupID, in: configurations[0].groups) else {
      throw ConfigurationWriter.SaveError.groupNotFound
    }

    let routes = legacyKeyboardRoutes(layout: layout, requireMarker: false)
    for w in configurations[0].groups[g].workflows.indices {
      let workflow = configurations[0].groups[g].workflows[w]
      guard let route = routes[workflow.id] else { continue }

      if let saved = workflow.importedKeyboardRoute, !route.expandsMenuScope(of: saved) { continue }

      configurations[0].groups[g].workflows[w].importedKeyboardRoute = route
      requiresActivationReview = true
    }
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
      acceptsFnAlias: Bool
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

  static func heldSequence(_ route: ImportedKeyboardRoute, delay: Int) -> ConfigurationDocument.Workflow
    .KeyboardSequenceActivation {
    .init(
      chords: route.keys.map { .init(keyCode: $0.code, modifiers: []) },
      heldLeader: true,
      minimumHoldMilliseconds: delay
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
      installed.values.filter { $0.claimsSharedPrefix == true && !$0.isApplicationBridgeLeaf }
        .compactMap { $0.keys.first?.signature }
    )
    return applyingLayoutConversions(layout).compileLegacyKeyboardRoutes(
      layout: layout,
      requireMarker: requireMarker,
      heldOnly: heldOnly,
      shellOnly: shellOnly,
      installedRoots: installedRoots,
      reservations: reservations,
      sharedRule: sharedRule
    )
  }

  private func compileLegacyKeyboardRoutes(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup, requireMarker: Bool, heldOnly: Bool, shellOnly: Bool,
    installedRoots: Set<KeyboardTriggers.Signature>, reservations: [KeyboardTriggers.Rule],
    sharedRule: ((KeyboardTriggers.Rule) -> Void)?,
  ) -> [String: ImportedKeyboardRoute] {
    guard configurations.count == 1, let configuration = configurations.first,
          configuration.legacyFields == nil else { return [:] }

    // Share the two large snapshots across scopes instead of stacking five inline copies per claim.
    final class Snapshots {
      let proposed: ImportedKeyboardRoute?
      let saved: ImportedKeyboardRoute?
      let fallback: LayoutConversion.GlobalFallback?

      init(
        _ proposed: ImportedKeyboardRoute?,
        _ saved: ImportedKeyboardRoute?,
        _ fallback: LayoutConversion.GlobalFallback?
      ) {
        self.proposed = proposed
        self.saved = saved
        self.fallback = fallback
      }
    }
    struct Claim {
      let id: String
      let bundle: String?
      let path: [KeyboardTriggers.Signature]?
      let preferred: Bool
      let eligibleScope: Bool
      let hasExactScope: Bool
      let snapshots: Snapshots
      var direct: Bool
      var route: ImportedKeyboardRoute? { direct ? snapshots.proposed : nil }
      let literalShell: Bool
      let hasScript: Bool
      let scriptPair: Bool
      let fixedOutput: Bool
      let scopedTerminal: Bool
      let globalOpen: Bool
      let sharedDestination: Bool
      var globalOpenSequence: ImportedKeyboardRoute? { globalOpen ? snapshots.proposed : nil }
      var sharedDestinationSequence: ImportedKeyboardRoute? { sharedDestination ? snapshots.proposed : nil }
      let functionDestination: Bool
      let applicationDestination: Bool
      let plainPrefix: Bool
      let delayedGlobalPair: Bool
      let timedFunctionDelay: Int?
      let controlDelay: Int?
      let keepsControlPrefix: Bool
      let allowsRepeat: Bool
      let unconditional: Bool
      let isMenu: Bool
      var marker: ImportedKeyboardRoute? { snapshots.saved }
      var menu: ImportedKeyboardRoute? { isMenu ? snapshots.proposed : nil }
    }
    let selection = configuration.preferredImportedKeyboardGroupIDs ?? []
    let unique = Set(selection)
    let validSelection = unique.count == selection.count && unique.allSatisfy { id in
      !id.isEmpty && Self.uniqueIndex(id, in: configuration.groups) != nil
    }
    let preferred: Set<String> = validSelection ? unique : []

    let counts = workflowIDCounts
    let compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
    var claims: [KeyboardTriggers.Signature: [Claim]] = [:]
    var timedReplacements: [String: ImportedKeyboardRoute] = [:]
    var modeExits: [String: ImportedKeyboardRoute] = [:]
    var modePairs: [String: ImportedKeyboardRoute] = [:]
    enum NativeBridge {
      case focus(Command.WindowFocus.Kind)
      case space(ConfigurationDocument.CommandRow.NavigationAction)
    }
    var nativeBridges: [String: (ImportedKeyboardRoute.Key, NativeBridge, Data)] = [:]
    var workspaceOwners: [UInt16: Set<String>] = [:]
    var modeClaims: [String: String] = [:]
    var lastAppPresses: [String: ImportedKeyboardRoute] = [:]
    var functionLeaves: [String: ImportedKeyboardRoute] = [:]
    var timedSequences: [String: ImportedKeyboardRoute] = [:]
    var timedControlLeaves: [String: ImportedKeyboardRoute] = [:]
    var nestedMenus: [String: ImportedKeyboardRoute] = [:]
    var globalFunctionPairs: [String: ImportedKeyboardRoute] = [:]
    var scopedButtons: [String: ImportedKeyboardRoute] = [:]
    var doublePlayback: [String: ImportedKeyboardRoute] = [:]
    var otherPrefixScopes: [KeyboardTriggers.Signature: Set<String?>] = [:]
    var wildcardContinuationScopes: Set<String?> = []
    var continuationScopes: [KeyboardTriggers.Signature: Set<String?>] = [:]
    var incomingWindowPaths: [KeyboardTriggers.Signature: [(bundle: String?, path: [ImportedKeyboardRoute.Key]?)]] = [:]
    var globalContinuations: [KeyboardTriggers.Signature: Set<String>] = [:]
    var precedingGlobalRoots: [KeyboardTriggers.Signature: Set<KeyboardTriggers.Signature>] = [:]
    var unguardableGlobalContinuations: Set<KeyboardTriggers.Signature> = []
    var complexContinuationScopes: [KeyboardTriggers.Signature: Set<String?>] = [:]
    var precedingKeys: [KeyboardTriggers.Signature: [ImportedKeyboardRoute.Key]] = [:]
    var scriptPrefixes: [KeyboardTriggers.Signature: [String: ImportedKeyboardRoute.Key]] = [:]
    var pinnedLeaves: Set<String> = []
    var uncertainPrefixes: [KeyboardTriggers.Signature: Set<String?>] = [:]
    var incomingPaths: [KeyboardTriggers.Signature: [(
      bundle: String?,
      path: [ImportedKeyboardRoute.Key]?,
      playback: [ImportedKeyboardRoute.Key]?,
      id: String
    )]] = [:]
    var scopedExactReplacements: [String: ImportedKeyboardRoute] = [:]
    var repeatingKeys: [String: ImportedKeyboardRoute] = [:]
    var standalonePlayback: [String: ImportedKeyboardRoute] = [:]
    var notifiedReplacements: [String: ImportedKeyboardRoute] = [:]
    var sharedPlayback: [String: ImportedKeyboardRoute] = [:]
    var timedPrefixes: [KeyboardTriggers.Signature: (bundle: String, key: ImportedKeyboardRoute.Key)] = [:]
    var reservedRoots: [WorkflowRoot] = []
    var reviewedCodes: Set<UInt16> = []
    var workspaceRootFlags: [UInt16: Set<UInt64>] = [:]
    let decoder = JSONDecoder()
    // Keep archive decoding and ownership resolution in separate worker-stack frames.
    @inline(never) func collectClaims() -> Bool {
      for group in configuration.groups where group.isEnabled {
        let scope = group.originalKeyboardScope
        for workflow in group.workflows where workflow.isEnabled {
          if let code = workflow.reviewedOriginalKeyCode { reviewedCodes.insert(code) }
          for chord in [workflow.keyboardActivation, workflow.keyboardModeActivation].compactMap(\.self) {
            reservedRoots.append(.init(
              code: chord.keyCode,
              modifiers: chord.modifiers,
              bundle: chord.bundleIdentifier,
              acceptsFnAlias: !(workflow.keyboardActivation?.consumesInput == true && workflow
                .keyboardPeek != nil)
            ))
          }
          if let sequence = workflow.keyboardSequenceActivation, let first = sequence.chords.first {
            reservedRoots.append(.init(
              code: first.keyCode,
              modifiers: first.modifiers,
              bundle: sequence.bundleIdentifier,
              acceptsFnAlias: false
            ))
          }
          guard let trigger = workflow.trigger else { continue }

          let data = Data(trigger.source.utf8)
          guard let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                let value = envelope["keyboardShortcuts"] else { continue }

          let fields = value as? [String: Any]
          guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
                let raw = fields?["shortcuts"] as? [[String: Any]] ?? value as? [[String: Any]],
                let shortcuts = try? decoder.decode(
                  [KeyboardTriggers.SavedShortcut].self,
                  from: JSONSerialization.data(withJSONObject: raw)
                )
          else { return false }

          // v3 skips unresolved keys while building the cache. Reserve the first resolved root,
          // even when the incomplete route itself cannot migrate.
          let signatures = shortcuts.compactMap(compiler.signature)
          guard let root = signatures.first else { continue }

          let sameModifiers = signatures.allSatisfy { $0.workflowSignature.flags == root.workflowSignature.flags }
          var incomingPath: [ImportedKeyboardRoute.Key]?
          @inline(never) func collectContinuations() -> Bool {
            var windowIncomingPath: [ImportedKeyboardRoute.Key]?
            // A global two-stroke continuation may change modifiers (e.g. Fn to Command).
            let playbackPrefix = group.rule == nil && !preferred.contains(group.id) && shortcuts.count == 2 &&
              shortcuts.allSatisfy { !$0.modifiers.isEmpty }
            var playbackPath: [ImportedKeyboardRoute.Key]?
            if !heldOnly, !shellOnly, envelope.count == 1, scope.supported, counts[workflow.id] == 1,
               let fields, (2 ... 3).contains(shortcuts.count), signatures.count == shortcuts.count,
               !signatures.dropFirst().contains(root),
               raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) }),
               playbackPrefix || signatures
                 .allSatisfy({ $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue }) ||
                 ((scope.bundle != nil || signatures.count == 2) && scope.claims.count == 1 && !preferred
                   .contains(group.id) &&
                   root.workflowSignature.flags != 0 && sameModifiers &&
                   (Set(fields.keys).isSubset(of: ["shortcuts", "allowRepeat"]) ||
                     (scope.bundle != nil && signatures.count == 2 && Set(fields.keys) == [
                       "shortcuts",
                       "holdDuration"
                     ]))) {
              let path: [ImportedKeyboardRoute.Key] = zip(shortcuts, signatures).map { shortcut, signature in
                .init(
                  display: (shortcut.modifiers.map(\.rawValue) + [shortcut.key]).joined(separator: " "),
                  code: signature.keyCode,
                  flags: signature.flags
                )
              }
              if Set(fields.keys).isSubset(of: ["shortcuts", "allowRepeat"]),
                 fields["allowRepeat"].map({ CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() }) ?? true {
                if playbackPrefix { playbackPath = path }
                if sameModifiers { incomingPath = path }
              } else if let bundle = scope.bundle, scope.claims.count == 1, !preferred.contains(group.id),
                        Set(fields.keys) == ["shortcuts", "holdDuration"], workflow.legacyLeaderDelay != nil,
                        path.count == 2 {
                timedPrefixes[signatures[1]] = (bundle, path[0])
              } else if scope.bundle != nil, scope.claims.count == 1, !preferred.contains(group.id),
                        Set(fields.keys) == ["shortcuts", "holdDuration"], workflow.legacyLeaderDelay != nil,
                        Set(signatures).count == 3 {
                windowIncomingPath = path
              }
            }
            if shortcuts.dropFirst()
              .contains(where: { $0.key == "any" }) { wildcardContinuationScopes.formUnion(scope.claims) }
            if shellOnly, !wildcardContinuationScopes.isEmpty { return false }
            for key in signatures.dropFirst() {
              continuationScopes[key, default: []].formUnion(scope.claims)
              if !heldOnly, !shellOnly {
                for bundle in scope.claims {
                  incomingPaths[key, default: []].append((bundle, incomingPath, playbackPath, workflow.id))
                  if key != root { incomingWindowPaths[key, default: []].append((
                    bundle,
                    key == signatures.last ? windowIncomingPath : nil
                  )) }
                }
              }
              if scope.claims.contains(nil) { globalContinuations[key, default: []].insert(workflow.id) }
              if key != root { otherPrefixScopes[key, default: []].formUnion(scope.claims) }
              if shellOnly {
                if scope.supported, scope.bundle != nil, !preferred.contains(group.id), envelope.count == 1,
                   shortcuts.count == 2, signatures.count == 2, key != root, let prefix = shortcuts.first,
                   !prefix.modifiers.isEmpty, let fields,
                   Set(fields.keys) == ["shortcuts"] ||
                   (Set(fields.keys) == ["shortcuts", "holdDuration"] && workflow.legacyLeaderDelay != nil),
                   raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) }) {
                  for bundle in scope.claims.compactMap(\.self) {
                    if let prior = scriptPrefixes[key]?[bundle], prior.signature != root {
                      uncertainPrefixes[key, default: []].insert(bundle)
                    }
                    scriptPrefixes[key, default: [:]][bundle] = .init(
                      display: (prefix.modifiers.map(\.rawValue) + [prefix.key]).joined(separator: " "),
                      code: root.keyCode,
                      flags: root.flags
                    )
                  }
                } else {
                  uncertainPrefixes[key, default: []].formUnion(scope.claims)
                }
              }
              if shellOnly, shortcuts.count == 2, signatures.count == 2, key != root,
                 let fields, Set(fields.keys).isSubset(of: ["shortcuts", "allowRepeat"]) ||
                 (scope.supported && scope.bundle != nil && envelope.count == 1 &&
                   Set(fields.keys) == ["shortcuts", "allowRepeat", "holdDuration"] &&
                   CFGetTypeID(fields["allowRepeat"] as CFTypeRef) == CFBooleanGetTypeID() &&
                   raw.allSatisfy { Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) } &&
                   fields["allowRepeat"] as? Bool == false && workflow.legacyLeaderDelay != nil),
                 let prefix = shortcuts.first {
                let preceding = ImportedKeyboardRoute.Key(
                  display: (prefix.modifiers.map(\.rawValue) + [prefix.key]).joined(separator: " "),
                  code: root.keyCode,
                  flags: root.flags
                )
                if precedingKeys[key]?.contains(where: { $0.signature == root }) != true {
                  precedingKeys[key, default: []].append(preceding)
                }
              } else if shellOnly {
                complexContinuationScopes[key, default: []].formUnion(scope.claims)
              }
            }
            if !heldOnly, !shellOnly, scope.claims.contains(nil), signatures.count > 1 {
              if signatures.count == shortcuts.count {
                precedingGlobalRoots[signatures[1], default: []].insert(root)
                unguardableGlobalContinuations.formUnion(signatures.dropFirst(2))
              } else {
                unguardableGlobalContinuations.formUnion(signatures.dropFirst())
              }
            }
            if workflow.commands.contains(where: \.mayCreateWorkspaceBindings) {
              workspaceOwners[root.keyCode, default: []].insert(workflow.id)
              workspaceRootFlags[root.keyCode, default: []].insert(shortcuts.count == 1 ? root.flags : 0)
              if shortcuts.count > 1, let terminal = signatures.last {
                workspaceOwners[terminal.keyCode, default: []].insert(workflow.id)
                // v3 also generates modified terminals after a workspace sequence's prefix.
                workspaceRootFlags[terminal.keyCode, default: []].insert(0)
              }
            }
            return true
          }
          guard collectContinuations() else { return false }

          @inline(never) func collectModeBindings() {
            if !heldOnly, !shellOnly, group.rule == nil, group.legacyFields == nil, !preferred.contains(group.id),
               counts[workflow.id] == 1, !workflow.id.isEmpty, envelope.count == 1, let fields,
               Set(fields.keys) == ["shortcuts", "allowRepeat"], let repeats = fields["allowRepeat"] as? NSNumber,
               CFGetTypeID(repeats) == CFBooleanGetTypeID(), !repeats.boolValue,
               shortcuts.count == 1, root.keyCode <= 50, !shortcuts[0].modifiers.isEmpty,
               Set(raw[0].keys).isSubset(of: ["id", "key", "modifiers"]),
               workflow.applicationActivationBundleID == nil, workflow.applicationCompanionActivation == nil {
              let display = (shortcuts[0].modifiers.map(\.rawValue) + [shortcuts[0].key]).joined(separator: " ")
              let key = ImportedKeyboardRoute.Key(display: display, code: root.keyCode, flags: root.flags)
              if let mode = singleLegacyMode(group, configurationID: configuration.id) {
                modeClaims[workflow.id] = mode
                if workflow.commands.filter(\.isEffectivelyEnabled).allSatisfy({ $0.kind == "keyboardCommand" }),
                   let digest = workflow.originalKeyboardPairDigest(layout: layout, allowTriple: false) {
                  modePairs[workflow.id] = .init(
                    keys: [key],
                    bundleIdentifier: nil,
                    requiredModeID: mode,
                    keyboardPairDigest: digest
                  )
                }
              } else if group.userModes == nil, root.flags & CGEventFlags.maskSecondaryFn.rawValue != 0,
                        workflow.keyboardActivation == nil, workflow.keyboardModeActivation == nil,
                        workflow.keyboardSequenceActivation == nil,
                        workflow.reviewedOriginalKeyCode == nil,
                        let archive = workflow.commands.first?.legacyPayload,
                        let bridge = workflow.focusBridgeKind.map(NativeBridge.focus) ?? workflow.spaceBridgeAction
                          .map(NativeBridge.space) {
                nativeBridges[workflow.id] = (key, bridge, Data(SHA256.hash(data: Data(archive.source.utf8))))
              }
            }
            if !heldOnly, !shellOnly, root.keyCode == kVK_Escape, root.workflowSignature.flags == 0,
               let bundle = scope.bundle, scope.claims.count == 1, counts[workflow.id] == 1,
               let mode = originalModeExit(group, workflow, configurationID: configuration.id) {
              modeExits[workflow.id] = .init(
                keys: [.init(display: shortcuts[0].key, code: root.keyCode, flags: root.flags)],
                bundleIdentifier: bundle,
                disableModeID: mode
              )
            }
          }
          collectModeBindings()
          var route: ImportedKeyboardRoute?
          let savedFocus = workflow.importedOriginalWindowFocus
          let ordinaryChord = scope.supported && shortcuts.count == 1 &&
            fields.map { Set($0.keys).isSubset(of: ["shortcuts", "allowRepeat"]) } == true
          let ordinaryScopedChord = ordinaryChord && scope.bundle != nil
          var hide = scope.bundle != nil && signatures.count == 2 ? workflow.originalHideApplication : nil
          if ordinaryScopedChord, scope.claims.count == 1, !shortcuts[0].modifiers.isEmpty,
             let command = workflow.originalHideApplication, command.application.bundleIdentifier == scope.bundle,
             let executable = Bundle(path: command.application.path)?.executableURL,
             FileManager.default.isExecutableFile(atPath: executable.path),
             (try? executable.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            hide = command
          }
          let relocation = ordinaryScopedChord && fields?["allowRepeat"] as? Bool == false && !shortcuts[0].modifiers
            .isEmpty
            ? workflow.validRelocation : nil
          let canResize = ordinaryChord && scope.claims.count == 1 && !shortcuts[0].modifiers.isEmpty
          let chain = canResize ? workflow.originalResizeChain : nil
          let resize = canResize ? chain?.first ?? workflow.originalEdgeResize : nil
          let scopedMenuSequence = scope.supported && scope.bundle != nil && scope.claims.count == 1 && (2 ... 3)
            .contains(shortcuts.count) &&
            fields.map { Set($0.keys).isSubset(of: ["shortcuts", "allowRepeat"]) } == true
          let buttonSequence = scopedMenuSequence && signatures.count == 2 && shortcuts.count == 2 &&
            root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue &&
            (signatures[1] == root || signatures[1].workflowSignature.flags == 0)
          let canPress = scope.claims.count == 1 && !shortcuts[0].modifiers
            .isEmpty && fields?["allowRepeat"] as? Bool != true
          let buttonPair = ordinaryScopedChord && canPress ? workflow.serialButtonPair : nil
          let button = (ordinaryScopedChord || buttonSequence) && canPress ? buttonPair?.0 ?? workflow
            .originalButton : nil
          let predicate = ordinaryScopedChord && canPress ? workflow.archivedButtonPredicate : nil
          let globalKeyPair = ordinaryChord && group.rule == nil && fields?["allowRepeat"] as? Bool == false &&
            workflow.commands.first(where: \.isEffectivelyEnabled)?.kind == "keyboardCommand"
          // v3 dispatches exact keyboard/menu-only runs before checking the hold scheduler.
          let timedSerial = workflow.execution == "serial" && scope.supported && scope.bundle != nil && shortcuts
            .count == 1 &&
            fields.map { Set($0.keys).isSubset(of: ["shortcuts", "allowRepeat", "holdDuration"]) } == true &&
            workflow.legacyLeaderDelay != nil && workflow.commands.filter(\.isEffectivelyEnabled).allSatisfy {
              $0.kind == "keyboardCommand" || $0.kind == "menuBarCommand"
            }
          let pair = (ordinaryScopedChord || scopedMenuSequence || globalKeyPair || timedSerial) && scope.claims
            .count == 1 && !shortcuts[0].modifiers.isEmpty
            ? workflow.originalKeyboardPairDigest(
              layout: layout,
              allowTriple: scope.bundle != nil,
              allowMenuHandoff: ordinaryScopedChord,
              nonRepeatingBundle: ordinaryScopedChord && fields?["allowRepeat"] as? Bool == false ? scope.bundle : nil
            ) : nil
          let sharedPair = pair != nil && scopedMenuSequence
          let controlDelay: Int? = {
            guard root.workflowSignature.flags == CGEventFlags.maskControl.rawValue, root.keyCode <= 50,
                  scope.supported, scope.bundle != nil, scope.claims.count == 1, envelope.count == 1, let fields,
                  Set(fields.keys).isSubset(of: ["shortcuts", "holdDuration", "allowRepeat", "keepLastPartialMatch"]),
                  ["allowRepeat", "keepLastPartialMatch"]
                    .allSatisfy({ key in
                      fields[key].map { CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() } ?? true }),
                  signatures.count == shortcuts.count, (2 ... 3).contains(signatures.count),
                  !signatures.dropFirst().contains(root),
                  raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) }) else { return nil }

            if fields["keepLastPartialMatch"] as? Bool == true {
              guard signatures.count == 2, sameModifiers, fields["allowRepeat"] as? Bool == false else { return nil }
            }
            if fields["holdDuration"] == nil { return 0 }
            guard let delay = workflow.legacyLeaderDelay, delay > 0 else { return nil }

            return delay
          }()
          let radioLeaf = (controlDelay ?? 0) > 0 && signatures
            .count == 2 && fields?["keepLastPartialMatch"] as? Bool == true
          let keypadText: Bool = {
            guard (controlDelay ?? 0) > 0, signatures.count == 2, shortcuts[1].modifiers.isEmpty,
                  KeyCodeSystem.keypad.contains(Int(signatures[1].keyCode)),
                  signatures[1].keyCode != kVK_ANSI_KeypadEnter,
                  fields?["keepLastPartialMatch"] == nil, workflow.commands.count == 1,
                  case let .text(command) = workflow.commands[0].content,
                  case let .insertText(insertion) = command.kind,
                  insertion.mode == .instant,
                  !insertion.input.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { return false }

            return workflow.originalTextDigest != nil
          }()
          let text = keypadText || (scope.supported && scope.claims.count == 1 && (1 ... 2).contains(shortcuts.count) &&
            !shortcuts[0].modifiers.isEmpty && fields
            .map { Set($0.keys).isSubset(of: ["shortcuts", "allowRepeat"]) } == true)
            ? workflow.originalTextDigest : nil
          // With repeat enabled v3 forwards each edge of the single enabled key, not a complete tap.
          @inline(never) func replacementKey() -> ImportedKeyboardRoute.Key? {
            var binding = workflow
            if ordinaryScopedChord, scope.claims.count == 1, !shortcuts[0].modifiers.isEmpty,
               fields?["allowRepeat"] as? Bool != false, workflow.commands.count > 1,
               workflow.commands.allSatisfy({ $0.kind == "keyboardCommand" }) {
              binding.commands = workflow.commands.filter(\.isEffectivelyEnabled)
            }
            return binding.originalReplacement(
              layout: layout,
              allowFixed: scope.supported,
              allowDelay: ordinaryScopedChord
            )
          }
          let replacement = signatures.count == 1 ? replacementKey() : nil
          let keyTap = signatures.count == 1 && fields?["allowRepeat"] as? Bool == false
            ? workflow.originalKeyTap(layout: layout) : nil
          let spaceOpen = group.rule == nil && signatures.count == 1 && fields?["allowRepeat"] as? Bool == false
            ? workflow.originalSwitchSpaceApplication : nil
          let webAppOpen = signatures.count == 2 && fields?["allowRepeat"] as? Bool == false
            ? workflow.originalSwitchSpaceWebApp : nil
          let wrapper = group.rule == nil && scope.supported && fields?
            .count == 2 && fields?["allowRepeat"] as? Bool == false
            ? workflow.validWrapperOpen : nil
          let functionBridge = wrapper?.isOrdinary == true && root.workflowSignature.flags == CGEventFlags
            .maskSecondaryFn.rawValue &&
            (2 ... 3).contains(signatures.count) && signatures.dropFirst().allSatisfy {
              $0.workflowSignature.flags == 0 || $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue
            }
          let webBridge = wrapper?.isOrdinary == false && signatures.count == 2 && shortcuts.count == 2 &&
            !shortcuts[0].modifiers.isEmpty && shortcuts[1].modifiers.isEmpty && signatures[0].keyCode != signatures[1]
            .keyCode
          // v3 dispatches exact menu chords before its delay scheduler. Only a partial starts a hold.
          let timedFunctionDelay = scope.supported && scope.bundle != nil && scope.claims.count == 1 && envelope
            .count == 1 &&
            root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue && (2 ... 3)
            .contains(shortcuts.count) &&
            signatures.count == shortcuts.count && Set(signatures.map(\.keyCode)).count == signatures.count &&
            raw.allSatisfy { Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) } &&
            fields.map { Set($0.keys).isSubset(of: ["shortcuts", "allowRepeat", "holdDuration"]) } == true &&
            (fields?["allowRepeat"].map { CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() } ?? true)
            ? workflow.legacyLeaderDelay : nil
          let timedFunctionMenu = (timedFunctionDelay ?? 0) > 0 && signatures.count == 2 &&
            signatures[1].workflowSignature.flags == CGEventFlags.maskShift.rawValue && workflow.originalMenuBar != nil
          let tabLeaf = (timedFunctionDelay ?? 0) > 0 && signatures.count == 2 && shortcuts[1].modifiers
            .isEmpty && fields?["allowRepeat"] == nil
          let sheet = tabLeaf ||
            (
              (radioLeaf || (ordinaryScopedChord && !shortcuts[0].modifiers.isEmpty)) && fields?[
                "allowRepeat"
              ] as? Bool ==
                false
            )
            ? workflow.originalMenuButton(radio: radioLeaf, tab: tabLeaf) : nil
          let searchKey = (timedFunctionDelay ?? 0) > 0 && signatures.count == 2 && shortcuts[1].modifiers.isEmpty &&
            fields?["allowRepeat"] as? Bool == false ? workflow.selectionSearchDigest(layout: layout) : nil
          let nestedMenu = (timedFunctionDelay ?? controlDelay ?? 0) > 0 && signatures.count == 3 && workflow.commands
            .count == 1 &&
            Set(signatures.map(\.keyCode)).count == 3 && shortcuts.dropFirst().allSatisfy(\.modifiers.isEmpty) &&
            fields?["keepLastPartialMatch"] == nil && workflow.originalMenuBar != nil
          let timedMenu = timedFunctionMenu || nestedMenu ||
            (scope.supported && scope.bundle != nil && fields?["holdDuration"] != nil &&
              fields.map { Set($0.keys).isSubset(of: ["shortcuts", "allowRepeat", "holdDuration"]) } == true &&
              ((shortcuts.count == 1 && !shortcuts[0].modifiers.isEmpty) ||
                (shortcuts.count == 2 && shortcuts.allSatisfy(\.modifiers.isEmpty))) &&
              (workflow.legacyLeaderDelay ?? 0) > 0 && workflow.originalMenuBar != nil)
          let passthroughMenu = scope.supported && scope.bundle != nil && shortcuts.count == 1 &&
            fields?["passthrough"] as? Bool == true && CFGetTypeID(fields?["passthrough"] as CFTypeRef) ==
            CFBooleanGetTypeID() &&
            fields.map { Set($0.keys).isSubset(of: ["shortcuts", "allowRepeat", "passthrough"]) } == true &&
            workflow.originalMenuBar != nil
          let sharedMenuLeaf = group.rule == nil && shortcuts.count == 3 &&
            root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue &&
            shortcuts.dropFirst().allSatisfy(\.modifiers.isEmpty) && workflow.originalMenuBar != nil
          let macro = group.rule == nil && group.userModes == nil && group.legacyFields == nil && signatures
            .count == 1 &&
            root.workflowSignature.flags & CGEventFlags.maskCommand.rawValue != 0 &&
            fields?["allowRepeat"] as? Bool != true ? workflow.navigationMacro : nil
          let switcher = group.rule == nil && group.userModes == nil && group.legacyFields == nil &&
            signatures == [root, root] && root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue &&
            fields?["allowRepeat"] as? Bool == false ? workflow.windowSwitcherDigest : nil
          let globalFunctionPair = group.rule == nil && signatures.count == 2 && signatures[0].keyCode != signatures[1]
            .keyCode &&
            signatures.allSatisfy { $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue } &&
            fields.map { Set($0.keys).isSubset(of: ["shortcuts", "allowRepeat"]) } == true
          let menu = ordinaryChord || scopedMenuSequence || timedMenu || passthroughMenu || sharedMenuLeaf ||
            globalFunctionPair ? workflow.originalMenuBar : nil
          let noticeDigest = ordinaryScopedChord && !shortcuts[0].modifiers
            .isEmpty && fields?["allowRepeat"] as? Bool != true &&
            group.userModes == nil && group.legacyFields == nil && workflow.commands.count > 1 ? workflow
            .originalNotifiedMenu?.digest : nil
          let isMenu = menu != nil || noticeDigest != nil
          let webSequence = signatures.count == 2 &&
            workflow.originalOpenDestination?.literalURL?.scheme == "https"
          let repeatGeneratedSequence = fields?["allowRepeat"] as? Bool != false &&
            root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue && signatures.last?.workflowSignature
            .flags == 0
          let plainFunctionPath = (3 ... 4).contains(signatures.count) && root.workflowSignature.flags == CGEventFlags
            .maskSecondaryFn.rawValue &&
            signatures.dropFirst().allSatisfy { $0.workflowSignature.flags == 0 }
          var leafBinding = workflow
          if group.rule == nil,
             plainFunctionPath { leafBinding.commands = workflow.commands.filter(\.isEffectivelyEnabled) }
          let dismissalBridge = !plainFunctionPath && group.rule == nil && group.userModes == nil && group
            .legacyFields == nil &&
            workflow.commands.first?.kind == "scriptCommand" ? workflow.dismissalBridgeDigest : nil
          let functionLeaf = group.rule == nil && leafBinding.commands.count == 1 &&
            (leafBinding.commands[0].kind == "keyboardCommand" || leafBinding.commands[0]
              .kind == "systemCommand" || dismissalBridge != nil) &&
            (plainFunctionPath || (signatures.count == 3 && fields?["allowRepeat"] as? Bool == false &&
                signatures.allSatisfy { $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue }))
          let bulkLeaf = if functionLeaf, plainFunctionPath, fields?["allowRepeat"] as? Bool == false,
                            case .windowSystem = leafBinding.commands[0].content { true } else { false }
          let savedSystem = signatures.count == 1 || bulkLeaf || buttonSequence ? workflow.originalSystemAction?
            .kind : nil
          let lastApp = savedSystem == "activateLastApplication"
          let canPeek = (ordinaryChord && group.rule == nil && group
            .userModes == nil && fields?["allowRepeat"] as? Bool == false &&
            root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue) ||
            (buttonSequence && signatures[1] == root)
          let systemAction = lastApp ? (canPeek ? savedSystem : nil) :
            (signatures.count == 1 || bulkLeaf ? savedSystem : nil)
          let tidy = group.rule == nil && group.userModes == nil && plainFunctionPath && signatures.count == 3 &&
            fields?["allowRepeat"] as? Bool == false ? workflow.originalWindowTidy : nil
          let modeSwitch: ImportedKeyboardRoute.ModeSwitch? = if group.rule == nil, group.userModes == nil,
                                                                 group.legacyFields == nil, plainFunctionPath,
                                                                 signatures.count == 3,
                                                                 Set(signatures.map(\.keyCode)).count == 3,
                                                                 workflow.commands.first?.kind == "builtInCommand",
                                                                 let fields, Set(fields.keys) == [
                                                                   "shortcuts",
                                                                   "allowRepeat",
                                                                   "holdDuration"
                                                                 ], fields["allowRepeat"] as? Bool == false,
                                                                 let hold = fields["holdDuration"] as? Double,
                                                                 (workflow.legacyLeaderDelay ?? 0) > 0,
                                                                 let ids = legacyUserModeIDs[configuration.id] {
            .init(workflow, ids: ids, hold: hold)
          } else { nil }
          let timedNoRepeat = scope.supported && scope.bundle != nil &&
            fields.map { Set($0.keys) == ["shortcuts", "allowRepeat", "holdDuration"] } == true &&
            fields?["allowRepeat"] as? Bool == false && (workflow.legacyLeaderDelay ?? 0) > 0
          let timedFunctionPath = timedNoRepeat && scope.claims.count == 1 && signatures.count == 2 &&
            root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue && signatures[1].workflowSignature
            .flags == 0
          let timedCycle = timedNoRepeat && scope.claims.count == 1 && signatures.count == 2 &&
            signatures[0].keyCode != signatures[1].keyCode &&
            signatures.allSatisfy { $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue } &&
            (savedFocus?.kind == .moveFocusToNextWindowFront || savedFocus?.kind == .moveFocusToPreviousWindowFront) &&
            savedFocus?.meta.id == workflow.commands.first?.id && workflow.isOrdinaryOriginalKeyboardAction
          let globalFunctionKey = globalFunctionPair && fields?["allowRepeat"] as? Bool == false
          let repeatedChord = scopedMenuSequence && signatures == [root, root] && shortcuts.count == 2 &&
            root.workflowSignature.flags != 0 && fields?["allowRepeat"] as? Bool != false
          let keyboardSequence = functionLeaf || globalFunctionKey || repeatedChord ? leafBinding
            .originalGeneratedKeyboardSequence(
              layout: layout,
              allowReturn: false
            ) :
            scope.bundle != nil && signatures.count == 2 &&
            (repeatGeneratedSequence || (scope.claims.count == 1 && fields?["allowRepeat"] as? Bool == false))
            ? workflow.originalGeneratedKeyboardSequence(layout: layout, allowReturn: !timedFunctionPath) : nil
          // Exact keyboard actions run before v3's hold scheduler. Keep the duration in the review.
          let timedPlayback = timedNoRepeat && shortcuts.count == 1
          let timedFunctionTap = timedFunctionPath && keyboardSequence != nil && keyboardSequence?.meta.id == workflow
            .commands.first?.id
          var playback = (ordinaryScopedChord || timedPlayback) && !shortcuts[0].modifiers.isEmpty
            ? workflow.originalMultiKeyPlayback(
              layout: layout,
              allowNotification: ordinaryScopedChord && fields?["allowRepeat"] as? Bool == false
            ) : nil
          // v3 checks all rows for direct rebinding, but plays only enabled rows in the runner.
          @inline(never) func resolveEnabledPlayback() {
            if ordinaryChord, !shortcuts[0].modifiers.isEmpty,
               group.rule == nil || (ordinaryScopedChord && scope.claims.count == 1 && workflow.commands.count == 2 &&
                 workflow.commands[0].id != workflow.commands[1].id &&
                 workflow.commands.contains { $0.kind == "menuBarCommand" && !$0.isEffectivelyEnabled }),
               fields?["allowRepeat"] as? Bool != false, workflow.commands.count > 1 {
              var enabled = workflow
              enabled.commands = workflow.commands.filter(\.isEffectivelyEnabled)
              if let sequence = enabled.originalGeneratedKeyboardSequence(layout: layout, allowReturn: false),
                 sequence.meta.id == enabled.commands.first?.id, let keys = sequence.layoutPlayback?.keys,
                 keys.count == 1, !keys[0].modifiers.isEmpty,
                 group.rule == nil || enabled.originalReplacement(layout: layout, allowFixed: false) != nil {
                playback = sequence
              }
            }
          }
          resolveEnabledPlayback()
          let sharedOutput = scope.supported && shortcuts.count == 2 && signatures.count == 2 &&
            signatures.allSatisfy { $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue } &&
            fields.map { Set($0.keys).isSubset(of: ["shortcuts", "allowRepeat"]) } == true &&
            ((scope.bundle != nil && fields?["allowRepeat"] as? Bool == false) ||
              (group.rule == nil && fields?["allowRepeat"] as? Bool != false))
            ? workflow.originalMultiKeyPlayback(layout: layout) : nil
          let newWindow = scope.bundle != nil && scope.claims.count == 1 && signatures.count == 2 &&
            fields.map { Set($0.keys).isSubset(of: ["shortcuts", "allowRepeat"]) } == true &&
            fields?["allowRepeat"] as? Bool != true &&
            signatures.allSatisfy { $0.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue }
            ? workflow.originalNewWindowTiling(layout: layout) : nil
          let globalOpenSequence = group.rule == nil && webSequence
          let sharedDestinationSequence = webSequence || webAppOpen != nil || webBridge || keyboardSequence != nil ||
            newWindow != nil || sharedPair
          let folderSequence = signatures.count == 3 && workflow.originalFolderOpenDestination != nil
          let applicationMenu = signatures.count == 2 && group.rule == nil ? workflow.originalApplicationMenu : nil
          let applicationSequence = functionBridge || applicationMenu != nil ||
            (signatures.count > 1 && workflow.originalApplicationSequenceOpen != nil)
          // v3 never repeats a workflow containing an application action, even when allowRepeat is omitted.
          let ordinaryHandoff = applicationMenu.map { pair in
            let app = pair.open.application
            guard !shortcuts[0].modifiers.isEmpty, fields?["allowRepeat"] == nil,
                  !ConfigurationDocument.Workflow.isSavedWebApp(app.bundleIdentifier),
                  !GuardedApplicationLaunch.requiresWebAppIdentity(app.bundleIdentifier) else { return false }

            let registration = GuardedApplicationLaunch.Registration(url: URL(filePath: app.path))
            return registration.info["LSTemplateApplication"] == nil && registration.bundleExecutable != nil
          } ?? false
          let sharedApp = applicationSequence && group
            .rule == nil && (fields?["allowRepeat"] as? Bool == false || ordinaryHandoff)
          let openDestination = folderSequence || globalOpenSequence ||
            (signatures.count == 1 && workflow.originalOpenDestination != nil)
          @inline(never) func compileShellRoute() {
            // A pinned Shortcut may own an isolated numbered function key, never a sequence prefix.
            let functionKey = shortcuts.count == 1 && shortcuts[0].modifiers.isEmpty &&
              shortcuts[0].key.hasPrefix("F") && KeyCodeSystem.specialKeys[Int(root.keyCode)] == shortcuts[0].key
            let shortcutPair = shortcuts.count == 2 && shortcuts[0].key == "Space" &&
              (shortcuts[0].modifiers == [.rightShift] || shortcuts[0].modifiers == [.leftShift]) &&
              shortcuts[1].modifiers.isEmpty && shortcuts[1].key.utf8.count == 1 &&
              shortcuts[1].key.first?.isLetter == true && signatures.last?.keyCode != root.keyCode
            let reservedLeaf = group.rule == nil && plainFunctionPath && Set(signatures).count == signatures
              .count && installedRoots.contains(root)
            let compiled = group.userModes == nil && group.legacyFields == nil &&
              (reservedLeaf ||
                (scope.bundle != nil && scope.claims.count == 1 && shortcuts.count == 1 && !shortcuts[0].modifiers
                  .isEmpty)) &&
              fields?.count == 1 && workflow.execution == "concurrent" && workflow.commands.count == 1 &&
              workflow.commands[0].reviewedAppleScriptFile != nil && workflow.executionSupport.isRunnable
            let shortcut = group.rule == nil && group.userModes == nil && group.legacyFields == nil &&
              (functionKey || shortcutPair || (reservedLeaf && signatures.count == 3)) &&
              fields
              .map {
                Set($0.keys)
                  .isSubset(of: ["shortcuts", "allowRepeat"]) &&
                  ($0["allowRepeat"].map { CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() } ?? true) } == true &&
              workflow.execution == "concurrent" && workflow.commands.count == 1 && workflow.commands[0]
              .keyboardShortcutTarget != nil
            // v3 never caches repeat execution for a script. Only fill a reserved leaf, never arm a prefix.
            let inheritedLeaf = raw.count > 2 && installedRoots
              .contains(root) && (group.rule == nil || (scope.bundle != nil && raw.count == 3)) &&
              fields?.count == 1 && fields?["shortcuts"] != nil && workflow.isArchivedInlineShell
            let timedShell = (controlDelay ?? 0) > 0 && fields?.count == 2 && shortcuts.count == 2 &&
              shortcuts[0].modifiers == shortcuts[1].modifiers && installedRoots.contains(root) &&
              group.userModes == nil && group.legacyFields == nil && workflow.execution == "concurrent" && workflow
              .isArchivedInlineShell
            let scopedPair = scope.bundle != nil && scope.claims.count == 1 && installedRoots.contains(root) &&
              shortcuts.count == 2 && fields?.count == 1 && fields?["shortcuts"] != nil && shortcuts
              .allSatisfy { $0.modifiers == [.function] } &&
              (root.keyCode <= 50 || root.keyCode == kVK_Escape) && signatures.last
              .map { $0.keyCode <= 50 && $0 != root } == true &&
              group.userModes == nil && group.legacyFields == nil && workflow.execution == "concurrent" && workflow
              .isArchivedInlineShell
            let explicitOnce = fields.map { fields in
              guard Set(fields.keys) == ["shortcuts", "allowRepeat"],
                    let repeats = fields["allowRepeat"] else { return false }

              return CFGetTypeID(repeats as CFTypeRef) == CFBooleanGetTypeID() && repeats as? Bool == false
            } ?? false
            if !requiresActivationReview, envelope.count == 1,
               compiled || shortcut || inheritedLeaf || timedShell || scopedPair ||
               (explicitOnce && (raw.count <= 2 || group.rule == nil)),
               (1 ... 4).contains(raw.count), signatures.count == shortcuts.count,
               Set(raw.flatMap(\.keys)).isSubset(of: [
                 "id",
                 "key",
                 "modifiers"
               ]),
               scopedPair || (shortcut && (functionKey || shortcutPair)) ||
               ((raw.count > 2 || shortcuts.allSatisfy { !$0.modifiers.isEmpty }) && signatures
                 .allSatisfy { $0.keyCode <= 50 }),
               scope.supported, counts[workflow.id] == 1,
               workflow.legacyFields == nil, workflow.metadata == nil, workflow.keyboardShortcuts == nil,
               workflow.applicationActivationBundleID == nil, workflow.applicationCompanionActivation == nil,
               workflow.importedKeyboardRoute == nil, workflow.reviewedOriginalKeyCode == nil,
               workflow.keyboardActivation == nil, workflow.keyboardModeActivation == nil,
               workflow.keyboardSequenceActivation == nil,
               let row = workflow.commands.first, row.isEffectivelyEnabled, row.legacyPayload != nil,
               compiled || shortcut ||
               (raw.count == 1 && scope.bundle != nil && workflow.originalCopyHandoff(layout: layout) != nil) ||
               (workflow.commands
                 .count == 1 &&
                 (workflow
                   .execution == "serial" || timedShell || scopedPair ||
                   (raw.count > 2 && workflow.execution == "concurrent")) && row.inlineShellRevision != nil && row
                 .editableLiteralInlineShell != nil &&
                 workflow.executionSupport.literalInlineShellCommandIDsRequiringApproval == [row.id]) ||
               (workflow.commands.count == 1 && ["serial", "concurrent"].contains(workflow.execution) && row
                 .originalInlineAppleScript != nil &&
                 workflow.executionSupport.isRunnable) {
              if shortcut || (compiled && reservedLeaf) { pinnedLeaves.insert(workflow.id) }
              route = .init(keys: zip(shortcuts, signatures).map { shortcut, signature in
                .init(
                  display: (shortcut.modifiers.map(\.rawValue) + [shortcut.key]).joined(separator: " "),
                  code: signature.keyCode,
                  flags: signature.flags
                )
              }, bundleIdentifier: scope.bundle)
              if timedShell { route?.prefixHoldMilliseconds = controlDelay }
              if scopedPair { route?.isolatedShellContinuations = [] }
            }
          }
          @inline(never) func compileSpecialRoute() -> Bool {
            if heldOnly {
              if root.flags == CGEventFlags.maskNonCoalesced.rawValue, envelope.count == 1, let fields,
                 Set(fields.keys) == [
                   "shortcuts",
                   "allowRepeat",
                   "holdDuration",
                   "keepLastPartialMatch"
                 ],
                 workflow.legacyLeaderDelay != nil,
                 let keep = fields["keepLastPartialMatch"], CFGetTypeID(keep as CFTypeRef) == CFBooleanGetTypeID(),
                 keep as? Bool == true,
                 let repeats = fields["allowRepeat"], CFGetTypeID(repeats as CFTypeRef) == CFBooleanGetTypeID(),
                 repeats as? Bool == false,
                 raw.count == 2, raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key"]) }), signatures.count == 2,
                 let leaf = signatures.last, leaf.flags == root.flags, scope.supported, group.rule == nil,
                 group.userModes == nil, counts[workflow.id] == 1,
                 let target = workflow.originalReplacement(layout: layout, allowFixed: true),
                 target.flags == root.flags {
                route = .init(
                  keys: zip(shortcuts, signatures).map { .init(display: $0.key, code: $1.keyCode, flags: $1.flags) },
                  bundleIdentifier: nil,
                  replacement: target
                )
              }
            } else if ordinaryChord, envelope.count == 1, fields?.count == 1, group.rule == nil, group.userModes == nil,
                      group.legacyFields == nil, counts[workflow.id] == 1, !workflow.id.isEmpty,
                      workflow.applicationActivationBundleID == nil, workflow.applicationCompanionActivation == nil,
                      Set(raw[0].keys).isSubset(of: ["id", "key", "modifiers"]),
                      shortcuts[0].modifiers.contains(where: { $0 != .function }),
                      shortcuts[0].key.hasPrefix("F"), KeyCodeSystem.specialKeys[Int(root.keyCode)] == shortcuts[0].key,
                      let sequence = workflow.originalGeneratedKeyboardSequence(
                        layout: layout,
                        allowReturn: false,
                        allowNotification: true
                      ),
                      sequence.meta.notification != nil, sequence.meta.id == workflow.commands.first?.id,
                      let keys = sequence.layoutPlayback?.keys, keys.count == 1, !keys[0].modifiers.isEmpty,
                      let output = ConfigurationDocument.Workflow.replacementKey(keys[0], layout: layout) {
              // v3 rewrites the physical down/up and generates only repeat downs for a single saved key.
              let display = (shortcuts[0].modifiers.map(\.rawValue) + [shortcuts[0].key]).joined(separator: " ")
              notifiedReplacements[workflow.id] = .init(
                keys: [.init(display: display, code: root.keyCode, flags: root.flags)],
                bundleIdentifier: nil,
                replacement: output,
                replacementNotification: sequence.meta,
                dispatchesRepeat: true
              )
            } else if envelope.count == 1, let fields,
                      Set(fields.keys).isSubset(of: [
                        "shortcuts",
                        "allowRepeat",
                        "holdDuration",
                        "keepLastPartialMatch"
                      ]) ||
                      (Set(fields.keys) == ["shortcuts", "allowRepeat", "leaderKey"] &&
                        fields["leaderKey"] as? Bool == true && CFGetTypeID(fields["leaderKey"] as CFTypeRef) ==
                        CFBooleanGetTypeID()),
                      fields["keepLastPartialMatch"]
                        .map({ CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() }) ?? true,
                      let repeats = fields["allowRepeat"], CFGetTypeID(repeats as CFTypeRef) == CFBooleanGetTypeID(),
                      repeats as? Bool == false,
                      scope.supported, let bundle = scope.bundle,
                      fields["leaderKey"] != nil || (scope.claims.count == 1 && (workflow.legacyLeaderDelay ?? 0) > 0),
                      counts[workflow.id] == 1, !workflow.id.isEmpty, workflow.applicationActivationBundleID == nil,
                      workflow.applicationCompanionActivation == nil,
                      raw.count == 2, raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) }),
                      signatures.count == 2, signatures[0].keyCode != signatures[1].keyCode,
                      signatures.allSatisfy({ $0.keyCode <= 50 }),
                      (timedMenu && !timedFunctionMenu) || workflow.originalOpenDestination?.literalURL?
                        .scheme == "https" ||
                        (
                          keyboardSequence != nil && fields["leaderKey"] == nil && fields[
                            "keepLastPartialMatch"
                          ] as? Bool ==
                            true &&
                            signatures.allSatisfy { $0.workflowSignature.flags == 0 }
                        ) {
              timedSequences[workflow.id] = .init(
                keys: zip(shortcuts, signatures).map { shortcut, signature in
                  .init(
                    display: (shortcut.modifiers.map(\.rawValue) + [shortcut.key]).joined(separator: " "),
                    code: signature.keyCode,
                    flags: signature.flags
                  )
                },
                bundleIdentifier: bundle,
                generatedKeyboardSequence: keyboardSequence,
                prefixHoldMilliseconds: workflow.legacyLeaderDelay,
                leaderKey: fields["leaderKey"] as? Bool
              )
              if timedMenu { timedSequences[workflow.id]?.menuHoldDuration = fields["holdDuration"] as? Double }
            } else { return false }
            return true
          }
          @inline(never) func ordinaryRouteFields() -> [String: Any]? {
            if envelope.count == 1, let fields,
               keypadText || sheet != nil || searchKey != nil || modeSwitch != nil || Set(fields.keys).isSubset(of: [
                 "shortcuts",
                 "allowRepeat"
               ]) ||
               passthroughMenu || (timedMenu && signatures.count == 1) || timedFunctionMenu || nestedMenu ||
               (timedPlayback && playback != nil) || timedFunctionTap || timedCycle || (timedSerial && pair != nil) ||
               (keyboardSequence == nil && sharedDestinationSequence && workflow.legacyLeaderDelay != nil &&
                 Set(fields.keys).isSubset(of: ["shortcuts", "allowRepeat", "holdDuration"])) ||
               (replacement != nil && workflow.legacyLeaderDelay != nil && scope.supported && scope.claims.count == 1 &&
                 Set(fields.keys).isSubset(of: ["shortcuts", "allowRepeat", "holdDuration"])),
               fields["allowRepeat"].map({ CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() }) ?? true,
               signatures.count == shortcuts.count, (1 ... 32).contains(signatures.count),
               keypadText || signatures
                 .allSatisfy({ $0.keyCode <= 50 }) || ((timedMenu || passthroughMenu) && root.keyCode == kVK_Escape) ||
                 (ordinaryScopedChord && KeyCodeSystem.keypad
                   .contains(Int(root.keyCode)) && (replacement != nil || chain != nil)) ||
                 ((text != nil || sharedOutput != nil || sharedPair) && signatures.count == 2 && root
                   .keyCode == kVK_Escape && signatures[1].keyCode <= 50),
               raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) }),
               scope.supported || (replacement != nil && scope.excluded != nil && group.userModes == nil),
               scope.claims
                 .count == 1 || sheet != nil || replacement != nil || savedFocus != nil || hide != nil || isMenu ||
                 keyboardSequence != nil || playback != nil || sharedOutput != nil,
               counts[workflow.id] == 1, !workflow.id.isEmpty,
               workflow
                 .isOrdinaryOriginalKeyboardAction || relocation != nil || macro != nil || switcher != nil ||
                 replacement !=
                 nil || keyTap != nil || spaceOpen != nil || systemAction != nil || isMenu || openDestination ||
                 sharedDestinationSequence || hide != nil ||
                 applicationSequence || text != nil || pair != nil || searchKey != nil || playback != nil ||
                 sharedOutput !=
                 nil || button != nil || predicate != nil || sheet != nil || resize != nil || tidy != nil ||
                 modeSwitch !=
                 nil ||
                 (functionLeaf && dismissalBridge != nil) ||
                 (preferred.contains(group.id) && workflow.hasNativeImportedKeyboardAction),
               workflow.applicationActivationBundleID == nil, workflow.applicationCompanionActivation == nil {
              return fields
            }
            return nil
          }
          @inline(never) func compileOrdinaryRoute(_ fields: [String: Any]) {
            let dispatchesRepeat =
              ((replacement != nil || playback != nil || pair != nil || resize != nil || timedMenu || passthroughMenu ||
                  sharedMenuLeaf) && fields["allowRepeat"] as? Bool != false) ||
              (keyboardSequence != nil && repeatGeneratedSequence)
            route = ImportedKeyboardRoute(
              keys: zip(shortcuts, signatures).map { shortcut, signature in
                .init(
                  display: (shortcut.modifiers.map(\.rawValue) + [shortcut.key]).joined(separator: " "),
                  code: signature.keyCode,
                  flags: signature.flags
                )
              },
              bundleIdentifier: scope.bundle,
              additionalBundleIdentifiers: scope.claims.count > 1 ? scope.claims.dropFirst().compactMap(\.self) : nil,
              excludedBundleIdentifiers: scope.excluded,
              replacement: replacement,
              keyTap: keyTap,
              generatedKeyboardSequence: keyboardSequence ?? playback ?? newWindow?.0,
              newWindowTiling: newWindow?.1,
              dispatchesRepeat: dispatchesRepeat ? true : nil,
              switchSpaceBundleIdentifier: (spaceOpen ?? webAppOpen)?.application.bundleIdentifier,
              application: hide,
              applicationMenu: applicationMenu,
              systemAction: systemAction
            )
            route?.textDigest = text
            route?.relocatedOpen = relocation
            if functionBridge || webBridge { route?.wrapperOpen = wrapper }
            route?.menuNoticeDigest = noticeDigest
            route?.navigationMacro = macro
            route?.reviewedButton = button
            if button?.role == .staticText, buttonPair == nil {
              route?.reviewedButton?.searchScope = workflow.importedKeyboardRoute?.reviewedButton?.searchScope
              route?.reviewedButton?.preferredSidebarRow = workflow.importedKeyboardRoute?.reviewedButton?
                .preferredSidebarRow
            }
            route?.buttonPredicate = predicate
            route?.sheetHandoff = sheet
            route?.followUpButton = buttonPair?.1
            route?.reviewedResize = resize
            route?.remainingResizes = chain.map { Array($0.dropFirst()) }
            route?.keyboardPairDigest = pair ?? searchKey
            if searchKey != nil { route?.serialSelectionSearch = true }
            if pair != nil, workflow.execution == "concurrent" {
              if workflow.commands.first(where: \.isEffectivelyEnabled)?.kind == "keyboardCommand" {
                route?.concurrentKeys = true
              } else if workflow.commands.last(where: \.isEffectivelyEnabled)?.kind == "keyboardCommand" {
                route?.concurrentMenuKey = true
              } else if workflow.commands.last(where: \.isEffectivelyEnabled)?.kind == "textCommand" {
                route?.concurrentSelection = true
                route?.dispatchesRepeat = nil
              } else { route?.concurrentMenus = true }
            }
            if pair != nil,
               case let .application(open) = workflow.commands.first(where: \.isEffectivelyEnabled)?.content {
              route?.reopenPath = open.application.path
            }
            if pair != nil,
               case let .windowTiling(tile) = workflow.commands.last(where: \.isEffectivelyEnabled)?.content {
              route?.newWindowTiling = tile.kind
            }
            if pair != nil, workflow.commands.first(where: \.isEffectivelyEnabled)?.kind == "menuBarCommand",
               case let .text(command) = workflow.commands
                 .last(where: { $0.isEffectivelyEnabled && $0.kind == "textCommand" })?.content,
               case let .insertText(insertion) = command.kind {
              route?.searchFieldText = insertion.input
            }
            if passthroughMenu { route?.menuPassthrough = true }
            if sharedMenuLeaf { route?.sharedMenuLeaf = true }
            // Queued taps without an ordinary app scope still need an exact prior review.
            if keyTap != nil, !ordinaryScopedChord, workflow.importedKeyboardRoute != route { route = nil }
            // The two original Space actions predate this review field.
            if let kind = savedFocus?.kind, kind != .moveFocusToNextWindowGlobal,
               kind != .moveFocusToPreviousWindowGlobal {
              route?.windowFocusKind = kind
            }
          }
          @inline(never) func classifyPrefix(_ fields: [String: Any]) -> Bool {
            if repeatedChord, let sequence = keyboardSequence, let keys = sequence.layoutPlayback?.keys,
               keys.count == 1, !keys[0].modifiers.isEmpty, sequence.meta.id == workflow.commands.first?.id {
              route?.claimsSharedPrefix = true
              route?.guardedSharedPlayback = true
              route?.dispatchesRepeat = true
              doublePlayback[workflow.id] = route
              route = nil
            } else if lastApp, systemAction != nil, signatures.count == 1 {
              lastAppPresses[workflow.id] = route
              route = nil
            } else if buttonSequence, lastApp, systemAction != nil {
              route?.claimsSharedPrefix = true
              functionLeaves[workflow.id] = route
              route = nil
            } else if buttonSequence, let button {
              if button.role != .staticText {
                route?.claimsSharedPrefix = true
                scopedButtons[workflow.id] = route
              }
              route = nil
            } else if let switcher {
              route?.windowSwitcherDigest = switcher
              globalFunctionPairs[workflow.id] = route
              route = nil
            } else if globalFunctionPair, var candidate = route, isMenu || keyboardSequence != nil {
              if isMenu {
                candidate.sharedMenuLeaf = true
                candidate.dispatchesRepeat = fields["allowRepeat"] as? Bool == false ? nil : true
                globalFunctionPairs[workflow.id] = candidate
              } else if let keys = keyboardSequence?.layoutPlayback?.keys, keys.count == 1, !keys[0].modifiers.isEmpty,
                        keyboardSequence?.meta.id == workflow.commands.first?.id {
                candidate.guardedSharedPlayback = true
                globalFunctionPairs[workflow.id] = candidate
              }
              route = nil
            } else if nestedMenu || sheet?.tabTitle != nil {
              route?.prefixHoldMilliseconds = workflow.legacyLeaderDelay
              route?.menuHoldDuration = fields["holdDuration"] as? Double
              route?.claimsSharedPrefix = true
              if nestedMenu { route?.sharedMenuLeaf = true }
              nestedMenus[workflow.id] = route
              route = nil
            } else if keypadText || (radioLeaf && sheet != nil) {
              route?.prefixHoldMilliseconds = controlDelay
              route?.claimsSharedPrefix = true
              timedControlLeaves[workflow.id] = route
              route = nil
            } else if timedCycle || timedFunctionMenu || searchKey != nil {
              if timedFunctionMenu || searchKey != nil { route?.menuHoldDuration = fields["holdDuration"] as? Double }
              route?.prefixHoldMilliseconds = workflow.legacyLeaderDelay
              route?.claimsSharedPrefix = true
              functionLeaves[workflow.id] = route
              route = nil
            } else if timedFunctionTap {
              route?.guardedSharedPlayback = true
              route?.playbackHoldDuration = fields["holdDuration"] as? Double
              sharedPlayback[workflow.id] = route
              route = nil
            } else if tidy != nil || modeSwitch != nil {
              route?.modeSwitch = modeSwitch
              route?.reviewedTidy = tidy
              functionLeaves[workflow.id] = route
              route = nil
            } else { return false }
            return true
          }
          @inline(never) func classifyPlayback(_ fields: [String: Any]) {
            if functionLeaf, var leaf = route {
              if let keys = keyboardSequence?.layoutPlayback?.keys,
                 keyboardSequence?.meta.id == leafBinding.commands[0].id,
                 !plainFunctionPath || (keys.count == 1 && !keys[0].modifiers.isEmpty) {
                leaf.guardedSharedPlayback = true
                functionLeaves[workflow.id] = leaf
              } else if bulkLeaf, systemAction != nil {
                functionLeaves[workflow.id] = leaf
              } else if let dismissalBridge, let shell = workflow.commands.first?.editableLiteralInlineShell {
                leaf.sharedDismissal = shell.command.meta
                leaf.dismissalBridgeDigest = dismissalBridge
                functionLeaves[workflow.id] = leaf
              } else if !plainFunctionPath, workflow.hasNativeImportedKeyboardAction,
                        let meta = workflow.sharedNotificationMetadata,
                        meta.id == workflow.commands[0].id,
                        meta.delay == nil, meta.notification == nil, meta.variableName == nil {
                if case .openNotification = workflow.commands[0].content {
                  leaf.sharedOpenNotification = meta
                } else if case .openNotificationDetails = workflow.commands[0].content {
                  leaf.sharedOpenNotificationDetails = meta
                } else {
                  leaf.sharedDismissal = meta
                }
                functionLeaves[workflow.id] = leaf
              }
              route = nil
            } else if playback != nil {
              route?.playbackHoldDuration = fields["holdDuration"] as? Double
              standalonePlayback[workflow.id] = route
              route = nil
            } else if let sharedOutput, var shared = route {
              shared.generatedKeyboardSequence = sharedOutput
              shared.guardedSharedPlayback = true
              shared.claimsSharedPrefix = true
              if scope.bundle != nil {
                sharedPlayback[workflow.id] = shared
              } else if let keys = sharedOutput.layoutPlayback?.keys, keys.count == shortcuts.count,
                        keys.indices.allSatisfy({ i in
                          keys[i].label == shortcuts[i].key && keys[i].modifiers.map(\.rawValue) == shortcuts[i]
                            .modifiers.map(\.rawValue) &&
                            layout
                            .keyCode(for: keys[i].label, expectedFixedCode: keys[i].expectedKeyCode) ==
                            Int(signatures[i].keyCode)
                        }) {
                // Only replay a global identity leaf under an independently owned prefix.
                shared.dispatchesRepeat = true
                sharedPlayback[workflow.id] = shared
              }
              if keyboardSequence == nil { route = nil }
            } else if timedMenu || (timedSerial && pair != nil) {
              route?.menuHoldDuration = fields["holdDuration"] as? Double
              // v3 rewrites an exact single-key replacement before consulting the hold scheduler.
            } else if fields["holdDuration"] != nil, !sharedDestinationSequence {
              timedReplacements[workflow.id] = route
              route = nil
            } else if let replacement, workflow.commands.count > 1 {
              if ![kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(replacement.code)) {
                repeatingKeys[workflow.id] = route
              }
              route = nil
            } else if replacement != nil, case let .keyboardSequence(sequence) = workflow.commands.first?.content,
                      root.keyCode > 50 || sequence.meta.delay != nil {
              scopedExactReplacements[workflow.id] = route
              route = nil
            }
          }
          if shellOnly {
            compileShellRoute()
          } else if !compileSpecialRoute(), let ordinaryFields = ordinaryRouteFields() {
            compileOrdinaryRoute(ordinaryFields)
            if !classifyPrefix(ordinaryFields) { classifyPlayback(ordinaryFields) }
          }
          @inline(never) func recordClaims() {
            let snapshots = Snapshots(
              route,
              workflow.importedKeyboardRoute,
              workflow.reviewedLayoutConversion?.globalFallback
            )
            for bundle in scope.claims {
              claims[root, default: []].append(.init(
                id: workflow.id,
                bundle: bundle,
                path: signatures.count == shortcuts.count ? signatures : nil,
                preferred: preferred.contains(group.id),
                eligibleScope: scope.supported && scope.claims.count == 1,
                hasExactScope: scope.supported || scope.excluded != nil,
                snapshots: snapshots,
                direct: !isMenu && !sharedDestinationSequence &&
                  !(text != nil && signatures.count > 1),
                literalShell: shellOnly && route != nil && workflow.commands.first?
                  .editableLiteralInlineShell != nil,
                hasScript: shellOnly && workflow.commands
                  .contains { $0.kind == "scriptCommand" },
                scriptPair: group.rule == nil && incomingPath?
                  .count == 2 && fields?["allowRepeat"] as? Bool == false &&
                  workflow.commands.count == 1 && workflow.commands.first?
                  .kind == "scriptCommand",
                fixedOutput: workflow.commands.first?.fixedKeyboardOutput == true,
                scopedTerminal: savedFocus != nil || button != nil || predicate !=
                  nil || sheet != nil || resize != nil ||
                  ((hide != nil || pair != nil || text != nil) && signatures
                    .count == 1),
                globalOpen: globalOpenSequence && fields?["holdDuration"] == nil,
                sharedDestination: sharedDestinationSequence ||
                  (sharedApp && signatures.count == 2) ||
                  (text != nil && signatures.count == 2),
                functionDestination: folderSequence ||
                  (applicationSequence && signatures.count == 2) ||
                  (sharedApp && signatures.count == 3),
                applicationDestination: applicationSequence && signatures
                  .count == 2,
                plainPrefix: fields.map { Set($0.keys).isSubset(of: [
                  "shortcuts",
                  "allowRepeat"
                ]) } == true,
                delayedGlobalPair: group.rule == nil && shortcuts
                  .count == 2 && fields?["holdDuration"] != nil &&
                  envelope.count == 1 && workflow.legacyLeaderDelay != nil &&
                  fields.map { Set($0.keys).isSubset(of: [
                    "shortcuts",
                    "allowRepeat",
                    "holdDuration"
                  ]) } == true,
                timedFunctionDelay: timedFunctionDelay,
                controlDelay: controlDelay,
                keepsControlPrefix: fields?["keepLastPartialMatch"] as? Bool ==
                  true,
                allowsRepeat: fields?["allowRepeat"] as? Bool != false,
                unconditional: group.userModes == nil,
                isMenu: isMenu
              ))
            }
          }
          recordClaims()
        }
      }
      return true
    }
    guard collectClaims() else { return [:] }

    var result: [String: ImportedKeyboardRoute] = [:]
    var overlappingMenus: [(Claim, ImportedKeyboardRoute)] = []
    var controlMenus: [(Claim, ImportedKeyboardRoute, String)] = []
    var overlappingHeld: [[Claim]] = []
    var compiledSharedRules: [KeyboardTriggers.Rule] = []
    func addSharedRule(_ rule: KeyboardTriggers.Rule) {
      compiledSharedRules.append(rule)
      sharedRule?(rule)
    }
    // Resolve script reservations only after ordinary ownership is known.
    @inline(never) func resolveFamilies() {
      for (root, var family) in claims where !reviewedCodes.contains(root.keyCode) {
        /// The reviewed exception belongs to the menu, never to the saved global rewrite.
        @inline(never) func resolveConvertedMenu() {
          guard family.count == 2, let scoped = family.first(where: { $0.snapshots.fallback != nil }),
                let fallback = scoped.snapshots.fallback, scoped.bundle == fallback.bundle, !scoped.allowsRepeat,
                family
                  .allSatisfy({
                    $0.eligibleScope && $0.unconditional && !$0.preferred && $0.plainPrefix && $0.path == [root] }),
                continuationScopes[root] == nil, wildcardContinuationScopes.isEmpty,
                workspaceRootFlags[root.keyCode] == nil,
                let global = family.first(where: { $0.bundle == nil && $0.id == fallback.id }),
                var binding = global.route, binding == global.marker, binding.replacement != nil,
                binding.excludedBundleIdentifiers == nil, let menu = scoped.menu, menu.menuPassthrough == nil,
                !reservedRoots.contains(where: { $0.overlaps(binding) || $0.overlaps(menu) }) else { return }

          if !requireMarker || scoped.marker == menu {
            binding.excludedBundleIdentifiers = [fallback.bundle]
            result[scoped.id] = menu
          }
          result[global.id] = binding
        }
        if !heldOnly, !shellOnly, family.contains(where: { $0.snapshots.fallback != nil }) {
          resolveConvertedMenu()
          continue
        }
        @inline(never) func resolveNativeBridge(_ winner: Claim) {
          guard let (key, kind, digest) = nativeBridges[winner.id],
                family.allSatisfy({ $0.bundle == nil && $0.unconditional && $0.eligibleScope && !$0.preferred &&
                    $0.plainPrefix && $0
                    .path == [root] && counts[$0.id] == 1 && ($0.id == winner.id || $0.marker == nil) }),
                workspaceRootFlags[root.keyCode] == nil, wildcardContinuationScopes.isEmpty else { return }

          var incoming = [ImportedKeyboardRoute.FocusBridge.Incoming]()
          for edge in incomingPaths[root] ?? [] {
            guard let path = edge.path, path.count == 2, path[1].signature == root else { return }

            let guardKey = ImportedKeyboardRoute.FocusBridge.Incoming(prefix: path[0], bundle: edge.bundle)
            if !incoming.contains(guardKey) { incoming.append(guardKey) }
          }
          var route = ImportedKeyboardRoute(keys: [key], bundleIdentifier: nil)
          switch kind {
          case let .focus(focus):
            route.windowFocusKind = focus
            route.focusBridge = .init(digest: digest, incoming: incoming)
          case let .space(action):
            guard incoming.isEmpty, continuationScopes[root] == nil else { return }

            route.spaceBridge = .init(action: action, digest: digest)
          }
          guard !reservedRoots.contains(where: { $0.overlaps(route) }) else { return }

          if !requireMarker || winner.marker == route { result[winner.id] = route }
        }
        if let winner = family.last, nativeBridges[winner.id] != nil {
          resolveNativeBridge(winner)
          if result[winner.id] != nil { continue }
        }
        @inline(never) func resolveFallbackOrIdentity() -> Bool {
          // Only the last global exact claim can supply the fallback. Never prefer its entire group.
          if let winner = family.last(where: \.unconditional),
             case let (key, .space(action), digest)? = nativeBridges[winner.id],
             family.filter({ !$0.unconditional }).count == 1,
             let conditional = family.first(where: { !$0.unconditional }), let mode = modeClaims[conditional.id],
             family
               .allSatisfy({
                 !$0.preferred && $0.bundle == nil && $0.path == [root] && $0.plainPrefix && counts[$0.id] == 1 &&
                   ($0.eligibleScope || $0.id == conditional.id) &&
                   ($0.id == winner.id || $0.marker == nil || ($0.id == conditional.id && $0.marker?.modeLaunch != nil))
               }),
             continuationScopes[root] == nil, wildcardContinuationScopes.isEmpty,
             // v3 synthesizes workspace toggles under the originating mode, which must be inactive here.
             workspaceOwners[root.keyCode] == nil || workspaceOwners[root.keyCode] == [conditional.id] {
            switch action {
            case .desktop, .moveWindowToDesktop: break
            default: return true
            }
            let route = ImportedKeyboardRoute(
              keys: [key],
              bundleIdentifier: nil,
              desktopFallback: .init(
                action: action,
                inactiveModeID: mode,
                archiveDigest: digest
              )
            )
            if !requireMarker || winner.marker == route { result[winner.id] = route }
            return true
          }
          // Identity mappings can observe a forwarded press after every sequence owner has declined it.
          if !heldOnly, !shellOnly, root.workflowSignature.flags == 0, continuationScopes[root]?.contains(nil) == true,
             wildcardContinuationScopes.isEmpty, workspaceRootFlags[root.keyCode] == nil,
             let claim = family.first, var route = claim.route, let output = route.replacement,
             claim.marker == nil || claim.marker?.suppressForwardedRepeats == true,
             output.signature == root, output.display == route.keys.first?.display, output.display.count == 1,
             output.display.first?.isLetter == true, !route.allowedBundles.isEmpty,
             route.excludedBundleIdentifiers == nil,
             family.allSatisfy({ $0.id == claim.id && $0.hasExactScope && !$0.preferred && $0.unconditional &&
                 $0.path == [root] && $0.plainPrefix && !$0.allowsRepeat }) {
            route.suppressForwardedRepeats = true
            if !requireMarker || claim.marker == route { result[claim.id] = route }
            return true
          }
          return false
        }
        if resolveFallbackOrIdentity() { continue }
        @inline(never) func resolveDirectBinding() -> Bool {
          if family.count == 1, let claim = family.first, let route = notifiedReplacements[claim.id],
             continuationScopes[root] == nil, wildcardContinuationScopes.isEmpty,
             workspaceRootFlags[root.keyCode] == nil,
             !requireMarker || claim.marker == route {
            result[claim.id] = route
            return true
          }
          if !heldOnly, !shellOnly, family.count == 1, let claim = family.first, let route = lastAppPresses[claim.id],
             claim.unconditional, claim.bundle == nil, claim.path == [root], continuationScopes[root] == nil,
             wildcardContinuationScopes.isEmpty, workspaceRootFlags[root.keyCode] == nil,
             !requireMarker || claim.marker == route {
            result[claim.id] = route
            return true
          }
          if family.count == 1, let claim = family.first, let pair = modePairs[claim.id],
             continuationScopes[root] == nil, wildcardContinuationScopes.isEmpty,
             workspaceRootFlags[root.keyCode]?.contains(where: { $0 != root.flags && root.flags & $0 == $0 }) != true,
             !requireMarker || claim.marker == pair {
            result[claim.id] = pair
            return true
          }
          if !modeExits.isEmpty, workspaceRootFlags[root.keyCode] == nil,
             family.allSatisfy({ $0.bundle != nil && !$0.preferred }) {
            let blocked = continuationScopes[root, default: []].union(wildcardContinuationScopes)
            for claim in family {
              guard let exit = modeExits[claim.id], !blocked.contains(nil), !blocked.contains(claim.bundle),
                    family.filter({ $0.bundle == claim.bundle }).count == 1,
                    !requireMarker || claim.marker == exit else { continue }

              result[claim.id] = exit
            }
          }
          if family.count == 1, let claim = family.first, let route = timedReplacements[claim.id],
             continuationScopes[root] == nil, wildcardContinuationScopes.isEmpty,
             workspaceRootFlags[root.keyCode] == nil,
             !requireMarker || claim.marker == route {
            result[claim.id] = route
            return true
          }
          return false
        }
        if resolveDirectBinding() { continue }
        // Keep shell route copies off the worker stack during ordinary archive validation.
        @inline(never) func resolveShellFamily() {
          // No individual Shortcut may acquire a prefix. The complete isolated family needs separate grants.
          if family.contains(where: { pinnedLeaves.contains($0.id) && $0.path?.count == 2 }) {
            guard family.count > 1, !installedRoots.contains(root), workspaceRootFlags[root.keyCode] == nil,
                  !continuationScopes.keys.contains(where: { $0.workflowSignature == root.workflowSignature }),
                  !claims.keys.contains(where: { $0 != root && $0.workflowSignature == root.workflowSignature }),
                  !reservedRoots.contains(where: { $0.signature.workflowSignature == root.workflowSignature }),
                  Set(family.compactMap { $0.path?.last }).count == family.count,
                  family.allSatisfy({ pinnedLeaves.contains($0.id) && $0.path?.count == 2 && $0.route != nil &&
                      $0.unconditional && $0.eligibleScope && !$0.preferred && $0.bundle == nil }) else { return }

            for claim in family { result[claim.id] = claim.route }
            return
          }
          if let claim = family.first(where: { pinnedLeaves.contains($0.id) && $0.path == [root] }) {
            guard family.count == 1, !claim.preferred, claim.marker == nil, let route = claim.route,
                  workspaceRootFlags[root.keyCode] == nil, continuationScopes[root] == nil,
                  !reservedRoots.contains(where: { $0.signature.keyCode == root.keyCode }),
                  !root.functionKeyFallbacks.contains(where: { claims[$0] != nil || continuationScopes[$0] != nil })
            else { return }

            result[claim.id] = route
            return
          }
          if installedRoots.contains(root) {
            // A scoped shell cannot arm a timed Control or untimed button family.
            for claim in family where claim.bundle != nil {
              guard let bundle = claim.bundle, claim.literalShell, claim.eligibleScope, claim.unconditional,
                    !claim.preferred,
                    let path = claim.path, path.count > 1, var route = claim.route, route.allowedBundles == [bundle],
                    family.filter({ $0.bundle == bundle && $0.path?.dropFirst().first == path[1] }).count == 1
              else { continue }

              if route.isolatedShellContinuations != nil {
                let peers = reservations.filter {
                  $0
                    .signature == root &&
                    ($0.allowedBundleIdentifiers.isEmpty || $0.allowedBundleIdentifiers.contains(bundle)) &&
                    !$0.disallowedBundleIdentifiers.contains(bundle)
                }
                let globals = peers.filter(\.allowedBundleIdentifiers.isEmpty)
                guard peers.contains(where: { $0.workflowID == claim.id && $0.allowedBundleIdentifiers == [bundle] }),
                      workspaceRootFlags[root.keyCode] == nil, wildcardContinuationScopes.isDisjoint(with: [
                        nil,
                        bundle
                      ]),
                      continuationScopes[root, default: []].isDisjoint(with: [nil, bundle]),
                      !reservedRoots.contains(where: { $0.signature.workflowSignature == root.workflowSignature }),
                      family.filter({ $0.bundle == bundle && $0.hasScript }).count == 1,
                      family.filter({ $0.bundle == nil || $0.bundle == bundle }).allSatisfy({
                        $0.plainPrefix && $0.unconditional && $0.path?.count == 2 && !$0.preferred
                      }),
                      globals.contains(where: \.isAvailable),
                      peers.allSatisfy({ $0.continuation.count == 1 && !$0.endsWithAnyKey && $0.modeIDs.isEmpty &&
                          !$0.leaderKey && !$0.keepLastPartialMatch && !$0.retainWhileModifierHeld && $0
                          .holdDuration == nil &&
                          ($0.allowedBundleIdentifiers.isEmpty || !$0.isAvailable) }),
                      peers.filter({ $0.continuation == [path[1]] }).map(\.workflowID) == [claim.id] else { continue }

                route.isolatedShellContinuations = Set(globals.map { $0.continuation[0] })
                  .sorted { ($0.keyCode, $0.flags) < ($1.keyCode, $1.flags) }
                  .map { .init(display: "", code: $0.keyCode, flags: $0.flags) }
                route.claimsSharedPrefix = true
                result[claim.id] = route
                continue
              }
              if let delay = route.prefixHoldMilliseconds, path.count == 2 {
                let peers = reservations.filter { $0.signature == root && $0.allowedBundleIdentifiers == [bundle] }
                guard peers
                  .contains(where: {
                    $0.isAvailable && !$0.requiresOwnedPrefix && $0.holdDuration == .milliseconds(delay) }),
                  peers.contains(where: {
                    $0.workflowID == claim.id && !$0.isAvailable && !$0.keepLastPartialMatch && !$0
                      .retainWhileModifierHeld &&
                      $0.holdDuration == .milliseconds(delay) && $0.continuation == [path[1]]
                  }) else { continue }

                route.claimsSharedPrefix = true
                result[claim.id] = route
                continue
              }
              guard path.count == 3,
                    reservations.contains(where: { owner in
                      owner.signature == root && owner.allowedBundleIdentifiers == [bundle] && owner
                        .isAvailable && !owner.requiresOwnedPrefix &&
                        owner.holdDuration == nil && !owner.retainWhileModifierHeld && !owner.continuation.isEmpty &&
                        family.contains { $0.id == owner.workflowID && $0.marker?.reviewedButton != nil }
                    }),
                    reservations.contains(where: {
                      $0.workflowID == claim.id && $0.signature == root && $0.allowedBundleIdentifiers == [bundle] &&
                        !$0.isAvailable && $0.holdDuration == nil && !$0.retainWhileModifierHeld && $0.continuation
                        .elementsEqual(path.dropFirst())
                    }) else { continue }

              route.claimsSharedPrefix = true
              result[claim.id] = route
            }
            let globals = family.filter { $0.bundle == nil }
            for claim in globals {
              let pinned = pinnedLeaves.contains(claim.id)
              guard claim.literalShell || pinned, claim.eligibleScope, claim.unconditional, !claim.preferred,
                    let path = claim.path, path.count > 2, var route = claim.route,
                    globals.last(where: { $0.path == path })?.id == claim.id,
                    !globals
                      .contains(where: {
                        $0.path != path && ($0.path?.starts(with: path) == true || path.starts(with: $0.path ?? [])) }),
                    (1 ..< path.count)
                      .allSatisfy({ length in
                        globals.last(where: { $0.path?.starts(with: path.prefix(length)) == true })?
                          .plainPrefix == true }),
                    let rule = reservations
                      .first(where: { $0.workflowID == claim.id && $0.allowedBundleIdentifiers.isEmpty }),
                    !rule.isAvailable, !rule.retainWhileModifierHeld, rule.signature == root,
                    rule.continuation.elementsEqual(path.dropFirst()) else { continue }

              if pinned {
                if path.count == 4 {
                  // Only group intact compiled siblings. A separate native leaf may share the partial.
                  let siblings = globals.filter { $0.hasScript && $0.path?.starts(with: path.dropLast()) == true }
                  guard siblings.count > 1, Set(siblings.compactMap { $0.path?.last }).count == siblings.count,
                        siblings.allSatisfy({ sibling in
                          guard let keys = sibling.path, keys.count == 4, pinnedLeaves.contains(sibling.id),
                                sibling.unconditional, sibling.eligibleScope, !sibling.preferred, sibling.route != nil,
                                globals.filter({ $0.path == keys }).count == 1 else { return false }

                          return reservations.contains {
                            $0.workflowID == sibling.id && $0.signature == root && $0.continuation
                              .elementsEqual(keys.dropFirst()) &&
                              !$0.isAvailable && $0.allowedBundleIdentifiers.isEmpty && $0
                              .disallowedBundleIdentifiers == rule.disallowedBundleIdentifiers &&
                              $0.holdDuration == nil && !$0.retainWhileModifierHeld
                          }
                        }) else { continue }
                }
                guard rule.holdDuration == nil, globals.filter({ $0.path == path }).count == 1,
                      reservations.contains(where: {
                        $0.signature == root && $0.allowedBundleIdentifiers.isEmpty && $0.isAvailable && !$0
                          .requiresOwnedPrefix &&
                          !$0.continuation.isEmpty && $0.holdDuration == nil && !$0.retainWhileModifierHeld
                      }) else { continue }
              }
              route.claimsSharedPrefix = true
              route.excludedBundleIdentifiers = rule.disallowedBundleIdentifiers.isEmpty ? nil : rule
                .disallowedBundleIdentifiers.sorted()
              result[claim.id] = route
            }
            return
          }
          guard workspaceRootFlags[root.keyCode] == nil,
                family.count == 1 || !family.contains(where: \.preferred),
                family.allSatisfy({ $0.unconditional && $0.hasExactScope }) else { return }

          if !family.allSatisfy({ $0.path == [root] }) {
            // Only an isolated family of explicit, non-repeating shell pairs can own a prefix.
            guard let first = family.first, !first.preferred, complexContinuationScopes[root] == nil,
                  family.allSatisfy({ $0.eligibleScope && $0.bundle == first.bundle && $0.literalShell &&
                      $0.path?.count == 2 && $0.path?.last != root && $0.marker == nil }) else { return }

            for peers in Dictionary(grouping: family, by: \.path).values {
              guard let winner = peers.last, var route = winner.route else { continue }

              route.guardedPrecedingKeys = precedingKeys[root]
              result[winner.id] = route
            }
            return
          }
          // v3 writes exact entries in saved order and tries the app entry before global.
          // An unsupported or unapproved winner still reserves its scope.
          let scopes = Dictionary(grouping: family, by: \.bundle)
          var winningBundles: [String: (route: ImportedKeyboardRoute, bundles: [String])] = [:]
          for (bundle, peers) in scopes {
            guard let winner = peers.last, var route = winner.route else { continue }

            let continuations = winner.literalShell ? complexContinuationScopes[root, default: []] : continuationScopes[
              root,
              default: []
            ]
            guard !continuations.contains(nil) else { continue }

            if winner.literalShell { route.guardedPrecedingKeys = precedingKeys[root] }
            if let bundle {
              guard !continuations.contains(bundle),
                    !family.contains(where: { $0.marker?.matchesScope(bundle) == true }) else { continue }

              winningBundles[winner.id, default: (route, [])].bundles.append(bundle)
            } else {
              guard peers.allSatisfy(\.eligibleScope),
                    !family.contains(where: { $0.marker?.allowedBundles.isEmpty == true }) else { continue }

              var excluded = Set(scopes.keys.compactMap(\.self)).union(continuations.compactMap(\.self))
              if !winner.literalShell, let prefixes = scriptPrefixes[root] {
                let guarded = prefixes
                  .filter { scopes[$0.key] == nil && uncertainPrefixes[root]?.contains($0.key) != true }
                if !guarded.isEmpty {
                  route.scopedScriptPrefixes = guarded
                  excluded.subtract(guarded.keys)
                }
              }
              route.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
              result[winner.id] = route
            }
          }
          for (id, entry) in winningBundles {
            let sorted = entry.bundles.sorted()
            result[id] = .init(
              keys: entry.route.keys,
              bundleIdentifier: sorted[0],
              additionalBundleIdentifiers: Array(sorted.dropFirst()),
              guardedPrecedingKeys: entry.route.guardedPrecedingKeys
            )
          }
        }
        if shellOnly {
          resolveShellFamily()
          continue
        }
        // Keep playback and menu temporaries off the archive decoder's worker stack.
        @inline(never) func resolveStandalonePlayback() {
          let continuations = continuationScopes[root, default: []].union(wildcardContinuationScopes)
          if family.count == 1, let claim = family.first, claim.bundle == nil, claim.unconditional, claim.eligibleScope,
             continuations.isEmpty, workspaceRootFlags[root.keyCode] == nil,
             let playback = standalonePlayback[claim.id],
             !requireMarker || claim.marker == playback {
            result[claim.id] = playback
          }
          for claim in family where claim.bundle != nil {
            guard var playback = standalonePlayback[claim.id], workspaceRootFlags[root.keyCode] == nil,
                  playback.allowedBundles.allSatisfy({ !continuations.contains($0) }),
                  family.allSatisfy({ peer in
                    if peer.id == claim
                      .id || (peer.hasExactScope && peer.bundle.map(playback.matchesScope) == false) { return true }
                    // v3's later exact entry wins per app. Never displace a reviewed menu or a prefix.
                    return playback.dispatchesRepeat == nil && playback.playbackHoldDuration == nil && peer
                      .menu != nil &&
                      peer.marker == nil && peer.unconditional && peer.eligibleScope && peer.path == [root] &&
                      family.last(where: { $0.bundle == peer.bundle })?.id == claim.id
                  }) else { continue }

            if continuations.contains(nil) {
              guard !wildcardContinuationScopes.contains(nil), let incoming = incomingPaths[root],
                    let path = incoming.first?.playback, incoming.allSatisfy({ $0.playback == path }) else { continue }

              playback.guardedIncomingPaths = [path]
            }
            if !requireMarker || claim.marker == playback { result[claim.id] = playback }
          }
        }
        @inline(never) func resolveStandaloneMenus() {
          let continuations = continuationScopes[root, default: []].union(wildcardContinuationScopes)
          if workspaceRootFlags[root.keyCode] == nil, continuations.isEmpty,
             family.allSatisfy({ $0.bundle == nil && $0.eligibleScope && $0.unconditional && $0.path == [root] }),
             let winner = family.last, let menu = winner.menu, !requireMarker || winner.marker == menu {
            result[winner.id] = menu
          }
          for claim in family where claim.bundle != nil {
            // A workspace can add modifiers, but cannot drop modifiers from its saved chord.
            guard workspaceRootFlags[root.keyCode]?.contains(where: { root.flags & $0 == $0 }) != true,
                  claim.path == [root], var menu = claim.menu, !wildcardContinuationScopes.contains(nil),
                  menu.allowedBundles.allSatisfy({ bundle in
                    family.last(where: { $0.bundle == bundle })?.id == claim.id &&
                      family.filter { $0.bundle == nil || $0.bundle == bundle }
                      .allSatisfy { $0.unconditional && $0.hasExactScope }
                  }) else { continue }

            // A script prefix may pass through without consent. Observe it without acquiring it.
            if continuations == [nil], let paths = incomingPaths[root], paths.count == 1,
               let path = paths.first?.path, let prefix = path.first, path.count == 2,
               claims[prefix.signature]?.allSatisfy({ $0.scriptPair && $0.unconditional && !$0.preferred }) == true,
               menu.allowedBundles.count == 1, menu.menuHoldDuration == nil, menu.menuPassthrough == nil {
              menu.guardedIncomingPaths = [path]
            } else if continuations == [nil], !claim.allowsRepeat, menu.menuHoldDuration == nil,
                      menu.menuPassthrough == nil,
                      let paths = incomingPaths[root], paths.count > 1,
                      let path = paths.first?.playback, let prefix = path.first?.signature,
                      (prefix.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue && root.workflowSignature
                        .flags != prefix.workflowSignature.flags) ||
                      (prefix.workflowSignature.flags == CGEventFlags.maskControl.rawValue && paths.first?
                        .path == path),
                      paths.allSatisfy({ $0.bundle == nil && $0.playback == path }),
                      let peers = claims[prefix], peers.last(where: { $0.bundle == nil })?.plainPrefix == true,
                      peers.allSatisfy({ peer in
                        if let bundle = peer.bundle { return !menu.matchesScope(bundle) }
                        // An unrelated delayed sibling cannot retain the Control prefix or own the guarded path.
                        let unrelatedControlLeaf = prefix.workflowSignature.flags == CGEventFlags.maskControl
                          .rawValue &&
                          peer.delayedGlobalPair && peer.path?.count == 2 && peer.path?.last != root && peer
                          .marker == nil
                        return peer.unconditional && peer
                          .eligibleScope && (peer.plainPrefix || unrelatedControlLeaf) && (peer.path?.count ?? 0) > 1 &&
                          (peer.path != [prefix, root] || peer.marker == nil)
                      }) {
              // Duplicate unreviewed destinations reserve one physical path. Observe it without arming either owner.
              menu.guardedIncomingPaths = [path]
            } else if menu.allowedBundles.contains(where: continuations.contains) {
              guard menu.allowedBundles.count == 1, !continuations.contains(nil), wildcardContinuationScopes.isEmpty,
                    menu.menuPassthrough == nil,
                    let incoming = incomingPaths[root]?.filter({ $0.bundle == claim.bundle }),
                    !incoming.isEmpty,
                    incoming
                      .allSatisfy({ $0.path == nil || ($0.path?.count == 2 && $0.path?.last?.signature == root) })
              else { continue }

              menu.guardedIncomingPaths = incoming.compactMap(\.path)
              if let unresolved = incoming.first(where: { $0.path == nil }) {
                if incoming.filter({ $0.path == nil }).count == 1, menu.menuHoldDuration == nil {
                  controlMenus.append((claim, menu, unresolved.id))
                }
                continue
              }
            }
            if continuations.contains(nil), menu.guardedIncomingPaths == nil {
              if menu.menuHoldDuration == nil, menu.menuPassthrough == nil { overlappingMenus.append((claim, menu)) }
            } else if !requireMarker || claim.marker == menu { result[claim.id] = menu }
          }
        }
        if !heldOnly, !family.contains(where: \.preferred) {
          resolveStandalonePlayback()
          resolveStandaloneMenus()
        }
        // A single global application action may own the root outside every scoped claim.
        // Also exclude unresolved sequence continuations: their prefixes may have passed through.
        if !heldOnly, family.count != 1 || continuationScopes[root] != nil || !wildcardContinuationScopes.isEmpty {
          for index in family.indices
            where family[index].fixedOutput && family[index].bundle == nil && family[index].route?.replacement != nil {
            family[index].direct = false
          }
        }
        let globals = family.filter { $0.bundle == nil }
        // Keep an app's distinct root (including timed and exact owners) and an incoming
        // continuation out of the global projection. Those contexts retain their saved bindings.
        let incoming = otherPrefixScopes[root, default: []].union(wildcardContinuationScopes)
        if family.contains(where: { $0.route?.navigationMacro != nil }) {
          guard family.count == 1, let claim = globals.first, claim.eligibleScope, claim.unconditional,
                !claim.preferred, claim.plainPrefix, incoming.isEmpty, workspaceRootFlags[root.keyCode] == nil,
                let route = claim.route, !requireMarker || claim.marker == route else { continue }

          result[claim.id] = route
          continue
        }
        var buttonScopes = Set<String>()
        @inline(never) func resolveControlPrefixes() {
          if !heldOnly, !incoming.contains(nil), workspaceRootFlags[root.keyCode] == nil,
             family.contains(where: { scopedButtons[$0.id] != nil }), family.allSatisfy(\.hasExactScope) {
            for (scope, peers) in Dictionary(grouping: family, by: \.bundle) {
              guard let scope, !incoming.contains(scope), peers.contains(where: { scopedButtons[$0.id] != nil }),
                    peers
                      .allSatisfy({
                        $0.eligibleScope && $0.unconditional && !$0.preferred && $0
                          .plainPrefix && ($0.path?.count ?? 0) >= 2 }),
                    Set(peers.compactMap { $0.path?[1] }).count == peers.count else { continue }

              buttonScopes.insert(scope)
            }
          }
          if globals.isEmpty, !incoming.contains(nil), workspaceRootFlags[root.keyCode] == nil,
             family.contains(where: { timedControlLeaves[$0.id] != nil }) {
            for (scope, peers) in Dictionary(grouping: family, by: \.bundle) {
              guard let scope, !incoming.contains(scope), let delay = peers.last?.controlDelay, delay > 0,
                    peers.allSatisfy({ !$0.preferred && ($0.controlDelay == 0 || $0.controlDelay == delay) }),
                    Set(peers.compactMap { $0.path?[1] }).count == peers.count,
                    peers.contains(where: { timedControlLeaves[$0.id] != nil }) else { continue }

              let ownsRoot = !requireMarker || peers
                .contains { $0.marker != nil && $0.marker == timedControlLeaves[$0.id] }
              for peer in peers {
                guard let path = peer.path else { continue }

                // An owned-only leaf cannot transfer the hold or replay either prefix into the menu.
                let route = timedControlLeaves[peer.id] ?? (ownsRoot ? nestedMenus[peer.id] : nil)
                let reviewed = route != nil && (!requireMarker || peer.marker == route)
                if reviewed { result[peer.id] = route }
                addSharedRule(.init(
                  workflowID: peer.id,
                  signature: root,
                  allowedBundleIdentifiers: [scope],
                  continuation: Array(path.dropFirst()),
                  allowRepeat: false,
                  holdDuration: .milliseconds(delay),
                  keepLastPartialMatch: peer.keepsControlPrefix,
                  isAvailable: reviewed,
                  requiresOwnedPrefix: nestedMenus[peer.id] != nil
                ))
              }
            }
          }
        }
        resolveControlPrefixes()
        var handlesFunctionFamily = false
        if !heldOnly, root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue,
           globals.count > 1, globals.contains(where: \.functionDestination), globals.last?.plainPrefix == true,
           globals.allSatisfy({ $0.eligibleScope && ($0.path?.count ?? 0) > 1 }),
           family.allSatisfy({ $0.hasExactScope && $0.unconditional && $0.path != nil }),
           family.filter(\.preferred).allSatisfy({ preferred in
             guard let path = preferred.path else { return false }

             return !globals
               .contains {
                 $0.functionDestination && ($0.path?.starts(with: path) == true || path.starts(with: $0.path ?? [])) }
           }),
           !incoming.contains(nil), workspaceRootFlags[root.keyCode] == nil {
          handlesFunctionFamily = true
          // Keep per-family route copies off the archive decoder's worker stack.
          @inline(never) func resolveFunctionFamily() {
            let scoped = Dictionary(grouping: family.filter { $0.bundle != nil }, by: \.bundle)
            let incomingApps = Set(incoming.compactMap(\.self))
            // A reviewed scoped Hide owns an ordinary partial. Other exact children in
            // that app still fall back to the global path when the app has no override.
            let ownedScopes = Set(scoped.compactMap { bundle, peers -> String? in
              guard let bundle, !incomingApps.contains(bundle), peers.count == 1, let owner = peers.first,
                    owner.plainPrefix, owner.path?.count == 2, owner.route?.application != nil,
                    owner.marker == owner.route else { return nil }

              return bundle
            })
            let reservedScopes = Set(family.compactMap(\.bundle)).subtracting(ownedScopes).union(incomingApps)
            // A single exact scoped system action owns the press, not the global Fn partial.
            for (scope, peers) in scoped {
              guard let scope, !incomingApps.contains(scope), peers.count == 1, let claim = peers.first,
                    claim.eligibleScope, !claim.preferred, claim.path == [root], claim.plainPrefix,
                    var route = claim.route, route.systemAction != nil else { continue }

              route.overridesFunctionPrefix = true
              if !requireMarker || claim.marker == route { result[claim.id] = route }
            }
            // The scoped rule owns the first stroke. A global menu may complete a
            // different branch, but cannot arm the root if the scoped rule is unavailable.
            let menuOwners = scoped.compactMapValues { peers -> KeyboardTriggers.Signature? in
              guard peers.count == 1, let owner = peers.first, owner.plainPrefix,
                    owner.menu != nil || owner.sharedDestinationSequence?.dispatchesRepeat == true,
                    let path = owner.path, path.count > 1 else { return nil }

              return path[1]
            }
            let retain = globals.contains(where: \.applicationDestination)
            // The last scoped partial owns timing even when its action is unavailable.
            let timedMenus = scoped.compactMapValues { peers -> Int? in
              guard let delay = peers.last?.timedFunctionDelay, delay > 0,
                    peers.contains(where: { functionLeaves[$0.id]?.menuHoldDuration != nil }),
                    peers.allSatisfy({ !$0.preferred && $0.timedFunctionDelay == delay }),
                    Set(peers.compactMap { $0.path?[1] }).count == peers.count else { return nil }

              return delay
            }
            @inline(never) func resolveGlobalFunctionLeaves() {
              for claim in globals {
                guard let path = claim.path else { continue }

                let shadowed = ownedScopes.filter { scope in scoped[scope]?.contains { $0.path == path } == true }
                var excluded = reservedScopes.union(shadowed)

                var route = claim.functionDestination ? claim.route : nil
                if let leaf = functionLeaves[claim.id], claim.plainPrefix || leaf.modeSwitch != nil,
                   !globals
                     .contains(where: {
                       $0.path != path && ($0.path?.starts(with: path) == true || path.starts(with: $0.path ?? [])) }) {
                  route = leaf
                }
                if !retain, claim.menu?.sharedMenuLeaf == true, claim.plainPrefix,
                   !globals
                     .contains(where: {
                       $0.path != path && ($0.path?.starts(with: path) == true || path.starts(with: $0.path ?? [])) }) {
                  route = claim.menu
                  excluded = excluded
                    .filter { incomingApps.contains($0) || menuOwners[$0] == nil || menuOwners[$0] == path[1] }
                }
                // Timing belongs to the last partial owner at each physical prefix.
                for length in 1 ..< path.count
                  where globals.last(where: { $0.path?.starts(with: path.prefix(length)) == true })?
                  .plainPrefix != true {
                  route = nil
                }
                if globals.last(where: { $0.path == path })?.id != claim.id { route = nil }
                route?.claimsSharedPrefix = true
                route?.retainWhileModifierHeld = retain ? true : nil
                route?.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
                // Keep existing narrower reviews intact until the user reviews the expansion.
                if requireMarker, let saved = claim.marker, route?.expandsMenuScope(of: saved) == true {
                  route = saved
                  excluded = Set(saved.excludedBundleIdentifiers ?? [])
                }
                let approved = route != nil && (!requireMarker || claim.marker == route)
                if approved { result[claim.id] = route }
                addSharedRule(.init(
                  workflowID: claim.id,
                  signature: root,
                  disallowedBundleIdentifiers: excluded,
                  continuation: Array(path.dropFirst()),
                  allowRepeat: false,
                  isAvailable: approved,
                  requiresOwnedPrefix: route?.isApplicationBridgeLeaf == true || route?
                    .sharedMenuLeaf == true || functionLeaves[claim.id] != nil,
                  retainWhileModifierHeld: retain
                ))
                if retain, !excluded.isEmpty {
                  // A retained global prefix can enter a shadowed scope before the next press.
                  addSharedRule(.init(
                    workflowID: claim.id,
                    signature: root,
                    allowedBundleIdentifiers: excluded,
                    continuation: Array(path.dropFirst()),
                    allowRepeat: false,
                    isAvailable: false
                  ))
                }
              }
            }
            resolveGlobalFunctionLeaves()
            @inline(never) func resolveScopedFunctionLeaves() {
              for claim in family where claim.bundle != nil {
                guard let path = claim.path, path.count > 1, let bundle = claim.bundle else { continue }

                let hide = claim.route?.application != nil && claim.route == claim.marker && !incoming.contains(bundle)
                var menu = claim.menu
                menu?.claimsSharedPrefix = true
                var generated = claim.sharedDestinationSequence
                if generated?.dispatchesRepeat != true, generated?.keyboardPairDigest == nil { generated = nil }
                generated?.claimsSharedPrefix = true
                var candidate = menu ?? generated ?? functionLeaves[claim.id] ?? nestedMenus[claim.id]
                if nestedMenus[claim.id] != nil, requireMarker,
                   scoped[bundle]?
                     .contains(where: { $0.marker?.menuHoldDuration != nil && $0.marker == functionLeaves[$0.id] }) !=
                     true {
                  candidate = nil
                }
                if candidate?.menuHoldDuration != nil {
                  if incoming.contains(bundle) || timedMenus[bundle] == nil { candidate = nil }
                }
                else if candidate?.allowedBundles
                  .allSatisfy({ !incoming.contains($0) && scoped[$0]?.count == 1 }) != true { candidate = nil }
                if buttonScopes.contains(bundle), let button = scopedButtons[claim.id] { candidate = button }
                // A later ordinary partial overwrites the earlier hold in v3, even if its own leaf is unavailable.
                if let tap = sharedPlayback[claim.id], tap.playbackHoldDuration != nil, let peers = scoped[bundle],
                   !incoming.contains(bundle), peers.last?.plainPrefix == true,
                   peers.allSatisfy({ $0.eligibleScope && !$0.preferred && $0.path?.count == 2 &&
                       ($0.id == claim.id || ($0.plainPrefix && $0.path != path)) }) {
                  candidate = tap
                  candidate?.claimsSharedPrefix = true
                }
                let reviewed = candidate != nil && (!requireMarker || claim.marker == candidate)
                if reviewed { result[claim.id] = candidate }
                addSharedRule(.init(
                  workflowID: claim.id,
                  signature: root,
                  allowedBundleIdentifiers: [bundle],
                  continuation: Array(path.dropFirst()),
                  allowRepeat: false,
                  holdDuration: (timedMenus[bundle] ?? candidate?.prefixHoldMilliseconds)
                    .map { .milliseconds($0) },
                  isAvailable: hide || reviewed,
                  requiresOwnedPrefix: nestedMenus[claim.id] != nil
                ))
              }
            }
            resolveScopedFunctionLeaves()
          }
          resolveFunctionFamily()
        }
        @inline(never) func resolveTimedSequences() {
          if family.allSatisfy({ $0.hasExactScope && $0.unconditional && !$0.preferred }),
             workspaceRootFlags[root.keyCode] == nil {
            let blocked = continuationScopes[root, default: []].union(wildcardContinuationScopes)
            for claim in family {
              guard let route = scopedExactReplacements[claim.id], !blocked.contains(nil),
                    route.allowedBundles.allSatisfy({ bundle in
                      !blocked.contains(bundle) && family.last(where: { $0.bundle == bundle })?.id == claim.id
                    }), !requireMarker || claim.marker == route else { continue }

              result[claim.id] = route
            }
          }
          if family.contains(where: { timedSequences[$0.id] != nil }), globals.isEmpty,
             !family.contains(where: \.preferred), workspaceRootFlags[root.keyCode] == nil {
            let blocked = continuationScopes[root, default: []].union(wildcardContinuationScopes)
            for (scope, peers) in Dictionary(grouping: family, by: \.bundle) {
              guard let scope, !blocked.contains(scope), !wildcardContinuationScopes.contains(nil),
                    let first = peers.first.flatMap({ timedSequences[$0.id] }) else { continue }

              // The first partial owns leader timing; the last exact path owns the destination.
              if first.leaderKey == true {
                guard blocked.contains(nil), peers.allSatisfy({ peer in
                  timedSequences[peer.id] != nil && peer.path?.allSatisfy { $0.workflowSignature.flags == 0 } == true
                }) else { continue }

                overlappingHeld.append(peers)
                continue
              }
              guard Set(peers.compactMap(\.path)).count == peers.count,
                    peers.allSatisfy({ peer in
                      guard let route = timedSequences[peer.id],
                            route.prefixHoldMilliseconds == first.prefixHoldMilliseconds,
                            (route.generatedKeyboardSequence != nil) == (first.generatedKeyboardSequence != nil)
                      else { return false }

                      return blocked.contains(nil) || !requireMarker || peer.marker == route
                    }) else { continue }

              if blocked.contains(nil) { overlappingHeld.append(peers) }
              else { for peer in peers { result[peer.id] = timedSequences[peer.id] } }
            }
          }
          // v3 looks up the first stroke in the app cache before trying the global sequence.
          if globals.count == 1, let claim = globals.first, var route = claim.globalOpenSequence,
             claim.eligibleScope, family.allSatisfy(\.unconditional), !family.contains(where: \.preferred),
             workspaceRootFlags[root.keyCode] == nil {
            let continuations = continuationScopes[root, default: []].union(wildcardContinuationScopes)
            if !continuations.contains(nil) {
              let excluded = Set(family.compactMap(\.bundle)).union(continuations.compactMap(\.self))
              route.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
              if !requireMarker || claim.marker == route { result[claim.id] = route }
            }
          }
        }
        resolveTimedSequences()
        @inline(never) func resolveSharedPrefixes() {
          // The last saved partial in each scope determines the root's behavior.
          // Unavailable terminals still reserve their exact path after a reviewed leaf arms it.
          let exactSingleScopes = family.allSatisfy(\.eligibleScope)
          let hasNewWindow = family.contains { $0.sharedDestinationSequence?.newWindowTiling != nil }
          let hasText = family.contains { $0.sharedDestinationSequence?.textDigest != nil }
          let hasPair = family.contains { $0.sharedDestinationSequence?.keyboardPairDigest != nil }
          let ordinaryFamily =
            (exactSingleScopes || ((hasNewWindow || hasText) && family.allSatisfy(\.hasExactScope))) &&
            (continuationScopes[root] == nil || hasNewWindow)
          let playbackFamily = family.contains { sharedPlayback[$0.id] != nil } && family.allSatisfy(\.hasExactScope)
          // Global Fn pairs can own an untimed root only outside every scoped family and incoming path.
          let globalPairs = globals.compactMap { globalFunctionPairs[$0.id] }
          let ownsFunctionRoot = !incoming.contains(nil) && family.allSatisfy(\.hasExactScope) &&
            globals.allSatisfy { $0.eligibleScope && $0.plainPrefix } && Set(globals.compactMap(\.path))
            .count == globals.count &&
            globalPairs.contains { $0.sharedMenuLeaf == true } && globalPairs
            .contains { $0.guardedSharedPlayback == true }
          // Duplicate global web claims do not decide ownership inside an exact app scope.
          let buttonFamily = !handlesFunctionFamily && !buttonScopes.isEmpty && globals.allSatisfy {
            $0.eligibleScope && $0.unconditional && $0.plainPrefix && $0.globalOpenSequence != nil && $0.path == globals
              .first?.path
          }
          var handledButtons = false
          if !heldOnly, !handlesFunctionFamily, family.count > 1 || hasText || hasPair,
             !(globals.count == 1 && globals.first?.globalOpenSequence != nil),
             ordinaryFamily || playbackFamily || ownsFunctionRoot,
             family.allSatisfy({ $0.unconditional && !$0.preferred &&
                 ($0.path?.count == 2 || (globals.isEmpty && $0.path?.count == 3)) }),
             workspaceRootFlags[root.keyCode] == nil, wildcardContinuationScopes.isEmpty {
            let scopes = Dictionary(grouping: family, by: \.bundle)
            if scopes.values.allSatisfy({ peers in
              guard peers.last?
                .plainPrefix == true ||
                (hasText && peers.allSatisfy { $0.sharedDestinationSequence == nil && $0.menu == nil })
              else { return false }

              let paths = peers.compactMap(\.path)
              let triples = paths.filter { $0.count == 3 }
              // A two-stroke terminal must not compete with a three-stroke partial in the same scope.
              return triples.isEmpty || (peers.allSatisfy(\.plainPrefix) &&
                !triples.contains { paths.contains(Array($0.prefix(2))) })
            }) {
              handledButtons = buttonFamily
              for peers in scopes.values {
                for winners in Dictionary(grouping: peers, by: \.path).values {
                  guard let winner = winners.last, let path = winner.path else { continue }

                  var route = ordinaryFamily ? winner.sharedDestinationSequence ?? winner.menu : nil
                  if route?.keyboardPairDigest != nil, !peers.allSatisfy(\.plainPrefix) { route = nil }
                  if !exactSingleScopes, route?.newWindowTiling == nil, route?.textDigest == nil,
                     !(route?.keyboardPairDigest != nil && winner.bundle != nil && peers.allSatisfy(\.eligibleScope)) {
                    route = nil }
                  if route?.generatedKeyboardSequence != nil,
                     route?.dispatchesRepeat == true || (route?.newWindowTiling == nil && scopes.count != 1) ||
                     winner.bundle == nil || !peers.allSatisfy(\.plainPrefix) { route = nil }
                  if continuationScopes[root] != nil {
                    let incoming = incomingWindowPaths[root, default: []]
                      .filter { $0.bundle == nil || $0.bundle == winner.bundle }
                    if route?.newWindowTiling != nil, incoming.count == 1, let path = incoming.first?.path {
                      route?.newWindowIncomingPath = path
                    } else if route?.newWindowTiling == nil || !incoming.isEmpty { route = nil }
                  }
                  if route?.textDigest != nil, winner.bundle == nil, winner.marker?.excludedBundleIdentifiers != nil,
                     !incoming.contains(nil), winners.count == 1, peers.allSatisfy(\.plainPrefix) {
                    // Recompute the playback family's exclusions; a stale marker must not expand.
                    let excluded = Set(family.compactMap(\.bundle)).union(incoming.compactMap(\.self))
                    route?.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
                  }
                  if route == nil, var candidate = sharedPlayback[winner.id], winners.count == 1,
                     !otherPrefixScopes[root, default: []].contains(nil), peers.allSatisfy(\.plainPrefix) {
                    if winner.bundle == nil,
                       globals.contains(where: { $0.sharedDestinationSequence?.textDigest != nil || $0.menu != nil }) {
                      let excluded = Set(family.compactMap(\.bundle))
                        .union(otherPrefixScopes[root, default: []].compactMap(\.self))
                      candidate.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
                      route = candidate
                    } else if winner.bundle != nil, candidate.allowedBundles.allSatisfy({ bundle in
                      guard let siblings = scopes[bundle], siblings.allSatisfy(\.plainPrefix),
                            !otherPrefixScopes[root, default: []].contains(bundle) else { return false }

                      return siblings.filter { $0.path == path }.map(\.id) == [winner.id]
                    }) {
                      route = candidate
                    }
                  }
                  if ownsFunctionRoot, winner.bundle == nil, var candidate = globalFunctionPairs[winner.id] {
                    let excluded = Set(family.compactMap(\.bundle)).union(incoming.compactMap(\.self))
                    if candidate.windowSwitcherDigest != nil {
                      // The picker only completes a reserved path; it cannot arm any scope.
                      if !requireMarker || globals.contains(where: { peer in
                        guard var owner = globalFunctionPairs[peer.id],
                              owner.sharedMenuLeaf == true else { return false }

                        owner.claimsSharedPrefix = true
                        owner.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
                        return peer.marker == owner
                      }) { route = candidate }
                    } else {
                      candidate.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
                      route = candidate
                    }
                  }
                  if buttonFamily, let bundle = winner.bundle, buttonScopes.contains(bundle),
                     let button = scopedButtons[winner.id] {
                    route = button
                  }
                  route?.claimsSharedPrefix = true
                  let approved = route != nil && (!requireMarker || winner.marker == route)
                  if approved { result[winner.id] = route }
                  addSharedRule(.init(
                    workflowID: winner.id,
                    signature: root,
                    allowedBundleIdentifiers: winner.bundle.map { [$0] } ?? [],
                    disallowedBundleIdentifiers: Set(route?.excludedBundleIdentifiers ?? []),
                    continuation: Array(path.dropFirst()),
                    allowRepeat: false,
                    isAvailable: approved,
                    requiresOwnedPrefix: route?.usesPlaybackEdges == true || route?
                      .windowSwitcherDigest != nil
                  ))
                  if let excluded = route?.excludedBundleIdentifiers,
                     route?.usesPlaybackEdges == true || route?.textDigest != nil {
                    // Keep an unavailable global leaf reserved unless an app owns that exact path.
                    let blocked = excluded.filter { bundle in scopes[bundle]?.contains { $0.path == path } == false }
                    if !blocked.isEmpty {
                      addSharedRule(.init(
                        workflowID: winner.id,
                        signature: root,
                        allowedBundleIdentifiers: Set(blocked),
                        continuation: Array(path.dropFirst()),
                        allowRepeat: false,
                        isAvailable: false
                      ))
                    }
                  }
                }
              }
            }
          }
          if buttonFamily, !handledButtons {
            for peer in family {
              guard let bundle = peer.bundle, buttonScopes.contains(bundle), let path = peer.path else { continue }

              let button = scopedButtons[peer.id]
              let reviewed = button != nil && (!requireMarker || peer.marker == button)
              if reviewed { result[peer.id] = button }
              addSharedRule(.init(
                workflowID: peer.id,
                signature: root,
                allowedBundleIdentifiers: [bundle],
                continuation: Array(path.dropFirst()),
                allowRepeat: false,
                isAvailable: reviewed
              ))
            }
          }
        }
        resolveSharedPrefixes()
        // A standalone action can share a key with a continuation only when every incoming global path is known.
        var blockedScopes = continuationScopes[root, default: []]
        var guards: [[ImportedKeyboardRoute.Key]]?
        var replacementGuard: [ImportedKeyboardRoute.Key]?
        if blockedScopes.contains(nil), wildcardContinuationScopes.isEmpty, let incoming = incomingPaths[root] {
          let global = incoming.filter { $0.bundle == nil }
          let paths = global.compactMap(\.path)
          // Duplicate global claims still describe one physical path. Never rewrite its second stroke.
          if let path = paths.first, path.count == 2, incoming.allSatisfy({ $0.bundle == nil && $0.path == path }) {
            replacementGuard = path
          }
          if root.workflowSignature.flags == CGEventFlags.maskSecondaryFn.rawValue, !paths.isEmpty,
             paths.count == global.count {
            guards = paths.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
            // Scoped copies of the same physical sequence are covered by the same guard.
            blockedScopes = Set(incoming.filter { !paths.contains($0.path ?? []) }.map(\.bundle))
          }
        }
        @inline(never) func resolveExactBindings() {
          // Exact app entries precede global lookup; the last exact in each app owns the key.
          // A mode, dynamic workspace, or unresolved continuation can change that answer.
          let exactGlobals = globals.allSatisfy(\.eligibleScope)
          if !heldOnly, !family.contains(where: \.preferred),
             workspaceRootFlags[root.keyCode]?.contains(where: { root.flags & $0 == $0 }) != true,
             family.allSatisfy(\.unconditional) {
            let continuations = blockedScopes.union(wildcardContinuationScopes)
            let byBundle = Dictionary(grouping: family, by: \.bundle)
            for claim in family {
              guard var route = repeatingKeys[claim.id], let bundle = claim.bundle,
                    byBundle[bundle]?.last?.id == claim.id, globals.isEmpty,
                    family.allSatisfy({ $0.hasExactScope && $0.path == [root] }),
                    wildcardContinuationScopes.isEmpty else { continue }

              if let replacementGuard {
                route.guardedIncomingPaths = [replacementGuard]
              } else if continuationScopes[root]?.contains(nil) == true { continue }
              else if continuationScopes[root]?.contains(bundle) == true {
                guard let prefix = timedPrefixes[root], prefix.bundle == bundle,
                      incomingPaths[root]?.count == 1 else { continue }

                route.guardedPrecedingKeys = [prefix.key]
              }
              if !requireMarker || claim.marker == route { result[claim.id] = route }
            }
            for claim in family where claim.scopedTerminal && claim.bundle != nil {
              // The global replacement below excludes every app with its own exact root.
              guard var route = claim.route, claim.path == [root],
                    exactGlobals || (route.keyboardPairDigest != nil && globals.count == 1 &&
                      globals.first?.route?.replacement != nil && globals.first?.route?
                      .excludedBundleIdentifiers != nil) else { continue }

              var blocked = continuations
              var paths = guards
              // Observe the same unambiguous global continuation as a scoped rewrite, without acquiring its prefix.
              if let replacementGuard, route.reviewedButton?.role == .button, route.followUpButton == nil {
                paths = [replacementGuard]
                blocked.remove(nil)
              }
              // A scoped pair may also be a leaf of a saved but unreviewed sequence.
              if route.keyboardPairDigest != nil, continuations.contains(claim.bundle),
                 guards == nil, wildcardContinuationScopes.isEmpty,
                 let incoming = incomingPaths[root]?.filter({ $0.bundle == claim.bundle }),
                 !incoming.isEmpty, incoming.allSatisfy({ $0.path?.last?.signature == root }) {
                paths = incoming.compactMap(\.path)
                blocked.remove(claim.bundle)
              }
              guard !blocked.contains(nil),
                    route.allowedBundles.allSatisfy({ bundle in
                      guard let peers = byBundle[bundle] else { return false }

                      return !blocked.contains(bundle) && peers.last?.id == claim.id && peers
                        .allSatisfy { $0.path == [root] }
                    }) else { continue }

              route.guardedIncomingPaths = paths
              if !requireMarker || claim.marker == route { result[claim.id] = route }
            }
            if exactGlobals, let claim = globals.last, claim.scopedTerminal, claim.path == [root],
               globals.count == 1 || (claim.route?.reviewedResize != nil && globals.allSatisfy { $0.path == [root] }),
               var route = claim.route, !continuations.contains(nil),
               guards == nil || (route.windowFocusKind != nil && guards?.allSatisfy { path in
                 path.last?.signature == root && !path.dropLast().contains { $0.signature == root }
               } == true) {
              route.guardedIncomingPaths = guards
              let excluded = Set(family.compactMap(\.bundle)).union(continuations.compactMap(\.self))
              route.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
              if !requireMarker || claim.marker == route { result[claim.id] = route }
            }
          }
        }
        resolveExactBindings()
        if !family.contains(where: \.preferred), globals.count == 1, let global = globals.first,
           var route = global.route,
           route.switchSpaceBundleIdentifier != nil {
          guard workspaceRootFlags[root.keyCode] == nil, !blockedScopes.contains(nil) else { continue }

          let excluded = Set(family.compactMap(\.bundle)).union(blockedScopes.compactMap(\.self))
          route.guardedIncomingPaths = guards
          route.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
          if global.marker == route || !requireMarker { result[global.id] = route }
          continue
        }
        // Keep unresolved paths and prefix conflicts in the conservative family check below.
        // Dominance is independent of action support: an unsupported winner must still block its loser.
        let surviving = family.enumerated()
          .filter { index, claim in
            guard !preferred.isEmpty, let path = claim.path else { return true }

            return !family.enumerated().contains { otherIndex, other in
              guard otherIndex != index, other.preferred, other.eligibleScope, other.path == path,
                    other.bundle == nil || other.bundle == claim.bundle else { return false }

              if !claim.preferred { return true }
              // In one tier the app-specific rule wins, then the last rule in saved order.
              return other.bundle == claim.bundle && otherIndex > index && claim.eligibleScope
            }
          }
          .map(\.element)
        // A dynamic workspace can synthesize other modifiers on this code. Only a preferred,
        // unconditional terminal owns this exact signature across every workspace app and mode.
        if let workspaceFlags = workspaceRootFlags[root.keyCode] {
          // A v3 workspace toggle adds flags; it cannot match a chord missing a workspace modifier.
          if !heldOnly, !workspaceFlags.contains(where: { root.flags & $0 == $0 }),
             !family.contains(where: \.preferred),
             family.allSatisfy(\.unconditional), continuationScopes[root] == nil, wildcardContinuationScopes.isEmpty {
            for claim in family {
              guard let route = claim.route, route.replacement != nil, route.excludedBundleIdentifiers == nil,
                    family.allSatisfy({ other in
                      if other.id == claim.id { return true }
                      guard let bundle = other.bundle, !route.allowedBundles.isEmpty else { return false }

                      return !route.allowedBundles.contains(bundle)
                    }),
                    !requireMarker || claim.marker == route else { continue }

              result[claim.id] = route
            }
          }
          guard surviving.count == 1, let winner = surviving.first, winner.preferred, winner.eligibleScope,
                winner.bundle == nil, winner.path == [root] else { continue }
        }
        if heldOnly,
           surviving.count != family.count || surviving
             .contains(where: { $0.route == nil || $0.bundle != nil || !$0.unconditional }) { continue }
        var scopes = Dictionary(grouping: surviving, by: \.bundle)
        let mixedScopes = scopes[nil] != nil && scopes.count > 1
        @inline(never) func resolveGlobalScope() -> Bool {
          if scopes.count > 1, let global = scopes[nil]?.first, var route = global.route,
             continuationScopes[root, default: []].isEmpty, wildcardContinuationScopes.isEmpty,
             scopes.values.allSatisfy({ $0.count == 1 }),
             surviving
               .allSatisfy({ $0.eligibleScope && $0.unconditional && $0.path == [root] && $0.route?.systemAction != nil
               }) {
            // v3 consults the exact app cache first; the global terminal covers only the remaining apps.
            route.excludedBundleIdentifiers = scopes.keys.compactMap(\.self).sorted()
            for claim in surviving {
              let scoped = claim.bundle == nil ? route : claim.route
              if !requireMarker || claim.marker == scoped { result[claim.id] = scoped }
            }
            return true
          }
          // A complete scoped Hide sequence owns its prefix before a global partial in v3.
          if !family.contains(where: \.preferred), family.allSatisfy(\.unconditional),
             scopes[nil]?.allSatisfy(\.eligibleScope) != false {
            let blocked = otherPrefixScopes[root, default: []].union(wildcardContinuationScopes)
            for claim in surviving {
              guard let route = claim.route, route.application != nil, route.keys.count == 2, !blocked.contains(nil),
                    route.allowedBundles.allSatisfy({ !blocked.contains($0) && scopes[$0]?.count == 1 }),
                    !requireMarker || claim.marker == route else { continue }

              result[claim.id] = route
            }
          }
          if !heldOnly, globals.count > 1, let winner = globals.last, var route = winner.route,
             route.replacement != nil,
             globals.allSatisfy({ $0.eligibleScope && $0.path == [root] }), family.allSatisfy(\.unconditional),
             !family.contains(where: \.preferred), wildcardContinuationScopes.isEmpty {
            // The last exact global owns only apps without a scoped root or a competing continuation.
            let continuations = continuationScopes[root, default: []]
            if !continuations.contains(nil) {
              let excluded = Set(family.compactMap(\.bundle)).union(continuations.compactMap(\.self))
              route.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
              if !requireMarker || winner.marker == route { result[winner.id] = route }
            }
          }
          if let globals = scopes[nil],
             mixedScopes || globals.contains(where: { $0.route?.excludedBundleIdentifiers != nil }) {
            // Scoped cache entries (including unsupported actions and partial matches) win before global lookup.
            if globals.count == 1, let claim = globals.first, var route = claim.route, route.replacement != nil,
               surviving.allSatisfy(\.unconditional) {
              let scoped = Set(scopes.keys.compactMap(\.self))
              if Set(route.excludedBundleIdentifiers ?? []).isSubset(of: scoped) {
                route.excludedBundleIdentifiers = scoped.sorted()
                if !requireMarker || claim.marker == route { result[claim.id] = route }
              }
            }
            // An exact app row also wins over an unsupported global terminal. Unknown scopes,
            // user modes and preferred-group overrides cannot establish that precedence.
            guard mixedScopes,
                  globals
                    .allSatisfy({ $0.path == [root] && ($0.eligibleScope || $0.route?.excludedBundleIdentifiers != nil)
                    }),
                  family.allSatisfy(\.unconditional),
                  !family.contains(where: \.preferred) else { return true }

            // A double press uses playback edges only inside an exclusion of the winning replacement.
            if !heldOnly, let winner = globals.last, let binding = result[winner.id], binding.replacement != nil,
               workspaceRootFlags[root.keyCode] == nil, !incoming.contains(nil), family.allSatisfy(\.hasExactScope) {
              for claim in family {
                guard let route = doublePlayback[claim.id], let bundle = claim.bundle, !binding.matchesScope(bundle),
                      !incoming.contains(bundle), scopes[bundle]?.count == 1,
                      !requireMarker || claim.marker == route else { continue }

                result[claim.id] = route
                addSharedRule(.init(
                  workflowID: claim.id,
                  signature: root,
                  allowedBundleIdentifiers: [bundle],
                  continuation: [root],
                  allowRepeat: false
                ))
              }
            }
            scopes.removeValue(forKey: nil)
          }

          return false
        }
        if resolveGlobalScope() { continue }
        @inline(never) func resolveOverlappingScopes() {
          for overlapping in scopes.values {
            // A complete family must not overwrite a guarded bridge with unguarded direct routes.
            guard !overlapping
              .contains(where: { $0.route?.switchSpaceBundleIdentifier != nil || $0.route?.wrapperOpen != nil })
            else { continue }

            if !mixedScopes, !heldOnly, let winner = overlapping.last, var route = winner.route,
               route.replacement != nil, !route.allowedBundles.isEmpty, let path = replacementGuard,
               winner.fixedOutput || route.additionalBundleIdentifiers != nil || overlapping.count > 1,
               workspaceRootFlags[root.keyCode] == nil, !family.contains(where: \.preferred),
               family.allSatisfy({ $0.unconditional && $0.hasExactScope && $0.path == [root] }),
               route.allowedBundles.allSatisfy({ scopes[$0]?.last?.id == winner.id }) {
              route.guardedIncomingPaths = [path]
              if !requireMarker || winner.marker == route { result[winner.id] = route }
              continue
            }
            // For exact app entries v3 overwrites earlier rows in saved order, even for unsupported actions.
            if let winner = overlapping.last, let route = winner.route, !route.allowedBundles.isEmpty,
               (!mixedScopes && winner.fixedOutput) ||
               (route.replacement != nil && !family
                 .contains(where: \.preferred) && (mixedScopes || overlapping.count > 1)) {
              let continuations = continuationScopes[root, default: []].union(wildcardContinuationScopes)
              guard !continuations.contains(nil), route.allowedBundles.allSatisfy({ bundle in
                guard let peers = scopes[bundle], !continuations.contains(bundle) else { return false }

                return peers.last?.id == winner.id && peers.allSatisfy { $0.unconditional && $0.path == [root] }
              }), !requireMarker || winner.marker == route else { continue }

              result[winner.id] = route
              continue
            }
            if mixedScopes { continue }
            // Do not consume a prefix without every overlapping branch. Reject a whole family on
            // duplicate/terminal-prefix conflicts, including aliases that resolve to the same physical key.
            let paths = Set(overlapping.compactMap { $0.route?.keys.map(\.signature) })
            guard (!requireMarker || overlapping.allSatisfy { $0.marker == $0.route }),
                  paths.count == overlapping.count,
                  !paths.contains(where: { path in
                    (1 ..< path.count).contains { paths.contains(Array(path.prefix($0))) }
                  }) else { continue }

            for claim in overlapping {
              if claim.route?.application != nil { continue }
              if claim.scopedTerminal, claim.path == [root], !family.contains(where: \.preferred) { continue }
              if let route = claim.route, route.additionalBundleIdentifiers != nil {
                let continuations = continuationScopes[root, default: []].union(wildcardContinuationScopes)
                guard !continuations.contains(nil),
                      route.allowedBundles
                        .allSatisfy({
                          scopes[$0]?.count == 1 && scopes[$0]?.first?.id == claim.id && !continuations.contains($0) })
                else { continue }
              }
              result[claim.id] = claim.route
            }
          }
        }
        resolveOverlappingScopes()
      }
    }
    resolveFamilies()
    @inline(never) func resolveMenuOverlaps() {
      result = result.filter { _, route in
        (route.applicationMenu == nil || route.claimsSharedPrefix == true) && !reservedRoots
          .contains { $0.overlaps(route) }
      }
      // A passive two-key guard alone cannot protect a retained leaf after another continuation.
      for (claim, var menu, id) in controlMenus {
        guard let bundle = claim.bundle, let key = menu.keys.first,
              !reservedRoots.contains(where: { $0.overlaps(menu) }),
              let leaf = compiledSharedRules.first(where: {
                $0.workflowID == id && $0.allowedBundleIdentifiers == [bundle] && $0
                  .continuation == [key.signature] && $0.holdDuration != nil
              }),
              let owner = result.values.first(where: {
                $0.prefixHoldMilliseconds != nil && $0.claimsSharedPrefix == true && $0.allowedBundles == [bundle] &&
                  $0.keys.first?.signature == leaf.signature && $0.keys.first?.signature.workflowSignature
                  .flags == CGEventFlags.maskControl.rawValue
              }), let first = owner.keys.first else { continue }

        menu.guardedIncomingPaths?.append([first, key])
        menu.dispatchesRepeat = claim.allowsRepeat ? true : nil
        if !requireMarker || claim.marker == menu { result[claim.id] = menu }
      }
      for (claim, var menu) in overlappingMenus {
        guard let root = menu.keys.first?.signature, let owners = globalContinuations[root],
              owners.allSatisfy({ id in
                guard let route = result[id], route.claimsSharedPrefix == true,
                      let first = route.keys.first?.signature, first != root,
                      route.keys.dropFirst().contains(where: { $0.signature == root }),
                      claims[first]?.contains(where: { $0.id == id && $0.marker == route }) == true
                else { return false }

                return menu.allowedBundles.allSatisfy { route.matchesScope($0) }
              }), !reservedRoots.contains(where: { $0.overlaps(menu) }) else { continue }

        menu.requiredSharedContinuations = owners.sorted()
        if !requireMarker || claim.marker == menu { result[claim.id] = menu }
      }
    }
    resolveMenuOverlaps()
    // Keep leader snapshots off the stack during archive decoding.
    @inline(never) func resolveOverlappingHolds() {
      let reviewedShared = result.filter { _, route in
        guard route.claimsSharedPrefix == true, let root = route.keys.first?.signature else { return false }

        return claims[root]?.contains(where: { $0.marker == route }) == true
      }
      let session = KeyboardTriggers.SequenceSession(matcher: .init(rules: compiledSharedRules), timeout: .seconds(1))
      var leaders: [String: ImportedKeyboardRoute] = [:]
      var leaderFamilies: [KeyboardTriggers.Signature: [Claim]] = [:]
      var reservations: [KeyboardTriggers.Signature: [KeyboardTriggers.Rule]] = [:]
      for peers in overlappingHeld {
        guard let claim = peers.first, let bundle = claim.bundle, let root = claim.path?.first,
              !unguardableGlobalContinuations.contains(root),
              let prefixes = precedingGlobalRoots[root], prefixes.count == 1, let first = prefixes.first, first != root
        else { continue }

        // Resolve every saved winner before checking approval. Never borrow another app's leader or fall
        // through to a loser.
        let isLeader = timedSequences[claim.id]?.leaderKey == true
        let winners = isLeader ? Dictionary(grouping: peers, by: \.path).values.compactMap(\.last) : []
        if requireMarker, winners.contains(where: { $0.marker?.allowedBundles.contains(bundle) != true }) { continue }

        // A different scoped tap can acquire the prefix without owning this continuation.
        let passive = timedSequences[claim.id]?.generatedKeyboardSequence != nil &&
          !reviewedShared.values.contains(where: { route in
            route.keys.first?.signature == first && route.matchesScope(bundle) &&
              !(route.guardedSharedPlayback == true && route.playbackHoldDuration != nil && route.keys.last?
                .signature != root)
          })
        guard let key = reviewedShared.values
          .compactMap({ (passive ? $0.playbackHoldDuration == nil : $0.matchesScope(bundle)) ? $0.keys.first : nil })
          .filter({ $0.signature == first })
          .min(by: { $0.display < $1.display })
        else { continue }

        // A newly reachable menu must not release the other reserved leaves of a scoped leader.
        let menuBranch = timedSequences[claim.id]?.leaderKey == true && reviewedShared.values.contains {
          $0.sharedMenuLeaf == true && $0.matchesScope(bundle) && $0.keys[0].signature == first && $0.keys[1]
            .signature == root
        }
        if !passive, menuBranch || !session.reservesContinuation(
          first,
          followedBy: root,
          bundle: bundle,
          canRunWorkflow: { reviewedShared[$0] != nil }
        ) {
          // A scoped prefix can exclude global destinations without freeing their incoming paths.
          guard timedSequences[claim.id]?.leaderKey == true else { continue }

          let blocked = compiledSharedRules.compactMap { rule -> KeyboardTriggers.Rule? in
            guard rule.signature == first, rule.continuation.first == root,
                  rule.disallowedBundleIdentifiers.contains(bundle),
                  !compiledSharedRules.contains(where: {
                    $0.signature == first && $0.continuation == rule.continuation && $0.allowedBundleIdentifiers
                      .contains(bundle)
                  }) else { return nil }

            return .init(
              workflowID: rule.workflowID,
              signature: first,
              allowedBundleIdentifiers: [bundle],
              continuation: rule.continuation,
              allowRepeat: false,
              isAvailable: false
            )
          }
          let probe = KeyboardTriggers.SequenceSession(
            matcher: .init(rules: compiledSharedRules + blocked),
            timeout: .seconds(1)
          )
          guard probe.reservesContinuation(
            first,
            followedBy: root,
            bundle: bundle,
            canRunWorkflow: { reviewedShared[$0] != nil }
          ) else { continue }

          reservations[root, default: []].append(contentsOf: blocked)
        }
        if isLeader {
          leaderFamilies[root, default: []].append(contentsOf: winners)
          for winner in winners {
            guard let saved = timedSequences[winner.id] else { continue }

            let scopes = ((leaders[winner.id]?.allowedBundles ?? []) + [bundle]).sorted()
            leaders[winner.id] = .init(
              keys: saved.keys,
              bundleIdentifier: scopes.first,
              additionalBundleIdentifiers: scopes.count > 1 ? Array(scopes.dropFirst()) : nil,
              leaderKey: true,
              requiredSharedPrecedingKey: key
            )
          }
          continue
        }
        let guarded = peers.compactMap { peer -> (String, ImportedKeyboardRoute)? in
          guard var route = timedSequences[peer.id],
                !reservedRoots.contains(where: { $0.overlaps(route) }) else { return nil }

          // An excluded shared prefix passes through, but its continuation must not start a hold.
          if passive { route.guardedPrecedingKeys = [key] }
          else { route.requiredSharedPrecedingKey = key }
          return !requireMarker || peer.marker == route ? (peer.id, route) : nil
        }
        if guarded.count == peers.count { for (id, route) in guarded { result[id] = route } }
      }
      for (root, winners) in leaderFamilies where winners.allSatisfy({ winner in
        guard let route = leaders[winner.id],
              !reservedRoots.contains(where: { $0.overlaps(route) }) else { return false }

        return !requireMarker || winner.marker == route
      }) {
        for rule in reservations[root] ?? [] { addSharedRule(rule) }
        for winner in winners { result[winner.id] = leaders[winner.id] }
      }
    }
    if !overlappingHeld.isEmpty { resolveOverlappingHolds() }
    // Add a dependent review only after the existing Desktop winner has been resolved.
    if !heldOnly, !shellOnly, wildcardContinuationScopes.isEmpty {
      for (root, family) in claims where root.flags & CGEventFlags.maskSecondaryFn.rawValue != 0 {
        guard continuationScopes[root] == nil, family.filter({ !$0.unconditional }).count == 1,
              let conditional = family.first(where: { !$0.unconditional }), let mode = modeClaims[conditional.id],
              workspaceOwners[root.keyCode] == nil || workspaceOwners[root.keyCode] == [conditional.id],
              family
                .allSatisfy({
                  $0.bundle == nil && $0.path == [root] && $0
                    .plainPrefix && counts[$0.id] == 1 && ($0.eligibleScope || $0.id == conditional.id) }),
              family.filter({ result[$0.id] != nil }).count == 1,
              let owner = family.first(where: { result[$0.id] != nil }), owner.unconditional,
              let route = result[owner.id], route.desktopFallback?.inactiveModeID == mode || owner.preferred,
              !reservedRoots.contains(where: { $0.overlaps(route) }),
              let paired = configuration.modeLaunchRoute(
                conditional.id,
                mode: mode,
                ownerID: owner.id,
                owner: route,
                layout: layout
              ),
              !requireMarker || conditional.marker == paired else { continue }

        result[conditional.id] = paired
      }
    }
    // Resolve ownership first: a conflicting winner must not release its shortcut to a competitor.
    configuration.removeConflictingRoutes(from: &result)
    return result
  }
}

private extension ConfigurationDocument.Configuration {
  func removeConflictingRoutes(from routes: inout [String: ConfigurationFile.ImportedKeyboardRoute]) {
    for group in groups {
      for workflow in group.workflows
        where routes[workflow.id] != nil && workflow.commands.contains(where: \.hasConflictingIdentity) {
        routes.removeValue(forKey: workflow.id)
      }
    }
  }
}

public extension ConfigurationDocument.Configuration {
  /// Preview only: a later exact claim need not be runnable or own the prefix.
  func reviewLegacyKeyboardClaims(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup?,
    registrations: (String) -> [GuardedApplicationLaunch.Registration],
    report: (ConfigurationDocument.Group, ConfigurationDocument.Workflow?, String) -> Void,
  ) {
    struct Claim: Hashable {
      let path: [KeyboardTriggers.Signature]
      let bundle: String?
      let mode: String?
    }
    struct Trigger: Decodable {
      struct Keyboard: Decodable { let shortcuts: [KeyboardTriggers.SavedShortcut] }
      let keyboardShortcuts: Keyboard
    }
    let compiler = layout.map { KeyboardTriggers.Compiler(lookup: $0.triggerKeyCode) }
    var later: [Claim: String] = [:]
    var occupied = Set<Claim>()
    var toggles: [(Claim, ConfigurationDocument.Group, ConfigurationDocument.Workflow, String)] = []
    for group in groups.reversed() where group.isEnabled {
      let scope = group.originalKeyboardScope
      var appScope = group
      appScope.userModes = nil
      let supported = appScope.originalKeyboardScope.supported
      let modes: [LegacyUserModeDefinition?]
      if let source = group.userModes?.source {
        let data = Data(source.utf8)
        modes = ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data)
          ? (try? JSONDecoder().decode([LegacyUserModeDefinition].self, from: data)) ?? [] : []
      } else {
        modes = [nil]
      }
      let workflows = group.workflows.compactMap { workflow -> (ConfigurationDocument.Workflow, Trigger)? in
        guard workflow.isEnabled, let source = workflow.trigger?.source else { return nil }

        let data = Data(source.utf8)
        guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
              let trigger = try? JSONDecoder().decode(Trigger.self, from: data) else { return nil }

        return (workflow, trigger)
      }
      guard !workflows.isEmpty else { continue }

      let missing = scope.claims.compactMap(\.self).filter { id in
        let apps = registrations(id)
        guard apps.count == 1, let app = apps.first else { return true }

        return GuardedApplicationLaunch(
          identifier: id,
          savedURL: app.url,
          registrations: { $0 == id ? apps : registrations($0) }
        ) == nil
      }
      if !missing.isEmpty {
        report(
          group,
          nil,
          """
          Could not verify a unique local registration for \(missing.count) of \(scope.claims.count) keyboard scope \
          apps: \(missing.joined(separator: ", ")). The saved scope is unchanged.
          """
        )
      }
      guard let compiler else { continue }

      for (workflow, trigger) in workflows.reversed() {
        let shortcuts = trigger.keyboardShortcuts.shortcuts
        guard let path = compiler.signatures(for: shortcuts) else {
          let unresolved = shortcuts.filter { $0.key != "any" && compiler.signature(for: $0) == nil }
          if !unresolved.isEmpty {
            report(
              group,
              workflow,
              """
              Cannot resolve \(unresolved.map(\.key).joined(separator: ", ")) on the current keyboard layout. Check \
              the original layout before changing the shortcut.
              """
            )
          }
          continue
        }
        guard supported, let last = path.last else { continue }

        let claims = modes.flatMap { mode in scope.claims.map { Claim(path: path, bundle: $0, mode: mode?.id) } }
        let peers = claims.compactMap { later[$0] }
        if scope.supported, peers.count == claims.count {
          report(
            group,
            workflow,
            """
            Later workflows also claim this shortcut across its entire app scope: \
            \(Set(peers).sorted().joined(separator: ", ")). Review before activation.
            """
          )
        }
        for claim in claims where later[claim] == nil {
          later[claim] = "\(group.name) › \(workflow.name)"
        }
        // v3 writes the ordinary exact claim after the first workspace's toggles, even for disabled commands.
        occupied.formUnion(claims)
        for modifier in workflow.workspaceToggleModifiers {
          var generated = path
          generated[path.count - 1] = .init(keyCode: last.keyCode, flags: last.flags | modifier.flags.rawValue)
          let keys = shortcuts.enumerated()
            .map { index, shortcut in
              let modifiers = shortcut.modifiers + (index == shortcuts.count - 1 ? [modifier] : [])
              return (modifiers.map(\.previewLabel) + [shortcut.key]).joined(separator: " + ")
            }
            .joined(separator: " → ")
          for mode in modes {
            for bundle in scope.claims {
              let claim = Claim(path: generated, bundle: bundle, mode: mode?.id)
              guard occupied.insert(claim).inserted else { continue }

              let layer = mode.map { "mode \($0.name) (\($0.id))" } ?? "default mode"
              toggles.append((claim, group, workflow, "\(keys) in \(bundle ?? "all apps"), \(layer)"))
            }
          }
        }
      }
    }
    for (claim, group, workflow, description) in toggles {
      let peers = later.compactMap { key, name in
        key.path == claim.path && (key.bundle == nil || claim.bundle == nil || key.bundle == claim.bundle)
          && (key.mode == nil || claim.mode == nil || key.mode == claim.mode) ? name : nil
      }
      let overlap = peers.isEmpty ? "" : " Also claimed by \(Set(peers).sorted().joined(separator: ", "))."
      report(group, workflow, "V3 workspace shortcut: \(description).\(overlap) Workspace actions are not activated.")
    }
  }
}

public extension KeyboardTriggers.Modifier {
  var previewLabel: String {
    switch self {
    case .function: "Fn"
    case .capsLock: "Caps Lock"
    case .leftShift: "Left Shift"
    case .rightShift: "Right Shift"
    case .leftControl: "Left Control"
    case .rightControl: "Right Control"
    case .leftOption: "Left Option"
    case .rightOption: "Right Option"
    case .leftCommand: "Left Command"
    case .rightCommand: "Right Command"
    }
  }
}

extension ConfigurationDocument.Group {
  var originalKeyboardScope: (supported: Bool, bundle: String?, claims: [String?], excluded: [String]?) {
    guard legacyFields == nil else { return (false, nil, [nil], nil) }
    guard let rule else { return (userModes == nil, nil, [nil], nil) }

    let data = Data(rule.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return (
      false,
      nil,
      [nil],
      nil
    ) }

    if Set(fields.keys).subtracting(["id"]) == ["disallowedBundleIdentifiers"],
       let ids = fields["disallowedBundleIdentifiers"] as? [String], !ids.isEmpty,
       ids.allSatisfy(ConfigurationFile.isExactBundleID) {
      return (false, nil, [nil], Array(Set(ids)).sorted())
    }
    guard [["allowedBundleIdentifiers"], ["bundleIdentifiers"]].contains(Set(fields.keys).subtracting(["id"])),
          let ids = (fields["allowedBundleIdentifiers"] ?? fields["bundleIdentifiers"]) as? [String],
          !ids.isEmpty, ids.allSatisfy(ConfigurationFile.isExactBundleID) else { return (false, nil, [nil], nil) }

    let bundles = Set(ids).sorted()
    return (userModes == nil, bundles.first, bundles, nil)
  }
}

private extension ConfigurationDocument.CommandRow {
  var fixedKeyboardOutput: Bool {
    if case let .keyboardSequence(sequence) = content { return sequence.layoutPlayback == nil }
    return false
  }

  var mayCreateWorkspaceBindings: Bool { workspacePayload != nil }

  var workspacePayload: Any? {
    guard kind == "bundledCommand", let legacyPayload,
          let envelope = (try? JSONSerialization.jsonObject(with: Data(legacyPayload.source.utf8))) as? [String: Any],
          let body = envelope["bundledCommand"] as? [String: Any],
          let kinds = body["kind"] as? [String: Any] else { return nil }

    return kinds["workspace"]
  }
}

extension ConfigurationDocument.Workflow {
  var workspaceToggleModifiers: [KeyboardTriggers.Modifier] {
    guard let workspace = commands.first(where: \.mayCreateWorkspaceBindings),
          let payload = workspace.legacyPayload,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(payload.source.utf8)),
          let body = workspace.workspacePayload as? [String: Any], let command = body["command"] as? [String: Any],
          let modifiers = command["appToggleModifiers"] as? [String] else { return [] }

    return modifiers.compactMap(KeyboardTriggers.Modifier.init(rawValue:))
  }

  public var supportsMacroSlotPreview: Bool { navigationMacro != nil }

  var legacyLeaderDelay: Int? {
    guard let trigger,
          let envelope = try? JSONSerialization.jsonObject(with: Data(trigger.source.utf8)) as? [String: Any],
          let fields = envelope["keyboardShortcuts"] as? [String: Any],
          let seconds = fields["holdDuration"] as? NSNumber,
          CFGetTypeID(seconds) != CFBooleanGetTypeID(), seconds.doubleValue > 0 else { return nil }

    // v3's TapHeldCoordinator schedules this transition with a 1.15 multiplier.
    let milliseconds = seconds.doubleValue * 1.15 * 1000
    return milliseconds <= 60000 ? Int(milliseconds) : nil
  }
}

public extension ConfigurationDocument.Workflow {
  fileprivate func originalMenuButton(radio: Bool, tab: Bool) -> ConfigurationFile.ImportedKeyboardRoute.SheetHandoff? {
    guard execution == (radio ? "concurrent" : "serial"), commands.count == 2,
          commands[0].id != commands[1].id, commands.allSatisfy(\.isEffectivelyEnabled),
          let source = commands[0].legacyPayload?.source,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(source.utf8)),
          case let .uiElement(button) = commands[1].content, button.isValid,
          button.role == (tab ? .wildcard : radio ? .radioButton : .button),
          button.property == (tab ? .title : .description),
          button.meta.delay == nil, button.meta.notification == nil, button.meta.variableName == nil,
          ConfigurationReader.retainedUIElement(commands[1], role: button.role) == button else { return nil }

    var first = self
    first.commands = [commands[0]]
    guard let menu = first.savedMenuBar, menu.meta.id == commands[0].id, menu.meta.notification == nil,
          !tab || (menu.namedPath?.count == 3 && menu.application == nil && menu.meta.variableName == nil),
          radio || tab ? menu.meta.delay == nil : (0 ... 500).contains(menu.meta.delay ?? -1) else { return nil }

    return .init(menu: menu, button: button)
  }

  fileprivate var navigationMacro: ConfigurationFile.ImportedKeyboardRoute.NavigationMacro? {
    struct Archived: Codable {
      struct Action: Codable {
        enum Kind: Codable { case record, remove }
        let id: String
        let kind: Kind
      }

      enum Kind: Codable { case macro(action: Action) }
      let kind: Kind
      let meta: Command.Metadata
    }
    guard execution == "concurrent", legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          commands.count == 1, let row = commands.first, row.kind == "builtInCommand",
          case .unsupported = row.content, row.isEffectivelyEnabled, !row.id.isEmpty,
          let source = row.legacyPayload?.source,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(source.utf8)),
          row.canRoundTripLegacyPayload("builtInCommand", as: Archived.self),
          let saved = (try? JSONDecoder().decode([String: Archived].self, from: Data(source.utf8)))?["builtInCommand"],
          saved.meta.id == row.id, saved.meta.isEnabled, saved.meta.delay == nil,
          saved.meta.notification == nil, saved.meta.variableName == nil,
          case let .macro(action) = saved.kind, !action.id.isEmpty else { return nil }

    return .init(remove: action.kind == .remove, digest: Data(SHA256.hash(data: Data(source.utf8))))
  }

  fileprivate var windowSwitcherDigest: Data? {
    struct Archived: Codable {
      enum Kind: Codable { case windowSwitcher }
      let kind: Kind
      let meta: Command.Metadata
    }
    guard execution == "serial", legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          commands.count == 1, let row = commands.first, row.kind == "builtInCommand",
          case .unsupported = row.content, row.isEffectivelyEnabled, !row.id.isEmpty,
          let source = row.legacyPayload?.source,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(source.utf8)),
          row.canRoundTripLegacyPayload("builtInCommand", as: Archived.self, accepting: {
            $0.meta.id == row.id && $0.meta.isEnabled && $0.meta.delay == nil && $0.meta.notification == nil && $0.meta
              .variableName == nil
          }) else { return nil }

    return Data(SHA256.hash(data: Data(source.utf8)))
  }

  fileprivate var serialButtonPair: (Command.UIElement, Command.UIElement)? {
    guard execution == "serial", commands.count == 2, legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          case let .steps(steps) = executionSupport, steps.count == 2,
          case let .uiElement(first) = steps[0], first.role == .button, first.property == .description,
          let delay = first.meta.delay, (0 ... 500).contains(delay),
          case let .uiElement(second) = steps[1], second.property == .identifier, second.meta.delay == nil,
          first.meta.notification == nil, second.meta.notification == nil,
          first.meta.variableName == nil, second.meta.variableName == nil,
          ConfigurationReader.retainedUIElement(commands[0], role: first.role) == first,
          ConfigurationReader.retainedUIElement(commands[1], role: second.role) == second else { return nil }

    return (first, second)
  }

  fileprivate var archivedButtonPredicate: Command.UIElement.ButtonPredicate? {
    struct Archived: Codable {
      struct Predicate: Codable {
        enum Comparison: Codable { case equals, hasSuffix }
        let id: String
        let kind: Command.UIElement.Role
        let compare: Comparison
        let properties: [Command.UIElement.Property]
        let value: String
      }

      let meta: Command.Metadata
      let predicates: [Predicate]
    }
    guard execution == "concurrent", legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          commands.count == 1, let row = commands.first, row.kind == "uiElementCommand",
          case .unsupported = row.content, row.isEffectivelyEnabled, !row.id.isEmpty,
          let source = row.legacyPayload?.source,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(source.utf8)),
          row.canRoundTripLegacyPayload("uiElementCommand", as: Archived.self),
          let command = (try? JSONDecoder().decode(
            [String: Archived].self,
            from: Data(source.utf8)
          ))?["uiElementCommand"],
          command.meta.id == row.id, command.meta.isEnabled, command.meta.delay == nil,
          command.meta.notification == nil, command.meta.variableName == nil else { return nil }

    let predicates = command.predicates
    guard let first = predicates.first, Set(predicates.map(\.id)).count == predicates.count,
          predicates.allSatisfy({ !$0.id.isEmpty && Command.UIElement.isValidMatchValue($0.value) }) else { return nil }

    if predicates.count == 1, first.kind == .menuButton, first.properties == [.description],
       case .hasSuffix = first.compare {
      return .menuDescriptionSuffix(first.value)
    }
    guard predicates.count > 1, predicates.allSatisfy({ predicate in
      guard case .equals = predicate.compare else { return false }

      return predicate.kind == .wildcard && predicate.properties == [.title]
    }) else { return nil }

    return .anyTitle(predicates.map(\.value))
  }

  fileprivate var originalButton: Command.UIElement? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first,
          case let .uiElement(command) = row.content, command.meta.delay == nil,
          command.meta.notification == nil, command.meta.variableName == nil,
          ConfigurationReader.retainedUIElement(row, role: command.role) == command,
          case let .steps(steps) = executionSupport, steps.count == 1 else { return nil }

    return command
  }

  private var archivedBridgeCommand: String? {
    execution == "serial" ? exactBridgeCommand : nil
  }

  internal var wrapperBridgeIdentifier: String? {
    guard execution == "concurrent" || execution == "serial", let command = exactBridgeCommand,
          let id = command.split(separator: " ").dropFirst().first,
          command == "open.app \(id) --switch-space", ConfigurationFile.isKeyboardPeekTarget(String(id)),
          id.lowercased() != "com.zenangst.keyboard-cowboy" else { return nil }

    if GuardedApplicationLaunch.requiresWebAppIdentity(String(id)) {
      guard execution == "concurrent",
            UUID(uuidString: String(id.dropFirst("com.apple.Safari.WebApp.".count))) != nil else { return nil }
    }

    return String(id)
  }

  private var exactBridgeCommand: String? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          isArchivedInlineShell, let row = commands.first, row.isEffectivelyEnabled,
          let shell = row.editableLiteralInlineShell,
          shell.command.meta.delay == nil, shell.command.meta.notification == nil,
          shell.command.meta.variableName == nil else { return nil }

    // Recognize only the literal kc bridge. Never evaluate or launch the archived shell.
    let prefix = "#!/bin/zsh\nexec \"/Applications/Keyboard Cowboy v4.app/Contents/MacOS/kc\" command run "
    guard shell.source.hasPrefix(prefix) else { return nil }

    return String(shell.source.dropFirst(prefix.count))
  }

  fileprivate var dismissalBridgeDigest: Data? {
    guard archivedBridgeCommand == "system.notifications.dismiss",
          let archive = commands.first?.legacyPayload else { return nil }

    return Data(SHA256.hash(data: Data(archive.source.utf8)))
  }

  fileprivate var focusBridgeKind: Command.WindowFocus.Kind? {
    switch archivedBridgeCommand {
    case "window.focus.left": .moveFocusToNextWindowOnLeft
    case "window.focus.right": .moveFocusToNextWindowOnRight
    case "window.focus.up": .moveFocusToNextWindowUpwards
    case "window.focus.down": .moveFocusToNextWindowDownwards
    case "window.focus.next-in-app": .moveFocusToNextWindowFront
    case "window.focus.previous-in-app": .moveFocusToPreviousWindowFront
    case "window.focus.next-in-space": .moveFocusToNextWindowGlobal
    case "window.focus.previous-in-space": .moveFocusToPreviousWindowGlobal
    case "window.focus.cycle-stack": .moveFocusToNextWindowInStack
    case "window.focus.previous-in-stack": .moveFocusToPreviousWindowInStack
    default: nil
    }
  }

  fileprivate var spaceBridgeAction: ConfigurationDocument.CommandRow.NavigationAction? {
    guard let command = archivedBridgeCommand else { return nil }

    switch command {
    case "space.next --wrap": return .nextSpace(wrap: true)
    case "space.previous --wrap": return .previousSpace(wrap: true)
    case "space.back": return .backSpace
    default: break
    }
    guard let token = command.split(separator: " ").last,
          let number = Int(token), number > 0 else { return nil }

    switch command {
    case "space.desktop \(number)": return .desktop(number)
    case "window.move.to-desktop \(number)": return .moveWindowToDesktop(number)
    default: return nil
    }
  }

  fileprivate var isArchivedInlineShell: Bool {
    guard commands.count == 1, let row = commands.first, let payload = row.legacyPayload,
          let archived = ConfigurationDocument.CommandRow.retainedLiteralInlineShell(payload),
          case let .inline(source) = archived.source, archived.meta.id == row.id, archived.meta.isEnabled,
          let current = row.editableLiteralInlineShell, current.command == archived else { return false }

    return current.source.utf8.elementsEqual(source.utf8)
  }

  fileprivate func originalMultiKeyPlayback(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    allowNotification: Bool = false
  ) -> Command.KeyboardSequence? {
    guard let sequence = originalGeneratedKeyboardSequence(
            layout: layout,
            allowReturn: false,
            allowNotification: allowNotification
          ),
          sequence.meta.id == commands.first?.id, let keys = sequence.layoutPlayback?.keys,
          keys.count > 1 else { return nil }

    return sequence
  }

  fileprivate func originalGeneratedKeyboardSequence(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    allowReturn: Bool = true,
    allowNotification: Bool = false
  ) -> Command.KeyboardSequence? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first else { return nil }

    return Self.originalGeneratedKeyboardSequence(
      row,
      layout: layout,
      allowReturn: allowReturn,
      allowNotification: allowNotification
    )
  }

  fileprivate func originalNewWindowTiling(
    layout: KeyCodeSystem.Layout
      .LegacyShortcutLookup
  ) -> (Command.KeyboardSequence, Command.WindowTiling.Kind)? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil, execution == "serial", commands.count == 2,
          let key = Self.originalGeneratedKeyboardSequence(commands[0], layout: layout),
          key.layoutPlayback?.keys == [.init(label: "n", modifiers: [.shift, .command])],
          let kind = Self.savedTiling(commands[1]),
          [.left, .right, .top, .bottom, .topLeft, .topRight, .bottomLeft, .bottomRight].contains(kind)
    else { return nil }

    return (key, kind)
  }

  private static func savedTiling(_ row: ConfigurationDocument.CommandRow) -> Command.WindowTiling.Kind? {
    guard row.isEffectivelyEnabled, row.kind == "windowTilingCommand",
          case let .windowTiling(tiling) = row.content, tiling.meta.id == row.id,
          let source = row.legacyPayload?.source else { return nil }

    let data = Data(source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], envelope.count == 1,
          let payload = envelope["windowTilingCommand"] as? [String: Any], Set(payload.keys) == ["kind", "meta"],
          let meta = payload["meta"] as? [String: Any], Set(meta.keys).isSubset(of: ["id", "name", "enabled"]),
          case let .windowTiling(original) = ConfigurationReader.parseCommandContent(
            kind: "windowTilingCommand",
            payload: payload
          ),
          original == tiling else { return nil }

    return tiling.kind
  }

  /// One reviewed helper, first with a literal argument, then with its decimal output as a single argument.
  internal func originalCopyHandoff(layout: KeyCodeSystem.Layout.LegacyShortcutLookup) -> InlineShellApproval
    .CopyHandoff? {
    guard execution == "serial", commands.count == 3, commands.allSatisfy(\.isEffectivelyEnabled),
          Set(commands.map(\.id)).count == 3 else { return nil }

    func script(_ row: ConfigurationDocument.CommandRow) -> Command.Script? {
      guard row.inlineShellRevision != nil, let payload = row.legacyPayload,
            let archived = ConfigurationDocument.CommandRow.retainedLiteralInlineShell(payload),
            case let .script(command) = row.content, command == archived, command.meta.id == row.id,
            command.meta.delay == nil, command.meta.notification == nil else { return nil }

      return command
    }
    var middle = self
    middle.commands = [commands[1]]
    guard let start = script(commands[0]), case let .inline(source) = start.source,
          let name = start.meta.variableName, name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil,
          let calls = Command.Script.legacyDirectInlineArguments(source), calls.count == 1, let args = calls.first,
          (2 ... 3).contains(args.count), args.dropLast().allSatisfy(Command.Script.isAbsoluteExecutablePath),
          source == args.joined(separator: " "),
          let finish = script(commands[2]), finish.meta.variableName == nil,
          case let .inline(finalSource) = finish.source,
          finalSource == args.dropLast().joined(separator: " ") + " $" + name,
          case let .keyboardSequence(copy) = commands[1].content, copy.meta.id == commands[1].id,
          copy.meta.notification == nil, copy.meta.variableName == nil, let delay = copy.meta.delay,
          (1 ... 1000).contains(delay),
          copy.layoutPlayback?.keys == [.init(label: "c", modifiers: [.command])],
          middle.originalReplacement(layout: layout, allowFixed: false, allowDelay: true) != nil else { return nil }

    return .init(start: start, copy: copy, finish: finish, arguments: args, finalSource: finalSource, layout: layout)
  }

  fileprivate func selectionSearchDigest(layout: KeyCodeSystem.Layout.LegacyShortcutLookup) -> Data? {
    guard execution == "serial", commands.count == 4, Set(commands.map(\.id)).count == 4,
          legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          case let .steps(steps) = executionSupport, steps.count == 4,
          let output = Self.originalGeneratedKeyboardSequence(commands[3], layout: layout, allowReturn: false),
          output.meta.id == commands[3].id, let keys = output.layoutPlayback?.keys, keys.count == 1,
          !keys[0].modifiers.isEmpty else { return nil }

    let sources = commands.compactMap { $0.legacyPayload?.source }
    guard sources.count == 4,
          sources.allSatisfy({ ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data($0.utf8)) }),
          let bytes = try? JSONEncoder().encode(sources) else { return nil }

    var part = self
    for row in commands.prefix(3) {
      part.commands = [row]
      guard let menu = part.originalMenuBar, menu.meta.id == row.id, menu.meta.notification == nil else { return nil }
    }
    return Data(SHA256.hash(data: bytes))
  }

  fileprivate func originalKeyboardPairDigest(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    allowTriple: Bool,
    allowMenuHandoff: Bool = false,
    nonRepeatingBundle: String? = nil
  ) -> Data? {
    var rows = commands.filter(\.isEffectivelyEnabled)
    let concurrentKeys = execution == "concurrent" && allowTriple && (2 ... 3).contains(rows.count) &&
      rows.allSatisfy { $0.kind == "keyboardCommand" }
    guard execution == "serial" || concurrentKeys || (execution == "concurrent" && allowMenuHandoff && rows.count <= 3),
          legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          rows.count == 2 || (allowTriple && rows.count == 3) || (allowMenuHandoff && rows.count == 4),
          Set(rows.map(\.id)).count == rows.count,
          case var .steps(steps) = executionSupport, steps.count == rows.count else { return nil }

    let sources = rows.compactMap { $0.legacyPayload?.source }
    guard sources.count == rows.count, let bytes = try? JSONEncoder().encode(sources) else { return nil }

    @inline(never) func concurrentMenuDigest() -> Data? {
      guard sources.allSatisfy({ ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data($0.utf8)) })
      else { return nil }

      var part = self
      if rows.count == 2, case let .text(text) = steps[1] {
        part.commands = [rows[0]]
        guard let menu = part.originalMenuBar, menu.meta.id == rows[0].id, menu.meta.notification == nil,
              text.mode == .instant, text.meta.notification == nil else { return nil }

        part.commands = [rows[1]]
        guard part.textDigest(allowDelay: false, selectionOnly: true) != nil else { return nil }

        return Data(SHA256.hash(data: bytes))
      }
      if rows.count == 2, case .keyboardSequence = steps[1] {
        part.commands = [rows[0]]
        guard nonRepeatingBundle != nil, let menu = part.originalMenuBar, menu.meta.id == rows[0].id,
              menu.meta.notification == nil,
              let output = Self.originalGeneratedKeyboardSequence(rows[1], layout: layout, allowReturn: false),
              output.meta.id == rows[1].id, let keys = output.layoutPlayback?.keys, keys.count == 1,
              !keys[0].modifiers.isEmpty else { return nil }

        return Data(SHA256.hash(data: bytes))
      }
      for row in rows {
        part.commands = [row]
        guard let menu = part.originalMenuBar, menu.meta.id == row.id, menu.meta.notification == nil else { return nil }
      }
      return Data(SHA256.hash(data: bytes))
    }

    if execution == "concurrent", !concurrentKeys { return concurrentMenuDigest() }

    @inline(never) func keyboardPairDigest() -> Data? {
      if rows.count == 4 {
        guard case .menuBar = steps[1], case .text = steps[2] else { return nil }

        var part = self
        for index in [0, 3] {
          part.commands = [rows[index]]
          guard let menu = part.savedMenuBar, menu.meta.id == rows[index].id,
                (menu.meta.delay ?? 0) == 0, menu.meta.notification == nil else { return nil }
        }
        // Validate the inner search pair below, keeping all four archives in the digest.
        rows = Array(rows[1 ... 2])
        steps = Array(steps[1 ... 2])
      }
      if rows.count == 3 || concurrentKeys {
        for row in rows {
          guard case let .keyboardSequence(sequence) = row.content, sequence.meta.id == row.id,
                !concurrentKeys || sequence.meta.delay == nil,
                sequence.meta.delay.map({ (0 ... 500).contains($0) }) ?? true else { return nil }

          var single = self
          single.commands = [row]
          if let key = single.originalReplacement(layout: layout, allowFixed: true, allowDelay: true) {
            guard ![kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(key.code)) else { return nil }
          }
          else if Self
            .originalGeneratedKeyboardSequence(row, layout: layout, allowReturn: false, allowDelay: true) ==
            nil { return nil }
        }
        return Data(SHA256.hash(data: bytes))
      }

      let output = Self.originalGeneratedKeyboardSequence(rows[1], layout: layout, allowReturn: false)
      let keys = output?.layoutPlayback?.keys

      var lead = self
      lead.commands = [rows[0]]
      switch steps[0] {
      case .application:
        guard let nonRepeatingBundle, let open = lead.originalApplicationSequenceOpen, open.meta.id == rows[0].id,
              open.modifiers.isEmpty, open.application.bundleIdentifier == nonRepeatingBundle,
              let keys, keys.count == 1, !keys[0].modifiers.isEmpty else { return nil }

      case .menuBar:
        guard let menu = lead.savedMenuBar, menu.meta.id == rows[0].id,
              menu.meta.delay.map({ (0 ... 500).contains($0) }) ?? true else { return nil }

      case let .text(text):
        guard nonRepeatingBundle != nil, lead.originalTextDigest != nil,
              !text.input.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let keys,
              keys.count == 1, let key = keys.first, key.modifiers.isEmpty, let code = key.expectedKeyCode,
              [kVK_LeftArrow, kVK_RightArrow].contains(Int(code)) else { return nil }

      case let .keyboardSequence(sequence):
        guard sequence.meta.id == rows[0].id,
              sequence.meta.delay.map({ (0 ... 500).contains($0) }) ?? true else { return nil }

        if case .menuBar = steps[1], lead.originalMultiKeyPlayback(layout: layout) != nil {
          break
        }
        guard let key = lead.originalReplacement(
                layout: layout,
                allowFixed: rows[1].kind == "menuBarCommand",
                allowDelay: true
              ),
              ![kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(key.code)) else { return nil }

      default: return nil
      }
      var tail = self
      tail.commands = [rows[1]]
      switch steps[1] {
      case let .text(text):
        guard allowMenuHandoff, case let .menuBar(menu) = steps[0], (menu.meta.delay ?? 0) == 0,
              text.mode == .instant, text.meta.notification == nil, tail.textDigest(allowDelay: true) != nil,
              !text.input.unicodeScalars.contains(where: CharacterSet.controlCharacters.union(.newlines).contains)
        else { return nil }

      case .windowTiling:
        guard allowMenuHandoff, case let .menuBar(menu) = steps[0], (menu.meta.delay ?? 0) == 0,
              menu.meta.notification == nil, let kind = Self.savedTiling(rows[1]),
              [.arrangeRightLeft, .arrangeLeftRight, .arrangeTopBottom, .arrangeBottomTop].contains(kind)
        else { return nil }

      case .menuBar:
        guard let menu = tail.savedMenuBar, menu.meta.id == rows[1].id,
              menu.meta.delay.map({ (0 ... 500).contains($0) }) ?? true else { return nil }

      case .keyboardSequence:
        guard let output,
              output.meta.id == rows[1].id else { return nil }

      default: return nil
      }
      return Data(SHA256.hash(data: bytes))
    }
    return keyboardPairDigest()
  }

  private static func originalGeneratedKeyboardSequence(
    _ row: ConfigurationDocument.CommandRow, layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    allowReturn: Bool = true,
    allowDelay: Bool = false, allowNotification: Bool = false,
  ) -> Command.KeyboardSequence? {
    guard row.isEffectivelyEnabled, row.kind == "keyboardCommand",
          let source = row.legacyPayload?.source else { return nil }

    let data = Data(source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], envelope.count == 1,
          let payload = envelope["keyboardCommand"] as? [String: Any],
          let meta = payload["meta"] as? [String: Any],
          Set(meta.keys)
            .isSubset(
              of: ["id", "name", "enabled"] + (allowDelay ? ["delay"] : []) +
                (allowNotification ? ["notification"] : [])
            ),
          case let .keyboardSequence(sequence) = ConfigurationReader.parseCommandContent(
            kind: "keyboardCommand",
            payload: payload
          ),
          sequence.isValid, sequence.meta.isEnabled, let playback = sequence.layoutPlayback,
          playback.iterations == 1, playback.keys.allSatisfy({ key in
            guard let code = layout.keyCode(for: key.label, expectedFixedCode: key.expectedKeyCode)
              .flatMap(UInt16.init(exactly:)) else { return false }

            return Command.KeyboardSequence.Key(keyCode: code).isValid && (allowReturn || ![
              kVK_Return,
              kVK_ANSI_KeypadEnter
            ].contains(Int(code)))
          }) else { return nil }

    if sequence.meta.notification != nil {
      guard !row.id.isEmpty, let kinds = payload["kind"] as? [String: Any], let key = kinds["key"] as? [String: Any],
            let command = key["command"] as? [String: Any], let count = command["iterations"] as? NSNumber,
            CFGetTypeID(count) != CFBooleanGetTypeID(), count == 1 else { return nil }
    }
    switch row.content {
    case let .keyboardSequence(current) where current == sequence: break
    case .unsupported
      where allowNotification && sequence.meta.notification != nil && !row.id.isEmpty && row.id == sequence.meta
      .id: break
    default: return nil
    }

    return sequence
  }

  var originalTextDigest: Data? { textDigest(allowDelay: false) }

  internal struct LiteralSubmission: Equatable {
    let digest: Data
    let text: Command.Text.Insertion

    struct Request: Equatable {
      let plan: LiteralSubmission
      let keyboardRevision: UUID
      /// Issued by the destination for one empty prompt, never derived from AX or a PID.
      let prompt: UUID
    }

    @MainActor final class Receipt {
      private var approved: Request?

      init(approved: Request) { self.approved = approved }

      /// The destination must atomically verify the prompt and consume it with the literal. Never post Return.
      func submit(
        _ request: Request,
        current: () -> Request?,
        compareAndSubmit: (Request) throws -> Bool
      ) rethrows -> Bool {
        let grant = approved
        approved = nil
        guard grant == request, !Task.isCancelled, current() == request, !Task.isCancelled else { return false }

        return try compareAndSubmit(request)
      }
    }
  }

  internal func literalSubmission(layout: KeyCodeSystem.Layout.LegacyShortcutLookup) -> LiteralSubmission? {
    guard isEnabled, execution == "concurrent", commands.count == 2, commands[0].id != commands[1].id,
          case let .text(command) = commands[0].content, case let .insertText(text) = command.kind,
          text.mode == .instant || text.mode == .typing, text.meta.notification == nil,
          text.input.utf8.allSatisfy({ (32 ... 126).contains($0) }),
          case let .keyboardSequence(sequence) = commands[1].content, sequence.meta.id == commands[1].id,
          sequence.keys == [.init(keyCode: UInt16(kVK_Return))] else { return nil }

    var part = self
    part.commands = [commands[1]]
    guard part.originalReplacement(layout: layout, allowFixed: true)?.code == UInt16(kVK_Return) else { return nil }

    part.commands = [commands[0]]
    guard part.originalTextDigest != nil, let first = commands[0].legacyPayload, let last = commands[1].legacyPayload,
          let bytes = try? JSONEncoder().encode([id, first.source, last.source]) else { return nil }

    return .init(digest: Data(SHA256.hash(data: bytes)), text: text)
  }

  private func textDigest(allowDelay: Bool, selectionOnly: Bool = false) -> Data? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, row.kind == "textCommand",
          case let .text(command) = row.content, case let .insertText(text) = command.kind,
          text.isValid, !text.input.isEmpty, text.permitsKeyboardInsertion,
          text.meta.delay.map({ allowDelay && (0 ... 500).contains($0) }) ?? true,
          text.meta.variableName == nil, text.meta.id == row.id,
          selectionOnly ? text.input == "$SELECTED_TEXT" : Command.ContextVariable.referenced(in: text.input).isEmpty,
          let source = row.legacyPayload?.source, row.canRoundTripLegacyPayload("textCommand", as: Command.Text.self),
          let archived = try? JSONDecoder().decode([String: Command.Text].self, from: Data(source.utf8))["textCommand"],
          archived == command, case let .insertText(original) = archived.kind,
          original.input.utf8.elementsEqual(text.input.utf8),
          case let .steps(steps) = executionSupport, steps.count == 1 else { return nil }

    return Data(SHA256.hash(data: Data(source.utf8)))
  }

  /// A display-only literal is data, not permission to execute the archived shell.
  var originalNotifiedMenu: (menu: Command.MenuBar, digest: Data)? {
    let rows = commands.filter(\.isEffectivelyEnabled)
    guard execution == "serial", rows.count == 2, rows[0].id != rows[1].id,
          let first = rows[0].legacyPayload, let second = rows[1].legacyPayload,
          let script = rows[1].editableLiteralInlineShell, script.command.meta.notification != nil,
          !script.command.meta.name.isEmpty,
          script.command.meta.variableName == nil, script.command.meta.delay == nil,
          script.source.hasPrefix("echo \""), script.source.hasSuffix("\"") else { return nil }

    let literal = script.source.dropFirst(6).dropLast()
    guard !literal.isEmpty, literal.first != "-",
          literal.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " ") }) else { return nil }

    var part = self
    part.commands = [rows[1]]
    guard part.isArchivedInlineShell else { return nil }

    part.commands = [rows[0]]
    guard var menu = part.originalMenuBar, menu.meta.id == rows[0].id, menu.meta.notification == nil,
          menu.namedPath != nil, let data = try? JSONEncoder().encode([first.source, second.source]) else { return nil }

    menu.meta = script.command.meta
    menu.meta.name += " " + literal
    return (menu, Data(SHA256.hash(data: data)))
  }

  var originalMenuBar: Command.MenuBar? {
    guard let menu = savedMenuBar, menu.meta.delay == nil else { return nil }

    return menu
  }

  private var savedMenuBar: Command.MenuBar? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, let command = row.editableMenuBarCommand,
          command.application == nil,
          command.meta.variableName == nil, let payload = row.legacyPayload,
          let original = try? JSONDecoder().decode([String: Command.MenuBar].self, from: Data(payload.source.utf8)),
          original["menuBarCommand"] == command, case let .steps(steps) = executionSupport, steps.count == 1
    else { return nil }

    return command
  }

  var originalSystemAction: (kind: String, meta: Command.Metadata)? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first, row.kind == "systemCommand", row.isEffectivelyEnabled,
          let source = row.legacyPayload?.source else { return nil }

    let action: String
    let metadata: Command.Metadata
    switch row.content {
    case let .dock(kind, meta): (action, metadata) = (kind.rawValue, meta)
    case let .showNotificationCenter(meta): (action, metadata) = ("showNotificationCenter", meta)
    case let .windowSystem(command): (action, metadata) = (command.kind.rawValue, command.meta)
    case let .activateLastApplication(meta) where !row.id.isEmpty && row.id == meta.id: (action, metadata) = (
        "activateLastApplication",
        meta
      )
    default: return nil
    }
    let data = Data(source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], envelope.count == 1,
          let fields = envelope["systemCommand"] as? [String: Any], Set(fields.keys) == ["kind", "meta"],
          fields["kind"] as? String == action, let meta = fields["meta"] as? [String: Any],
          Set(meta.keys).isSubset(of: ["id", "name", "enabled"]),
          let original = try? JSONDecoder().decode(
            Command.Metadata.self,
            from: JSONSerialization.data(withJSONObject: meta)
          ),
          original == metadata, original.isEnabled else { return nil }

    return (action, metadata)
  }

  func originalKeyTap(layout: KeyCodeSystem.Layout.LegacyShortcutLookup) -> ConfigurationFile.ImportedKeyboardRoute
    .Key? {
    // v3 rewrites a single-row binding in place, but emits a complete tap when other rows are disabled.
    guard commands.count > 1 else { return nil }

    return originalReplacement(layout: layout, allowFixed: true, tap: true)
  }

  var originalHideApplication: Command.Application? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first, row.isEffectivelyEnabled, row.kind == "applicationCommand",
          row.legacyPayload != nil, case let .application(command) = row.content,
          command.action == .hide, command.supportsManualExecution, command.modifiers.isEmpty,
          command.meta.delay == nil, command.meta.notification == nil, command.meta.variableName == nil,
          row.canRoundTripLegacyPayload(
            "applicationCommand",
            as: Command.Application.self,
            accepting: { $0 == command }
          ),
          command.application.path.hasPrefix("/"),
          ConfigurationFile.isKeyboardPeekTarget(command.application.bundleIdentifier),
          Bundle(path: command.application.path)?.bundleIdentifier == command.application.bundleIdentifier
    else { return nil }

    return command
  }

  var originalSwitchSpaceApplication: Command.Application? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, let command = row.editableOpenAppCommand,
          command.modifiers == [.switchSpace], let payload = row.legacyPayload,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(payload.source.utf8)),
          let archived = try? JSONDecoder()
            .decode([String: Command.Application].self, from: Data(payload.source.utf8))["applicationCommand"],
          archived.action == .open || archived.action == .peek, archived.modifiers.isEmpty,
          archived.application == command.application, archived.meta == command.meta,
          command.meta.delay == nil, command.meta.notification == nil, command.meta.variableName == nil,
          case let .steps(steps) = executionSupport, steps.count == 1 else { return nil }

    return command
  }

  fileprivate var originalSwitchSpaceWebApp: Command.Application? {
    guard let command = originalSwitchSpaceApplication,
          command.application.path.hasPrefix("/"),
          Self.isSavedWebApp(command.application.bundleIdentifier) else { return nil }

    return command
  }

  internal static func isSavedWebApp(_ bundle: String) -> Bool {
    bundle.hasPrefix("com.apple.Safari.WebApp.") || bundle.hasPrefix("com.kagi.kagimacOS.WebApp.")
  }

  var sharedNotificationMetadata: Command.Metadata? {
    switch commands.first?.content {
    case let .dismissNotification(meta), let .openNotification(meta), let .openNotificationDetails(meta): meta
    default: nil
    }
  }

  var hasNativeImportedKeyboardAction: Bool {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first, row.isEffectivelyEnabled,
          case let .steps(steps) = executionSupport, steps.count == 1 else { return false }

    if importedOriginalWindowFullscreen != nil { return true }
    guard row.legacyPayload == nil else { return false }

    switch steps[0] {
    case .navigation, .dismissNotification, .openNotification, .openNotificationDetails: return true
    case let .windowFocus(kind, _): return !kind.isStageCycle
    default: return false
    }
  }

  var originalFolderOpenDestination: Command.Open? {
    guard let command = originalOpenDestination, !command.path.contains("$"), let url = command.literalURL,
          url.isFileURL,
          (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    else { return nil }

    return command
  }

  internal var archivedLiteralOpen: Command.Open? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, let command = row.editableOpenCommand,
          let payload = row.legacyPayload, row.kind == "openCommand",
          row.canRoundTripLegacyPayload("openCommand", as: Command.Open.self, accepting: { $0 == command }),
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(payload.source.utf8)),
          command.meta.delay == nil, command.meta.variableName == nil,
          command.reuseBrowserTab == nil, Command.ContextVariable.referenced(in: command.path).isEmpty,
          case let .steps(steps) = executionSupport, steps.count == 1,
          let url = command.literalURL, command.meta.notification == nil || url.scheme == "https" else { return nil }

    return command
  }

  var originalOpenDestination: Command.Open? {
    guard let command = archivedLiteralOpen, let url = command.literalURL else { return nil }

    if let app = command.application {
      guard app.path.hasPrefix("/"), let bundle = Bundle(path: app.path),
            bundle.bundleIdentifier == app.bundleIdentifier else { return nil }

      // Safari template wrappers use a shared host; ordinary bundles need their own executable.
      if !app.bundleIdentifier.hasPrefix("com.apple.Safari.WebApp.") {
        guard let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path),
              (try? executable.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
      }

      if url.isFileURL {
        guard app.bundleIdentifier == "com.apple.finder" else { return nil }
      } else {
        guard (app.bundleIdentifier == "com.apple.Safari" && app.displayName == "Safari")
          || Self.isSavedWebApp(app.bundleIdentifier) else { return nil }
      }
    }
    if url.isFileURL {
      // The original parser treats file: and ~ as literal path text.
      let resolved = url.resolvingSymlinksInPath()
      guard command.path.hasPrefix("/"), !command.path.hasPrefix("//"),
            let info = try? resolved.resourceValues(forKeys: [
              .isDirectoryKey,
              .isPackageKey,
              .isRegularFileKey,
              .isExecutableKey
            ]),
            info.isPackage == false else { return nil }

      if info.isDirectory != true {
        guard info.isRegularFile == true, info.isExecutable == false,
              ["txt", "pdf", "png", "jpg", "jpeg"].contains(resolved.pathExtension.lowercased()),
              resolved.pathExtension.lowercased() == url.pathExtension.lowercased() else { return nil }
      }
    }
    return command
  }

  var importedOriginalWindowFocus: Command.WindowFocus? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first, row.isEffectivelyEnabled, let payload = row.legacyPayload,
          let focus = row.editableWindowFocus, focus.meta.isEnabled,
          let archived = try? JSONDecoder().decode([String: Command.WindowFocus].self, from: Data(payload.source.utf8)),
          archived["windowFocusCommand"] == focus,
          focus.meta.delay == nil, focus.meta.notification == nil, focus.meta.variableName == nil else { return nil }

    switch focus.kind {
    case .moveFocusToNextWindowOnLeft, .moveFocusToNextWindowOnRight, .moveFocusToNextWindowUpwards,
         .moveFocusToNextWindowDownwards, .moveFocusToNextWindowInStack, .moveFocusToPreviousWindowInStack:
      // The native directional selector has extra display fallbacks; stack is v4-only.
      return nil
    default: return focus
    }
  }
}

private extension ConfigurationDocument.Workflow {
  var importedOriginalWindowFullscreen: Command.WindowManagement? {
    guard let command = originalWindowManagement, case .fullscreen = command.kind else { return nil }

    return command
  }

  var originalResizeChain: [Command.WindowManagement]? {
    struct ArchivedResize: Codable {
      let animationDuration: Double
      let kind: Command.WindowManagement.Kind
      let meta: Command.Metadata
    }

    guard execution == "concurrent", commands.count == 4, Set(commands.map(\.id)).count == 4 else { return nil }

    var single = self
    var edges = Set<Command.WindowManagement.Direction>()
    var result: [Command.WindowManagement] = []
    var growing: Bool?
    for row in commands {
      single.commands = [row]
      guard let command = single.originalEdgeResize, !row.id.isEmpty, command.meta.id == row.id,
            row.canRoundTripLegacyPayload("windowManagementCommand", as: ArchivedResize.self) else { return nil }

      let grow: Bool
      let edge: Command.WindowManagement.Direction
      switch command.kind {
      case let .increaseSize(_, direction, _, true): (grow, edge) = (true, direction)
      case let .decreaseSize(_, direction, true): (grow, edge) = (false, direction)
      default: return nil
      }
      guard growing == nil || growing == grow, edges.insert(edge).inserted else { return nil }

      growing = grow
      result.append(command)
    }
    return result
  }

  var originalEdgeResize: Command.WindowManagement? {
    guard let command = originalWindowManagement, command.kind.isValid else { return nil }

    switch command.kind {
    case let .increaseSize(by, direction, _, _), let .decreaseSize(by, direction, _):
      guard by > 0, [.leading, .trailing, .top, .bottom].contains(direction) else { return nil }

      return command
    default: return nil
    }
  }

  var originalWindowManagement: Command.WindowManagement? {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first, row.isEffectivelyEnabled,
          row.kind == "windowManagementCommand",
          case let .windowManagement(command) = row.content,
          let source = row.legacyPayload?.source,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(source.utf8)),
          let envelope = (try? JSONSerialization.jsonObject(with: Data(source.utf8))) as? [String: Any],
          Set(envelope.keys) == ["windowManagementCommand"],
          let payload = envelope["windowManagementCommand"] as? [String: Any],
          Set(payload.keys) == ["animationDuration", "kind", "meta"],
          let duration = payload["animationDuration"] as? NSNumber,
          CFGetTypeID(duration) != CFBooleanGetTypeID(), duration.doubleValue == 0,
          command.meta.delay == nil, command.meta.notification == nil, command.meta.variableName == nil,
          let archived = try? JSONDecoder().decode([String: Command.WindowManagement].self, from: Data(source.utf8)),
          archived["windowManagementCommand"] == command,
          case let .steps(steps) = executionSupport, steps.count == 1
    else { return nil }

    return command
  }
}

extension ConfigurationDocument.Workflow {
  func originalReplacement(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    allowFixed: Bool,
    tap: Bool = false,
    allowDelay: Bool = false
  ) -> ConfigurationFile.ImportedKeyboardRoute.Key? {
    let rows = tap ? commands.filter(\.isEffectivelyEnabled) : commands
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          rows.count == 1, let row = rows.first, row.isEffectivelyEnabled, row.kind == "keyboardCommand",
          case let .keyboardSequence(sequence) = row.content, sequence.isValid,
          let source = row.legacyPayload?.source else { return nil }

    let data = Data(source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], envelope.count == 1,
          let payload = envelope["keyboardCommand"] as? [String: Any],
          // v3's single-key rewrite and its repeat runner bypass the workflow command delay.
          let meta = payload["meta"] as? [String: Any], Set(meta.keys).isSubset(of: tap || allowDelay ? [
            "id",
            "name",
            "enabled",
            "delay"
          ] : ["id", "name", "enabled"]),
          case let .keyboardSequence(original) = ConfigurationReader.parseCommandContent(
            kind: "keyboardCommand",
            payload: payload
          ),
          original == sequence, original.meta.isEnabled,
          let kind = payload["kind"] as? [String: Any], let wrapper = kind["key"] as? [String: Any],
          let command = wrapper["command"] as? [String: Any], let count = command["iterations"] as? NSNumber,
          CFGetTypeID(count) != CFBooleanGetTypeID(), count == 1 else { return nil }

    let key: Command.KeyboardSequence.LayoutPlayback.Key
    if let playback = sequence.layoutPlayback, playback.iterations == 1, playback.keys.count == 1,
       let only = playback.keys.first {
      key = only
    } else if allowFixed, sequence.keys.count == 1, let saved = command["keyboardShortcuts"] as? [[String: Any]],
              let label = saved.first?["key"] as? String {
      key = .init(label: label)
    } else { return nil }
    return Self.replacementKey(key, layout: layout)
  }
}

private extension ConfigurationDocument.Workflow {
  static func replacementKey(
    _ key: Command.KeyboardSequence.LayoutPlayback.Key,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup
  ) -> ConfigurationFile.ImportedKeyboardRoute.Key? {
    guard let code = layout.keyCode(for: key.label, expectedFixedCode: key.expectedKeyCode),
          let outputCode = UInt16(exactly: code) else { return nil }

    let modifiers = key.modifiers.compactMap { KeyboardTriggers.Modifier(rawValue: $0.rawValue) }
    guard modifiers.count == key.modifiers.count else { return nil }

    let flags = KeyCodeSystem.legacyOutputFlags(
      label: key.label,
      code: outputCode,
      modifiers: modifiers.reduce(into: []) { $0.formUnion($1.flags) }
    )
    return .init(
      display: (modifiers.map(\.rawValue) + [key.label]).joined(separator: " "),
      code: outputCode,
      flags: flags.rawValue
    )
  }

  var isOrdinaryOriginalKeyboardAction: Bool {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let command = commands.first, command.isEffectivelyEnabled,
          let payload = command.legacyPayload,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(payload.source.utf8)) else { return false }

    switch executionSupport {
    case .steps:
      if importedOriginalWindowFocus != nil { return true }
      if importedOriginalWindowFullscreen != nil { return true }
      guard let open = reviewedOriginalOpen, command.editableOpenAppCommand != nil else { return false }

      return open.command.meta.delay == nil && open.command.meta.notification == nil && open.command.meta
        .variableName == nil
    case .repeatLastWorkflow:
      guard case let .repeatLastWorkflow(meta) = command.content,
            let envelope = (try? JSONSerialization.jsonObject(with: Data(payload.source.utf8))) as? [String: Any],
            envelope.count == 1, let body = envelope["builtInCommand"] as? [String: Any], Set(body.keys) == [
              "kind",
              "meta"
            ],
            let metadata = body["meta"] as? [String: Any],
            Set(metadata.keys).isSubset(of: ["id", "name", "enabled"]) else { return false }

      return meta.delay == nil && meta.notification == nil && meta.variableName == nil
    default: return false
    }
  }
}
