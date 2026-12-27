import ApplicationCatalog
import Carbon
import Commands
import CryptoKit
import Foundation
import KeyboardTriggers
import KeyCodeSystem

extension ConfigurationDocument.Workflow {
  func guardedPeek(at index: Int, layout: KeyCodeSystem.Layout.ShortcutLookup) -> ConfigurationDocument.CommandRow? {
    let row = commands[index]
    guard case .unsupported = row.content, row.kind == "applicationCommand",
          !hasExplicitActivation, row.migrationReview == nil, row.inlineShellRevision == nil,
          row.keyboardScriptDigest == nil, Set(commands.map(\.id)).count == commands.count,
          let plan = GuardedApplicationLaunch.plan(self, layout: layout),
          plan.apps.count == 1, let command = plan.apps.first, command.action == .peek,
          command.meta.id == row.id else { return nil }

    return .init(id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .application(command))
  }
}

/// Registration identifies a wrapper, not a running instance or permission to launch it.
public struct GuardedApplicationLaunch: Equatable, Sendable {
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
              isDirectory: true,
            )
            .standardizedFileURL else { return nil }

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
      running: ([String]) -> [Process]?,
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
          Self.verifiedSafariWebAppUUID(identifier: identifier, info: app.info) != nil else { return nil }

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
            .background,
          ]),
          command.application.path.hasPrefix("/"), command.application.path.hasSuffix(".app") else { return false }

    return true
  }

  /// Press only. The caller pins approval and mode generation before dispatch.
  /// A nil snapshot means incomplete evidence, not an empty process list.
  @MainActor
  func press(
    _ command: Command.Application,
    mode: ModePress,
    inventory: Inventory,
    identifiers: [String],
    launchAndWait: (URL, Bool, ContinuousClock.Instant) async throws -> Process?,
  ) async throws -> Bool {
    guard Self.supported(command), command.application.bundleIdentifier == identifier,
          URL(fileURLWithPath: command.application.path, isDirectory: true) == wrapper else { return false }

    func snapshot() -> [Process]? {
      guard mode.valid,
            Self(identifier: identifier, savedURL: wrapper, registrations: inventory.registrations) == self,
            let processes = inventory.running(identifiers), mode.valid else { return nil }

      return processes
    }
    guard let before = snapshot() else { return false }

    if let existing = before.first(where: { $0.identifier == identifier }) {
      return matches(existing, running: before)
    }
    guard let result = try await launchAndWait(wrapper, !command.modifiers.contains(.background), mode.deadline),
          let after = snapshot() else { return false }

    return matches(result, running: after)
  }

  public struct ModePress {
    let enabled: Bool
    let generation: UUID
    let current: (Bool) -> UUID?
    let deadline: ContinuousClock.Instant
    public init(
      enabled: Bool, generation: UUID, current: @escaping (Bool) -> UUID?, deadline: ContinuousClock.Instant,
    ) {
      self.enabled = enabled
      self.generation = generation
      self.current = current
      self.deadline = deadline
    }

    var valid: Bool { !Task.isCancelled && current(enabled) == generation && ContinuousClock.now < deadline }
  }

  public enum Outcome: Sendable { case desktop, completed, stopped }

  /// Never fall back to Desktop after claiming a mode press.
  @MainActor
  public static func dispatch(
    _ input: (workflow: ConfigurationDocument.Workflow, layout: KeyCodeSystem.Layout.LegacyShortcutLookup),
    press: ModePress,
    inventory: Inventory,
    tap: (ConfigurationFile.ImportedKeyboardRoute.Key) async throws -> Bool,
    launchAndWait: (URL, Bool, ContinuousClock.Instant) async throws
      -> Process?,
  ) async throws -> Outcome {
    guard press.valid else { return .stopped }
    guard press.enabled else { return .desktop }
    guard let plan = plan(input.workflow, layout: input.layout),
          let launches = targets(plan.apps, inventory: inventory) else { return .stopped }

    let identifiers = launches.map(\.0.identifier)
    guard let before = inventory.running(identifiers) else { return .stopped }

    for (target, _) in launches {
      if let existing = before.first(where: { $0.identifier == target.identifier }), !target.matches(
        existing,
        running: before,
      ) { return .stopped }
    }
    for _ in 0 ..< 2 {
      guard press.valid, try await tap(plan.key) else { return .stopped }
    }
    for (target, command) in launches {
      guard try await target
        .press(
          command,
          mode: press, inventory: inventory, identifiers: identifiers,
          launchAndWait: launchAndWait,
        )
      else { return .stopped }
    }
    return press.valid ? .completed : .stopped
  }

  private static func targets(_ apps: [Command.Application], inventory: Inventory) -> [(Self, Command.Application)]? {
    var launches: [(Self, Command.Application)] = []
    for command in apps {
      guard let target = Self(
        identifier: command.application.bundleIdentifier,
        savedURL: URL(fileURLWithPath: command.application.path, isDirectory: true),
        registrations: inventory.registrations,
      ) else { return nil }

      launches.append((target, command))
    }
    return launches
  }

  static func plan(
    _ workflow: ConfigurationDocument.Workflow, layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
  ) -> (key: ConfigurationFile.ImportedKeyboardRoute.Key, apps: [Command.Application])? {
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
      guard row.kind == "applicationCommand", let command = launchCommand(row, allowsOpaquePeek: rows.count == 3),
            command.meta.id == row.id, ConfigurationFile.isKeyboardPeekTarget(command.application.bundleIdentifier),
            supported(command) else { return nil }

      apps.append(command)
    }
    return (keys[0], apps)
  }

  private static func launchCommand(
    _ row: ConfigurationDocument.CommandRow, allowsOpaquePeek: Bool,
  ) -> Command.Application? {
    switch row.content {
    case let .application(command):
      return row.matchesSavedApplication(command) ? command : nil
    case .unsupported where allowsOpaquePeek:
      guard let command = row.archivedCommand("applicationCommand", as: Command.Application.self),
            command.action == .peek else { return nil }

      return command
    default: return nil
    }
  }
}

extension GuardedApplicationLaunch {
  public struct Inventory {
    public struct PathlessOpen: Sendable {
      fileprivate let target: GuardedApplicationLaunch
      fileprivate let process: Process?

      public var url: URL { target.wrapper }
    }

    let registrations: (String) -> [Registration]
    let running: ([String]) -> [Process]?
    public init(registrations: @escaping (String) -> [Registration], running: @escaping ([String]) -> [Process]?) {
      self.registrations = registrations
      self.running = running
    }

    public func pinPathlessOpen(_ command: Command.Application) -> PathlessOpen? {
      let app = command.application
      guard command.action == .open, app.path.isEmpty else { return nil }

      let matches = registrations(app.bundleIdentifier)
      guard matches.count == 1, let url = matches.first?.url,
            let target = GuardedApplicationLaunch(identifier: app.bundleIdentifier, savedURL: url, registrations: {
              $0 == app.bundleIdentifier ? matches : registrations($0)
            }), let processes = running([app.bundleIdentifier]),
            target.matchesRunning(processes) else { return nil }

      return PathlessOpen(target: target, process: processes.first)
    }

    public func matchesSavedApplication(
      _ command: Command.Application, pin: PathlessOpen? = nil, candidate: Process? = nil,
    ) -> Bool {
      let app = command.application
      guard !app.path.isEmpty, let target = GuardedApplicationLaunch(
        identifier: app.bundleIdentifier, savedURL: URL(filePath: app.path, directoryHint: .isDirectory),
        registrations: registrations,
      ), pin.map({ $0.target == target }) ?? true,
            let processes = running([app.bundleIdentifier]) else { return false }

      if let process = pin?.process {
        guard candidate.map({ $0 == process }) ?? true else { return false }

        return target.matches(process, running: processes)
      }
      if let candidate { return target.matches(candidate, running: processes) }

      return target.matchesRunning(processes)
    }
  }

  private func matchesRunning(_ processes: [Process]) -> Bool {
    processes.isEmpty || (processes.count == 1 && matches(processes[0], running: processes))
  }
}
