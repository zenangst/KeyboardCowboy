import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationFile {
  /// One compilation owns its claims, reservations and resolved routes. Never reused across revisions.
  final class LegacyKeyboardCompiler {
    typealias ImportedKeyboardRoute = ConfigurationFile.ImportedKeyboardRoute
    let file: ConfigurationFile
    let configuration: ConfigurationDocument.Configuration
    let layout: KeyCodeSystem.Layout.LegacyShortcutLookup
    let requireMarker: Bool
    let heldOnly: Bool
    let shellOnly: Bool
    let installedRoots: Set<KeyboardTriggers.Signature>
    let reservations: [KeyboardTriggers.Rule]
    let sharedRule: ((KeyboardTriggers.Rule) -> Void)?
    let counts: [String: Int]
    let preferred: Set<String>
    let compiler: KeyboardTriggers.Compiler

    init(
      file: ConfigurationFile, configuration: ConfigurationDocument.Configuration,
      layout: KeyCodeSystem.Layout.LegacyShortcutLookup, requireMarker: Bool, heldOnly: Bool, shellOnly: Bool,
      installedRoots: Set<KeyboardTriggers.Signature>, reservations: [KeyboardTriggers.Rule],
      sharedRule: ((KeyboardTriggers.Rule) -> Void)?,
    ) {
      self.file = file
      self.configuration = configuration
      self.layout = layout
      self.requireMarker = requireMarker
      self.heldOnly = heldOnly
      self.shellOnly = shellOnly
      self.installedRoots = installedRoots
      self.reservations = reservations
      self.sharedRule = sharedRule
      // A withheld peer still participates in the compiler's unique-owner checks, never in workflow lookup.
      var claimCounts = file.workflowIDCounts
      for group in configuration.groups {
        for claim in group.shortcutReservations ?? [] { claimCounts[claim.id, default: 0] += 1 }
      }
      counts = claimCounts
      compiler = KeyboardTriggers.Compiler(lookup: layout.triggerKeyCode)
      let selection = configuration.preferredImportedKeyboardGroupIDs ?? []
      let unique = Set(selection)
      let validSelection = unique.count == selection.count && unique.allSatisfy { id in
        !id.isEmpty && ConfigurationFile.uniqueIndex(id, in: configuration.groups) != nil
      }
      preferred = validSelection ? unique : []
    }

    /// Share the two large snapshots across scopes instead of stacking five inline copies per claim.
    final class Snapshots {
      let proposed: ImportedKeyboardRoute?
      let saved: ImportedKeyboardRoute?
      let fallback: LayoutConversion.GlobalFallback?

      init(
        _ proposed: ImportedKeyboardRoute?,
        _ saved: ImportedKeyboardRoute?,
        _ fallback: LayoutConversion.GlobalFallback?,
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

    var claims: [KeyboardTriggers.Signature: [Claim]] = [:]
    var claimRoots: [KeyboardTriggers.Signature] = []
    var timedReplacements: [String: ImportedKeyboardRoute] = [:]
    var modeExits: [String: ImportedKeyboardRoute] = [:]
    var modePairs: [String: ImportedKeyboardRoute] = [:]
    enum NativeBridge {
      case focus(Command.WindowFocus.Kind)
      case space(ConfigurationDocument.CommandRow.NavigationAction)
    }

    struct Bridge {
      let key: ImportedKeyboardRoute.Key
      let kind: NativeBridge
      let digest: Data
    }

    var nativeBridges: [String: Bridge] = [:]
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
    struct IncomingPath {
      let bundle: String?
      let path: [ImportedKeyboardRoute.Key]?
      let playback: [ImportedKeyboardRoute.Key]?
      let id: String
    }

    var incomingPaths: [KeyboardTriggers.Signature: [IncomingPath]] = [:]
    var passthroughPaths: [String: [ImportedKeyboardRoute.Key]] = [:]
    var scopedExactReplacements: [String: ImportedKeyboardRoute] = [:]
    var repeatingKeys: [String: ImportedKeyboardRoute] = [:]
    var standalonePlayback: [String: ImportedKeyboardRoute] = [:]
    var notifiedReplacements: [String: ImportedKeyboardRoute] = [:]
    var sharedPlayback: [String: ImportedKeyboardRoute] = [:]
    var timedPrefixes: [KeyboardTriggers.Signature: (bundle: String, key: ImportedKeyboardRoute.Key)] = [:]
    var reservedRoots: [WorkflowRoot] = []
    var reviewedCodes: Set<UInt16> = []
    var workspaceRootFlags: [UInt16: Set<UInt64>] = [:]
    var result: [String: ImportedKeyboardRoute] = [:]
    var overlappingMenus: [(Claim, ImportedKeyboardRoute)] = []
    struct ControlMenu {
      let claim: Claim
      let menu: ImportedKeyboardRoute
      let id: String
    }

    var controlMenus: [ControlMenu] = []
    var overlappingHeld: [[Claim]] = []
    var compiledSharedRules: [KeyboardTriggers.Rule] = []
    func addSharedRule(_ rule: KeyboardTriggers.Rule) {
      compiledSharedRules.append(rule)
      sharedRule?(rule)
    }

    func compile() -> [String: ImportedKeyboardRoute] {
      guard collectClaims() else { return [:] }

      resolveFamilies()
      resolveMenuOverlaps()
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
                  layout: layout,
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
}

private extension ConfigurationDocument.Configuration {
  func removeConflictingRoutes(from routes: inout [String: ConfigurationFile.ImportedKeyboardRoute]) {
    for group in groups {
      for workflow in group.workflows where routes[workflow.id] != nil {
        guard workflow.commands.contains(where: \.hasConflictingIdentity) else { continue }

        routes.removeValue(forKey: workflow.id)
      }
    }
  }
}
