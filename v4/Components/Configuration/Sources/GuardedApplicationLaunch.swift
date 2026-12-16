import ApplicationCatalog
import Carbon
import Commands
import CryptoKit
import Foundation
import KeyCodeSystem

public extension ConfigurationDocument.CommandRow {
  /// Import preview only. A matching bundle ID at a new path is not permission to retarget.
  func applicationDestinationIssue(registrations: (String) -> [GuardedApplicationLaunch.Registration]) -> String? {
    guard isEffectivelyEnabled else { return nil }

    let destination: ApplicationCatalog.Application? = switch content {
    case let .application(command): command.application
    case let .open(command): command.application
    default: nil
    }
    guard let destination, !destination.bundleIdentifier.isEmpty, destination.path.hasPrefix("/"),
          destination.path.hasSuffix(".app") else { return nil }

    let id = destination.bundleIdentifier
    let matches = registrations(id)
    guard matches.count == 1, let candidate = matches.first,
          GuardedApplicationLaunch(identifier: id, savedURL: candidate.url, registrations: {
            $0 == id ? matches : registrations($0)
          }) != nil
    else {
      return "Could not verify a unique registered app for \(id) at \(destination.path). Check the destination before activation."
    }
    guard candidate.url.path != destination.path else { return nil }

    return "Saved app: \(destination.path). Registered app with the same identifier (\(id)): \(candidate.url.path). The saved path will not change."
  }
}

extension ConfigurationDocument.Configuration {
  func modeLaunchRoute(_ id: String, mode: String, ownerID: String, owner: ConfigurationFile.ImportedKeyboardRoute,
                       layout: KeyCodeSystem.Layout.LegacyShortcutLookup) -> ConfigurationFile.ImportedKeyboardRoute?
  {
    let workflows = groups.lazy.flatMap(\.workflows)
    guard let workflow = workflows.first(where: { $0.id == id }), workflow.keyboardActivation == nil,
          workflow.keyboardModeActivation == nil, workflow.keyboardSequenceActivation == nil,
          workflow.reviewedOriginalKeyCode == nil, let trigger = workflow.trigger,
          let plan = GuardedApplicationLaunch.plan(workflow, layout: layout),
          let saved = workflows.first(where: { $0.id == ownerID }), saved.commands.count == 1,
          owner.keys.count == 1, owner.allowedBundles.isEmpty, owner.excludedBundleIdentifiers == nil else { return nil }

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
    return .init(keys: owner.keys, bundleIdentifier: nil, requiredModeID: mode,
                 modeLaunch: .init(ownerID: ownerID, action: action, output: plan.key, applications: apps,
                                   digest: Data(SHA256.hash(data: data))))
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
      self.executable = executable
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
            executable.deletingLastPathComponent().standardizedFileURL == url.appendingPathComponent("Contents/MacOS", isDirectory: true).standardizedFileURL else { return nil }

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
      self.executable = executable
    }

    /// A bundle-only scope names the wrapper, never the shared Safari host.
    public func matchesWebAppScope(_ route: ConfigurationFile.ImportedKeyboardRoute,
                                   registrations: (String) -> [Registration], running: ([String]) -> [Process]?) -> Bool
    {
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
    guard command.meta.isEnabled, command.meta.delay == nil, command.meta.notification == nil, command.meta.variableName == nil,
          command.action == .open || (command.action == .peek && background),
          command.modifiers.contains(.onlyIfNotRunning), command.modifiers.isSubset(of: [.onlyIfNotRunning, .background]),
          command.application.path.hasPrefix("/"), command.application.path.hasSuffix(".app") else { return false }

    return true
  }

  /// Press only. The caller pins approval and mode generation before dispatch.
  /// A nil snapshot means incomplete evidence, not an empty process list.
  @MainActor
  func press(_ command: Command.Application, generation: UUID, current: () -> UUID?,
             registrations: (String) -> [Registration], running: () -> [Process]?,
             deadline: ContinuousClock.Instant,
             launchAndWait: (URL, Bool, ContinuousClock.Instant) async throws -> Process?) async throws -> Bool
  {
    guard Self.supported(command), command.application.bundleIdentifier == identifier,
          URL(fileURLWithPath: command.application.path, isDirectory: true) == wrapper else { return false }

    func snapshot() -> [Process]? {
      guard !Task.isCancelled, current() == generation, ContinuousClock.now < deadline,
            Self(identifier: identifier, savedURL: wrapper, registrations: registrations) == self,
            let processes = running(), !Task.isCancelled, current() == generation, ContinuousClock.now < deadline else { return nil }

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
  public static func dispatch(_ workflow: ConfigurationDocument.Workflow, layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
                              enabled: Bool, generation: UUID, current: (Bool) -> UUID?,
                              registrations: (String) -> [Registration], running: ([String]) -> [Process]?,
                              deadline: ContinuousClock.Instant,
                              tap: (ConfigurationFile.ImportedKeyboardRoute.Key) async throws -> Bool,
                              launchAndWait: (URL, Bool, ContinuousClock.Instant) async throws -> Process?) async throws -> Outcome
  {
    func valid() -> Bool { !Task.isCancelled && current(enabled) == generation && ContinuousClock.now < deadline }
    guard valid() else { return .stopped }
    guard enabled else { return .desktop }
    guard let plan = plan(workflow, layout: layout) else { return .stopped }

    var launches: [(Self, Command.Application)] = []
    for command in plan.apps {
      guard let target = Self(identifier: command.application.bundleIdentifier, savedURL: URL(fileURLWithPath: command.application.path, isDirectory: true),
                              registrations: registrations) else { return .stopped }

      launches.append((target, command))
    }
    let identifiers = launches.map(\.0.identifier)
    guard let before = running(identifiers) else { return .stopped }

    for (target, _) in launches {
      if let existing = before.first(where: { $0.identifier == target.identifier }), !target.matches(existing, running: before) { return .stopped }
    }
    for _ in 0 ..< 2 {
      guard valid(), try await tap(plan.key) else { return .stopped }
    }
    for (target, command) in launches {
      guard try await target.press(command, generation: generation, current: { current(true) }, registrations: registrations,
                                   running: { running(identifiers) }, deadline: deadline, launchAndWait: launchAndWait) else { return .stopped }
    }
    return valid() ? .completed : .stopped
  }

  static func plan(_ workflow: ConfigurationDocument.Workflow, layout: KeyCodeSystem.Layout.LegacyShortcutLookup)
    -> (key: ConfigurationFile.ImportedKeyboardRoute.Key, apps: [Command.Application])?
  {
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
            let command = try? JSONDecoder().decode([String: Command.Application].self, from: Data(source.utf8))["applicationCommand"],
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
