import ApplicationCatalog
import Carbon
import Commands
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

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
      registrations: (String) -> [GuardedApplicationLaunch.Registration],
      running: ([String]) -> [GuardedApplicationLaunch.Process]?,
      current: () -> Bool, sourceFocused: () -> Bool,
      focus: (GuardedApplicationLaunch.Process) async throws -> Bool?,
      open: (URL, Bool, ContinuousClock.Instant) async throws -> GuardedApplicationLaunch.Process?,
    ) async throws -> Bool {
      typealias Launch = GuardedApplicationLaunch
      let deadline = ContinuousClock.now + .seconds(7)
      func snapshot() -> [Launch.Process]? {
        guard !Task.isCancelled, current(), ContinuousClock.now < deadline,
              original.map({ !FileManager.default.fileExists(atPath: $0) }) ?? true,
              let target = Launch(identifier: identifier, savedURL: wrapper, registrations: registrations),
              target.executable == executable,
              let apps = running([identifier]), apps.isEmpty || (apps.count == 1 && target.matches(
                apps[0],
                running: apps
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
    registrations: (String) -> [GuardedApplicationLaunch.Registration]
  ) throws -> Self {
    let workflow = try workflow(at: address)
    guard !workflow.hasExplicitActivation, let id = workflow.wrapperOpenIdentifier,
          let target = GuardedApplicationLaunch(identifier: id, savedURL: destination, registrations: registrations)
    else { throw ConfigurationWriter.SaveError.invalidOpenApplication }

    let review = try WrapperOpen(workflow, target: target)
    return try stagingDestination(
      at: address,
      layout: layout,
      seed: .init(keys: [], bundleIdentifier: nil, wrapperOpen: review)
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
        path: url.path
      )
      self.command = updated
      digest = try workflow.conversionDigest()
    }

    public static func == (lhs: RelocatedOpen, rhs: RelocatedOpen) -> Bool {
      lhs.original == rhs.original && lhs.command == rhs.command && lhs.digest == rhs.digest
    }

    public func isCurrent(
      registrations: (String) -> [GuardedApplicationLaunch.Registration],
      running: ([String]) -> [GuardedApplicationLaunch.Process]?
    ) -> Bool {
      let app = command.application
      let matches = registrations(app.bundleIdentifier)
      guard !FileManager.default.fileExists(atPath: original), let url = matches.first?.url, url.path == app.path,
            let target = GuardedApplicationLaunch(
              identifier: app.bundleIdentifier,
              savedURL: url,
              registrations: { _ in matches }
            ),
            let snapshot = running([app.bundleIdentifier]) else { return false }

      return snapshot.isEmpty || (snapshot.count == 1 && target.matches(snapshot[0], running: snapshot))
    }
  }

  func stagingRelocatedOpen(
    at address: ConfigurationWriter.WorkflowAddress,
    destination: URL,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    registrations: (String) -> [GuardedApplicationLaunch.Registration]
  ) throws -> Self {
    let workflow = try workflow(at: address)
    guard !workflow.hasExplicitActivation, let command = workflow.missingOrdinaryOpen,
          destination.isFileURL,
          GuardedApplicationLaunch(
            identifier: command.application.bundleIdentifier,
            savedURL: destination,
            registrations: registrations
          ) != nil
    else {
      throw ConfigurationWriter.SaveError.invalidOpenApplication }

    let relocation = try RelocatedOpen(workflow, command: command, url: destination)
    return try stagingDestination(
      at: address,
      layout: layout,
      seed: .init(keys: [], bundleIdentifier: nil, relocatedOpen: relocation)
    )
  }

  private func stagingDestination(
    at address: ConfigurationWriter.WorkflowAddress,
    layout: KeyCodeSystem.Layout.ShortcutLookup,
    seed: ImportedKeyboardRoute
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
          let payload = row.legacyPayload,
          ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(payload.source.utf8)),
          row.canRoundTripLegacyPayload(
            "applicationCommand",
            as: Command.Application.self,
            accepting: { $0 == command }
          ),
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
  /// Import preview only. A matching bundle ID at a new path is not permission to retarget.
  func applicationDestinationIssue(
    includeDisabled: Bool = false, registrations: (String) -> [GuardedApplicationLaunch.Registration],
  ) -> String? {
    guard includeDisabled || isEffectivelyEnabled else { return nil }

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
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup
  ) -> ConfigurationFile.ImportedKeyboardRoute? {
    let workflows = groups.lazy.flatMap(\.workflows)
    guard let workflow = workflows.first(where: { $0.id == id }), workflow.keyboardActivation == nil,
          workflow.keyboardModeActivation == nil, workflow.keyboardSequenceActivation == nil,
          workflow.reviewedOriginalKeyCode == nil, let trigger = workflow.trigger,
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
    let archives = workflow.commands.filter(\.isEffectivelyEnabled).compactMap { $0.legacyPayload?.source }
    guard let data = try? JSONEncoder().encode([trigger.source] + archives) else { return nil }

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
        digest: Data(SHA256.hash(data: data))
      )
    )
  }
}

/// Registration identifies a wrapper, not a running instance or permission to launch it.
public struct GuardedApplicationLaunch: Equatable {
  private static let safariHost = "com.apple.Safari.WebApp"

  public static func requiresWebAppIdentity(_ identifier: String) -> Bool {
    identifier == safariHost || identifier.hasPrefix(safariHost + ".")
  }

  public struct Registration {
    let url: URL
    let info: [String: Any]
    /// Only populated for a verified executable file.
    let executable: URL?

    public init(url: URL, info: [String: Any], executable: URL?) {
      self.url = url
      self.info = info
      // Bundle can return a base-relative executable while NSRunningApplication returns an absolute URL.
      self.executable = executable?.absoluteURL
    }

    public init(url: URL) {
      let bundle = Bundle(url: url)
      self.init(url: url, info: bundle?.infoDictionary ?? [:], executable: bundle?.executableURL.flatMap {
        guard FileManager.default.isExecutableFile(atPath: $0.path),
              (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }

        return $0
      })
    }

    var bundleExecutable: URL? {
      guard let executable, executable.isFileURL,
            executable.deletingLastPathComponent().standardizedFileURL == url.appendingPathComponent(
              "Contents/MacOS",
              isDirectory: true
            ).standardizedFileURL else { return nil }

      return executable
    }
  }

  public struct Process: Equatable, Sendable {
    public let pid: Int32
    public let launched: Date
    let identifier: String
    let wrapper: URL
    let executable: URL

    public init(pid: Int32, launched: Date, identifier: String, wrapper: URL, executable: URL) {
      self.pid = pid
      self.launched = launched
      self.identifier = identifier
      self.wrapper = wrapper
      self.executable = executable.absoluteURL
    }

    /// A bundle-only scope names the wrapper, never the shared Safari host.
    public func matchesWebAppScope(
      _ route: ConfigurationFile.ImportedKeyboardRoute,
      registrations: (String) -> [Registration],
      running: ([String]) -> [Process]?
    ) -> Bool {
      guard !route.allowedBundles.isEmpty, route.matchesScope(identifier),
            let target = GuardedApplicationLaunch(identifier: identifier, savedURL: nil, registrations: registrations),
            let snapshot = running([identifier]) else { return false }

      return target.matches(self, running: snapshot)
    }
  }

  let identifier: String
  let wrapper: URL
  let executable: URL

  init?(identifier: String, savedURL: URL?, registrations: (String) -> [Registration]) {
    let host = Self.safariHost
    guard !identifier.isEmpty, identifier != host else { return nil }

    let apps = registrations(identifier)
    guard apps.count == 1, let app = apps.first, app.url.isFileURL, app.url.pathExtension == "app",
          savedURL == nil || app.url == savedURL,
          app.info["CFBundleIdentifier"] as? String == identifier else { return nil }

    self.identifier = identifier
    wrapper = app.url
    if !Self.requiresWebAppIdentity(identifier) {
      guard savedURL != nil, app.info["LSTemplateApplication"] == nil,
            let executable = app.bundleExecutable else { return nil }

      self.executable = executable
      return
    }
    guard app.executable == nil,
          let marker = app.info["LSTemplateApplication"] as? NSNumber,
          CFGetTypeID(marker) == CFBooleanGetTypeID(), marker.boolValue,
          let parameters = app.info["LSTemplateApplicationParameters"] as? [String: Any],
          parameters["CFBundleIdentifier"] as? String == host,
          let uuid = parameters["TemplateAppUUID"] as? String, UUID(uuidString: uuid) != nil,
          identifier == "\(host).\(uuid)" else { return nil }

    let hosts = registrations(host)
    guard hosts.count == 1, let template = hosts.first, template.url.isFileURL,
          template.info["CFBundleIdentifier"] as? String == host,
          let executable = template.bundleExecutable else { return nil }

    self.executable = executable
  }

  func matches(_ result: Process, running: [Process]) -> Bool {
    result.pid > 0 && result.identifier == identifier && result.wrapper == wrapper && result.executable == executable &&
      running.filter { $0.identifier == identifier || $0.pid == result.pid } == [result]
  }

  private static func supported(_ command: Command.Application) -> Bool {
    let background = command.modifiers.contains(.background)
    guard command.meta.isEnabled, command.meta.delay == nil, command.meta.notification == nil,
          command.meta.variableName == nil,
          command.action == .open || (command.action == .peek && background),
          command.modifiers.contains(.onlyIfNotRunning), command.modifiers.isSubset(of: [
            .onlyIfNotRunning,
            .background
          ]),
          command.application.path.hasPrefix("/"), command.application.path.hasSuffix(".app") else { return false }

    return true
  }

  /// Press only. The caller pins approval and mode generation before dispatch.
  /// A nil snapshot means incomplete evidence, not an empty process list.
  @MainActor
  func press(
    _ command: Command.Application,
    generation: UUID,
    current: () -> UUID?,
    registrations: (String) -> [Registration],
    running: () -> [Process]?,
    deadline: ContinuousClock.Instant,
    launchAndWait: (URL, Bool, ContinuousClock.Instant) async throws -> Process?
  ) async throws -> Bool {
    guard Self.supported(command), command.application.bundleIdentifier == identifier,
          URL(fileURLWithPath: command.application.path, isDirectory: true) == wrapper else { return false }

    func snapshot() -> [Process]? {
      guard !Task.isCancelled, current() == generation, ContinuousClock.now < deadline,
            Self(identifier: identifier, savedURL: wrapper, registrations: registrations) == self,
            let processes = running(), !Task.isCancelled, current() == generation,
            ContinuousClock.now < deadline else { return nil }

      return processes
    }
    guard let before = snapshot() else { return false }

    if let existing = before.first(where: { $0.identifier == identifier }) {
      return matches(existing, running: before)
    }
    guard let result = try await launchAndWait(wrapper, !command.modifiers.contains(.background), deadline),
          let after = snapshot() else { return false }

    return matches(result, running: after)
  }

  public enum Outcome: Sendable { case desktop, completed, stopped }

  /// Never fall back to Desktop after claiming a mode press.
  @MainActor
  public static func dispatch(
    _ workflow: ConfigurationDocument.Workflow,
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    enabled: Bool,
    generation: UUID,
    current: (Bool) -> UUID?,
    registrations: (String) -> [Registration],
    running: ([String]) -> [Process]?,
    deadline: ContinuousClock.Instant,
    tap: (ConfigurationFile.ImportedKeyboardRoute.Key) async throws -> Bool,
    launchAndWait: (URL, Bool, ContinuousClock.Instant) async throws
      -> Process?
  ) async throws -> Outcome {
    func valid() -> Bool { !Task.isCancelled && current(enabled) == generation && ContinuousClock.now < deadline }
    guard valid() else { return .stopped }
    guard enabled else { return .desktop }
    guard let plan = plan(workflow, layout: layout) else { return .stopped }

    var launches: [(Self, Command.Application)] = []
    for command in plan.apps {
      guard let target = Self(
        identifier: command.application.bundleIdentifier,
        savedURL: URL(fileURLWithPath: command.application.path, isDirectory: true),
        registrations: registrations
      ) else { return .stopped }

      launches.append((target, command))
    }
    let identifiers = launches.map(\.0.identifier)
    guard let before = running(identifiers) else { return .stopped }

    for (target, _) in launches {
      if let existing = before.first(where: { $0.identifier == target.identifier }), !target.matches(
        existing,
        running: before
      ) { return .stopped }
    }
    for _ in 0 ..< 2 {
      guard valid(), try await tap(plan.key) else { return .stopped }
    }
    for (target, command) in launches {
      guard try await target
        .press(
          command,
          generation: generation,
          current: { current(true) },
          registrations: registrations,
          running: { running(identifiers) },
          deadline: deadline,
          launchAndWait: launchAndWait
        )
      else { return .stopped }
    }
    return valid() ? .completed : .stopped
  }

  static func plan(_ workflow: ConfigurationDocument.Workflow, layout: KeyCodeSystem.Layout.LegacyShortcutLookup)
    -> (key: ConfigurationFile.ImportedKeyboardRoute.Key, apps: [Command.Application])? {
    let rows = workflow.commands.filter(\.isEffectivelyEnabled)
    guard workflow.isEnabled, workflow.execution == "serial", [3, 5].contains(rows.count),
          Set(rows.map(\.id)).count == rows.count, !rows.contains(where: \.id.isEmpty) else { return nil }

    var part = workflow
    var keys: [ConfigurationFile.ImportedKeyboardRoute.Key] = []
    for row in rows.prefix(2) {
      part.commands = [row]
      guard case let .keyboardSequence(sequence) = row.content, sequence.meta.id == row.id,
            let key = part.originalReplacement(layout: layout, allowFixed: false),
            key.flags & CGEventFlags.maskCommand.rawValue != 0,
            ![kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(key.code)) else { return nil }

      keys.append(key)
    }
    guard keys[0] == keys[1] else { return nil }

    var apps: [Command.Application] = []
    for row in rows.dropFirst(2) {
      guard row.kind == "applicationCommand", let source = row.legacyPayload?.source,
            row.canRoundTripLegacyPayload("applicationCommand", as: Command.Application.self),
            let command = try? JSONDecoder()
              .decode([String: Command.Application].self, from: Data(source.utf8))["applicationCommand"],
            command.meta.id == row.id, ConfigurationFile.isKeyboardPeekTarget(command.application.bundleIdentifier),
            supported(command) else { return nil }

      switch row.content {
      case let .application(saved) where saved == command: break
      case .unsupported where command.action == .peek && rows.count == 3: break
      default: return nil
      }
      apps.append(command)
    }
    return (keys[0], apps)
  }
}
