import AppKit
import ApplicationTriggers
import Configuration
import FileSystem
import HostInput
import os
import OSLog
import ScriptingFeature
import ServiceIPC
import Spaces

@MainActor
final class ServiceDelegate: NSObject, NSApplicationDelegate {
  let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "Configuration")
  private var watch: Task<Void, Never>?
  private var shellWatch: Task<Void, Never>?
  private var ipcServer: ServiceIPC.Server?
  let appleScriptClient = AppleScript.XPC.embedded()
  private(set) lazy var runner = makeRunner(keyboard: keyboard)

  private let activation = ApplicationActivation()
  private let keyboard: KeyboardActivation
  private var keyboardModeID: String?
  let preferences: ServicePreferences
  let modifierRemaps: ModifierRemapRuntime

  override convenience init() {
    let preferences = ServicePreferences()
    let keyboard = KeyboardActivation(playbackDelivery: { preferences.keystrokeDelivery })
    self.init(preferences: preferences, keyboard: keyboard, modifierRemaps: ModifierRemapRuntime(keyboard: keyboard))
  }

  init(preferences: ServicePreferences, keyboard: KeyboardActivation, modifierRemaps: ModifierRemapRuntime) {
    self.preferences = preferences
    self.keyboard = keyboard
    self.modifierRemaps = modifierRemaps
    super.init()
    modifierRemaps.restoreKeyboardBindings = { [weak self] in
      guard let self, !self.isQuitting, !self.runner.configurationReloadFailed else { return }

      refreshKeyboardActivation()
    }
    keyboard.restoreKeyboardBindings = modifierRemaps.restoreKeyboardBindings
    keyboard.cacheOriginalRoutes = { [weak self] in self?.runner.originalRoutes = $0 }
    keyboard.sessionActive = { [weak modifierRemaps] in modifierRemaps?.sessionReady == true }
  }

  private var isQuitting = false
  private var quitBarriers = 0
  let ipcState = OSAllocatedUnfairLock(initialState: (
    status: ServiceIPC.Status(
      serviceVersion: Bundle.main
        .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ??
        "development",
      configuration: .loading, hasSnapshot: false,
    ),
    workflows: nil as [ServiceIPC.WorkflowList.Row]?,
  ))
  private var configurationLocation: ConfigurationLocation?
  var configurationOverrideURL: URL? {
    guard let configurationLocation, !configurationLocation.isDefault else { return nil }

    return configurationLocation.url
  }

  private var configuration: ConfigurationDocument? { runner.configuration }

  var sessionModes: [SessionModeMenu.Item] { runner.sessionModeMenu.items }

  func toggleSessionMode(_ item: SessionModeMenu.Item) {
    guard !isQuitting, preferences.workflowsEnabled else { return }

    if !runner.toggleSessionMode(item) { NSSound.beep() }
  }

  func applicationDidFinishLaunching(_: Notification) {
    let arguments = Array(CommandLine.arguments.dropFirst())
    #if DEBUG || WINDOW_FOCUS_VALIDATION
    if runSmokeIfRequested(arguments) { return }
    #endif
    RunDiagnostics
      .active = RunDiagnostics(directory: URL.homeDirectory.appending(path: "Library/Logs/Keyboard Cowboy v4"))
    let version = ipcState.withLock { $0.status.serviceVersion }
    RunDiagnostics.active?
      .record(
        """
        launch version=\(version) workflows=\(preferences.workflowsEnabled) remapping=\(preferences.remappingRequested)
        """,
      )
    runner.setWorkflowsEnabled(preferences.workflowsEnabled)
    runner.start()
    if arguments.contains("--enable-modifier-remaps") { preferences.requestRemappingForLaunch() }
    if preferences.remappingRequested { modifierRemaps.enable() }
    do {
      ipcServer = try makeServer()
    } catch {
      log.error("Could not start kc endpoint: \(error.localizedDescription, privacy: .public)")
    }
    do {
      let location = try ConfigurationLocation.resolve(in: arguments)
      try location.prepareForObservation()
      configurationLocation = location
      if location.isDefault { observeShellApprovals(at: location) }
      watch = Task { [weak self] in
        await ConfigurationReader.observe(from: location.url) { update in
          self?.apply(update, at: location)
        }
      }
    } catch {
      reportConfigurationError(error.localizedDescription)
    }
  }

  private func observeShellApprovals(at location: ConfigurationLocation) {
    let url = InlineShellApproval.keyboardApprovalURL(at: location)
    guard let observer = try? FileSystem.FileObserver(at: url) else { return }

    shellWatch = Task { [weak self] in
      defer { observer.cancel() }
      for await _ in observer.changes {
        guard let self, !runner.configurationReloadFailed else { continue }

        refreshKeyboardActivation()
      }
    }
  }

  func toggleWorkflows() {
    guard !isQuitting else { return }

    let enabled = !preferences.workflowsEnabled
    preferences.setWorkflowsEnabled(enabled)
    runner.setWorkflowsEnabled(enabled)
    if enabled {
      if !runner.configurationReloadFailed { refreshActivation() }
    } else {
      activation.stop()
      keyboard.stop()
    }
  }

  func toggleModifierRemaps() {
    guard !isQuitting else { return }

    let enabled = !preferences.remappingRequested
    preferences.setRemappingEnabled(enabled)
    if enabled {
      modifierRemaps.enable()
    } else {
      modifierRemaps.disable()
    }
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    prepareToQuit { [weak sender] in sender?.reply(toApplicationShouldTerminate: true) }
  }

  func prepareToQuit(reply: @escaping @MainActor () -> Void) -> NSApplication.TerminateReply {
    guard !isQuitting else { return quitBarriers > 0 ? .terminateLater : .terminateNow }

    stopWork()
    let finished: @MainActor () -> Void = { [weak self] in
      guard let self else { return }

      quitBarriers -= 1
      if quitBarriers == 0 { reply() }
    }
    // Barriers call back asynchronously, and only when they return true.
    if appleScriptClient?.prepareToQuit(reply: finished) == true { quitBarriers += 1 }
    if modifierRemaps.prepareToQuit(reply: finished) { quitBarriers += 1 }
    if HostInput.prepareTextClipboardToQuit(reply: finished) { quitBarriers += 1 }
    return quitBarriers > 0 ? .terminateLater : .terminateNow
  }

  func applicationWillTerminate(_: Notification) {
    stopWork()
    appleScriptClient?.cancelCurrentRequest()
    modifierRemaps.stop()
    RunDiagnostics.active?.record("terminate")
    RunDiagnostics.active?.close()
    RunDiagnostics.active = nil
  }

  private func stopWork() {
    guard !isQuitting else { return }

    isQuitting = true
    Spaces.Navigator.endDockDrag()
    watch?.cancel()
    shellWatch?.cancel()
    ipcServer?.stop()
    activation.stop()
    keyboard.stop()
    runner.stop()
  }
}

extension ServiceDelegate {
  func runWorkflow(_ id: String) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    guard !isQuitting else { throw .unavailable }

    return try await runner.run(id, cliLocation: configurationLocation)
  }

  func runEditorWorkflow(_ id: String, digest: Data) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    guard !isQuitting else { throw .unavailable }
    guard let configurationLocation else { throw .noConfigurationSnapshot }

    return try await runner.run(id, editorSnapshot: (configurationLocation, digest))
  }

  func runCommand(
    _ id: ServiceIPC.CommandID, argument: String?, applicationBundleID: String?, includeOutput: Bool,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.CommandResult {
    try await RunDiagnostics.trace("cli command=\(id.rawValue)") { () async throws(ServiceIPC.Failure) in
      try await self.dispatchCommand(
        id,
        argument: argument,
        applicationBundleID: applicationBundleID,
        includeOutput: includeOutput,
      )
    }
  }

  private func dispatchCommand(
    _ id: ServiceIPC.CommandID, argument: String?, applicationBundleID: String?, includeOutput: Bool,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.CommandResult {
    guard !isQuitting else { throw .unavailable }
    guard !Task.isCancelled else { throw .runCancelled }

    switch id {
    case .setKeyboardMode:
      guard let argument else { throw .invalidRequest }
      guard let file = configuration?.file else { throw .noConfigurationSnapshot }
      guard !runner.configurationReloadFailed else { throw .staleConfiguration }
      guard !file.requiresActivationReview else { throw .activationReviewRequired }
      guard file.keyboardModeIDs.contains(argument) else { throw .keyboardModeNotFound }

      return try .init(selectKeyboardMode(argument))
    case .clearKeyboardMode:
      return try .init(selectKeyboardMode(nil))
    default: break
    }
    return try await runner.run(
      id,
      argument: argument,
      applicationBundleID: applicationBundleID,
      includeOutput: includeOutput,
    )
  }

  private func selectKeyboardMode(_ id: String?) throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    guard !Task.isCancelled else { throw .runCancelled }
    guard keyboardModeID != id else { return .noOp }

    keyboardModeID = id
    refreshKeyboardActivation()
    publishStatus(.loaded)
    return .succeeded
  }
}

extension ServiceDelegate {
  private func refreshActivation() {
    guard preferences.workflowsEnabled else { return }

    activation.replace(from: configuration) { [weak self] match, isCurrent in
      guard let self else { return }

      do throws(ServiceIPC.Failure) {
        let outcome = try await runner.run(
          match.workflowID,
          origin: .applicationTrigger(bundleIdentifier: match.bundleIdentifier, context: match.context.rawValue),
          activationIsCurrent: isCurrent,
        )
        log.info("Application activation finished: \(outcome.rawValue, privacy: .public)")
      } catch {
        log.info("Application activation did not run: \(error.rawValue, privacy: .public)")
      }
    }
    refreshKeyboardActivation()
  }

  func refreshKeyboardActivation() {
    guard preferences.workflowsEnabled else { return }

    keyboard.replace(
      from: configuration, activeModeID: keyboardModeID,
      shellLocation: configurationLocation,
      allowAppleScript: runner.appleScriptAllowed(),
      canRunShell: { [weak self] in self?.runner.canRunKeyboardShell == true },
      runShell: { [weak self] id, pid, review, app in
        guard let self, let location = configurationLocation else { return }

        _ = try? await runner.run(
          id,
          origin: .keyboardTrigger(processIdentifier: pid),
          keyboardShell: (location, review), matchedApplication: app,
        )
      },
      pressPeek: { [weak self] command, source in
        let pressed = await self?.runner.pressPeek(command, from: source)
        RunDiagnostics.active?.record(pressed == nil ? "peek notConfirmed" : "peek focused")
        return pressed
      },
      releasePeek: { [weak self] command, pressed in await self?.runner.releasePeek(command, pressed: pressed) },
      switchLastApp: { [weak self] id, source, expected in
        let pressed = await self?.runner.switchLastApp(id, from: source, expected: expected)
        RunDiagnostics.active?.record(
          pressed == nil ? "lastApplication notConfirmed" : "lastApplication activated",
          workflow: id,
        )
        return pressed
      },
      run: { [weak self] id, pid in await self?.runKeyboard(id, pid: pid) },
      runMatchedMenu: { [weak self] id, app in await self?.runKeyboardMenu(id, application: app) },
      runWindow: { [weak self] id, app, window in await self?.runKeyboardWindow(id, application: app, window: window) },
      modeActivation: { [weak self] key, enabled in self?.runner.legacyUserModes.generation(key, enabled: enabled) },
      runInactive: { [weak self] id, app, generation in
        await self?.runInactive(id, app: app, generation: generation)
      },
    )
  }

  private func apply(_ update: ConfigurationReader.Update, at location: ConfigurationLocation) {
    switch update {
    case let .snapshot(document):
      runner.loadConfiguration(document, at: location.url)
      keyboardModeID = nil
      refreshActivation()
      publishStatus(.loaded, workflows: Self.workflowRows(in: document))
      let groups = document.configurations.flatMap(\.groups)
      let workflows = groups.flatMap(\.workflows)
      let commands = workflows.flatMap(\.commands)
      let unsupported = commands.count { if case .unsupported = $0.content { true } else { false } }
      let invalid = commands.count { if case .invalid = $0.content { true } else { false } }
      RunDiagnostics.active?
        .record("configuration loaded workflows=\(workflows.count) unsupported=\(unsupported) invalid=\(invalid)")
      log.notice("""
      Configuration snapshot loaded: \(document.configurations.count, privacy: .public) configurations, \
      \(groups.count, privacy: .public) groups, \(workflows.count, privacy: .public) workflows, \
      \(unsupported, privacy: .public) unsupported commands, \(invalid, privacy: .public) invalid commands
      """)
    case let .failure(.missingFile(url)) where configuration == nil:
      if location.isDefault {
        runner.configurationReloadFailed = false
        publishStatus(.missing)
      } else {
        reportConfigurationError(ConfigurationReader.ReadError.missingFile(url).localizedDescription, state: .missing)
      }
    case let .failure(error):
      reportConfigurationError(error.localizedDescription)
    case .recovered:
      runner.configurationReloadFailed = false
      refreshActivation()
      publishStatus(.loaded)
      log.notice("Configuration recovered with the same snapshot")
      RunDiagnostics.active?.record("configuration recovered")
    }
  }

  private func reportConfigurationError(
    _ message: String, state: ServiceIPC.Status.Configuration = .reloadError,
  ) {
    runner.configurationReloadFailed = true
    keyboardModeID = nil
    activation.stop()
    keyboard.stop()
    publishStatus(state)
    RunDiagnostics.active?.record("configuration unavailable")
    log.error("Configuration reload failed; previous snapshot unchanged: \(message, privacy: .private)")
  }

  private static func workflowRows(in document: ConfigurationDocument) -> [ServiceIPC.WorkflowList.Row] {
    document.configurations.flatMap { configuration in
      configuration.groups.flatMap { group in
        group.workflows.map { workflow in
          ServiceIPC.WorkflowList.Row(
            configurationID: configuration.id, groupID: group.id, id: workflow.id, name: workflow.name,
            isEnabled: group.isEnabled && workflow.isEnabled,
          )
        }
      }
    }
  }

  private func publishStatus(
    _ configurationState: ServiceIPC.Status.Configuration, workflows: [ServiceIPC.WorkflowList.Row]? = nil,
  ) {
    let reader = Self.triggerOnlyImportDigest(at: configurationLocation, state: configurationState,
                                              rolloutEnabled: Self.allowsFreshV3Import && !isQuitting)
    ipcState.withLock { [hasSnapshot = configuration != nil, keyboardModeID] in
      $0.status = ServiceIPC.Status(
        serviceVersion: $0.status.serviceVersion, configuration: configurationState, hasSnapshot: hasSnapshot,
        keyboardModeID: keyboardModeID, triggerOnlyImportLocationDigest: reader,
      )
      if let workflows { $0.workflows = workflows }
    }
  }
}
