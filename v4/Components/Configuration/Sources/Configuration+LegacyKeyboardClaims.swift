import Carbon
import Commands
import CoreGraphics
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

public extension ConfigurationDocument.Configuration {
  /// Preview only: a later exact claim need not be runnable or own the prefix.
  func reviewLegacyKeyboardClaims(
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup?,
    registrations: (String) -> [GuardedApplicationLaunch.Registration],
    report: (ConfigurationDocument.Group, ConfigurationDocument.Workflow?, String) -> Void,
  ) {
    let compiler = layout.map { KeyboardTriggers.Compiler(lookup: $0.triggerKeyCode) }
    var review = KeyboardClaimReview()
    for group in groups.reversed() where group.isEnabled {
      let workflows = review.triggers(in: group)
      guard !workflows.isEmpty else { continue }

      if let warning = review.registrationWarning(group.originalKeyboardScope, registrations: registrations) {
        report(group, nil, warning)
      }
      guard let compiler else { continue }

      review.record(workflows, in: group, compiler: compiler, report: report)
    }
    review.reportToggles(report)
  }
}

private struct KeyboardClaimReview {
  typealias Group = ConfigurationDocument.Group
  typealias Workflow = ConfigurationDocument.Workflow
  typealias Report = (Group, Workflow?, String) -> Void
  struct Claim: Hashable {
    let path: [KeyboardTriggers.Signature]
    let bundle: String?
    let mode: String?
  }

  struct Trigger: Decodable {
    struct Keyboard: Decodable { let shortcuts: [KeyboardTriggers.SavedShortcut] }
    let keyboardShortcuts: Keyboard
  }

  struct Toggle {
    let claim: Claim
    let group: Group
    let workflow: Workflow
    let description: String
  }

  var later: [Claim: String] = [:]
  var occupied = Set<Claim>()
  var toggles: [Toggle] = []

  func triggers(in group: Group) -> [(Workflow, Trigger)] {
    group.workflows.compactMap { workflow in
      guard workflow.isEnabled, let source = workflow.trigger?.source else { return nil }

      let data = Data(source.utf8)
      guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
            let trigger = try? JSONDecoder().decode(Trigger.self, from: data) else { return nil }

      return (workflow, trigger)
    }
  }

  func registrationWarning(
    _ scope: Group.KeyboardScope, registrations: (String) -> [GuardedApplicationLaunch.Registration],
  ) -> String? {
    let missing = scope.claims.compactMap(\.self).filter { id in
      let apps = registrations(id)
      guard apps.count == 1, let app = apps.first else { return true }

      return GuardedApplicationLaunch(
        identifier: id,
        savedURL: app.url,
        registrations: { $0 == id ? apps : registrations($0) },
      ) == nil
    }
    guard !missing.isEmpty else { return nil }

    return """
    Could not verify a unique local registration for \(missing.count) of \(scope.claims.count) keyboard scope \
    apps: \(missing.joined(separator: ", ")). The saved scope is unchanged.
    """
  }

  mutating func record(
    _ workflows: [(Workflow, Trigger)], in group: Group, compiler: KeyboardTriggers.Compiler, report: Report,
  ) {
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
            """,
          )
        }
        continue
      }
      guard supported, !path.isEmpty else { continue }

      let claims = modes.flatMap { mode in scope.claims.map { Claim(path: path, bundle: $0, mode: mode?.id) } }
      let peers = claims.compactMap { later[$0] }
      if scope.supported, peers.count == claims.count {
        report(
          group,
          workflow,
          """
          Later workflows also claim this shortcut across its entire app scope: \
          \(Set(peers).sorted().joined(separator: ", ")). Review before activation.
          """,
        )
      }
      for claim in claims where later[claim] == nil {
        later[claim] = "\(group.name) › \(workflow.name)"
      }
      // v3 writes the ordinary exact claim after the first workspace's toggles, even for disabled commands.
      occupied.formUnion(claims)
      recordToggles(for: workflow, in: group, path: path, shortcuts: shortcuts, modes: modes)
    }
  }

  mutating func recordToggles(
    for workflow: Workflow, in group: Group, path: [KeyboardTriggers.Signature],
    shortcuts: [KeyboardTriggers.SavedShortcut], modes: [LegacyUserModeDefinition?],
  ) {
    let modifiers = workflow.workspaceToggleModifiers
    guard let last = path.last, !modifiers.isEmpty else { return }

    let scope = group.originalKeyboardScope
    for modifier in modifiers {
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
          let description = "\(keys) in \(bundle ?? "all apps"), \(layer)"
          toggles.append(.init(claim: claim, group: group, workflow: workflow, description: description))
        }
      }
    }
  }

  func reportToggles(_ report: Report) {
    for toggle in toggles {
      let claim = toggle.claim
      let peers = later.compactMap { key, name in
        key.path == claim.path && (key.bundle == nil || claim.bundle == nil || key.bundle == claim.bundle)
          && (key.mode == nil || claim.mode == nil || key.mode == claim.mode) ? name : nil
      }
      let overlap = peers.isEmpty ? "" : " Also claimed by \(Set(peers).sorted().joined(separator: ", "))."
      report(
        toggle.group,
        toggle.workflow,
        "V3 workspace shortcut: \(toggle.description).\(overlap) Workspace actions are not activated.",
      )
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
  struct KeyboardScope {
    let supported: Bool
    var bundle: String? { claims.first ?? nil }
    var claims: [String?] = [nil]
    var excluded: [String]?
  }

  var originalKeyboardScope: KeyboardScope {
    guard legacyFields == nil else { return .init(supported: false) }
    guard let rule else { return .init(supported: userModes == nil) }

    let data = Data(rule.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { return .init(supported: false) }

    let keys = Set(fields.keys).subtracting(["id"])
    let disallowed = keys == ["disallowedBundleIdentifiers"]
    let allowed = keys == ["allowedBundleIdentifiers"] || keys == ["bundleIdentifiers"]
    guard allowed || disallowed, let key = keys.first, let ids = fields[key] as? [String],
          !ids.isEmpty, ids.allSatisfy(ConfigurationFile.isExactBundleID) else { return .init(supported: false) }

    let bundles = Set(ids).sorted()
    if disallowed { return .init(supported: false, excluded: bundles) }
    return .init(supported: userModes == nil, claims: bundles)
  }
}

extension ConfigurationDocument.CommandRow {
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
