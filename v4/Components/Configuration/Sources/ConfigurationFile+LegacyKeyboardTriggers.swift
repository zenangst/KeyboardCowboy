import Carbon
import Commands
import CoreGraphics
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

    public internal(set) var excludedBundleIdentifiers: [String]?
    public internal(set) var replacement: Key?
    public internal(set) var keyTap: Key?
    public internal(set) var dispatchesRepeat: Bool?
    public internal(set) var switchSpaceBundleIdentifier: String?
    public internal(set) var appFocus: Command.AppFocus?
  }

  var hasImportedKeyboardRoutes: Bool {
    configurations.contains { $0.groups.contains { $0.workflows.contains { $0.importedKeyboardRoute != nil } } }
  }

  func approvedImportedKeyboardRoutes(layout: KeyCodeSystem.Layout.LegacyShortcutLookup) -> [String: ImportedKeyboardRoute] {
    guard !requiresActivationReview, hasImportedKeyboardRoutes else { return [:] }

    return legacyKeyboardRoutes(layout: layout, requireMarker: true)
  }

  mutating func importOriginalKeyboardTriggers(in groupID: String, layout: KeyCodeSystem.Layout.LegacyShortcutLookup) throws {
    guard configurations.count == 1, let g = Self.uniqueIndex(groupID, in: configurations[0].groups) else {
      throw ConfigurationWriter.SaveError.groupNotFound
    }

    let routes = legacyKeyboardRoutes(layout: layout, requireMarker: false)
    for w in configurations[0].groups[g].workflows.indices {
      let workflow = configurations[0].groups[g].workflows[w]
      guard workflow.importedKeyboardRoute == nil, let route = routes[workflow.id] else { continue }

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

    init(code: UInt16, modifiers: [ConfigurationDocument.Workflow.KeyboardActivation.Modifier], bundle: String?, acceptsFnAlias: Bool) {
      signature = .init(keyCode: code, workflowModifiers: modifiers)
      self.bundle = bundle
      self.acceptsFnAlias = acceptsFnAlias
    }

    func overlaps(_ route: ImportedKeyboardRoute) -> Bool {
      guard let root = route.keys.first?.signature.workflowSignature, root.keyCode == signature.keyCode else { return false }

      if let bundle, route.excludedBundleIdentifiers?.contains(bundle) == true || (!route.allowedBundles.isEmpty && !route.allowedBundles.contains(bundle)) { return false }
      return root.flags == signature.flags || (acceptsFnAlias && root.flags == (signature.flags | CGEventFlags.maskSecondaryFn.rawValue))
    }
  }

  func importedKeyboardRootIsReserved(_ root: WorkflowRoot) -> Bool {
    configurations.contains { $0.groups.contains { group in
      group.isEnabled && group.workflows.contains { $0.isEnabled && $0.importedKeyboardRoute.map(root.overlaps) == true }
    } }
  }

  mutating func migrateLegacyKeyboardTriggers() async {
    guard let layout = try? await KeyCodeSystem.Layout.LegacyShortcutLookup.current() else { return }

    let routes = legacyKeyboardRoutes(layout: layout, requireMarker: false)
    let held = legacyKeyboardRoutes(layout: layout, requireMarker: false, heldOnly: true)
    guard !routes.isEmpty || !held.isEmpty else { return }

    for g in configurations[0].groups.indices {
      for w in configurations[0].groups[g].workflows.indices {
        let id = configurations[0].groups[g].workflows[w].id
        configurations[0].groups[g].workflows[w].importedKeyboardRoute = routes[id]
        if let route = held[id], let delay = configurations[0].groups[g].workflows[w].legacyLeaderDelay {
          configurations[0].groups[g].workflows[w].keyboardSequenceActivation = Self.heldSequence(route, delay: delay)
        }
      }
    }
  }

  static func heldSequence(_ route: ImportedKeyboardRoute, delay: Int) -> ConfigurationDocument.Workflow.KeyboardSequenceActivation {
    .init(chords: route.keys.map { .init(keyCode: $0.code, modifiers: []) }, heldLeader: true, minimumHoldMilliseconds: delay)
  }

  func legacyKeyboardRoutes(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup, requireMarker: Bool, heldOnly: Bool = false,
  ) -> [String: ImportedKeyboardRoute] {
    guard configurations.count == 1, let configuration = configurations.first, configuration.legacyFields == nil else { return [:] }

    struct Claim {
      let id: String
      let bundle: String?
      let path: [KeyboardTriggers.Signature]?
      let preferred: Bool
      let eligibleScope: Bool
      let route: ImportedKeyboardRoute?
      let fixedOutput: Bool
      let unconditional: Bool
      let marker: ImportedKeyboardRoute?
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
    var continuationScopes: [KeyboardTriggers.Signature: Set<String?>] = [:]
    var reservedRoots: [WorkflowRoot] = []
    var reviewedCodes: Set<UInt16> = []
    var workspaceCodes: Set<UInt16> = []
    let decoder = JSONDecoder()
    for group in configuration.groups where group.isEnabled {
      let scope = group.originalKeyboardScope
      for workflow in group.workflows where workflow.isEnabled {
        if let code = workflow.reviewedOriginalKeyCode { reviewedCodes.insert(code) }
        for chord in [workflow.keyboardActivation, workflow.keyboardModeActivation].compactMap(\.self) {
          reservedRoots.append(.init(code: chord.keyCode, modifiers: chord.modifiers, bundle: chord.bundleIdentifier,
                                     acceptsFnAlias: !(workflow.keyboardActivation?.consumesInput == true && workflow.keyboardPeek != nil)))
        }
        if let sequence = workflow.keyboardSequenceActivation, let first = sequence.chords.first {
          reservedRoots.append(.init(code: first.keyCode, modifiers: first.modifiers, bundle: sequence.bundleIdentifier, acceptsFnAlias: false))
        }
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

        for key in signatures.dropFirst() { continuationScopes[key, default: []].formUnion(scope.claims) }
        if workflow.commands.contains(where: \.mayCreateWorkspaceBindings) {
          workspaceCodes.insert(root.keyCode)
        }
        var route: ImportedKeyboardRoute?
        let replacement = signatures.count == 1 ? workflow.originalReplacement(layout: layout, allowFixed: scope.supported && scope.bundle != nil) : nil
        let keyTap = signatures.count == 1 && fields?["allowRepeat"] as? Bool == false
          ? workflow.originalKeyTap(layout: layout) : nil
        let spaceOpen = group.rule == nil && signatures.count == 1 && fields?["allowRepeat"] as? Bool == false
          ? workflow.originalSwitchSpaceApplication : nil
        let appFocus = group.rule == nil && signatures.count == 1 ? workflow.originalAppFocus : nil
        if heldOnly {
          if root.flags == CGEventFlags.maskNonCoalesced.rawValue, envelope.count == 1, let fields, Set(fields.keys) == ["shortcuts", "allowRepeat", "holdDuration", "keepLastPartialMatch"],
             workflow.legacyLeaderDelay != nil,
             let keep = fields["keepLastPartialMatch"], CFGetTypeID(keep as CFTypeRef) == CFBooleanGetTypeID(), keep as? Bool == true,
             let repeats = fields["allowRepeat"], CFGetTypeID(repeats as CFTypeRef) == CFBooleanGetTypeID(), repeats as? Bool == false,
             raw.count == 2, raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key"]) }), signatures.count == 2,
             let leaf = signatures.last, leaf.flags == root.flags, scope.supported, group.rule == nil, group.userModes == nil, counts[workflow.id] == 1,
             let target = workflow.originalReplacement(layout: layout, allowFixed: true), target.flags == root.flags
          {
            route = .init(keys: zip(shortcuts, signatures).map { .init(display: $0.key, code: $1.keyCode, flags: $1.flags) }, bundleIdentifier: nil, replacement: target)
          }
        } else if envelope.count == 1, let fields, Set(fields.keys).isSubset(of: ["shortcuts", "allowRepeat"]),
                  fields["allowRepeat"].map({ CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() }) ?? true,
                  signatures.count == shortcuts.count, (1 ... 32).contains(signatures.count),
                  signatures.allSatisfy({ $0.keyCode <= 50 }), raw.allSatisfy({ Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) }),
                  scope.supported || (replacement != nil && scope.excluded != nil && group.userModes == nil), scope.claims.count == 1 || replacement != nil, counts[workflow.id] == 1, !workflow.id.isEmpty,
                  workflow.isOrdinaryOriginalKeyboardAction || replacement != nil || keyTap != nil || spaceOpen != nil || appFocus != nil || (preferred.contains(group.id) && workflow.hasNativeImportedKeyboardAction),
                  workflow.applicationActivationBundleID == nil
        {
          let dispatchesRepeat = replacement != nil && fields["allowRepeat"] as? Bool != false
          route = ImportedKeyboardRoute(keys: zip(shortcuts, signatures).map { shortcut, signature in
            .init(display: (shortcut.modifiers.map(\.rawValue) + [shortcut.key]).joined(separator: " "),
                  code: signature.keyCode, flags: signature.flags)
          }, bundleIdentifier: scope.bundle, additionalBundleIdentifiers: scope.claims.count > 1 ? scope.claims.dropFirst().compactMap(\.self) : nil,
          excludedBundleIdentifiers: scope.excluded, replacement: replacement, keyTap: keyTap, dispatchesRepeat: dispatchesRepeat ? true : nil,
          switchSpaceBundleIdentifier: spaceOpen?.application.bundleIdentifier, appFocus: appFocus)
        }
        for bundle in scope.claims {
          claims[root, default: []].append(.init(id: workflow.id, bundle: bundle,
                                                 path: signatures.count == shortcuts.count ? signatures : nil,
                                                 preferred: preferred.contains(group.id), eligibleScope: scope.supported && scope.claims.count == 1, route: route,
                                                 fixedOutput: workflow.commands.first?.fixedKeyboardOutput == true,
                                                 unconditional: group.userModes == nil, marker: workflow.importedKeyboardRoute))
        }
      }
    }
    var result: [String: ImportedKeyboardRoute] = [:]
    for (root, family) in claims where !reviewedCodes.contains(root.keyCode) {
      // A single global application action may own the root outside every scoped claim.
      // Also exclude unresolved sequence continuations: their prefixes may have passed through.
      let globals = family.filter { $0.bundle == nil }
      if !family.contains(where: \.preferred), globals.count == 1, let global = globals.first, var route = global.route,
         route.switchSpaceBundleIdentifier != nil || route.appFocus != nil
      {
        let continuations = continuationScopes[root, default: []]
        guard !workspaceCodes.contains(root.keyCode), !continuations.contains(nil) else { continue }

        let excluded = Set(family.compactMap(\.bundle)).union(continuations.compactMap(\.self))
        route.excludedBundleIdentifiers = excluded.isEmpty ? nil : excluded.sorted()
        if !requireMarker || global.marker == route { result[global.id] = route }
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
      if workspaceCodes.contains(root.keyCode) {
        guard surviving.count == 1, let winner = surviving.first, winner.preferred, winner.eligibleScope,
              winner.bundle == nil, winner.path == [root] else { continue }
      }
      if heldOnly, surviving.count != family.count || surviving.contains(where: { $0.route == nil || $0.bundle != nil || !$0.unconditional }) { continue }
      let scopes = Dictionary(grouping: surviving, by: \.bundle)
      if let globals = scopes[nil], scopes.count > 1 || globals.contains(where: { $0.route?.excludedBundleIdentifiers != nil }) {
        // Scoped cache entries (including unsupported actions and partial matches) win before global lookup.
        guard globals.count == 1, let claim = globals.first, var route = claim.route, route.replacement != nil,
              surviving.allSatisfy(\.unconditional) else { continue }

        let scoped = Set(scopes.keys.compactMap(\.self))
        // v3 rebuilds its deny set per group. An explicit scoped claim is an independent witness
        // that an excluded app cannot fall through, regardless of the group's position in that cache.
        guard Set(route.excludedBundleIdentifiers ?? []).isSubset(of: scoped) else { continue }

        route.excludedBundleIdentifiers = scoped.sorted()
        if !requireMarker || claim.marker == route { result[claim.id] = route }
        continue
      }

      for overlapping in scopes.values {
        guard !overlapping.contains(where: { $0.route?.appFocus != nil || $0.route?.switchSpaceBundleIdentifier != nil }) else { continue }

        // For exact app entries v3 overwrites earlier rows in saved order, even for unsupported actions.
        if let winner = overlapping.last, winner.fixedOutput, let route = winner.route, !route.allowedBundles.isEmpty {
          let continuations = continuationScopes[root, default: []]
          guard !continuations.contains(nil), route.allowedBundles.allSatisfy({ bundle in
            guard let peers = scopes[bundle], !continuations.contains(bundle) else { return false }

            return peers.last?.id == winner.id && peers.allSatisfy { $0.unconditional && $0.path == [root] }
          }), !requireMarker || winner.marker == route else { continue }

          result[winner.id] = route
          continue
        }
        // Do not consume a prefix without every overlapping branch. Reject a whole family on
        // duplicate/terminal-prefix conflicts, including aliases that resolve to the same physical key.
        let paths = Set(overlapping.compactMap { $0.route?.keys.map(\.signature) })
        guard (!requireMarker || overlapping.allSatisfy { $0.marker == $0.route }), paths.count == overlapping.count,
              !paths.contains(where: { path in
                (1 ..< path.count).contains { paths.contains(Array(path.prefix($0))) }
              }) else { continue }

        for claim in overlapping {
          if let route = claim.route, route.additionalBundleIdentifiers != nil {
            let continuations = continuationScopes[root, default: []]
            guard !continuations.contains(nil),
                  route.allowedBundles.allSatisfy({ scopes[$0]?.count == 1 && scopes[$0]?.first?.id == claim.id && !continuations.contains($0) }) else { continue }
          }
          result[claim.id] = claim.route
        }
      }
    }
    return result.filter { _, route in !reservedRoots.contains { $0.overlaps(route) } }
  }
}

private extension ConfigurationDocument.Group {
  var originalKeyboardScope: (supported: Bool, bundle: String?, claims: [String?], excluded: [String]?) {
    guard legacyFields == nil else { return (false, nil, [nil], nil) }
    guard let rule else { return (userModes == nil, nil, [nil], nil) }

    let data = Data(rule.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return (false, nil, [nil], nil) }

    if Set(fields.keys).subtracting(["id"]) == ["disallowedBundleIdentifiers"],
       let ids = fields["disallowedBundleIdentifiers"] as? [String], !ids.isEmpty, ids.allSatisfy(ConfigurationFile.isExactBundleID)
    {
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
    if case let .keyboardSequence(sequence) = content { return sequence.legacy == nil }
    return false
  }

  var mayCreateWorkspaceBindings: Bool {
    guard kind == "bundledCommand", let legacyPayload,
          let envelope = (try? JSONSerialization.jsonObject(with: Data(legacyPayload.source.utf8))) as? [String: Any],
          let body = envelope["bundledCommand"] as? [String: Any], let kinds = body["kind"] as? [String: Any] else { return false }

    return kinds["workspace"] != nil
  }
}

extension ConfigurationDocument.Workflow {
  var legacyLeaderDelay: Int? {
    guard let trigger, let envelope = try? JSONSerialization.jsonObject(with: Data(trigger.source.utf8)) as? [String: Any],
          let fields = envelope["keyboardShortcuts"] as? [String: Any], let seconds = fields["holdDuration"] as? NSNumber,
          CFGetTypeID(seconds) != CFBooleanGetTypeID(), seconds.doubleValue > 0 else { return nil }

    // v3's TapHeldCoordinator schedules this transition with a 1.15 multiplier.
    let milliseconds = seconds.doubleValue * 1.15 * 1000
    return milliseconds <= 60000 ? Int(milliseconds) : nil
  }
}

public extension ConfigurationDocument.Workflow {
  func originalKeyTap(layout: KeyCodeSystem.Layout.LegacyShortcutLookup) -> ConfigurationFile.ImportedKeyboardRoute.Key? {
    // v3 rewrites a single-row binding in place, but emits a complete tap when other rows are disabled.
    guard commands.count > 1 else { return nil }

    return originalReplacement(layout: layout, allowFixed: true, tap: true)
  }

  var originalAppFocus: Command.AppFocus? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, let focus = row.editableAppFocus,
          case .application = focus.target, let payload = row.legacyPayload else { return nil }

    let data = Data(payload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let body = envelope["bundledCommand"] as? [String: Any],
          case let .appFocus(original) = ConfigurationReader.parseCommandContent(kind: "bundledCommand", payload: body),
          original == focus, focus.meta.delay == nil, focus.meta.notification == nil, focus.meta.variableName == nil,
          case let .steps(steps) = executionSupport, steps.count == 1 else { return nil }

    return focus
  }

  var originalSwitchSpaceApplication: Command.Application? {
    let enabled = commands.filter(\.isEffectivelyEnabled)
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          enabled.count == 1, let row = enabled.first, let command = row.editableOpenAppCommand,
          command.modifiers == [.switchSpace], let payload = row.legacyPayload,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(payload.source.utf8)),
          let archived = try? JSONDecoder().decode([String: Command.Application].self, from: Data(payload.source.utf8))["applicationCommand"],
          archived.action == .open || archived.action == .peek, archived.modifiers.isEmpty,
          archived.application == command.application, archived.meta == command.meta,
          command.meta.delay == nil, command.meta.notification == nil, command.meta.variableName == nil,
          case let .steps(steps) = executionSupport, steps.count == 1 else { return nil }

    return command
  }

  var hasNativeImportedKeyboardAction: Bool {
    guard legacyFields == nil, metadata == nil, keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first, row.legacyPayload == nil, row.isEffectivelyEnabled,
          case let .steps(steps) = executionSupport, steps.count == 1 else { return false }

    switch steps[0] {
    case .navigation, .dismissNotification: return true
    case let .windowFocus(kind, _): return !kind.isStageCycle
    default: return false
    }
  }

  var importedOriginalWindowFocus: Command.WindowFocus? {
    guard commands.count == 1, let row = commands.first, row.isEffectivelyEnabled, row.legacyPayload != nil,
          let focus = row.editableWindowFocus,
          focus.kind == .moveFocusToNextWindowGlobal || focus.kind == .moveFocusToPreviousWindowGlobal,
          focus.meta.delay == nil, focus.meta.notification == nil, focus.meta.variableName == nil else { return nil }

    return focus
  }
}

private extension ConfigurationDocument.Workflow {
  func originalReplacement(layout: KeyCodeSystem.Layout.LegacyShortcutLookup, allowFixed: Bool, tap: Bool = false) -> ConfigurationFile.ImportedKeyboardRoute.Key? {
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
          let meta = payload["meta"] as? [String: Any], Set(meta.keys).isSubset(of: tap ? ["id", "name", "enabled", "delay"] : ["id", "name", "enabled"]),
          case let .keyboardSequence(original) = ConfigurationReader.parseCommandContent(kind: "keyboardCommand", payload: payload),
          original == sequence, original.meta.isEnabled,
          let kind = payload["kind"] as? [String: Any], let wrapper = kind["key"] as? [String: Any],
          let command = wrapper["command"] as? [String: Any], command["iterations"] as? Int == 1 else { return nil }

    let key: Command.KeyboardSequence.Legacy.Key
    if let legacy = sequence.legacy, legacy.iterations == 1, legacy.keys.count == 1, let only = legacy.keys.first {
      key = only
    } else if allowFixed, sequence.keys.count == 1, let saved = command["keyboardShortcuts"] as? [[String: Any]], let label = saved.first?["key"] as? String {
      key = .init(label: label)
    } else { return nil }
    guard let code = layout.keyCode(for: key.label, expectedFixedCode: key.expectedKeyCode), let outputCode = UInt16(exactly: code) else { return nil }

    let modifiers = key.modifiers.compactMap { KeyboardTriggers.Modifier(rawValue: $0.rawValue) }
    guard modifiers.count == key.modifiers.count else { return nil }

    let flags = KeyCodeSystem.legacyOutputFlags(label: key.label, code: outputCode, modifiers: modifiers.reduce(into: []) { $0.formUnion($1.flags) })
    return .init(display: (modifiers.map(\.rawValue) + [key.label]).joined(separator: " "), code: outputCode, flags: flags.rawValue)
  }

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
