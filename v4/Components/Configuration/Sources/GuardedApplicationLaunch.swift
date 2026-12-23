import ApplicationCatalog
import Carbon
import Commands
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem
import Migration

public extension ConfigurationFile {
  final class WrapperOpen: Codable, Sendable, Equatable {
    public let identifier: String
    public let wrapper: URL
    public let original: String?
    var usesBridge: Bool { original == nil }
    var isOrdinary: Bool { !GuardedApplicationLaunch.requiresWebAppIdentity(identifier) }
    private let executable: URL
    private let digest: Data

    fileprivate init(_ workflow: ConfigurationDocument.Workflow, target: GuardedApplicationLaunch) throws {
      identifier = target.identifier
      wrapper = target.wrapper
      executable = target.executable
      original = workflow.originalSwitchSpaceApplication?.application.path
      digest = try workflow.conversionDigest()
    }

    public static func == (lhs: WrapperOpen, rhs: WrapperOpen) -> Bool {
      lhs.identifier == rhs.identifier && lhs.wrapper == rhs.wrapper && lhs.original == rhs.original &&
        lhs.executable == rhs.executable && lhs.digest == rhs.digest
    }

    fileprivate func matches(_ workflow: ConfigurationDocument.Workflow) -> Bool {
      workflow.wrapperOpenIdentifier == identifier && original == workflow.originalSwitchSpaceApplication?.application
        .path &&
        (try? workflow.conversionDigest()) == digest
    }

    @MainActor public func perform(
      inventory: GuardedApplicationLaunch.Inventory,
      current: () -> Bool, sourceFocused: () -> Bool,
      focus: (GuardedApplicationLaunch.Process) async throws -> Bool?,
      open: (URL, Bool, ContinuousClock.Instant) async throws -> GuardedApplicationLaunch.Process?,
    ) async throws -> Bool {
      typealias Launch = GuardedApplicationLaunch
      let deadline = ContinuousClock.now + .seconds(7)
      func snapshot() -> [Launch.Process]? {
        guard !Task.isCancelled, current(), ContinuousClock.now < deadline,
              original.map({ !FileManager.default.fileExists(atPath: $0) }) ?? true,
              let target = Launch(identifier: identifier, savedURL: wrapper, registrations: inventory.registrations),
              target.executable == executable,
              let apps = inventory.running([identifier]), apps.isEmpty || (apps.count == 1 && target.matches(
                apps[0],
                running: apps,
              )),
              current(), !Task.isCancelled, ContinuousClock.now < deadline else { return nil }

        return apps
      }
      guard let before = snapshot(), sourceFocused() else { return false }

      if let existing = before.first {
        if let focused = try await focus(existing) { return focused && snapshot() == before }
        guard snapshot() == before, sourceFocused() else { return false }
      }
      guard let launched = try await open(wrapper, true, deadline),
            before.isEmpty || before == [launched] else { return false }

      return snapshot() == [launched]
    }
  }

  func stagingWrapperOpen(
    at address: ConfigurationWriter.WorkflowAddress,
    destination: URL,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    registrations: (String) -> [GuardedApplicationLaunch.Registration],
  ) throws -> Self {
    let workflow = try workflow(at: address)
    guard !workflow.hasExplicitActivation, let id = workflow.wrapperOpenIdentifier,
          let target = GuardedApplicationLaunch(identifier: id, savedURL: destination, registrations: registrations)
    else { throw ConfigurationWriter.SaveError.invalidOpenApplication }

    let review = try WrapperOpen(workflow, target: target)
    return try stagingDestination(
      at: address,
      layout: layout,
      seed: .init(keys: [], bundleIdentifier: nil, wrapperOpen: review),
    )
  }

  final class RelocatedOpen: Codable, Sendable, Equatable {
    public let original: String
    public let command: Command.Application
    fileprivate let digest: Data

    fileprivate init(_ workflow: ConfigurationDocument.Workflow, command: Command.Application, url: URL) throws {
      let app = command.application
      original = app.path
      var updated = command
      updated.application = .init(
        bundleIdentifier: app.bundleIdentifier,
        bundleName: app.bundleName,
        displayName: app.displayName,
        path: url.path,
      )
      self.command = updated
      digest = try workflow.conversionDigest()
    }

    public static func == (lhs: RelocatedOpen, rhs: RelocatedOpen) -> Bool {
      lhs.original == rhs.original && lhs.command == rhs.command && lhs.digest == rhs.digest
    }

    public func isCurrent(
      registrations: (String) -> [GuardedApplicationLaunch.Registration],
      running: ([String]) -> [GuardedApplicationLaunch.Process]?,
    ) -> Bool {
      let app = command.application
      let matches = registrations(app.bundleIdentifier)
      guard !FileManager.default.fileExists(atPath: original), let url = matches.first?.url, url.path == app.path,
            let target = GuardedApplicationLaunch(
              identifier: app.bundleIdentifier,
              savedURL: url,
              registrations: { _ in matches },
            ),
            let snapshot = running([app.bundleIdentifier]) else { return false }

      return snapshot.isEmpty || (snapshot.count == 1 && target.matches(snapshot[0], running: snapshot))
    }
  }

  func stagingRelocatedOpen(
    at address: ConfigurationWriter.WorkflowAddress,
    destination: URL,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    registrations: (String) -> [GuardedApplicationLaunch.Registration],
  ) throws -> Self {
    let workflow = try workflow(at: address)
    guard !workflow.hasExplicitActivation, let command = workflow.missingOrdinaryOpen,
          destination.isFileURL,
          GuardedApplicationLaunch(
            identifier: command.application.bundleIdentifier,
            savedURL: destination,
            registrations: registrations,
          ) != nil
    else {
      throw ConfigurationWriter.SaveError.invalidOpenApplication
    }

    let relocation = try RelocatedOpen(workflow, command: command, url: destination)
    return try stagingDestination(
      at: address,
      layout: layout,
      seed: .init(keys: [], bundleIdentifier: nil, relocatedOpen: relocation),
    )
  }

  private func stagingDestination(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    seed: ImportedKeyboardRoute,
  ) throws -> Self {
    let id = address.workflowID
    var baseline = self
    baseline.requiresActivationReview = false
    var reservations = [KeyboardTriggers.Rule]()
    var expected = baseline.approvedImportedKeyboardRoutes(layout: layout) { reservations.append($0) }
    var copy = baseline
    // Supply only the reviewed destination. The compiler must independently resolve the saved winner.
    try copy.editWorkflow(at: address) { $0.importedKeyboardRoute = seed }
    guard let route = copy.legacyKeyboardRoutes(layout: layout, requireMarker: false)[id],
          route.relocatedOpen == seed.relocatedOpen, route.wrapperOpen == seed.wrapperOpen,
          seed.wrapperOpen == nil ? route.allowedBundles.count == 1 && route.keys.count == 1 :
          route.allowedBundles.isEmpty && (2 ... 3).contains(route.keys.count) && route
          .claimsSharedPrefix == true && route.dispatchesRepeat != true,
          expected.updateValue(route, forKey: id) == nil
    else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    var shells = baseline.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true)
    if route.isApplicationBridgeLeaf {
      guard reservations.contains(where: {
        $0.signature == route.keys[0].signature && $0.isAvailable && !$0.requiresOwnedPrefix &&
          $0.allowedBundleIdentifiers.isEmpty && $0.disallowedBundleIdentifiers
          .isSubset(of: Set(route.excludedBundleIdentifiers ?? [])) &&
          !$0.continuation.isEmpty && !$0.retainWhileModifierHeld && $0.holdDuration == nil
      }) else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

      // The reviewed native leaf replaces only its own automatic script proposal.
      shells.removeValue(forKey: id)
    }
    try copy.editWorkflow(at: address) { $0.importedKeyboardRoute = route }
    guard copy.approvedImportedKeyboardRoutes(layout: layout) == expected,
          copy.legacyKeyboardRoutes(layout: layout, requireMarker: false, shellOnly: true) == shells
    else { throw ConfigurationWriter.SaveError.keyboardShortcutConflict }

    copy.requiresActivationReview = true
    return copy
  }
}

extension ConfigurationDocument.Workflow {
  public var wrapperOpenIdentifier: String? {
    guard isEnabled, reviewedLayoutConversion == nil, reviewedQuoteLayerTap == nil else { return nil }

    // Recognize only the enabled bridge; the review digest still pins every disabled sibling.
    var enabled = self
    enabled.commands.removeAll { $0.isEnabled == false }
    if let id = enabled.wrapperBridgeIdentifier { return id }
    guard commands.count == 1, let row = commands.first, let command = originalSwitchSpaceApplication,
          command.meta.id == row.id,
          command.application.bundleIdentifier.hasPrefix("com.apple.Safari.WebApp."),
          command.application.path.hasPrefix("/"), command.application.path.hasSuffix(".app"),
          !FileManager.default.fileExists(atPath: command.application.path) else { return nil }

    return command.application.bundleIdentifier
  }

  var validWrapperOpen: ConfigurationFile.WrapperOpen? {
    guard let review = importedKeyboardRoute?.wrapperOpen, review.matches(self) else { return nil }

    return review
  }

  public var missingOrdinaryOpen: Command.Application? {
    guard isEnabled, reviewedLayoutConversion == nil, reviewedQuoteLayerTap == nil, legacyFields == nil,
          metadata == nil,
          keyboardShortcuts == nil,
          execution == nil || execution == "serial" || execution == "concurrent",
          commands.count == 1, let row = commands.first, row.isEffectivelyEnabled,
          let command = row.editableOpenAppCommand,
          command.meta.id == row.id, command.modifiers.isEmpty, command.meta.delay == nil,
          command.meta.notification == nil, command.meta.variableName == nil,
          row.matchesSavedApplication(command),
          ConfigurationFile.isKeyboardPeekTarget(command.application.bundleIdentifier),
          command.application.bundleIdentifier != "com.zenangst.Keyboard-Cowboy",
          !Self.isSavedWebApp(command.application.bundleIdentifier), command.application.path.hasPrefix("/"),
          command.application.path.hasSuffix(".app"),
          !FileManager.default.fileExists(atPath: command.application.path) else { return nil }

    return command
  }

  var validRelocation: ConfigurationFile.RelocatedOpen? {
    guard let saved = importedKeyboardRoute?.relocatedOpen, let command = missingOrdinaryOpen else { return nil }

    let url = URL(filePath: saved.command.application.path)
    guard url.pathExtension == "app", let bundle = Bundle(url: url),
          bundle.bundleIdentifier == command.application.bundleIdentifier,
          GuardedApplicationLaunch.Registration(url: url).bundleExecutable != nil,
          (try? ConfigurationFile.RelocatedOpen(self, command: command, url: url)) == saved else { return nil }

    return saved
  }
}

public extension ConfigurationDocument.CommandRow {
  func importedApplicationIsAvailable(
    registrations: (String) -> [GuardedApplicationLaunch.Registration],
  ) -> Bool {
    guard isEffectivelyEnabled else { return true }

    return destinationIssue(resolveAliases: true, registrations: registrations) == nil
  }

  /// A matching bundle ID at a new path is not permission to retarget.
  func applicationDestinationIssue(
    includeDisabled: Bool = false, registrations: (String) -> [GuardedApplicationLaunch.Registration],
  ) -> String? {
    guard includeDisabled || isEffectivelyEnabled else { return nil }

    return destinationIssue(resolveAliases: false, registrations: registrations)
  }

  private func destinationIssue(
    resolveAliases: Bool, registrations: (String) -> [GuardedApplicationLaunch.Registration],
  ) -> String? {
    let destination: ApplicationCatalog.Application? = switch content {
    case let .application(command): command.application
    case let .open(command): command.application
    default: nil
    }
    guard let destination else { return nil }
    guard !destination.bundleIdentifier.isEmpty, destination.path.hasPrefix("/"),
          destination.path.hasSuffix(".app")
    else { return "The saved application destination is incomplete. Review it before activation." }

    let id = destination.bundleIdentifier
    let matches = registrations(id)
    if matches.isEmpty {
      return """
      This workflow will be imported but cannot run until you reinstall \(id) at \(destination.path) or \
      choose another application for this command.
      """
    }
    guard matches.count == 1, let candidate = matches.first,
          GuardedApplicationLaunch(identifier: id, savedURL: candidate.url, registrations: {
            $0 == id ? matches : registrations($0)
          }) != nil
    else {
      return """
      Could not verify a unique registered app for \(id) at \(destination.path). Check the destination before \
      activation.
      """
    }
    guard candidate.url.path != destination.path else { return nil }

    // A system app's saved symlink can resolve to its registered bundle on a different volume.
    if resolveAliases, candidate.url.resolvingSymlinksInPath().path ==
      URL(filePath: destination.path).resolvingSymlinksInPath().path { return nil }

    return """
    Saved app: \(destination.path). Registered app with the same identifier (\(id)): \(candidate.url.path). The \
    saved path will not change.
    """
  }
}

extension ConfigurationDocument.Configuration {
  func modeLaunchRoute(
    _ id: String,
    mode: String,
    ownerID: String,
    owner: ConfigurationFile.ImportedKeyboardRoute,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) -> ConfigurationFile.ImportedKeyboardRoute? {
    let workflows = groups.lazy.flatMap(\.workflows)
    guard let workflow = workflows.first(where: { $0.id == id }), workflow.keyboardActivation == nil,
          workflow.keyboardModeActivation == nil, workflow.keyboardSequenceActivation == nil,
          workflow.reviewedOriginalKeyCode == nil, workflow.hasTrigger,
          let plan = GuardedApplicationLaunch.plan(workflow, layout: layout),
          let saved = workflows.first(where: { $0.id == ownerID }), saved.commands.count == 1,
          owner.keys.count == 1, owner.allowedBundles.isEmpty,
          owner.excludedBundleIdentifiers == nil else { return nil }

    let action: ConfigurationDocument.CommandRow.NavigationAction
    if let fallback = owner.desktopFallback {
      action = fallback.action
    } else {
      guard case let .navigation(navigation, _) = saved.commands[0].content else { return nil }

      action = navigation
    }
    switch action {
    case .desktop, .moveWindowToDesktop: break
    default: return nil
    }
    let rows = workflow.commands.filter(\.isEffectivelyEnabled)
    let sources = rows.compactMap(\.keyboardReviewSource)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    // Compare new proposals by binding, but never rewrite a review tied to the exact archived bytes.
    let archived = workflow.trigger?.source
    let binding = workflow.keyboardBinding ?? archived.flatMap { try? V3KeyboardBinding.convert(Data($0.utf8)) }
    let data: Data?
    if let archived, let previous = try? encoder.encode([archived] + sources),
       binding == nil || workflow.importedKeyboardRoute?.modeLaunch?.digest == Data(SHA256.hash(data: previous)) {
      data = previous
    } else if let binding, let bytes = try? encoder.encode(binding), let key = String(data: bytes, encoding: .utf8) {
      data = try? encoder.encode([key] + sources)
    } else {
      return nil
    }
    guard let data, sources.count == rows.count else { return nil }

    let apps = plan.apps.map { $0.application.path + ($0.modifiers.contains(.background) ? " (background)" : "") }
    return .init(
      keys: owner.keys,
      bundleIdentifier: nil,
      requiredModeID: mode,
      modeLaunch: .init(
        ownerID: ownerID,
        action: action,
        output: plan.key,
        applications: apps,
        digest: Data(SHA256.hash(data: data)),
      ),
    )
  }
}
