import AccessibilitySystem
import AppKit
import ApplicationServices
import Carbon
import Commands
import Configuration
import FileSystem
import HostInput
import HostOpen
import KeyCodeSystem
import MachPortSystem
import MenuBarFeature
import OSLog
import ScriptingFeature
import ServiceIPC
import ShortcutsFeature
import Spaces
import SystemFeature
import WindowFeature
import WorkflowRuntime

@MainActor
final class ServiceRunner {
  typealias SearchCheck = @MainActor @Sendable (Bool) async throws -> Bool
  private nonisolated static func searchAccessIsCurrent() -> Bool {
    AXIsProcessTrusted() && CGPreflightPostEventAccess() && !IsSecureEventInputEnabled()
  }

  typealias TabPress = @MainActor @Sendable (String) async throws -> Bool
  static func hasSavedApplication(_ command: Command.Application, requiresRegisteredURL: Bool = true) -> Bool {
    let target = command.application
    let url = URL(filePath: target.path).resolvingSymlinksInPath()
    guard FileManager.default.fileExists(atPath: url.path), let bundle = Bundle(url: url),
          bundle.bundleIdentifier == target.bundleIdentifier,
          !requiresRegisteredURL ||
          NSWorkspace.shared.urlForApplication(withBundleIdentifier: target.bundleIdentifier)?.resolvingSymlinksInPath()
          .path == url.path
    else { return false }

    return NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleIdentifier)
      .allSatisfy { $0.isTerminated || $0.bundleURL?.resolvingSymlinksInPath().path == url.path }
  }

  enum Action: Sendable {
    case focus(Command.WindowFocus.Kind), tiling(Command.WindowTiling.Kind), management(Command.WindowManagement.Kind)
    case originalWindowFocus(ServiceWindowCommands.SavedFocus)
    case resizeChain([Command.WindowManagement.Kind])
    case tidy(Command.WindowTidy), bulk(Command.WindowSystem.Kind), keyboardSequence(Command.KeyboardSequence)
    case openAndTileNewWindow(Command.KeyboardSequence, Command.WindowTiling.Kind)
    case menuAndTileNewWindow(Command.MenuBar, Command.WindowTiling.Kind)
    case savedSystem(SystemCommand.Action)
    case originalSystem(SystemCommand.Action)
    case originalHide(Command.Application)
    case originalApplication(URL, bundleID: String)
    case relocatedOpen(ConfigurationFile.RelocatedOpen)
    case wrapperOpen(ConfigurationFile.WrapperOpen)
    case originalMenuBar(Command.MenuBar)
    case launchForHandoff(Command.Application)
    case originalApplicationOpen(Command.Application, requiresRegisteredURL: Bool = false)
    case originalOpen(Command.Open)
    case originalKeyTap(ConfigurationFile.ImportedKeyboardRoute.Key)
    case open(Command.Open), openDestination(URL, applicationBundleID: String?)
    case application(Command.Application.Action, bundleID: String, modifiers: Set<Command.Application.Modifier> = [])
    case inputSource(Command.InputSource)
    case text(Command.Text.Insertion)
    case searchFieldText(String)
    case shortcut(UUID, captureOutput: Bool = false)
    case keyboardShortcut(ApprovedInlineShell)
    case appleScript(Command.Script, approval: ApprovedInlineShell? = nil)
    case literalInlineShell(ApprovedInlineShell)
    case mouseClick(Command.Mouse)
    case menuBar(Command.MenuBar)
    case uiElement(Command.UIElement)
    case buttonPredicate(Command.UIElement.ButtonPredicate)
    case activateLastApplication
    case legacyUserMode(LegacyUserModeState.Action, LegacyUserModeState.Key)
    case space(Spaces.Navigation)
    case moveWindowToDesktop(Int)
    case notification(SystemCommand.Action)
    case lastFocusedWindow(acrossSpaces: Bool)
    indirect case runWorkflow(String, steps: [WorkflowRuntime.Step<Action>])

    var diagnosticName: String {
      switch self {
      case let .focus(kind), let .originalWindowFocus(.cycle(kind)): "focus.\(kind.rawValue)"
      case .originalWindowFocus: "focus.position"
      case let .tiling(kind): "tile.\(kind.rawValue)"
      case .management: "windowManagement"
      case .resizeChain: "resizeChain"
      case .tidy: "tidy"
      case let .bulk(kind): kind.rawValue
      case .keyboardSequence: "keyboardSequence"
      case .openAndTileNewWindow: "openAndTile"
      case .menuAndTileNewWindow: "menuAndTile"
      case let .savedSystem(action), let .originalSystem(action), let .notification(action): action.rawValue
      case .originalHide: "hide"
      case .originalApplication, .originalApplicationOpen, .launchForHandoff: "openApplication"
      case let .application(action, _, _): "application.\(action.rawValue)"
      case .relocatedOpen, .wrapperOpen, .originalOpen, .open, .openDestination: "open"
      case .originalMenuBar, .menuBar: "menu"
      case .originalKeyTap: "keyTap"
      case .inputSource: "inputSource"
      case .text: "insertText"
      case .searchFieldText: "searchFieldText"
      case .shortcut, .keyboardShortcut: "shortcut"
      case .appleScript: "appleScript"
      case .literalInlineShell: "shell"
      case .mouseClick: "mouseClick"
      case .uiElement: "uiElement"
      case .buttonPredicate: "button"
      case .activateLastApplication: "lastApplication"
      case .legacyUserMode: "userMode"
      case let .space(.adjacent(direction, _)): "space.\(direction.rawValue)"
      case .space(.desktop): "space.desktop"
      case .space(.back): "space.back"
      case .moveWindowToDesktop: "moveWindowToDesktop"
      case let .lastFocusedWindow(acrossSpaces): acrossSpaces ? "lastFocusedWindow.acrossSpaces" : "lastFocusedWindow"
      case .runWorkflow: "childWorkflow"
      }
    }

    var needsAccessibility: Bool {
      switch self {
      case .open, .literalInlineShell: contextReferences.contains(where: \.usesAccessibility)
      case .openDestination, .originalOpen, .originalHide, .originalApplication, .originalApplicationOpen, .application,
           .inputSource, .shortcut, .appleScript,
           .activateLastApplication, .savedSystem, .legacyUserMode: false
      case let .originalSystem(action): action == .fillAllOpenWindows || action == .minimizeAllOpenWindows
      case let .runWorkflow(_, steps): steps.contains { $0.payload.needsAccessibility }
      default: true
      }
    }

    var requiresManualOrigin: Bool {
      switch self {
      case let .focus(kind): kind.isStageCycle
      case .shortcut, .keyboardShortcut, .appleScript, .literalInlineShell, .mouseClick, .menuBar, .uiElement,
           .activateLastApplication,
           .savedSystem, .legacyUserMode, .keyboardSequence: true
      case .originalMenuBar: false
      case let .runWorkflow(_, steps): steps.contains { $0.payload.requiresManualOrigin }
      default: false
      }
    }

    var inlineShellApprovals: [ApprovedInlineShell] {
      switch self {
      case let .literalInlineShell(approval): [approval]
      case let .appleScript(_, .some(approval)): [approval]
      case let .runWorkflow(_, steps): steps.flatMap(\.payload.inlineShellApprovals)
      default: []
      }
    }

    var contextReferences: Set<Command.ContextVariable> {
      switch self {
      case let .open(command): Command.ContextVariable.referenced(in: command.path)
      case let .text(insertion): Command.ContextVariable.referenced(in: insertion.input)
      case let .literalInlineShell(approval)
        where !approval.review.isKeyboardAppleScript && !approval.review.usesLegacyDirectShell &&
        approval.review.executableShellArguments == nil:
        Command.ContextVariable.referenced(inShell: approval.review.source)
      case let .runWorkflow(_, steps): Set(steps.flatMap(\.payload.contextReferences))
      default: []
      }
    }

    var postsInput: Bool {
      switch self {
      case .originalKeyTap, .keyboardSequence, .openAndTileNewWindow, .text, .searchFieldText, .moveWindowToDesktop,
           .mouseClick: true
      case let .runWorkflow(_, steps): steps.contains { $0.payload.postsInput }
      default: false
      }
    }

    var switchesSpace: Bool {
      switch self {
      case .space, .wrapperOpen, .lastFocusedWindow(acrossSpaces: true): true
      case let .runWorkflow(_, steps): steps.contains { $0.payload.switchesSpace }
      default: false
      }
    }

    var isNavigation: Bool {
      switch self {
      case .focus, .originalWindowFocus, .space, .lastFocusedWindow: true
      default: false
      }
    }
  }

  private struct SavedRun: Sendable {
    let session: UUID
    let revision: Int
    var activationIsCurrent: ApplicationActivation.TargetCheck?
    var shouldRecord = false
  }

  private struct RunState: Sendable {
    struct Target: Sendable {
      let application: NSRunningApplication
      let launchDate: Date?

      init(application: NSRunningApplication) {
        self.application = application
        launchDate = application.launchDate
      }

      func matches(_ app: NSRunningApplication?) -> Bool {
        application == app && app?.launchDate == launchDate && !application.isTerminated
      }
    }

    var changed = false
    var invokedSystemAction = false
    var validateRun: @MainActor @Sendable () throws -> Void = {}
    var lastStepChanged = false
    var concurrentHandoff = false
    var keyboardTarget: Target?
    var activationIsCurrent: ApplicationActivation.TargetCheck?
    var handoffIsCurrent: (@MainActor @Sendable () -> Bool)?
    var verifyTextFocus: (@MainActor @Sendable () async throws -> Void)?
    var searchFocus: AccessibilitySystem.Session.TextFocus?
    var checkSelectionSearch: SearchCheck?
    var pressTab: TabPress?
    var buttonWindow: WindowFocusTarget?
    var textSearch: ServiceRunGate.Search?
    var matchedWindowID: CGWindowID?
    var originalFrontmostApplication: NSRunningApplication?
    var keystrokeDelivery: HostInput.KeystrokeDelivery = .systemWide
    var contextVariables: [String: String] = [:]
    var commandOutput: String?
    var applyLegacyUserMode: (@MainActor @Sendable (
      LegacyUserModeState.Action, LegacyUserModeState.Key,
    ) throws -> (changed: Bool, isEnabled: Bool))?
  }

  private enum RunFailure: Error {
    case keyboardTargetChanged, buttonUnavailable, movedWindowNotFocused, staleConfiguration, serviceStopped
  }

  private let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "WorkflowRun")
  private let scheduler: WorkflowRuntime.Scheduler<Action, RunState>
  private let captureContext: @MainActor (Set<Command.ContextVariable>, NSRunningApplication?) async throws
    -> [String: String]
  private let runGate = ServiceRunGate()
  private let modeHost: ModeLaunchHost
  private let previousWindowFocus = PreviousWindowFocus()
  private var windowSwitcher: WindowSwitcherPicker?
  typealias PresentMacros = @MainActor (
    NavigationMacros,
    Bool,
    NSRunningApplication,
    CGWindowID,
    @escaping () -> Bool
  ) async throws -> NavigationMacroPanel?
  private let presentMacros: PresentMacros
  private var macros = NavigationMacros()
  private var macroPanel: NavigationMacroPanel?
  private var openingMacros = false

  private let presentSwitcher: @MainActor (NSRunningApplication, @escaping () -> Bool) -> WindowSwitcherPicker?
  private(set) var configuration: ConfigurationDocument?
  private var configurationRevision = 0 {
    didSet {
      runGate.cancelPending(with: .staleConfiguration)
      runGate.interruptSearch()
    }
  }

  private var originalRoutes: (
    layout: KeyCodeSystem.Layout.LegacyShortcutLookup,
    routes: [String: ConfigurationFile.ImportedKeyboardRoute],
    inactive: [String: (route: ConfigurationFile.ImportedKeyboardRoute, mode: String)]
  )?
  private var heldWorkflowIDs: Set<String> = []
  // A fresh token prevents a pending run from surviving pause and resume.
  private var workflowSession: UUID? = UUID()
  private struct RepeatHistory {
    private(set) var workflowID: String?

    mutating func scheduled(_ id: String, eligible: Bool) {
      if eligible { workflowID = id }
    }

    mutating func clear() {
      workflowID = nil
    }
  }

  private var repeatHistory = RepeatHistory()
  let sessionModeMenu = SessionModeMenu()
  private(set) var legacyUserModes = LegacyUserModeState() {
    didSet { sessionModeMenu.items = sessionModeItems() }
  }

  private func sessionModeItems() -> [SessionModeMenu.Item] {
    guard let session = workflowSession, !configurationReloadFailed, !runGate.isStopped,
          let file = configuration?.file, !file.requiresActivationReview, let config = file.configurations.first,
          config.groups.contains(where: { $0.workflows.contains { $0.importedKeyboardRoute?.disableModeID != nil } }),
          let routes = cachedOriginalRoutes(in: file) else { return [] }

    let exits = ConfigurationFile.sessionModeExits(in: routes)
    var items: [SessionModeMenu.Item] = []
    for group in config.groups {
      for workflow in group.workflows {
        guard let mode = exits[workflow.id], let bundle = routes[workflow.id]?.bundleIdentifier else { continue }

        let key = LegacyUserModeState.Key(configurationID: config.id, modeID: mode)
        let enabled = legacyUserModes.enabledModes.contains(key)
        guard let generation = legacyUserModes.generation(key, enabled: enabled) else { continue }

        items.append(.init(
          id: workflow.id,
          name: "\(group.name) — Esc in \(bundle)",
          key: key,
          enabled: enabled,
          generation: generation,
          session: session,
          revision: configurationRevision
        ))
      }
    }
    return items
  }

  @discardableResult
  func toggleSessionMode(_ item: SessionModeMenu.Item) -> Bool {
    guard runGate.canAcquireImmediately, sessionModeItems().contains(item) else { return false }

    do {
      if item.enabled { return try legacyUserModes.apply(.disable, to: item.key) }
      try legacyUserModes.enterFromMenu(item.key)
      return true
    } catch { return false }
  }

  var configurationReloadFailed = false {
    didSet {
      if configurationReloadFailed, !oldValue {
        resetMacros()
        windowSwitcher?.dismiss()
        configurationRevision &+= 1
      }
      guard !configurationReloadFailed, let file = configuration?.file, !file.requiresActivationReview else {
        legacyUserModes.update(approvedModes: nil)
        return
      }

      legacyUserModes.update(approvedModes: Set(file.legacyUserModeIDs.flatMap { configurationID, modeIDs in
        modeIDs.map { .init(configurationID: configurationID, modeID: $0) }
      }))
    }
  }

  private func resetMacros() {
    macroPanel?.dismiss()
    macros.close()
    macros = NavigationMacros()
  }

  func loadConfiguration(_ document: ConfigurationDocument) {
    if configuration?.source != document.source {
      legacyUserModes.endMenuSession()
      resetMacros()
      windowSwitcher?.dismiss()
      originalRoutes = nil
      configurationRevision &+= 1
      repeatHistory.clear()
      heldWorkflowIDs = Set(
        document.file?.keyboardSequenceActivations().filter { $0.sequence.heldLeader == true }
          .map(\.workflowID) ?? []
      )
    }
    configuration = document
    configurationReloadFailed = false
  }

  private func cachedOriginalRoute(_ id: String, in file: ConfigurationFile) -> ConfigurationFile
    .ImportedKeyboardRoute? {
    cachedOriginalRoutes(in: file)?[id]
  }

  private func cachedOriginalRoutes(in file: ConfigurationFile) -> [String: ConfigurationFile.ImportedKeyboardRoute]? {
    if originalRoutes?.layout.isCurrent != true {
      guard let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current() else { return nil }

      let approved = file.approvedImportedKeyboardRoutes(layout: layout)
      originalRoutes = (layout, approved, file.inactiveModeFallbacks(layout: layout, approved: approved))
    }
    return originalRoutes?.routes
  }

  func setWorkflowsEnabled(_ enabled: Bool) {
    guard enabled != (workflowSession != nil) else { return }

    workflowSession = enabled ? UUID() : nil
    legacyUserModes.endMenuSession()
    resetMacros()
    windowSwitcher?.dismiss()
    if !enabled { repeatHistory.clear() }
  }

  static func hideOriginal(
    _ command: Command.Application,
    running: [NSRunningApplication],
    frontmost: NSRunningApplication?
  ) -> Bool {
    let targets = running.filter { !$0.isTerminated }
    let path = URL(fileURLWithPath: command.application.path).resolvingSymlinksInPath().path
    guard command.action == .hide, let frontmost, frontmost == NSWorkspace.shared.frontmostApplication,
          targets.count == 1, let target = targets.first, target.launchDate != nil,
          target.bundleIdentifier == command.application.bundleIdentifier, !target.isHidden,
          target.bundleURL?.resolvingSymlinksInPath().path == path, !Task.isCancelled else { return false }

    if frontmost != target { frontmost.activate(options: []) }
    return target.hide()
  }

  func start() { previousWindowFocus.start() }

  func switchLastApp(
    _ id: String,
    from source: NSRunningApplication,
    expected: NSRunningApplication?
  ) async -> KeyboardActivation.Peek.Pressed? {
    guard let session = workflowSession, !configurationReloadFailed, let file = configuration?.file,
          let workflow = try? file.workflowForRun(id), let route = workflow.importedKeyboardRoute,
          route.peeksLastApplication, cachedOriginalRoute(id, in: file) == route,
          let bundle = (expected ?? source).bundleIdentifier, route.matchesScope(bundle) else { return nil }

    let revision = configurationRevision
    do {
      try await runGate.acquire(.rejectIfBusy)
      defer { runGate.release() }
      guard session == workflowSession, revision == configurationRevision, !runGate.isStopped, !Task.isCancelled,
            CGPreflightListenEventAccess(), hasAccessibility(), !IsSecureEventInputEnabled(),
            KeyboardActivation.Peek.sameApplication(source, frontmostApplication()),
            let target = previousWindowFocus.previousRunningApplication(relativeTo: source),
            expected.map({ KeyboardActivation.Peek.sameApplication($0, target) }) ?? true,
            try await previousWindowFocus.activateLastApplication(from: source, expected: target) else { return nil }

      return .init(target: target, previous: source)
    } catch { return nil }
  }

  func pressPeek(
    _ command: Command.Application,
    from source: NSRunningApplication
  ) async -> KeyboardActivation.Peek.Pressed? {
    guard let workflowSession else { return nil }

    let workspace = NSWorkspace.shared
    let id = command.application.bundleIdentifier
    do {
      try await runGate.acquire(.rejectIfBusy)
      defer { runGate.release() }
      guard self.workflowSession == workflowSession, !Task.isCancelled, !runGate.isStopped,
            CGPreflightListenEventAccess(), AXIsProcessTrusted(),
            !IsSecureEventInputEnabled(),
            KeyboardActivation.Peek.sameApplication(source, workspace.frontmostApplication)
      else { return nil }

      let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
      guard running.count <= 1, running.isEmpty || !command.modifiers.contains(.onlyIfNotRunning)
      else { return nil }

      let previous = if source.bundleIdentifier == id {
        previousWindowFocus.previousRunningApplication(relativeTo: source)
      } else {
        source
      }
      var modifiers = command.modifiers
      if command.application.metadata.isElectron { modifiers.insert(.waitForAppToLaunch) }
      let target = try await HostOpen.launchApplication(bundleID: id, modifiers: modifiers)
      guard !Task.isCancelled, target.bundleIdentifier == id, target.launchDate != nil, !target.isTerminated,
            running.first.map({ KeyboardActivation.Peek.sameApplication($0, target) }) ?? true
      else { return nil }

      // Launch Services can return before the activation is visible in NSWorkspace.
      for attempt in 0 ... 6 {
        let frontmost = workspace.frontmostApplication
        if KeyboardActivation.Peek
          .sameApplication(target, frontmost) { return .init(target: target, previous: previous) }
        guard attempt < 6, KeyboardActivation.Peek.sameApplication(source, frontmost) else { return nil }

        try await Task.sleep(for: .milliseconds(30))
      }
      return nil
    } catch {
      log.debug("Peek press did not complete: \(String(describing: error), privacy: .private)")
      return nil
    }
  }

  func releasePeek(_ command: Command.Application, pressed: KeyboardActivation.Peek.Pressed) async {
    guard !command.modifiers.contains(.onlyIfNotRunning) else { return }

    do { try await runGate.acquire(.rejectIfBusy) } catch { return }
    defer { runGate.release() }
    let stageManager = UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") == true
    guard !Task.isCancelled, !runGate.isStopped, CGPreflightListenEventAccess(), AXIsProcessTrusted(),
          !IsSecureEventInputEnabled(),
          KeyboardActivation.Peek.sameApplication(pressed.target, NSWorkspace.shared.frontmostApplication)
    else { return }

    // Apply the release policy to these exact running instances. Re-opening by
    // bundle ID could relaunch a previous app or hide another copy of the target.
    if stageManager {
      if let previous = pressed.previous, !previous.isTerminated, previous.launchDate != nil {
        previous.activate(from: pressed.target, options: [])
      }
    } else {
      pressed.target.hide()
    }
  }

  private let frontmostApplication: @MainActor @Sendable () -> NSRunningApplication?
  private let focusedWindow: @MainActor (NSRunningApplication) async throws -> WindowFocusTarget?
  private let hasAccessibility: () -> Bool
  private let canPost: () -> Bool
  private let secureInput: @MainActor () -> Bool
  private let keystrokeDelivery: @MainActor () -> HostInput.KeystrokeDelivery
  private let isApplicationRunning: (NSRunningApplication) -> Bool
  private let pickOriginalMenuBar: (@MainActor (Command.MenuBar, NSRunningApplication) async throws -> Bool)?
  private let presentNotification: @MainActor (String, SavedCommandNotification.Event) -> Bool

  init(
    windows: ServiceWindowCommands = .init(),
    frontmostApplication: @escaping @MainActor @Sendable ()
      -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
    hasAccessibility: @escaping () -> Bool = { AXIsProcessTrusted() },
    canPost: @escaping () -> Bool = { CGPreflightPostEventAccess() },
    keystrokeDelivery: @escaping @MainActor () -> HostInput.KeystrokeDelivery = { .systemWide },
    isApplicationRunning: @escaping (NSRunningApplication) -> Bool = { !$0.isTerminated },
    presentNotification: (@MainActor (String, SavedCommandNotification.Event) -> Bool)? = nil,
    makeScriptDispatcher: @escaping @MainActor () -> ScriptCommandDispatcher = { .init(.production) },
    captureContext: @escaping @MainActor (Set<Command.ContextVariable>, NSRunningApplication?) async throws
      -> [String: String] = {
        try await ServiceWorkflowContext.capture($0, in: $1)
      },
    runSavedSystemAction: (@MainActor (SystemCommand.Action) async throws -> SystemCommand.Completion)? = nil,
    runOriginalWindowFocus: (
      @MainActor (ServiceWindowCommands.SavedFocus, NSRunningApplication) async throws -> Bool
    )? =
      nil,
    focusedButtonWindow: (@MainActor (NSRunningApplication) async throws -> WindowFocusTarget?)? = nil,
    sheetFree: (@MainActor (pid_t, CGWindowID) async throws -> Bool)? = nil,
    captureTab: (@MainActor (NSRunningApplication, CGWindowID, String) async throws -> TabPress?)? = nil,
    pressPredicate: @escaping @MainActor (
      Command.UIElement.ButtonPredicate,
      NSRunningApplication,
      CGWindowID
    ) async throws -> Bool = HostInput.pressButtonPredicate,
    resizeChain: (
      @MainActor ([Command.WindowManagement.Kind], NSRunningApplication, CGWindowID) async throws -> Bool
    )? =
      nil,
    pressSheetButton: @escaping @MainActor (Command.UIElement, NSRunningApplication, CGWindowID) async throws
      -> Bool = {
        try await HostInput.pressSavedUIElement($0, in: $1, expectedWindowID: $2, inAttachedSheet: true)
      },
    pressButton: @escaping @MainActor (
      Command.UIElement,
      NSRunningApplication,
      CGWindowID,
      ServiceRunGate.Search?
    ) async throws -> Bool = { command, app, window, search in
      try await HostInput.pressSavedUIElement(
        command,
        in: app,
        expectedWindowID: window,
        claimEffect: { search?.claim() ?? true }
      )
    },
    runNewWindowTiling: (@MainActor (
      Command.KeyboardSequence,
      Command.WindowTiling.Kind,
      NSRunningApplication,
      HostInput.KeystrokeDelivery
    ) async throws -> Bool)? = nil,
    runApplication: (@MainActor (Command.Application.Action, String, Set<Command.Application.Modifier>) async throws
      -> Bool)? = nil,
    pickOriginalMenuBar: (@MainActor (Command.MenuBar, NSRunningApplication) async throws -> Bool)? = nil,
    toolbarVisible: (@MainActor (pid_t) async throws -> Bool)? = nil,
    captureSelectionSearch: (@MainActor (pid_t) async throws -> SearchCheck?)? = nil,
    secureInput: @escaping @MainActor () -> Bool = { IsSecureEventInputEnabled() },
    modeHost: ModeLaunchHost = .native(),
    presentMacros: @escaping PresentMacros = NavigationMacroPanel.present,
    presentSwitcher: @escaping @MainActor (NSRunningApplication, @escaping () -> Bool)
      -> WindowSwitcherPicker? = { source, current in
        let picker = WindowSwitcherPicker(source: source, current: current)
        picker.present()
        return picker
      },
    runKeyboardShortcut: @escaping @MainActor (UUID) async throws -> String? = {
      try await Shortcuts.Executor().run($0.uuidString, cancellation: .checkBeforeLaunch)
    },
    postKeyboardSequence: (@MainActor (
      Command.KeyboardSequence,
      HostInput.KeystrokeDelivery,
      NSRunningApplication?
    ) async throws -> Bool)? = nil,
    openSavedDestination: (@MainActor (URL, String?) async throws -> Bool)? = nil,
    openOriginalDestination: (@MainActor (Command.Open) async throws -> Void)? = nil,
    openSavedApplication: (@MainActor (Command.Application) async throws -> Bool)? = nil,
    launchForMenu: (@MainActor (Command.Application) async throws -> NSRunningApplication)? = nil,
    recordAction: (@MainActor @Sendable (Action) -> Void)? = nil,
    openOriginalApplication: @escaping @MainActor (URL, String) async throws -> Bool = { url, id in
      guard Bundle(url: url)?.bundleIdentifier == id else { throw ServiceIPC.Failure.unsupportedWorkflow }

      _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
      return true
    },
    openEditor: @escaping @MainActor () async throws -> Void,
  ) {
    self.frontmostApplication = frontmostApplication
    self.hasAccessibility = hasAccessibility
    self.canPost = canPost
    self.secureInput = secureInput
    self.modeHost = modeHost
    self.presentSwitcher = presentSwitcher
    self.presentMacros = presentMacros
    self.keystrokeDelivery = keystrokeDelivery
    self.isApplicationRunning = isApplicationRunning
    self.pickOriginalMenuBar = pickOriginalMenuBar
    self.captureContext = captureContext
    let resizeChain = resizeChain ?? windows.resizeChain
    let runOriginalWindowFocus = runOriginalWindowFocus ?? windows.runOriginalWindowFocus
    let runSavedSystemAction = runSavedSystemAction ?? windows.runSystem
    let runApplication = runApplication ?? { action, bundle, modifiers in
      try await HostOpen.runApplication(action, bundleID: bundle, modifiers: modifiers, openEditor: openEditor)
    }
    let layouts = HostInput.KeyboardLayoutSession()
    let shortcuts = Shortcuts.Executor()
    let spaces = Spaces.Navigator(syntheticSignature: KeyboardActivation.syntheticSignature)
    let accessibility = AccessibilitySystem.Client()
    let toolbarVisible = toolbarVisible ?? { pid in
      try await accessibility.withApplication(processIdentifier: pid) { session in
        guard let window = try session.focusedWindow(),
              try session.processIdentifier(of: window) == pid else { return false }

        for child in try session.children(of: window)
          where try session.read(.role, of: child).rawValue == kAXToolbarRole {
          guard try session.processIdentifier(of: child) == pid, try session.parent(of: child) == window,
                try session.frame(of: child).intersects(session.frame(of: window)) else { return false }

          return try session.focusedWindow() == window
        }
        return false
      }
    }
    let captureSelectionSearch = captureSelectionSearch ?? { pid -> SearchCheck? in
      let source = try await accessibility.withApplication(processIdentifier: pid) { session in
        guard let window = try session.focusedWindow() else { return nil as AccessibilitySystem.Session.TextFocus? }

        return try session.textFocus(in: window, capturingSelection: true, isCurrent: Self.searchAccessIsCurrent)
      }
      guard let source else { return nil }

      return { succeeded in
        try await accessibility.withApplication(processIdentifier: pid) { session in
          try session.matchesSelectionSearch(
            after: source,
            menuSucceeded: succeeded,
            isCurrent: Self.searchAccessIsCurrent
          )
        }
      }
    }
    let focusedButtonWindow = focusedButtonWindow ??
      { try await WindowFocusTarget.focused(in: $0, using: accessibility) }
    focusedWindow = focusedButtonWindow
    let captureTab = captureTab ?? { app, expected, title -> TabPress? in
      let pid = app.processIdentifier
      guard let launch = app.launchDate,
            let transition = try await accessibility.withApplication(
              processIdentifier: pid,
              { session -> AccessibilitySystem.Session.TabTransition? in
                guard let window = try session.focusedWindow(), try session.read(.role, of: window) == .window,
                      try session.windowIDCandidate(for: window) == expected else { return nil }

                return try session.pendingTab(title, in: window) { try session.processIdentifier(of: $0) == pid }
              }
            ) else { return nil }

      return { button in
        try await accessibility.withApplication(processIdentifier: pid) { session in
          try session.pressTabButton(
            button,
            after: transition,
            owns: { try session.processIdentifier(of: $0) == pid },
            isCurrent: {
              guard let current = NSWorkspace.shared.frontmostApplication else { return false }

              return current.processIdentifier == pid && current.launchDate == launch && !current
                .isTerminated && !IsSecureEventInputEnabled()
            }
          )
        }
      }
    }
    let sheetFree = sheetFree ?? { pid, expected in
      try await accessibility.withApplication(processIdentifier: pid) { session in
        guard let window = try session.focusedWindow(), try session.read(.role, of: window) == .window,
              try session.processIdentifier(of: window) == pid, try session.windowIDCandidate(for: window) == expected,
              try session.attachedSheets(of: window).isEmpty else { return false }

        return try session.focusedWindow() == window
      }
    }
    let originalOpen = HostOpen(
      hostBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.zenangst.Keyboard-Cowboy",
      hostBundleURL: Bundle.main.bundleURL,
      openHost: { try? await openEditor() }
    )
    let openOriginalDestination = openOriginalDestination ?? { command in
      try await originalOpen.run(command, resolvedPath: command.path, checkCancellation: true)
    }
    let previousWindowFocus = previousWindowFocus
    previousWindowFocus.observedFocus = windows.observeStageFocus
    let openDestination: @MainActor (URL, String?) async throws -> Bool = openSavedDestination ?? { url, bundleID in
      func open() async throws -> Bool {
        try await HostOpen.openLiteral(url, in: bundleID, openEditor: openEditor)
      }

      if let bundleID, SafariWebAppOpen.applies(to: url, bundleID: bundleID) {
        return try await SafariWebAppOpen.deliver(
          url, bundleID: bundleID, history: previousWindowFocus, accessibility: accessibility, open: open,
        )
      }
      return try await open()
    }
    let poster = MachPortSystem.KeyboardEventPoster(
      eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature,
    )
    let runNewWindowTiling = runNewWindowTiling ?? { sequence, kind, app, delivery in
      guard let action = WindowTiling.Action(rawValue: kind.rawValue) else { return false }

      return try await WindowTilingNewWindow.openAndTile(action, in: app, accessibility: accessibility) {
        try await HostInput.postKeyboardSequence(sequence, delivery: delivery, to: app, using: poster)
      }
    }
    let presentNotification = presentNotification ?? SavedCommandNotification().present
    self.presentNotification = presentNotification
    let openSavedApplication = openSavedApplication ?? { command in
      try await HostOpen.runApplication(
        .open, bundleID: command.application.bundleIdentifier, modifiers: command.modifiers,
        savedURL: URL(filePath: command.application.path), openEditor: openEditor,
      )
    }
    let runLog = log
    scheduler = WorkflowRuntime.Scheduler(
      executor: .init(
        failurePolicy: { _, _, _ in .abort },
        dispatchingNested: Self.notifying(using: presentNotification) { step, request, context, runChild in
          var state = context.snapshot
          if case let .literalInlineShell(approval) = request.steps.first?.payload,
             let handoff = approval.review.copyHandoff {
            try Task.checkCancellation()
            guard state.handoffIsCurrent?() == true,
                  handoff.layout.isCurrent else { throw RunFailure.staleConfiguration }
            guard canPost(),
                  step.metadata.id == handoff.start.meta.id || state.lastStepChanged
            else { throw RunFailure.keyboardTargetChanged }

            // The helper launches recheck consent in the dispatcher. Check it before Copy too.
            if step.metadata.id == handoff.copy.meta.id { _ = try approval.approvedSource() }
          }
          if let isCurrent = state.handoffIsCurrent {
            if step.metadata.id != request.steps.first?.metadata.id, case .keyboardSequence = step.payload {
              guard state.lastStepChanged else { return .init(context: context, output: "") }

              if let check = state.checkSelectionSearch {
                guard !secureInput(), try await check(true), hasAccessibility(), canPost(),
                      !secureInput() else { throw RunFailure.keyboardTargetChanged }
              }

              // v3's command runner pauses between keyboard rows even in the concurrent lane.
              if state.concurrentHandoff, case .keyboardSequence = request.steps.first?.payload {
                try await Task.sleep(for: .milliseconds(1))
              }
              try await state.verifyTextFocus?()
            }
            try Task.checkCancellation()
            guard isCurrent() else { throw RunFailure.staleConfiguration }
          }
          let frontmost = frontmostApplication()
          if case .applicationTrigger = request.origin, state.activationIsCurrent?() != true {
            return .init(context: context, output: "")
          }
          if let target = state.keyboardTarget, !target.matches(frontmost) {
            throw RunFailure.keyboardTargetChanged
          }
          if let recordAction {
            recordAction(step.payload)
            state.changed = true
            state.lastStepChanged = true
            return .init(snapshot: state, output: "")
          }
          let changed: Bool
          var output = ""
          switch step.payload {
          case let .runWorkflow(id, steps):
            let child = WorkflowRuntime.Request(workflowID: id, origin: request.origin, steps: steps)
            do {
              let result = try await runChild(child, .shared(context))
              return .init(context: result.context, output: "")
            } catch let failure as WorkflowRuntime.SharedChildFailure<RunState> {
              runLog
                .error(
                  """
                  Child stopped at \(failure.failedStepID, privacy: .private) after \(failure.completedStepIDs.count) \
                  completed steps
                  """
                )
              throw failure
            }
          case let .focus(kind):
            changed = try await windows.runFocus(
              kind,
              in: kind.isStageCycle ? state.originalFrontmostApplication : frontmost
            )
          case let .originalWindowFocus(kind):
            guard let app = state.originalFrontmostApplication else { throw RunFailure.keyboardTargetChanged }

            changed = try await runOriginalWindowFocus(kind, app)
          case let .tiling(kind): changed = try await windows.runTiling(
              kind,
              in: frontmost,
              expectedWindowID: state.matchedWindowID
            )
          case let .management(kind):
            changed = try await windows.runManagement(kind, in: frontmost, expectedWindowID: state.matchedWindowID)
          case let .resizeChain(kinds):
            guard let window = state.matchedWindowID, let app = frontmost,
                  try await resizeChain(kinds, app, window),
                  state.keyboardTarget?.matches(frontmostApplication()) == true
            else { throw RunFailure.keyboardTargetChanged }

            changed = true
          case let .tidy(command): changed = try await windows.runTidy(
              command,
              in: frontmost,
              expectedWindowID: state.matchedWindowID
            )
          case let .bulk(kind): changed = try await windows.runBulk(kind)
          case let .savedSystem(action), let .originalSystem(action), let .notification(action):
            let completion = try await runSavedSystemAction(action)
            switch completion {
            case .invoked, .applicationOpenCompleted: state.invokedSystemAction = true
            case .noPreviousApplication, .noDismissibleNotification, .noOpenableNotification: break
            }
            // Invocation is enough for IPC success, not proof of a visible change.
            changed = false
            output = if case .notification = step.payload { "" } else { step.metadata.name }
          case let .legacyUserMode(action, key):
            guard request.origin == .manual, let apply = state.applyLegacyUserMode else {
              throw ServiceIPC.Failure.unsupportedWorkflow
            }

            let result = try apply(action, key)
            changed = result.changed
            output = ServiceWorkflowValues.legacyUserModeOutput(
              action,
              name: step.metadata.name,
              isEnabled: result.isEnabled
            )
          case let .space(navigation): changed = try await spaces.move(navigation)
          case let .moveWindowToDesktop(number):
            if let target = try await WindowFocusTarget.focused(in: frontmost, using: accessibility),
               try await spaces.moveWindow(target.id, toDesktop: number, dragPoint: { frame, mode in
                 try await target.dragPoint(in: frame, mode: mode, using: accessibility)
               }) {
              guard try await target.focus(using: accessibility) else { throw RunFailure.movedWindowNotFocused }

              changed = true
            } else {
              changed = false
            }
          case let .lastFocusedWindow(acrossSpaces): changed = try await previousWindowFocus.run(
              using: spaces,
              acrossSpaces: acrossSpaces
            )
          case let .inputSource(command):
            changed = try await layouts.selectInputSource(command)
          case let .keyboardSequence(sequence):
            let requiresWindow = switch request.steps.first?.payload {
            case .launchForHandoff: true
            case .originalMenuBar: state.concurrentHandoff
            default: false
            }
            if requiresWindow {
              guard let app = state.originalFrontmostApplication, let window = state.buttonWindow,
                    try await focusedButtonWindow(app) == window,
                    !Task.isCancelled, canPost(), hasAccessibility(), state.handoffIsCurrent?() == true,
                    state.keyboardTarget?.matches(frontmostApplication()) == true
              else { throw RunFailure.keyboardTargetChanged }
            }
            if let postKeyboardSequence {
              changed = try await postKeyboardSequence(
                sequence,
                state.keystrokeDelivery,
                state.originalFrontmostApplication
              )
            } else {
              changed = try await HostInput.postKeyboardSequence(
                sequence, delivery: state.keystrokeDelivery, to: state.originalFrontmostApplication,
                using: poster, requireOriginalFocus: state.handoffIsCurrent != nil,
              )
            }
          case let .menuAndTileNewWindow(menu, kind):
            guard let target = state.keyboardTarget, let current = state.handoffIsCurrent,
                  let action = WindowTiling.Action(rawValue: kind.rawValue)
            else { throw RunFailure.keyboardTargetChanged }

            changed = try await WindowTilingNewWindow.openAndTile(
              action,
              in: target.application,
              accessibility: accessibility,
              isCurrent: {
                current() && target.matches(frontmostApplication())
              }
            ) {
              try await MenuBar.pickOriginal(menu.tokens, in: target.application, using: accessibility)
            }
          case let .openAndTileNewWindow(sequence, kind):
            guard let app = state.originalFrontmostApplication else { throw RunFailure.keyboardTargetChanged }

            changed = try await runNewWindowTiling(sequence, kind, app, state.keystrokeDelivery)
          case let .originalKeyTap(key):
            try HostInput.postKeyboardPair(
              key.code, CGEventFlags(rawValue: key.flags), delivery: state.keystrokeDelivery,
              to: state.originalFrontmostApplication, using: poster,
            )
            changed = true
          case let .originalHide(command):
            let running = NSRunningApplication
              .runningApplications(withBundleIdentifier: command.application.bundleIdentifier)
            changed = Self.hideOriginal(command, running: running, frontmost: frontmost)
          case let .originalOpen(command):
            try await openOriginalDestination(command)
            changed = true
            output = command.name.isEmpty ? command.path : command.name
          case let .open(command):
            let variables = ServiceWorkflowValues.inputVariables(context.variables, snapshot: state.contextVariables)
            let resolved = try ServiceWorkflowValues.resolve(command, variables: variables)
            if try HostOpen.reuseSafariTab(for: command, url: resolved.url) {
              changed = true
            } else {
              changed = try await openDestination(resolved.url, command.application?.bundleIdentifier)
            }
            output = resolved.output
          case let .openDestination(url, bundleID):
            changed = try await openDestination(url, bundleID)
          case let .originalApplication(url, bundleID):
            changed = try await openOriginalApplication(url, bundleID)
          case let .wrapperOpen(review):
            guard let current = state.handoffIsCurrent,
                  let source = state.keyboardTarget else { throw RunFailure.keyboardTargetChanged }

            changed = try await review.perform(
              registrations: modeHost.registrations,
              running: modeHost.running,
              current: {
                current() && hasAccessibility() && canPost() && !secureInput()
              }, sourceFocused: { source.matches(frontmostApplication()) }, focus: { process in
                switch try await ApplicationSpaceOpen.focusExistingWindowOutcome(
                  bundleID: review.identifier, from: frontmost, using: spaces, history: previousWindowFocus,
                  accessibility: accessibility,
                  validate: {
                    ModeLaunchHost
                      .process($0) == process && current() && hasAccessibility() && canPost() && !secureInput()
                  },
                ) {
                case .confirmed: return true
                case .notAttempted: return nil
                case .unconfirmed: throw ApplicationSpaceOpen.Failure.windowNotFocused
                }
              },
              open: modeHost.open
            )
          case let .relocatedOpen(review):
            guard review.isCurrent(registrations: modeHost.registrations, running: modeHost.running),
                  state.handoffIsCurrent?() == true, state.keyboardTarget?.matches(frontmostApplication()) == true,
                  hasAccessibility(), canPost(), !secureInput() else { throw RunFailure.keyboardTargetChanged }

            changed = try await openOriginalApplication(
              URL(filePath: review.command.application.path),
              review.command.application.bundleIdentifier
            )
          case let .launchForHandoff(command):
            let id = command.application.bundleIdentifier
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
            guard let frontmost, state.keyboardTarget != nil, running.count <= 1,
                  Self.hasSavedApplication(command, requiresRegisteredURL: false)
            else { throw RunFailure.keyboardTargetChanged }

            let reopensForKeys = if case .keyboardSequence = request.steps.last?.payload { true } else { false }
            if reopensForKeys {
              guard running.first == frontmost,
                    frontmost.bundleURL?.resolvingSymlinksInPath().path == URL(filePath: command.application.path)
                      .resolvingSymlinksInPath().path,
                    let window = try await focusedButtonWindow(frontmost), window.matches(frontmost),
                    state.handoffIsCurrent?() == true,
                    state.keyboardTarget?.matches(frontmostApplication()) == true
              else { throw RunFailure.keyboardTargetChanged }

              state.buttonWindow = window
            }

            let opened: NSRunningApplication
            if let launchForMenu {
              opened = try await launchForMenu(command)
            } else {
              let outcome: ApplicationSpaceOpen.FocusOutcome = if command.modifiers.contains(.switchSpace),
                                                                  let existing = running.first {
                try await ApplicationSpaceOpen.focusExistingWindowOutcome(
                  bundleID: id, from: frontmost, using: spaces, history: previousWindowFocus,
                  accessibility: accessibility,
                  validate: { KeyboardActivation.Peek.sameApplication(existing, $0) && Self.hasSavedApplication(
                    command,
                    requiresRegisteredURL: false
                  ) },
                )
              } else { .notAttempted }
              switch outcome {
              case .confirmed:
                guard let existing = running.first else { throw RunFailure.keyboardTargetChanged }

                opened = existing
              case .unconfirmed: throw ApplicationSpaceOpen.Failure.windowNotFocused
              case .notAttempted:
                try Task.checkCancellation()
                try state.validateRun()
                guard state.keyboardTarget?.matches(frontmostApplication()) == true,
                      Self.hasSavedApplication(command, requiresRegisteredURL: false)
                else { throw RunFailure.keyboardTargetChanged }

                opened = try await HostOpen.launchApplication(
                  bundleID: id,
                  modifiers: command.modifiers,
                  savedURL: URL(filePath: command.application.path)
                )
              }
            }
            guard opened.bundleIdentifier == id, opened.launchDate != nil,
                  running.first.map({ KeyboardActivation.Peek.sameApplication($0, opened) }) ?? true
            else { throw RunFailure.keyboardTargetChanged }

            // Launch Services may return before focus moves. Never follow an unrelated focus change.
            for _ in 0 ..< 20 {
              try Task.checkCancellation()
              let current = frontmostApplication()
              if opened.isFinishedLaunching, KeyboardActivation.Peek.sameApplication(opened, current) { break }
              guard !opened.isTerminated, KeyboardActivation.Peek.sameApplication(frontmost, current) ||
                KeyboardActivation.Peek.sameApplication(opened, current) else { throw RunFailure.keyboardTargetChanged }

              try await Task.sleep(for: .milliseconds(50))
            }
            let matches = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
            guard matches.count == 1, opened.isFinishedLaunching, KeyboardActivation.Peek.sameApplication(
                    opened,
                    matches.first
                  ),
                  KeyboardActivation.Peek.sameApplication(opened, frontmostApplication()),
                  Self.hasSavedApplication(command, requiresRegisteredURL: false)
            else { throw RunFailure.keyboardTargetChanged }

            state.keyboardTarget = .init(application: opened)
            changed = reopensForKeys
          case let .originalApplicationOpen(command, requiresRegisteredURL):
            guard Self.hasSavedApplication(command, requiresRegisteredURL: requiresRegisteredURL)
            else { throw ServiceIPC.Failure.unsupportedWorkflow }

            let target = command.application
            let url = URL(filePath: target.path)
            changed = try await ApplicationSpaceOpen.perform(focus: {
              guard command.modifiers.contains(.switchSpace), command.modifiers.isDisjoint(with: [
                .background,
                .hidden,
                .onlyIfNotRunning
              ]) else { return .notAttempted }

              return try await ApplicationSpaceOpen.focusExistingWindowOutcome(
                bundleID: target.bundleIdentifier, from: frontmost, using: spaces, history: previousWindowFocus,
                accessibility: accessibility,
                validate: { _ in Self.hasSavedApplication(command, requiresRegisteredURL: requiresRegisteredURL) },
              )
            }, fallbackAuthorized: command.action == .open) {
              try state.validateRun()
              guard Self.hasSavedApplication(command, requiresRegisteredURL: requiresRegisteredURL)
              else { throw RunFailure.keyboardTargetChanged }

              if command.modifiers == [.switchSpace] { return try await openOriginalApplication(
                url,
                target.bundleIdentifier
              ) }
              return try await openSavedApplication(command)
            }
          case let .application(action, bundleID, modifiers):
            if action == .open, modifiers.contains(.switchSpace), modifiers.isDisjoint(with: [
              .background,
              .hidden,
              .onlyIfNotRunning
            ]) {
              changed = try await ApplicationSpaceOpen.perform(focus: {
                try await ApplicationSpaceOpen.focusExistingWindowOutcome(
                  bundleID: bundleID, from: frontmost, using: spaces, history: previousWindowFocus,
                  accessibility: accessibility,
                )
              }, fallbackAuthorized: true) {
                try state.validateRun()
                return try await runApplication(action, bundleID, modifiers)
              }
            } else {
              changed = try await runApplication(action, bundleID, modifiers)
            }
          case let .searchFieldText(text):
            guard state.lastStepChanged, let before = state.searchFocus, let target = state.keyboardTarget,
                  canPost(), hasAccessibility(), state.handoffIsCurrent?() == true else { return .init(
              context: context,
              output: ""
            ) }

            let transferSelection = state.concurrentHandoff
            state.searchFocus = try await accessibility
              .withApplication(processIdentifier: target.application.processIdentifier) { session in
                func current() -> Bool {
                  target.matches(NSWorkspace.shared.frontmostApplication) && Self.searchAccessIsCurrent()
                }
                guard current() else { return nil }

                if transferSelection { return try session.transferSelectionToSearch(after: before, isCurrent: current) }
                return try session.writeSearchText(text, after: before, isCurrent: current)
              }
            changed = state.searchFocus != nil && !Task.isCancelled && state.handoffIsCurrent?() == true &&
              target.matches(frontmostApplication()) && hasAccessibility() && canPost() && !secureInput()
          case let .text(insertion):
            let variables = ServiceWorkflowValues.inputVariables(context.variables, snapshot: state.contextVariables)
            let resolved = try ServiceWorkflowValues.resolve(insertion, variables: variables)
            let keyboard = if case .keyboardTrigger = request.origin { true } else { false }
            changed = try await HostInput.insertText(
              resolved,
              to: frontmost,
              using: poster,
              layouts: layouts,
              requireTextFocus: keyboard
            ) {
              state.verifyTextFocus = $0
            }
          case let .keyboardShortcut(approval):
            try Task.checkCancellation()
            guard let id = approval.review.shortcutID, approval.review.shortcutLayout?.isCurrent == true,
                  !secureInput(), hasAccessibility(), state.handoffIsCurrent?() == true,
                  state.keyboardTarget?.matches(frontmostApplication()) == true,
                  InlineShellApproval.isApproved(approval.review, at: approval.location)
            else { throw RunFailure.staleConfiguration }

            let stdout = try await runKeyboardShortcut(id)
            output = ServiceWorkflowValues.shortcutOutput(name: step.metadata.name, stdout: stdout)
            changed = true
          case let .shortcut(id, captureOutput):
            if captureOutput {
              state.commandOutput = try await shortcuts.runCapturingStdout(
                id.uuidString,
                cancellation: .checkBeforeLaunch
              )
            } else {
              let stdout = try await shortcuts.run(id.uuidString, cancellation: .checkBeforeLaunch)
              output = ServiceWorkflowValues.shortcutOutput(name: step.metadata.name, stdout: stdout)
            }
            changed = true
          case let .appleScript(command, approval):
            // A fresh dispatcher avoids reusing compiled source when saved steps share an ID or the file changes.
            if let approval {
              if let snapshot = approval.review.compiledAppleScript {
                let dispatcher = makeScriptDispatcher()
                switch (request.origin, approval.review.binding) {
                case (.manual, nil): break

                case (.keyboardTrigger, .some):
                  try Task.checkCancellation()
                  guard state.keyboardTarget?.matches(frontmostApplication()) == true
                  else { throw RunFailure.keyboardTargetChanged }
                  guard approval.review.shortcutLayout?.isCurrent == true, !secureInput(), hasAccessibility(),
                        state.handoffIsCurrent?() == true
                  else { throw RunFailure.staleConfiguration }

                default: throw ServiceIPC.Failure.unsupportedWorkflow
                }
                _ = try approval.approvedSource()
                let result = try dispatcher.executeReviewedAppleScriptFile(snapshot)
                output = ServiceWorkflowValues.scriptOutput(command.meta, output: result)
              } else {
                guard case .keyboardTrigger = request.origin else { throw ServiceIPC.Failure.unsupportedWorkflow }

                let result = try await makeScriptDispatcher().executeReviewedAppleScript(id: command.id) {
                  do throws(ServiceIPC.Failure) { return try approval.approvedSource() }
                  catch { throw InlineShellLaunchFailure.authorization(error) }
                }
                output = ServiceWorkflowValues.scriptOutput(command.meta, output: result)
              }
            } else {
              output = try await ServiceWorkflowValues.runAppleScript(command, using: makeScriptDispatcher())
            }
            changed = true
          case let .literalInlineShell(approval):
            switch (request.origin, approval.review.binding) {
            case (.manual, nil), (.keyboardTrigger, .some): break
            default: throw ServiceIPC.Failure.unsupportedWorkflow
            }

            if approval.review.requiresPinnedKeyboardTarget {
              try Task.checkCancellation()
              guard state.keyboardTarget?.matches(frontmostApplication()) == true
              else { throw RunFailure.keyboardTargetChanged }
              guard approval.review.shortcutLayout?.isCurrent == true, !secureInput(), hasAccessibility(),
                    state.handoffIsCurrent?() == true
              else { throw RunFailure.staleConfiguration }
            }
            let result: String?
            if let handoff = approval.review.copyHandoff, let name = handoff.start.meta.variableName {
              var arguments = handoff.arguments
              let first = step.metadata.id == handoff.start.meta.id
              if !first {
                guard step.metadata.id == handoff.finish.meta.id,
                      let count = context.variables[name] else { throw ServiceIPC.Failure.workflowFailed }

                arguments[arguments.count - 1] = count
              }
              result = try await makeScriptDispatcher().executeApprovedInlineShell(
                approval,
                environment: [:],
                arguments: arguments
              )
              if first, result?.wholeMatch(of: /[0-9]{1,20}/) == nil { throw ServiceIPC.Failure.workflowFailed }
            } else {
              result = try await makeScriptDispatcher().executeApprovedInlineShell(
                approval,
                environment: ServiceWorkflowContext.shellEnvironment(
                  state.contextVariables,
                  source: approval.review.source
                ),
              )
            }
            output = step.metadata.notification == nil ? result ?? "" : ServiceWorkflowValues.scriptOutput(
              step.metadata,
              output: result
            )
            changed = true
          case let .mouseClick(command):
            changed = try await HostInput.postSavedMouseClick(command, to: state.originalFrontmostApplication)
            output = command.name
          case let .menuBar(command):
            changed = try await Self.executeMenuBar(
              command, origin: request.origin, hasPinnedInputTarget: state.keyboardTarget != nil,
              originalFrontmostApplication: state.originalFrontmostApplication,
              runNamed: { try await MenuBar.executeManualInNamedApplication(command, using: accessibility) },
              runInOriginal: { try await MenuBar.executeManual(command, in: $0) },
            )
            output = command.name
          case let .originalMenuBar(command):
            let first = step.metadata.id == request.steps.first?.metadata.id
            if !first, !state.lastStepChanged, !state.concurrentHandoff, state.checkSelectionSearch == nil {
              switch request.steps.first?.payload {
              case .launchForHandoff: break

              case let .originalMenuBar(lead) where request.steps.count == 2 && lead.namedPath == [
                "View",
                "Show Toolbar"
              ]:
                // An already-visible toolbar satisfies the prerequisite without a menu pick.
                guard let target = state.keyboardTarget, hasAccessibility(),
                      try await toolbarVisible(target.application.processIdentifier),
                      !Task.isCancelled, hasAccessibility(), state.handoffIsCurrent?() == true else { return .init(
                  context: context,
                  output: ""
                ) }

              default: return .init(context: context, output: "")
              }
            }
            guard let target = state.keyboardTarget, target.matches(frontmostApplication()) else {
              throw MenuBar.ManualSelectionError.frontmostTargetChanged
            }

            let searchStep = request.steps.count == 4 ? request.steps[2] : request.steps.last
            if request.steps.count == 4, case .keyboardSequence = request.steps.last?.payload {
              guard !secureInput(), hasAccessibility(), canPost() else { throw RunFailure.keyboardTargetChanged }

              if first {
                state.checkSelectionSearch = try await captureSelectionSearch(target.application.processIdentifier)
                guard !Task.isCancelled, state.handoffIsCurrent?() == true, target.matches(frontmostApplication()),
                      !secureInput(), hasAccessibility(), canPost() else { throw RunFailure.keyboardTargetChanged }
              }
              guard let check = state.checkSelectionSearch, try await check(state.changed),
                    !Task.isCancelled, state.handoffIsCurrent?() == true, target.matches(frontmostApplication()),
                    !secureInput(), hasAccessibility(), canPost() else { throw RunFailure.keyboardTargetChanged }
            }
            if first, case let .uiElement(button) = request.steps.last?.payload {
              guard let expected = state.matchedWindowID, !secureInput() else { throw RunFailure.buttonUnavailable }

              if button.role == .wildcard {
                guard let title = command.namedPath?.last, hasAccessibility(),
                      let press = try await captureTab(target.application, expected, title)
                else { throw RunFailure.buttonUnavailable }

                state.pressTab = press
              }
              else if try await !sheetFree(target.application.processIdentifier, expected) {
                throw RunFailure.buttonUnavailable }
              guard !Task.isCancelled, !secureInput(), hasAccessibility(), state.handoffIsCurrent?() == true,
                    target.matches(frontmostApplication()) else { throw RunFailure.buttonUnavailable }
            }
            if first, state.concurrentHandoff, case .keyboardSequence = request.steps.last?.payload {
              guard let window = try await focusedButtonWindow(target.application), window.id != 0,
                    window.matches(target.application),
                    !Task.isCancelled, canPost(), hasAccessibility(), state.handoffIsCurrent?() == true,
                    target.matches(frontmostApplication()) else { throw RunFailure.keyboardTargetChanged }

              state.buttonWindow = window
            }
            if case let .searchFieldText(value) = searchStep?.payload {
              let previous = state.searchFocus
              let captureSelection = state.concurrentHandoff
              let finishing = step.metadata.id == request.steps.last?.metadata.id
              state.searchFocus = try await accessibility
                .withApplication(processIdentifier: target.application.processIdentifier) { session in
                  guard !IsSecureEventInputEnabled(), let window = try session.focusedWindow() else { return nil }

                  if first { return try session.textFocus(
                    in: window,
                    capturingSelection: captureSelection,
                    isCurrent: Self.searchAccessIsCurrent
                  ) }
                  guard let previous else { return nil }

                  if finishing { return try session.matchesSearchValue(
                    value,
                    focus: previous,
                    isCurrent: Self.searchAccessIsCurrent
                  ) ? previous : nil }
                  return try session.matchesTextFocus(previous, in: window) ? previous : nil
                }
              guard state.searchFocus != nil, canPost(), hasAccessibility(), state.handoffIsCurrent?() == true,
                    target.matches(frontmostApplication()),
                    !IsSecureEventInputEnabled()
              else {
                state.lastStepChanged = false
                return .init(snapshot: state, output: "")
              }
            }
            if let pickOriginalMenuBar {
              changed = try await pickOriginalMenuBar(command, target.application)
            } else {
              changed = try await MenuBar.pickOriginal(command.tokens, in: target.application, using: accessibility)
            }
            output = command.name
          case let .buttonPredicate(predicate):
            guard let target = state.keyboardTarget, let window = state.matchedWindowID,
                  hasAccessibility(), state.handoffIsCurrent?() == true, target.matches(frontmostApplication()),
                  try await pressPredicate(predicate, target.application, window)
            else { throw RunFailure.buttonUnavailable }

            changed = true
          case let .uiElement(command):
            if case .originalMenuBar = request.steps.first?.payload {
              guard state.lastStepChanged, let target = state.keyboardTarget, let expected = state.matchedWindowID,
                    target.matches(frontmostApplication()), hasAccessibility(), state.handoffIsCurrent?() == true,
                    !secureInput() else { throw RunFailure.buttonUnavailable }

              if command.role == .wildcard {
                guard let press = state.pressTab,
                      try await press(command.value) else { throw RunFailure.buttonUnavailable }
              }
              else if try await !pressSheetButton(command, target.application, expected) {
                throw RunFailure.buttonUnavailable }

              changed = true
            } else if request.steps.count == 1, state.matchedWindowID == nil {
              changed = try await HostInput.pressSavedUIElement(command, in: state.originalFrontmostApplication)
            } else {
              guard let app = state.originalFrontmostApplication, app == frontmost,
                    command
                      .role != .staticText || (request.steps.count == 1 && state.matchedWindowID != nil && canPost())
              else {
                throw RunFailure.buttonUnavailable
              }

              if state.buttonWindow == nil || state.matchedWindowID != nil {
                state.buttonWindow = try await focusedButtonWindow(app)
              }
              try Task.checkCancellation()
              if let expected = state.matchedWindowID {
                guard state.handoffIsCurrent?() == true else { throw RunFailure.staleConfiguration }
                guard state.buttonWindow?.id == expected else { throw RunFailure.buttonUnavailable }
              }
              guard let window = state.buttonWindow, window.launchDate != nil, window.matches(app),
                    app == frontmostApplication(),
                    try await pressButton(command, app, window.id, state.textSearch)
              else { throw RunFailure.buttonUnavailable }

              changed = true
            }
            output = command.name
          case .activateLastApplication:
            changed = try await previousWindowFocus.activateLastApplication(from: frontmost)
            output = step.metadata.name
          }
          // A missing path is not a failed pick. Require at least one successful menu before the final key.
          if !changed {
            switch step.payload {
            case .menuBar, .originalMenuBar: runLog.debug("Menu item unavailable")
            default: break
            }
          }
          state.lastStepChanged = changed || (state.checkSelectionSearch != nil && state.changed)
          state.changed = state.changed || changed
          return .init(snapshot: state, output: output)
        },
      ),
      onFinish: { id, diagnostics in
        switch diagnostics.terminalOutcome {
        case .completed: runLog.debug("Run \(id) completed")
        case .cancelled: runLog.debug("Run \(id) cancelled")
        case .aborted: runLog.debug("Run \(id) aborted")
        case let .failed(stepID): runLog.debug("Run \(id) failed at \(stepID, privacy: .private)")
        }
      },
    )
  }

  private typealias DispatchStep = WorkflowRuntime.Executor<Action, RunState>.NestedDispatch

  private static func traced(_ dispatch: @escaping DispatchStep) -> DispatchStep {
    { step, request, context, runChild in
      guard let log = RunDiagnostics.active else { return try await dispatch(step, request, context, runChild) }

      let start = DispatchTime.now()
      let action = step.payload.diagnosticName
      log.record("dispatch action=\(action)", workflow: request.workflowID, step: step.metadata.id)
      do {
        let result = try await dispatch(step, request, context, runChild)
        log.record(
          "returned action=\(action) changed=\(result.snapshot.lastStepChanged)",
          step: step.metadata.id,
          since: start
        )
        return result
      } catch {
        let reason: String = switch error {
        case is CancellationError: "cancelled"
        case RunFailure.keyboardTargetChanged: "targetChanged"
        case RunFailure.staleConfiguration: "staleConfiguration"
        case HostInput.StaticTextFailure.submittedUnconfirmed: "submittedUnconfirmed"
        case let failure as HostInput.GuardedTextFailure: failure.rawValue
        case let failure as Spaces.Navigator.Failure: String(describing: failure)
        case let failure as ServiceIPC.Failure: failure.rawValue
        case let failure as AccessibilitySystem.Failure: "accessibility.\(failure.rawAXStatus ?? 0)"
        default: String(describing: type(of: error))
        }
        log.record("failed action=\(action) reason=\(reason)", step: step.metadata.id, since: start)
        throw error
      }
    }
  }

  private static func notifying(
    using present: @escaping @MainActor (String, SavedCommandNotification.Event) -> Bool,
    dispatch: @escaping DispatchStep,
  ) -> DispatchStep {
    traced { step, request, context, runChild in
      try context.snapshot.validateRun()
      let metadata = step.metadata
      guard metadata.notification != nil else { return try await dispatch(step, request, context, runChild) }

      if case .keyboardTrigger = request.origin, case .text = step.payload {
        let result = try await dispatch(step, request, context, runChild)
        try Task.checkCancellation()
        try context.snapshot.validateRun()
        if result.snapshot.lastStepChanged { _ = present(metadata.id, .success(metadata.name)) }
        return result
      }

      var showedRunning = false
      let pending = Task { @MainActor in
        try await Task.sleep(for: .milliseconds(500))
        try context.snapshot.validateRun()
        showedRunning = present(metadata.id, .running)
      }
      defer { pending.cancel() }
      do {
        let result = try await dispatch(step, request, context, runChild)
        try Task.checkCancellation()
        try context.snapshot.validateRun()
        switch step.payload {
        case .menuBar, .originalMenuBar, .text:
          guard result.snapshot.lastStepChanged else {
            if showedRunning { _ = present(metadata.id, .dismiss) }
            return result
          }

        default: break
        }
        _ = present(metadata.id, .success(result.output.isEmpty ? metadata.name : result.output))
        return result
      } catch {
        if Task.isCancelled || error is CancellationError || (try? context.snapshot.validateRun()) == nil {
          if showedRunning { _ = present(metadata.id, .dismiss) }
        } else if case InlineShellLaunchFailure.dispatch = error {
          _ = present(metadata.id, .failure("Shell command failed"))
        } else {
          _ = present(metadata.id, .failure(error.localizedDescription))
        }
        throw error
      }
    }
  }

  static func executeMenuBar(
    _ command: Command.MenuBar, origin: WorkflowRuntime.Origin, hasPinnedInputTarget: Bool,
    originalFrontmostApplication: NSRunningApplication?,
    runNamed: @MainActor () async throws -> Bool,
    runInOriginal: @MainActor (NSRunningApplication) async throws -> Bool,
  ) async throws -> Bool {
    guard origin == .manual else { throw ServiceIPC.Failure.unsupportedWorkflow }

    if command.application != nil, !hasPinnedInputTarget { return try await runNamed() }
    guard let originalFrontmostApplication else { return false }

    return try await runInOriginal(originalFrontmostApplication)
  }

  func run(
    _ id: String,
    origin: WorkflowRuntime.Origin = .manual,
    activationIsCurrent: ApplicationActivation.TargetCheck? = nil,
    editorSnapshot: (ConfigurationLocation, Data)? = nil,
    cliLocation: ConfigurationLocation? = nil,
    keyboardShell: (ConfigurationLocation, InlineShellApproval.Review)? = nil,
    matchedApplication: NSRunningApplication? = nil,
    matchedWindowID: CGWindowID? = nil,
    inactiveGeneration: UUID? = nil,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    let source = switch origin {
    case .manual: editorSnapshot == nil ? "manual" : "editor"
    case .keyboardTrigger: "keyboard"
    case .applicationTrigger: "application"
    }
    return try await RunDiagnostics.trace(source, workflow: id) { () async throws(ServiceIPC.Failure) in
      try await .init(self.runWorkflow(
        id, origin: origin, activationIsCurrent: activationIsCurrent, editorSnapshot: editorSnapshot,
        cliLocation: cliLocation,
        keyboardShell: keyboardShell, matchedApplication: matchedApplication, matchedWindowID: matchedWindowID,
        inactiveGeneration: inactiveGeneration,
      ))
    }.outcome
  }

  private func runWorkflow(
    _ id: String, origin: WorkflowRuntime.Origin, activationIsCurrent: ApplicationActivation.TargetCheck?,
    editorSnapshot: (ConfigurationLocation, Data)?, cliLocation: ConfigurationLocation?,
    keyboardShell: (ConfigurationLocation, InlineShellApproval.Review)?, matchedApplication: NSRunningApplication?,
    matchedWindowID: CGWindowID?, inactiveGeneration: UUID?,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    if origin == .manual, Task.isCancelled { throw .runCancelled }
    guard let workflowSession else { throw .workflowsPaused }
    guard let configuration else { throw .noConfigurationSnapshot }
    guard !configurationReloadFailed else { throw .staleConfiguration }

    var savedRun = SavedRun(session: workflowSession, revision: configurationRevision)

    if let (location, digest) = editorSnapshot {
      guard location.isDefault, location.snapshotDigest(for: configuration.source) == digest,
            (try? ConfigurationReader.read(from: location.url)) == configuration.source
      else { throw .configurationMismatch }
    }
    guard let file = configuration.file else { throw .activationReviewRequired }

    let fromEditor = editorSnapshot != nil

    func savedWorkflow(_ id: String) throws(ServiceIPC.Failure) -> ConfigurationDocument.Workflow {
      do {
        return try file.workflowForRun(id)
      } catch {
        throw Self.failure(for: error)
      }
    }

    var workflow = try savedWorkflow(id)
    var support = file.executionSupport(for: workflow)
    let companion: Command.Application?
    if case let .applicationTrigger(bundle, context) = origin {
      guard let route = file.applicationActivation(), route.workflowID == id,
            route.bundleIdentifier == bundle, route.contexts.contains(context) else { throw .unsupportedWorkflow }

      companion = route.companion
      savedRun.activationIsCurrent = activationIsCurrent
    } else {
      companion = nil
    }
    if case let .keyboardTrigger(pid) = origin, let matchedApplication {
      guard let current = frontmostApplication(), current == matchedApplication,
            matchedApplication.processIdentifier == pid, isApplicationRunning(matchedApplication) else { return .noOp }
    }
    let fromOriginalBinding: Bool
    if case .keyboardTrigger = origin, workflow.importedKeyboardRoute != nil {
      fromOriginalBinding = true
    } else if case .keyboardTrigger = origin, workflow.reviewedOriginalKeyCode != nil {
      guard file.keyboardActivations().contains(where: { $0.originalKey != nil && $0.workflowID == id }) else {
        throw .unsupportedWorkflow
      }

      fromOriginalBinding = true
    } else {
      fromOriginalBinding = false
    }
    if fromEditor, let blocker = support.editorRunBlocker { throw Self.failure(for: blocker) }

    let isReplay: Bool
    if case .repeatLastWorkflow = support {
      switch origin {
      case .manual: break
      case .keyboardTrigger where workflow.keyboardActivation != nil: break
      case .keyboardTrigger where fromOriginalBinding: break
      default: throw .unsupportedWorkflow
      }
      guard let lastWorkflowID = repeatHistory.workflowID else {
        RunDiagnostics.active?.record("repeat empty")
        return .noOp
      }

      RunDiagnostics.active?.record("repeat target", workflow: lastWorkflowID)

      workflow = try savedWorkflow(lastWorkflowID)
      support = file.executionSupport(for: workflow)
      if case let .keyboardTrigger(pid) = origin, case let .steps(steps) = support,
         let step = Self.keyboardReplayStep(steps, workflow: workflow) {
        guard let app = matchedApplication ?? frontmostApplication(), app.processIdentifier == pid,
              let bundle = app.bundleIdentifier, !secureInput() else { return .noOp }

        // Repeat and its target have independent approvals and application scopes.
        guard permitsKeyboardReplay(id, in: file, bundle: bundle),
              let target = cachedOriginalRoute(workflow.id, in: file), target == workflow.importedKeyboardRoute,
              target.matchesScope(bundle) else { throw .unsupportedWorkflow }
        guard app.launchDate != nil || target.reviewedResize != nil else { return .noOp }

        var windowID: CGWindowID?
        if target.reviewedResize != nil {
          guard hasAccessibility() else { throw .accessibilityRequired }
          guard let window = try? await focusedWindow(app), window.id != 0, window.matches(app),
                repeatHistory.workflowID == workflow.id, !configurationReloadFailed, !secureInput(),
                originalRoutes?.layout.isCurrent == true, !Task.isCancelled else { return .noOp }

          windowID = window.id
        }
        return try await execute(
          [step], id: workflow.id, lane: .serial, origin: origin,
          savedRun: savedRun, matchedApplication: app,
          matchedWindowID: windowID, guardedPlayback: step.payload.postsInput,
        ).outcome
      }
      guard workflow.hasOnlyRepeatableCommands,
            origin == .manual || support.supportsKeyboardActivation else { throw .unsupportedWorkflow }

      isReplay = true
    } else {
      isReplay = false
    }
    if let (location, review) = keyboardShell, let handoff = review.copyHandoff {
      guard case let .keyboardTrigger(pid) = origin, !fromOriginalBinding, !fromEditor, !isReplay,
            review.authorizesKeyboardCommand(handoff.start.meta.id, workflow: id, in: configuration),
            let app = frontmostApplication(), app.processIdentifier == pid,
            let bundle = app.bundleIdentifier,
            review.binding?.matchesScope(bundle) == true else { throw .unsupportedWorkflow }

      let approval = ApprovedInlineShell(review: review, location: location, revision: configuration.source)
      return try await execute(
        [
          .init(metadata: handoff.start.meta, payload: .literalInlineShell(approval)),
          .init(metadata: handoff.copy.meta, payload: .keyboardSequence(handoff.copy)),
          .init(metadata: handoff.finish.meta, payload: .literalInlineShell(approval))
        ],
        id: id, lane: .serial, origin: origin,
        savedRun: savedRun,
        inlineShellApprovals: [approval], matchedApplication: app,
      ).outcome
    }
    if let route = workflow.importedKeyboardRoute, route.modeLaunch != nil {
      guard fromOriginalBinding, !fromEditor, !isReplay, keyboardShell == nil, let matchedApplication,
            matchedApplication.launchDate != nil,
            let configurationID = file.configurations.first?.id, let modeID = route.requiredModeID,
            cachedOriginalRoute(id, in: file) == route,
            let layout = originalRoutes?.layout else { throw .unsupportedWorkflow }

      let mode = LegacyUserModeState.Key(configurationID: configurationID, modeID: modeID)
      let revision = configurationRevision
      guard let generation = legacyUserModes.generation(mode, enabled: true),
            try await runGate.acquire(.rejectIfBusy) else { return .noOp }

      defer { runGate.release() }
      let delivery = keystrokeDelivery()
      var expected = matchedApplication
      func current(_ enabled: Bool) -> UUID? {
        guard self.workflowSession == workflowSession, configurationRevision == revision, !configurationReloadFailed,
              !runGate.isStopped, layout.isCurrent, !secureInput(), hasAccessibility(), canPost(),
              isApplicationRunning(expected), frontmostApplication() == expected else { return nil }

        return legacyUserModes.generation(mode, enabled: enabled)
      }
      do {
        let outcome = try await GuardedApplicationLaunch.dispatch(
          workflow, layout: layout, enabled: true, generation: generation,
          current: current, registrations: modeHost.registrations, running: modeHost.running,
          deadline: .now + .seconds(7),
          tap: { key in
            try self.modeHost.tap(key, matchedApplication, delivery)
            return true
          }, launchAndWait: { url, activates, deadline in
            guard let result = try await self.modeHost.open(url, activates, deadline) else { return nil }

            if activates {
              guard let front = self.frontmostApplication(), front.processIdentifier == result.pid,
                    front.launchDate == result.launched else { return nil }

              expected = front
            }
            return result
          },
        )
        return outcome == .completed ? .succeeded : .noOp
      } catch { return .noOp }
    }
    if fromOriginalBinding, let route = workflow.importedKeyboardRoute,
       route.desktopFallback != nil || workflow.commands
         .contains(where: { if case .navigation = $0.content { true } else { false } }) {
      guard cachedOriginalRoute(id, in: file) == route else { throw .unsupportedWorkflow }

      let override = originalRoutes?.routes.values.first { $0.modeLaunch?.ownerID == id }
      if let action = route.desktopFallback?.action ?? override?.modeLaunch?.action,
         let inactive = route.desktopFallback?.inactiveModeID ?? override?.requiredModeID {
        guard !fromEditor, !isReplay, keyboardShell == nil, let matchedApplication,
              matchedApplication.launchDate != nil,
              let configurationID = file.configurations.first?.id,
              let row = workflow.commands.first else { throw .unsupportedWorkflow }

        return try await execute(
          [.init(metadata: .init(id: row.id), payload: Self.navigationAction(action))],
          id: id, lane: .serial, origin: origin, savedRun: savedRun,
          matchedApplication: matchedApplication, requiredMode: .init(
            configurationID: configurationID,
            modeID: inactive
          ),
          modeEnabled: false,
        ).outcome
      }
    }
    if fromOriginalBinding, let route = workflow.importedKeyboardRoute,
       route.windowSwitcherDigest != nil || route.navigationMacro != nil {
      guard !fromEditor, !isReplay, keyboardShell == nil, let matchedApplication, matchedApplication.launchDate != nil,
            let bundle = matchedApplication.bundleIdentifier, route.matchesScope(bundle),
            cachedOriginalRoute(id, in: file) == route else { throw .unsupportedWorkflow }

      if let macroPanel {
        macroPanel.dismiss()
        return .noOp
      }
      guard !openingMacros else { return .noOp }

      if let windowSwitcher, windowSwitcher.isVisible {
        windowSwitcher.dismiss()
        return .noOp
      }
      if !Task.isCancelled { runGate.interruptSearch() }
      let revision = configurationRevision
      let current = { [weak self] in
        guard let self else { return false }

        return self.workflowSession == workflowSession && configurationRevision == revision &&
          runGate.canAcquireImmediately && !configurationReloadFailed && originalRoutes?.layout.isCurrent == true &&
          hasAccessibility() && canPost() && !secureInput()
      }
      guard !Task.isCancelled, current() else { return .noOp }

      if let macro = route.navigationMacro {
        guard let matchedWindowID, matchedWindowID != 0 else { throw .unsupportedWorkflow }

        openingMacros = true
        defer { openingMacros = false }
        let valid = { [weak self] in
          current() && self?.frontmostApplication() == matchedApplication && !matchedApplication.isTerminated
        }
        do {
          macroPanel = try await presentMacros(macros, macro.remove, matchedApplication, matchedWindowID, valid)
        } catch { return .noOp }
        macroPanel?.onDismiss = { [weak self] in self?.macroPanel = nil }
        guard valid(), !Task.isCancelled else {
          macroPanel?.dismiss()
          return .noOp
        }

        return macroPanel == nil ? .noOp : .succeeded
      }
      windowSwitcher = presentSwitcher(matchedApplication, current)
      windowSwitcher?.onDismiss = { [weak self] in self?.windowSwitcher = nil }
      return .succeeded
    }
    if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let pair = route.modeSwitch {
      guard !fromEditor, !isReplay, let matchedApplication, let date = matchedApplication.launchDate,
            frontmostApplication()?.launchDate == date, let bundle = matchedApplication.bundleIdentifier,
            route.matchesScope(bundle), cachedOriginalRoute(id, in: file) == route,
            let configurationID = file.configurations.first?.id else { throw .unsupportedWorkflow }
      guard !Task.isCancelled else { return .noOp }

      runGate.interruptSearch()
      guard runGate.canAcquireImmediately else { return .noOp }

      // Publish the two ordered session edits together, never a half-switched state.
      var next = legacyUserModes
      let key = LegacyUserModeState.Key(configurationID: configurationID, modeID: pair.toggleID)
      do {
        try next.apply(.toggle, to: key)
        try next.apply(.disable, to: .init(configurationID: configurationID, modeID: pair.disableID))
      } catch { throw .unsupportedWorkflow }
      legacyUserModes = next
      let output = ServiceWorkflowValues.legacyUserModeOutput(
        .toggle,
        name: pair.notification.name,
        isEnabled: next.enabledModes.contains(key)
      )
      _ = presentNotification(pair.notification.id, .success(output))
      return .succeeded
    }
    if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let digest = route.menuNoticeDigest {
      guard !fromEditor, !isReplay, keyboardShell == nil, let matchedApplication, matchedApplication.launchDate != nil,
            let bundle = matchedApplication.bundleIdentifier, route.matchesScope(bundle), cachedOriginalRoute(
              id,
              in: file
            ) == route,
            let notice = workflow.originalNotifiedMenu, notice.digest == digest else { throw .unsupportedWorkflow }

      return try await execute(
        [.init(metadata: notice.menu.meta, payload: .originalMenuBar(notice.menu))],
        id: id, lane: .serial, origin: origin, savedRun: savedRun,
        matchedApplication: matchedApplication,
      ).outcome
    }
    // These archived UI plans are keyboard-only and require an exact reviewed marker.
    if fromOriginalBinding, let route = workflow.importedKeyboardRoute,
       route.sheetHandoff != nil || route.buttonPredicate != nil {
      guard !fromEditor, !isReplay, let matchedApplication, matchedApplication.launchDate != nil,
            let matchedWindowID, matchedWindowID != 0, let bundle = matchedApplication.bundleIdentifier,
            route.matchesScope(bundle), cachedOriginalRoute(id, in: file) == route else { throw .unsupportedWorkflow }

      if let predicate = route.buttonPredicate, let row = workflow.commands.first {
        return try await execute(
          [.init(metadata: .init(id: row.id), payload: .buttonPredicate(predicate))],
          id: id, lane: .concurrent, origin: origin, savedRun: savedRun,
          matchedApplication: matchedApplication, matchedWindowID: matchedWindowID,
        ).outcome
      }
      guard let sheet = route.sheetHandoff else { throw .unsupportedWorkflow }

      return try await execute(
        [
          .init(metadata: sheet.menu.meta, payload: .originalMenuBar(sheet.menu)),
          .init(metadata: sheet.button.meta, payload: .uiElement(sheet.button))
        ],
        id: id, lane: workflow.execution == "concurrent" ? .concurrent : .serial, origin: origin,
        savedRun: savedRun,
        matchedApplication: matchedApplication, matchedWindowID: matchedWindowID,
      ).outcome
    }
    if fromOriginalBinding, !isReplay, !fromEditor, let route = workflow.importedKeyboardRoute,
       route.isStandalonePlayback, let sequence = route.generatedKeyboardSequence, sequence.meta.notification != nil,
       case .unsupported = workflow.commands.first?.content, cachedOriginalRoute(id, in: file) == route {
      // Older imports retained notified playback as opaque data. Keep manual execution unavailable.
      support = .steps([.keyboardSequence(sequence)])
    }
    if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let review = route.wrapperOpen {
      guard !fromEditor, !isReplay, keyboardShell == nil, let matchedApplication, matchedApplication.launchDate != nil,
            let bundle = matchedApplication.bundleIdentifier, route.matchesScope(bundle),
            route.claimsSharedPrefix == true,
            cachedOriginalRoute(id, in: file) == route,
            let row = workflow.commands.first(where: \.isEffectivelyEnabled) else { throw .unsupportedWorkflow }

      return try await execute(
        [.init(metadata: .init(id: row.id), payload: .wrapperOpen(review))],
        id: id,
        lane: .serial,
        origin: origin,
        savedRun: savedRun,
        matchedApplication: matchedApplication,
        guardedPlayback: true
      ).outcome
    }
    guard case let .steps(supported) = support else { throw .unsupportedWorkflow }

    if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let mode = route.disableModeID {
      guard !fromEditor, !isReplay, let matchedApplication, matchedApplication.launchDate != nil,
            let bundle = matchedApplication.bundleIdentifier, route.matchesScope(bundle),
            cachedOriginalRoute(id, in: file) == route, supported.count == 1,
            case let .legacyUserMode(.disable, configurationID, modeID, _) = supported[0],
            modeID == mode else { throw .unsupportedWorkflow }

      let key = LegacyUserModeState.Key(configurationID: configurationID, modeID: modeID)
      guard !Task.isCancelled, legacyUserModes.enabledModes.contains(key) else { return .noOp }

      runGate.interruptSearch()
      guard runGate.canAcquireImmediately else { return .noOp }

      do {
        return try legacyUserModes.apply(.disable, to: key) ? .succeeded : .noOp
      } catch { throw .unsupportedWorkflow }
    }
    let windowSteps: [WorkflowRuntime.Step<Action>]?
    if case .keyboardTrigger = origin,
       let route = workflow.importedKeyboardRoute,
       route.reviewedButton != nil || route.reviewedResize != nil || route.reviewedTidy != nil {
      guard let matchedApplication, let matchedWindowID, matchedWindowID != 0,
            !fromEditor, !isReplay,
            supported.count == (route.followUpButton == nil ? 1 : 2) + (route.remainingResizes?.count ?? 0),
            cachedOriginalRoute(id, in: file) == route,
            let bundle = matchedApplication.bundleIdentifier, route.matchesScope(bundle),
            let current = frontmostApplication(), current == matchedApplication,
            WindowFocusTarget(
              id: matchedWindowID,
              pid: matchedApplication.processIdentifier,
              launchDate: matchedApplication.launchDate,
              undatedApplication: route.reviewedResize != nil || route.reviewedTidy != nil ? matchedApplication : nil
            ).matches(current),
            isApplicationRunning(matchedApplication)
      else { throw .unsupportedWorkflow }

      switch supported[0] {
      case var .uiElement(button):
        button.searchScope = route.reviewedButton?.searchScope
        button.preferredSidebarRow = route.reviewedButton?.preferredSidebarRow
        guard button.isValid, button == route.reviewedButton else { throw .unsupportedWorkflow }

        var presses = [WorkflowRuntime.Step<Action>(metadata: button.meta, payload: .uiElement(button))]
        if let next = route.followUpButton {
          guard case let .uiElement(second) = supported[1], second == next else { throw .unsupportedWorkflow }

          presses.append(.init(metadata: second.meta, payload: .uiElement(second)))
        }
        windowSteps = presses
      case let .windowTidy(tidy) where tidy == route.reviewedTidy:
        windowSteps = [.init(metadata: tidy.meta, payload: .tidy(tidy))]
      case .windowManagement:
        guard let resize = Self.resizeStep(supported, route: route) else { throw .unsupportedWorkflow }

        windowSteps = [resize]
      default: throw .unsupportedWorkflow
      }
    } else {
      windowSteps = nil
    }

    let keyboardPair = fromOriginalBinding && !isReplay && workflow.importedKeyboardRoute?.keyboardPairDigest != nil
    var requiredMode: LegacyUserModeState.Key?
    if let inactiveGeneration {
      guard fromOriginalBinding, !fromEditor, !isReplay, keyboardShell == nil, matchedApplication?.launchDate != nil,
            let config = file.configurations.first, cachedOriginalRoutes(in: file) != nil,
            let fallback = originalRoutes?.inactive[id],
            fallback.route == workflow.importedKeyboardRoute,
            fallback.route.replacement == nil else { throw .unsupportedWorkflow }

      let key = LegacyUserModeState.Key(configurationID: config.id, modeID: fallback.mode)
      guard legacyUserModes.generation(key, enabled: false) == inactiveGeneration else { return .noOp }

      requiredMode = key
    }
    if keyboardPair, let mode = workflow.importedKeyboardRoute?.requiredModeID {
      guard let configurationID = file.configurations.first?.id else { throw .unsupportedWorkflow }

      requiredMode = .init(configurationID: configurationID, modeID: mode)
    }
    let guardedPlayback = fromOriginalBinding && !isReplay &&
      (workflow.importedKeyboardRoute?.isStandalonePlayback == true || workflow.importedKeyboardRoute?
        .guardedSharedPlayback == true || workflow.importedKeyboardRoute?.relocatedOpen != nil)
    if fromOriginalBinding, let route = workflow.importedKeyboardRoute,
       keyboardPair || route.keyTap != nil || route.generatedKeyboardSequence != nil || route
         .application != nil || route.switchSpaceBundleIdentifier != nil ||
         route.systemAction != nil || route.applicationMenu != nil || route.textDigest != nil || workflow
         .originalOpenDestination != nil || workflow.originalMenuBar != nil {
      let routeMatches = if inactiveGeneration != nil {
        originalRoutes?.inactive[id]?.route == route
      } else if keyboardPair || route.generatedKeyboardSequence != nil || route.textDigest != nil {
        cachedOriginalRoute(id, in: file) == route
      } else {
        (try? KeyCodeSystem.Layout.LegacyShortcutLookup.current())
          .map { file.approvedImportedKeyboardRoutes(layout: $0)[id] == route } ?? false
      }
      let currentBundle = (matchedApplication ?? frontmostApplication())?.bundleIdentifier
      let bundleMatches = currentBundle
        .map { route.allowedBundles.isEmpty || route.allowedBundles.contains($0) } ?? false
      let bundleExcluded = currentBundle.map { route.excludedBundleIdentifiers?.contains($0) == true } ?? true
      guard routeMatches, bundleMatches, !bundleExcluded else {
        throw .unsupportedWorkflow
      }
    }

    let steps: [WorkflowRuntime.Step<Action>]
    if let companion {
      steps = [.init(metadata: companion.meta, payload: .originalApplicationOpen(companion))]
    } else if let (location, review) = keyboardShell {
      guard case let .keyboardTrigger(pid) = origin, !fromOriginalBinding, !fromEditor, !isReplay,
            supported.count == 1, let row = workflow.commands.first?.id,
            review.authorizesKeyboardCommand(row, workflow: id, in: configuration),
            let app = frontmostApplication(), app.processIdentifier == pid,
            let bundle = app.bundleIdentifier,
            review.binding?.matchesScope(bundle) == true else { throw .unsupportedWorkflow }

      let approval = ApprovedInlineShell(review: review, location: location, revision: configuration.source)
      switch supported[0] {
      case let .shortcut(command)
        where review.shortcutID != nil && review.shortcutID == UUID(uuidString: command.shortcutIdentifier):
        guard app.launchDate != nil, review.shortcutLayout?.isCurrent == true,
              InlineShellApproval.isApproved(review, at: location) else { throw .staleConfiguration }

        return try await execute(
          [.init(metadata: command.meta, payload: .keyboardShortcut(approval))], id: id, lane: .concurrent,
          origin: origin,
          savedRun: savedRun, matchedApplication: app,
        ).outcome
      case let .literalInlineShell(command, owner, commandID)
        where owner == id && commandID == row && !review.isKeyboardAppleScript:
        steps = [.init(metadata: command.meta, payload: .literalInlineShell(approval))]
      case let .appleScript(command) where review.isKeyboardAppleScript && command.id == row:
        if review.compiledAppleScript != nil {
          guard app.launchDate != nil, case .path = command.source else { throw .unsupportedWorkflow }
        }
        steps = [.init(metadata: command.meta, payload: .appleScript(command, approval: approval))]
      default: throw .unsupportedWorkflow
      }
    } else if let windowSteps {
      steps = windowSteps
    } else if fromOriginalBinding, let key = workflow.importedKeyboardRoute?.keyTap {
      let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      guard let layout, workflow.originalKeyTap(layout: layout) == key,
            supported.count == 1,
            case let .keyboardSequence(sequence) = supported[0] else { throw .unsupportedWorkflow }

      // v3's single enabled keyboard-command path bypasses the command scheduler and its delay.
      var meta = sequence.meta
      meta.delay = nil
      steps = [.init(metadata: meta, payload: .originalKeyTap(key))]
    } else if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let review = route.relocatedOpen {
      guard !fromEditor, !isReplay, matchedApplication?.launchDate != nil,
            let bundle = matchedApplication?.bundleIdentifier,
            route.matchesScope(bundle), cachedOriginalRoute(id, in: file) == route else { throw .unsupportedWorkflow }

      steps = [.init(metadata: review.command.meta, payload: .relocatedOpen(review))]
    } else if fromOriginalBinding, let command = workflow.importedKeyboardRoute?.application {
      guard !isReplay, command == workflow.originalHideApplication else { throw .unsupportedWorkflow }

      if workflow.importedKeyboardRoute?.isStandaloneHide == true {
        guard matchedApplication?.launchDate != nil,
              matchedApplication?.bundleIdentifier == command.application.bundleIdentifier,
              !secureInput() else { return .noOp }
      }

      steps = [.init(metadata: command.meta, payload: .originalHide(command))]
    } else if fromOriginalBinding, let target = workflow.importedKeyboardRoute?.switchSpaceBundleIdentifier {
      guard let command = workflow.originalSwitchSpaceApplication,
            command.application.bundleIdentifier == target else { throw .unsupportedWorkflow }

      if workflow.importedKeyboardRoute?.claimsSharedPrefix == true {
        guard Self.hasSavedApplication(command) else { throw .unsupportedWorkflow }

        steps = [.init(metadata: command.meta, payload: .originalApplicationOpen(command, requiresRegisteredURL: true))]
      } else {
        steps = [.init(
          metadata: command.meta,
          payload: .application(.open, bundleID: target, modifiers: [.switchSpace])
        )]
      }
    } else if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let bridge = route.spaceBridge {
      guard !fromEditor, !isReplay, keyboardShell == nil, matchedApplication?.launchDate != nil,
            cachedOriginalRoute(id, in: file) == route,
            let row = workflow.commands.first else { throw .unsupportedWorkflow }

      steps = [.init(metadata: .init(id: row.id), payload: Self.navigationAction(bridge.action))]
    } else if fromOriginalBinding, let route = workflow.importedKeyboardRoute, route.focusBridge != nil {
      guard !fromEditor, !isReplay, keyboardShell == nil, matchedApplication?.launchDate != nil,
            cachedOriginalRoute(id, in: file) == route, let kind = route.windowFocusKind,
            let row = workflow.commands.first else { throw .unsupportedWorkflow }

      steps = [.init(metadata: .init(id: row.id), payload: .focus(kind))]
    } else if fromOriginalBinding, let route = workflow.importedKeyboardRoute,
              let meta = route.sharedDismissal ?? route.sharedOpenNotification ?? route.sharedOpenNotificationDetails {
      guard !isReplay, matchedApplication?.launchDate != nil, let bundle = matchedApplication?.bundleIdentifier,
            route.matchesScope(bundle),
            cachedOriginalRoute(id, in: file) == route else { throw .unsupportedWorkflow }

      let action: SystemCommand.Action = route
        .sharedDismissal != nil ? .dismissNotification :
        (route.sharedOpenNotification != nil ? .openNotification : .openNotificationDetails)
      steps = [.init(metadata: meta, payload: .notification(action))]
    } else if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let action = route.systemAction {
      guard !route.peeksLastApplication, !isReplay, let original = workflow.originalSystemAction,
            action == original.kind,
            let effect = SystemCommand.Action(rawValue: action) else { throw .unsupportedWorkflow }

      if route.claimsSharedPrefix == true {
        // Window actions can pin the live application even when macOS omits its launch date.
        guard let matchedApplication,
              matchedApplication
                .launchDate != nil || effect == .fillAllOpenWindows || effect == .minimizeAllOpenWindows,
              RunState.Target(application: matchedApplication).matches(frontmostApplication())
        else { throw .unsupportedWorkflow }
      }

      steps = [.init(metadata: original.meta, payload: .originalSystem(effect))]
    } else if fromOriginalBinding, !isReplay, workflow.importedKeyboardRoute != nil,
              let focus = workflow.importedOriginalWindowFocus {
      guard let route = cachedOriginalRoute(id, in: file),
            let bundle = frontmostApplication()?.bundleIdentifier,
            route.allowedBundles.isEmpty || route.allowedBundles.contains(bundle),
            route.excludedBundleIdentifiers?.contains(bundle) != true,
            let selection = ServiceWindowCommands.SavedFocus(focus.kind) else { throw .unsupportedWorkflow }

      steps = [.init(metadata: focus.meta, payload: .originalWindowFocus(selection))]
    } else if fromOriginalBinding, !isReplay, let pair = workflow.importedKeyboardRoute?.applicationMenu {
      guard workflow.importedKeyboardRoute?.claimsSharedPrefix == true else { throw .unsupportedWorkflow }

      steps = [
        .init(metadata: pair.open.meta, payload: .launchForHandoff(pair.open)),
        .init(metadata: pair.menu.meta, payload: .originalMenuBar(pair.menu))
      ]
    } else if keyboardPair, supported.count == 2, case let .menuBar(menu) = supported[0],
              case let .windowTiling(tile) = supported[1] {
      guard matchedApplication?.launchDate != nil else { throw .unsupportedWorkflow }

      steps = [.init(metadata: menu.meta, payload: .menuAndTileNewWindow(menu, tile.kind))]
    } else if keyboardPair {
      let search = workflow.importedKeyboardRoute?.searchFieldText
      let selectionSearch = workflow.importedKeyboardRoute?.serialSelectionSearch == true
      guard matchedApplication?.launchDate != nil,
            (2 ... 3).contains(supported.count) || (supported.count == 4 && (search != nil || selectionSearch))
      else { throw .unsupportedWorkflow }

      steps = try supported.enumerated().map { index, step throws(ServiceIPC.Failure) in
        switch step {
        case let .application(command) where supported.count == 2 && index == 0: .init(
            metadata: command.meta,
            payload: .launchForHandoff(command)
          )
        case let .menuBar(menu)
          where supported.count == 2 || search != nil || selectionSearch || workflow.importedKeyboardRoute?
          .concurrentMenus == true: .init(
            metadata: menu.meta,
            payload: .originalMenuBar(menu)
          )
        case let .text(text) where supported.count == 2 && index == 0: .init(metadata: text.meta, payload: .text(text))
        case let .text(text) where index > 0 && search == text.input:
          .init(metadata: text.meta, payload: .searchFieldText(text.input))
        case let .keyboardSequence(keys): .init(metadata: keys.meta, payload: .keyboardSequence(keys))
        default: throw .unsupportedWorkflow
        }
      }
    } else if fromOriginalBinding, !isReplay, workflow.importedKeyboardRoute?.textDigest != nil {
      guard matchedApplication != nil, supported.count == 1,
            case let .text(text) = supported[0] else { throw .unsupportedWorkflow }

      steps = [.init(metadata: text.meta, payload: .text(text))]
    } else if fromOriginalBinding, !isReplay, workflow.importedKeyboardRoute != nil,
              let menu = workflow.originalMenuBar {
      steps = [.init(metadata: menu.meta, payload: .originalMenuBar(menu))]
    } else if fromOriginalBinding, !isReplay, workflow.importedKeyboardRoute != nil,
              let command = workflow.originalOpenDestination {
      steps = [.init(metadata: command.meta, payload: .originalOpen(command))]
    } else if fromOriginalBinding, !isReplay, let sequence = workflow.importedKeyboardRoute?.generatedKeyboardSequence {
      // Repeating playback belongs to the physical press and release, never a queued tap.
      guard !guardedPlayback ||
        (matchedApplication != nil && workflow.importedKeyboardRoute?.usesPlaybackEdges == false)
      else { throw .unsupportedWorkflow }

      let action = workflow.importedKeyboardRoute?.newWindowTiling
        .map { Action.openAndTileNewWindow(sequence, $0) } ?? .keyboardSequence(sequence)
      steps = [.init(metadata: sequence.meta, payload: action)]
    } else if fromOriginalBinding, !isReplay, let route = workflow.importedKeyboardRoute, route.keys.count > 1,
              let command = workflow.originalApplicationSequenceOpen,
              route.claimsSharedPrefix == true || !command.modifiers.isEmpty {
      guard let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current(),
            file.approvedImportedKeyboardRoutes(layout: layout)[id] == route,
            let bundle = frontmostApplication()?.bundleIdentifier, route.matchesScope(bundle),
            Self.hasSavedApplication(command, requiresRegisteredURL: false) else { throw .unsupportedWorkflow }

      steps = [.init(metadata: command.meta, payload: .originalApplicationOpen(command))]
    } else if fromOriginalBinding,
              isReplay || workflow.importedKeyboardRoute == nil || !workflow.hasNativeImportedKeyboardAction {
      guard supported.count == 1, let original = workflow.reviewedOriginalOpen else { throw .unsupportedWorkflow }

      steps = [.init(
        metadata: original.command.meta,
        payload: .originalApplication(original.url, bundleID: original.command.application.bundleIdentifier)
      )]
    } else {
      steps = try Self
        .makeSteps(supported, workflowID: workflow.id) { workflowID, commandID throws(ServiceIPC.Failure) in
          guard origin == .manual, !fromEditor, !isReplay, let cliLocation,
                cliLocation.isDefault, cliLocation.url.isFileURL else { throw .unsupportedWorkflow }

          return try ApprovedInlineShell(
            document: configuration, location: cliLocation, workflowID: workflowID, commandID: commandID,
          )
        }
    }
    let approvedKeyboardPlayback = if case .keyboardTrigger = origin, !isReplay,
                                      heldWorkflowIDs
                                        .contains(id) ||
                                        (fromOriginalBinding && workflow.importedKeyboardRoute?
                                          .generatedKeyboardSequence != nil),
                                      steps.count == 1, case .keyboardSequence = steps[0].payload {
      true
    } else { false }
    guard origin == .manual || windowSteps != nil || approvedKeyboardPlayback || keyboardPair || keyboardShell != nil ||
      !steps.contains(where: \.payload.requiresManualOrigin) else {
      throw .unsupportedWorkflow
    }

    let approvals = steps.flatMap(\.payload.inlineShellApprovals)
    savedRun.shouldRecord = switch origin {
    case .manual, .keyboardTrigger:
      inactiveGeneration == nil && !keyboardPair && !isReplay && approvals.isEmpty &&
        ((windowSteps == nil && !guardedPlayback && workflow.hasOnlyRepeatableCommands) ||
          (fromOriginalBinding && Self.keyboardReplayStep(supported, workflow: workflow) != nil))
    case .applicationTrigger: false
    }
    return try await execute(
      steps, id: workflow.id, lane: workflow.execution == "concurrent" ? .concurrent : .serial, origin: origin,
      savedRun: savedRun,
      inlineShellApprovals: approvals,
      matchedApplication: matchedApplication, matchedWindowID: windowSteps == nil ? nil : matchedWindowID,
      guardedPlayback: keyboardPair || guardedPlayback, requiredMode: requiredMode,
      modeEnabled: inactiveGeneration == nil,
    ).outcome
  }

  private static func failure(for blocker: ConfigurationFile.RunBlocker) -> ServiceIPC.Failure {
    switch blocker {
    case .pendingReview: .activationReviewRequired
    case .notFound: .workflowNotFound
    case .ambiguousID: .ambiguousWorkflowID
    case .disabled: .workflowDisabled
    case .unsupported: .unsupportedWorkflow
    case .requiresExternalContext: .editorWorkflowRequiresExternalContext
    }
  }

  private static func resizeStep(
    _ steps: [ConfigurationDocument.Workflow.ExecutionStep], route: ConfigurationFile.ImportedKeyboardRoute,
  ) -> WorkflowRuntime.Step<Action>? {
    guard let resize = route.reviewedResize else { return nil }

    let commands = [resize] + (route.remainingResizes ?? [])
    guard steps.count == commands.count else { return nil }

    for (step, command) in zip(steps, commands) {
      guard case let .windowManagement(current) = step, current == command else { return nil }
    }
    let action: Action = commands.count == 1 ? .management(resize.kind) : .resizeChain(commands.map(\.kind))
    return .init(metadata: resize.meta, payload: action)
  }

  private static func keyboardReplayStep(
    _ steps: [ConfigurationDocument.Workflow.ExecutionStep], workflow: ConfigurationDocument.Workflow,
  ) -> WorkflowRuntime.Step<Action>? {
    guard let route = workflow.importedKeyboardRoute, route.requiredModeID == nil,
          route.focusBridge == nil else { return nil }

    if route.reviewedResize != nil { return resizeStep(steps, route: route) }
    guard workflow.commands.count == 1, steps.count == 1 else { return nil }

    switch steps[0] {
    case let .navigation(action, metadata) where workflow.hasNativeImportedKeyboardAction:
      switch action {
      case .previousSpace, .lastFocusedWindow: return .init(metadata: metadata, payload: navigationAction(action))
      default: return nil
      }
    case let .windowFocus(kind, metadata) where workflow.hasNativeImportedKeyboardAction:
      guard kind == .moveFocusToPreviousWindowGlobal || kind == .moveFocusToPreviousWindowFront else { return nil }

      return .init(metadata: metadata, payload: .focus(kind))
    case let .keyboardSequence(sequence):
      guard route.isStandalonePlayback, !route.usesPlaybackEdges, route.playbackHoldDuration == nil,
            route.newWindowTiling == nil, sequence == route.generatedKeyboardSequence else { return nil }

      return .init(metadata: sequence.meta, payload: .keyboardSequence(sequence))
    case let .windowSystem(command):
      guard let system = workflow.originalSystemAction, route.systemAction == system.kind,
            let action = SystemCommand.Action(rawValue: system.kind),
            action == .fillAllOpenWindows || action == .minimizeAllOpenWindows else { return nil }

      return .init(metadata: command.meta, payload: .originalSystem(action))
    default: break
    }
    guard workflow.hasOnlyRepeatableCommands else { return nil }

    switch steps[0] {
    case let .openNotification(meta): return .init(metadata: meta, payload: .notification(.openNotification))
    case let .dismissNotification(meta): return .init(metadata: meta, payload: .notification(.dismissNotification))
    case .menuBar:
      guard let menu = workflow.originalMenuBar else { return nil }

      return .init(metadata: menu.meta, payload: .originalMenuBar(menu))
    case .windowFocus:
      guard let focus = workflow.importedOriginalWindowFocus,
            let selection = ServiceWindowCommands.SavedFocus(focus.kind) else { return nil }

      return .init(metadata: focus.meta, payload: .originalWindowFocus(selection))
    default: return nil
    }
  }

  private func permitsKeyboardReplay(_ id: String, in file: ConfigurationFile, bundle: String) -> Bool {
    if let route = cachedOriginalRoute(id, in: file) {
      return route.requiredModeID == nil && route.matchesScope(bundle)
    }
    return file.keyboardActivations().contains {
      $0.workflowID == id && $0.chord
        .modeID == nil && ($0.chord.bundleIdentifier == nil || $0.chord.bundleIdentifier == bundle)
        && !$0.excludedBundleIdentifiers.contains(bundle)
    }
  }

  private static func makeSteps(
    _ supported: [ConfigurationDocument.Workflow.ExecutionStep], workflowID: String,
    reviewInlineShell: (String, String) throws(ServiceIPC.Failure) -> ApprovedInlineShell,
  ) throws(ServiceIPC.Failure) -> [WorkflowRuntime.Step<Action>] {
    try supported.map { step throws(ServiceIPC.Failure) in
      switch step {
      case let .windowFocus(action, metadata): return .init(metadata: metadata, payload: .focus(action))
      case let .windowTiling(command): return .init(metadata: command.meta, payload: .tiling(command.kind))
      case let .windowManagement(command): return .init(metadata: command.meta, payload: .management(command.kind))
      case let .windowTidy(command): return .init(metadata: command.meta, payload: .tidy(command))
      case let .windowSystem(command): return .init(metadata: command.meta, payload: .bulk(command.kind))
      case let .dock(action, metadata):
        let effect: SystemCommand.Action = switch action {
        case .applicationWindows: .applicationWindows
        case .missionControl: .missionControl
        case .showDesktop: .showDesktop
        }
        return .init(metadata: metadata, payload: .savedSystem(effect))
      case let .showNotificationCenter(metadata):
        return .init(metadata: metadata, payload: .savedSystem(.showNotificationCenter))
      case let .navigation(action, metadata): return .init(metadata: metadata, payload: Self.navigationAction(action))
      case let .dismissNotification(metadata): return .init(
          metadata: metadata,
          payload: .notification(.dismissNotification)
        )
      case let .openNotification(metadata): return .init(metadata: metadata, payload: .notification(.openNotification))
      case let .openNotificationDetails(metadata): return .init(
          metadata: metadata,
          payload: .notification(.openNotificationDetails)
        )
      case let .inputSource(command): return .init(metadata: command.meta, payload: .inputSource(command))
      case let .keyboardSequence(sequence): return .init(metadata: sequence.meta, payload: .keyboardSequence(sequence))
      case let .open(command):
        return .init(metadata: command.meta, payload: .open(command))
      case let .application(command):
        return .init(metadata: command.meta, payload: .application(
          command.action, bundleID: command.application.bundleIdentifier, modifiers: command.modifiers,
        ))
      case let .text(insertion):
        return .init(metadata: insertion.meta, payload: .text(insertion))
      case let .shortcut(command):
        guard let id = UUID(uuidString: command.shortcutIdentifier) else { throw .unsupportedWorkflow }

        return .init(metadata: command.meta, payload: .shortcut(id))
      case let .appleScript(command):
        if case .path = command.source {
          let approval = try reviewInlineShell(workflowID, command.id)
          guard approval.review.compiledAppleScript != nil else { throw .unsupportedWorkflow }

          return .init(metadata: command.meta, payload: .appleScript(command, approval: approval))
        }
        return .init(metadata: command.meta, payload: .appleScript(command))
      case let .literalInlineShell(command, ownerID, commandID):
        guard ownerID == workflowID else { throw .unsupportedWorkflow }

        let source: String = switch command.source { case let .inline(text), let .path(text): text }

        let approval = try reviewInlineShell(ownerID, commandID)
        guard source.utf8.elementsEqual(approval.review.source.utf8) else { throw .unsupportedWorkflow }

        return .init(metadata: command.meta, payload: .literalInlineShell(approval))
      case let .mouseClick(command):
        return .init(metadata: command.meta, payload: .mouseClick(command))
      case let .menuBar(command):
        return .init(metadata: command.meta, payload: .menuBar(command))
      case let .uiElement(command):
        return .init(metadata: command.meta, payload: .uiElement(command))
      case let .activateLastApplication(metadata):
        return .init(metadata: metadata, payload: .activateLastApplication)
      case let .legacyUserMode(action, configurationID, modeID, metadata):
        let operation: LegacyUserModeState.Action = switch action {
        case .enable: .enable
        case .disable: .disable
        case .toggle: .toggle
        }
        return .init(
          metadata: metadata,
          payload: .legacyUserMode(operation, .init(configurationID: configurationID, modeID: modeID))
        )
      case let .runWorkflow(command, child):
        let steps = try makeSteps(child, workflowID: command.workflowID, reviewInlineShell: reviewInlineShell)
        return .init(metadata: command.meta, payload: .runWorkflow(command.workflowID, steps: steps))
      }
    }
  }

  private static func navigationAction(_ action: ConfigurationDocument.CommandRow.NavigationAction) -> Action {
    switch action {
    case let .openAppInSpace(bundleID): .application(.open, bundleID: bundleID, modifiers: [.switchSpace])
    case let .desktop(number): .space(.desktop(number))
    case let .moveWindowToDesktop(number): .moveWindowToDesktop(number)
    case let .nextSpace(wrap): .space(.adjacent(.next, wrap: wrap))
    case let .previousSpace(wrap): .space(.adjacent(.previous, wrap: wrap))
    case .backSpace: .space(.back)
    case let .lastFocusedWindow(acrossSpaces): .lastFocusedWindow(acrossSpaces: acrossSpaces)
    }
  }

  func run(
    _ id: ServiceIPC.CommandID, argument: String?, applicationBundleID: String? = nil, includeOutput: Bool,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.CommandResult {
    guard !Task.isCancelled else { throw .runCancelled }

    if let applicationBundleID {
      guard id.supportsApplicationBundleID, Command.Open.isBundleIdentifier(applicationBundleID)
      else { throw .invalidRequest }
    }
    if id.requiresArgument {
      guard let argument else { throw .invalidRequest }

      let action: Action
      switch id {
      case .openApp, .openAppInSpace, .closeApp, .hideApp, .unhideApp:
        guard Command.Open.isBundleIdentifier(argument) else { throw .invalidRequest }

        let operation: Command.Application.Action = switch id {
        case .closeApp: .close
        case .hideApp: .hide
        case .unhideApp: .unhide
        default: .open
        }
        action = id == .openAppInSpace ? Self.navigationAction(.openAppInSpace(bundleID: argument)) : .application(
          operation,
          bundleID: argument
        )
      case .openURL:
        guard let url = Command.Open.webURL(argument) else { throw .invalidRequest }

        action = .openDestination(url, applicationBundleID: applicationBundleID)
      case .openFile:
        guard let url = Command.Open(path: argument).literalURL, url.isFileURL else { throw .invalidRequest }

        action = .openDestination(url, applicationBundleID: applicationBundleID)
      case .insertText, .pasteText, .typeText:
        let mode: Command.Text.Insertion.Mode = id == .insertText ? .instant : id == .pasteText ? .paste : .typing
        let insertion = Command.Text.Insertion(input: argument, mode: mode)
        guard insertion.isValid, !insertion.input.isEmpty else { throw .invalidRequest }

        action = .text(insertion)
      case .runShortcut:
        guard let uuid = UUID(uuidString: argument) else { throw .invalidRequest }

        action = .shortcut(uuid, captureOutput: includeOutput)
      case .desktopSpace, .moveWindowToDesktop:
        guard let desktop = Int(argument), desktop > 0 else { throw .invalidRequest }

        action = Self.navigationAction(id == .desktopSpace ? .desktop(desktop) : .moveWindowToDesktop(desktop))
      default: throw .invalidRequest
      }
      return try await execute(
        [.init(metadata: .init(), payload: action)],
        id: id.rawValue,
        lane: .serial,
        direct: true,
      )
    }
    let action: Action = switch id {
    case .nextWindowInStack: .focus(.moveFocusToNextWindowInStack)
    case .previousWindowInStack: .focus(.moveFocusToPreviousWindowInStack)
    case .nextWindowInSpace: .focus(.moveFocusToNextWindowGlobal)
    case .previousWindowInSpace: .focus(.moveFocusToPreviousWindowGlobal)
    case .lastFocusedWindow: Self.navigationAction(.lastFocusedWindow(acrossSpaces: argument == "--across-spaces"))
    case .focusLeft: .focus(.moveFocusToNextWindowOnLeft)
    case .focusRight: .focus(.moveFocusToNextWindowOnRight)
    case .focusUp: .focus(.moveFocusToNextWindowUpwards)
    case .focusDown: .focus(.moveFocusToNextWindowDownwards)
    case .focusTopLeft: .focus(.moveFocusToNextWindowUpperLeftQuarter)
    case .focusTopRight: .focus(.moveFocusToNextWindowUpperRightQuarter)
    case .focusBottomLeft: .focus(.moveFocusToNextWindowLowerLeftQuarter)
    case .focusBottomRight: .focus(.moveFocusToNextWindowLowerRightQuarter)
    case .focusCenter: .focus(.moveFocusToNextWindowCenter)
    case .nextWindowInApp: .focus(.moveFocusToNextWindowFront)
    case .previousWindowInApp: .focus(.moveFocusToPreviousWindowFront)
    case .fillWindow: .tiling(.fill)
    case .centerWindow: .tiling(.center)
    case .tileLeft: .tiling(.left)
    case .tileRight: .tiling(.right)
    case .tileTop: .tiling(.top)
    case .tileBottom: .tiling(.bottom)
    case .tileTopLeft: .tiling(.topLeft)
    case .tileTopRight: .tiling(.topRight)
    case .tileBottomLeft: .tiling(.bottomLeft)
    case .tileBottomRight: .tiling(.bottomRight)
    case .zoomWindow: .tiling(.zoom)
    case .previousWindowSize: .tiling(.previousSize)
    case .arrangeLeftRight: .tiling(.arrangeLeftRight)
    case .arrangeRightLeft: .tiling(.arrangeRightLeft)
    case .arrangeTopBottom: .tiling(.arrangeTopBottom)
    case .arrangeBottomTop: .tiling(.arrangeBottomTop)
    case .arrangeLeftQuarters: .tiling(.arrangeLeftQuarters)
    case .arrangeRightQuarters: .tiling(.arrangeRightQuarters)
    case .arrangeTopQuarters: .tiling(.arrangeTopQuarters)
    case .arrangeBottomQuarters: .tiling(.arrangeBottomQuarters)
    case .arrangeDynamicQuarters: .tiling(.arrangeDynamicQuarters)
    case .arrangeQuarters: .tiling(.arrangeQuarters)
    case .moveToNextDisplay: .management(.moveToNextDisplay(mode: .center))
    case .moveToNextDisplayRelative: .management(.moveToNextDisplay(mode: .relative))
    case .tidyWindows: .tidy(.init())
    case .fillAllWindows: .bulk(.fillAllOpenWindows)
    case .minimizeAllWindows: .bulk(.minimizeAllOpenWindows)
    case .dismissNotification: .notification(.dismissNotification)
    case .openNotification: .notification(.openNotification)
    case .openNotificationDetails: .notification(.openNotificationDetails)
    case .nextSpace: Self.navigationAction(.nextSpace(wrap: argument == "--wrap"))
    case .previousSpace: Self.navigationAction(.previousSpace(wrap: argument == "--wrap"))
    case .backSpace: Self.navigationAction(.backSpace)
    case .openApp, .openAppInSpace, .openURL, .openFile, .insertText, .pasteText, .typeText, .runShortcut,
         .closeApp, .hideApp, .unhideApp, .setKeyboardMode, .clearKeyboardMode, .desktopSpace,
         .moveWindowToDesktop: throw .invalidRequest
    }
    return try await execute(
      [.init(metadata: .init(), payload: action)],
      id: id.rawValue,
      lane: .serial,
      direct: true,
    )
  }

  private func validate(_ run: SavedRun) throws(ServiceIPC.Failure) {
    guard !runGate.isStopped else { throw .unavailable }
    guard run.session == workflowSession else { throw .workflowsPaused }
    guard run.revision == configurationRevision, !configurationReloadFailed else { throw .staleConfiguration }
  }

  private func execute(
    _ steps: [WorkflowRuntime.Step<Action>],
    id: String,
    lane: WorkflowRuntime.Lane,
    origin: WorkflowRuntime.Origin = .manual,
    direct: Bool = false,
    savedRun: SavedRun? = nil,
    inlineShellApprovals: [ApprovedInlineShell] = [],
    matchedApplication: NSRunningApplication? = nil,
    matchedWindowID: CGWindowID? = nil,
    guardedPlayback: Bool = false,
    requiredMode: LegacyUserModeState.Key? = nil,
    modeEnabled: Bool = true,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.CommandResult {
    let postsInput = steps.contains(where: \.payload.postsInput)
    let submittedTarget = if direct, postsInput, let app = frontmostApplication(), !app.isTerminated {
      RunState.Target(application: app)
    } else {
      nil as RunState.Target?
    }
    let policy: ServiceRunGate.Policy = if !direct {
      .rejectIfBusy
    } else if steps.first?.payload.isNavigation == true {
      .latestNavigation
    } else {
      .enqueue
    }
    let activation = requiredMode.flatMap { legacyUserModes.generation($0, enabled: modeEnabled) }
    let submittedRevision = configurationRevision
    guard try await runGate.acquire(policy) else { return .init(.noOp) }

    var search: ServiceRunGate.Search?
    defer { runGate.release(search) }
    // A waiter may have received the slot just before a reload drained the queue.
    guard submittedRevision == configurationRevision else { throw .staleConfiguration }

    if let savedRun { try validate(savedRun) }
    if let requiredMode,
       activation == nil || legacyUserModes
         .generation(requiredMode, enabled: modeEnabled) != activation { return .init(.noOp) }
    if !modeEnabled, secureInput() || !hasAccessibility() || !canPost() || originalRoutes?.layout.isCurrent != true ||
      matchedApplication != frontmostApplication() { return .init(.noOp) }
    guard !runGate.isStopped else { throw .unavailable }
    guard !Task.isCancelled else { throw origin == .manual ? .runCancelled : .unavailable }
    guard !steps.isEmpty else { return .init(.noOp) }

    for approval in inlineShellApprovals { _ = try approval.approvedSource() }

    if steps.contains(where: \.payload.needsAccessibility) {
      guard hasAccessibility() else { throw .accessibilityRequired }
    }
    if steps.contains(where: \.payload.switchesSpace) {
      guard canPost() else { throw .accessibilityRequired }
    }

    let originalFrontmostApplication = frontmostApplication()
    var state = RunState(
      originalFrontmostApplication: originalFrontmostApplication,
      keystrokeDelivery: keystrokeDelivery()
    )
    // v3's concurrent lane awaits each menu but a missing item does not stop the next lookup.
    state.concurrentHandoff = lane == .concurrent && guardedPlayback
    state.activationIsCurrent = savedRun?.activationIsCurrent
    if let savedRun {
      state.validateRun = { [weak self] in
        guard let self else { throw RunFailure.serviceStopped }

        try validate(savedRun)
      }
      let launchesForHandoff = if case .launchForHandoff = steps.first?.payload { true } else { false }
      let reviewedShortcut = if case .keyboardShortcut = steps.first?.payload { true } else { false }
      var pinnedWebApp: GuardedApplicationLaunch.Process?
      if case .keyboardTrigger = origin, case .originalMenuBar = steps.first?.payload,
         let app = matchedApplication ?? originalFrontmostApplication,
         let bundle = app.bundleIdentifier, GuardedApplicationLaunch.requiresWebAppIdentity(bundle) {
        guard let file = configuration?.file, let route = cachedOriginalRoute(id, in: file) else { return .init(.noOp) }

        if !route.allowedBundles.isEmpty {
          guard let process = ModeLaunchHost.process(app),
                process.matchesWebAppScope(route, registrations: modeHost.registrations, running: modeHost.running)
          else { return .init(.noOp) }

          pinnedWebApp = process
        }
      }
      if requiredMode != nil || pinnedWebApp != nil || reviewedShortcut || launchesForHandoff || matchedWindowID !=
        nil ||
        guardedPlayback || inlineShellApprovals.first?.review.copyHandoff != nil ||
        inlineShellApprovals.first?.review.requiresPinnedKeyboardTarget == true {
        state.handoffIsCurrent = { [
          weak self,
          webApp = pinnedWebApp,
          revision = savedRun.revision,
          session = savedRun.session
        ] in
          guard let self else { return false }

          if let webApp {
            guard let route = originalRoutes?.routes[id], let front = frontmostApplication(),
                  ModeLaunchHost.process(front) == webApp,
                  webApp.matchesWebAppScope(route, registrations: modeHost.registrations, running: modeHost.running)
            else { return false }
          }
          return workflowSession == session && configurationRevision == revision && !configurationReloadFailed &&
            !runGate.isStopped &&
            (requiredMode.map { legacyUserModes.generation($0, enabled: modeEnabled) == activation } ?? true) &&
            (!guardedPlayback || originalRoutes?.layout.isCurrent == true)
        }
      }
      state.applyLegacyUserMode = { [weak self, revision = savedRun.revision, session = savedRun.session] action, key in
        try Task.checkCancellation()
        guard let self, !runGate.isStopped else { throw RunFailure.serviceStopped }
        guard workflowSession == session else { throw ServiceIPC.Failure.workflowsPaused }
        guard configurationRevision == revision, !configurationReloadFailed else { throw RunFailure.staleConfiguration }

        let changed = try legacyUserModes.apply(action, to: key)
        return (changed, legacyUserModes.enabledModes.contains(key))
      }
    }
    if case let .keyboardTrigger(pid) = origin {
      let app = matchedApplication ?? originalFrontmostApplication
      guard let current = originalFrontmostApplication, current == app, let app,
            app.processIdentifier == pid, isApplicationRunning(app)
      else {
        log.debug("Not run: matched application changed or exited before scheduling")
        RunDiagnostics.active?.record("blocked targetChangedBeforeScheduling")
        return .init(.noOp)
      }

      state.keyboardTarget = .init(application: app)
    }
    state.matchedWindowID = matchedWindowID
    if postsInput {
      guard canPost() else { throw .accessibilityRequired }
      guard let app = originalFrontmostApplication,
            !app.isTerminated, app.processIdentifier != getpid(),
            !direct || submittedTarget?.matches(app) == true else { return .init(.noOp) }

      state.keyboardTarget = .init(application: app)
    }

    let request = WorkflowRuntime.Request(
      workflowID: id, origin: origin, steps: steps,
    )
    do {
      let references = Set(steps.flatMap(\.payload.contextReferences))
      if !references.isEmpty {
        let app = frontmostApplication()
        guard state.keyboardTarget?.matches(app) ?? true,
              app != nil || !references.contains(where: \.usesAccessibility) else { return .init(.noOp) }

        let source = references.contains(where: \.usesAccessibility) ? app.map(RunState.Target.init(application:)) : nil
        state.contextVariables = try await captureContext(references, app)
        if let source, !source.matches(frontmostApplication()) { return .init(.noOp) }
        for step in steps {
          guard case .literalInlineShell = step.payload else { continue }
          guard step.payload.contextReferences.allSatisfy({ state.contextVariables[$0.rawValue]?.isEmpty == false })
          else { return .init(.noOp) }
        }
      }
      try state.validateRun()
      if origin == .manual { try Task.checkCancellation() }
      if case .keyboardTrigger = origin, Task.isCancelled { return .init(.noOp) }
      if !references.isEmpty {
        for approval in inlineShellApprovals { _ = try approval.approvedSource() }
      }

      // Context capture can suspend across a reload; commit history only at scheduling.
      if let savedRun {
        guard state.keyboardTarget?.matches(frontmostApplication()) ?? true else { return .init(.noOp) }

        repeatHistory.scheduled(id, eligible: savedRun.shouldRecord)
      }
      if case .keyboardTrigger = origin, matchedWindowID != nil, steps.count == 1,
         case let .uiElement(command) = steps[0].payload, command.role == .staticText {
        search = ServiceRunGate.Search()
        state.textSearch = search
      }
      let run = scheduler.start(request, from: .init(snapshot: state), lane: lane)
      if let search { runGate.allowInterruption(of: search) { run.cancel() } }
      let result = try await withTaskCancellationHandler {
        try await run.value
      } onCancel: {
        run.cancel()
      }
      let snapshot = result.context.snapshot
      return .init(
        snapshot.changed || snapshot.invokedSystemAction ? .succeeded : .noOp,
        output: snapshot.commandOutput
      )
    } catch is CancellationError where origin == .manual {
      throw .runCancelled
    } catch ServiceIPC.Failure.workflowsPaused {
      throw .workflowsPaused
    } catch RunFailure.staleConfiguration, ServiceIPC.Failure.staleConfiguration {
      throw .staleConfiguration
    } catch RunFailure.serviceStopped, ServiceIPC.Failure.unavailable {
      throw .unavailable
    } catch RunFailure.keyboardTargetChanged {
      log.debug("Not run: keyboard target or input conditions changed before dispatch")
      RunDiagnostics.active?.record("blocked targetOrInputChanged")
      throw direct ? .commandFailed : .workflowFailed
    } catch let InlineShellLaunchFailure.authorization(failure) {
      throw failure
    } catch InlineShellLaunchFailure.dispatch {
      throw .workflowFailed
    } catch {
      if case HostInput.StaticTextFailure.submittedUnconfirmed = error {
        log.error("Sidebar selection submitted but not confirmed; stopped without retry")
      } else if let failure = error as? HostInput.GuardedTextFailure {
        log.debug("Insertion blocked: \(failure.rawValue, privacy: .public)")
      } else if let failure = error as? MenuBar.ManualSelectionError {
        switch failure {
        case .frontmostTargetChanged, .focusedWindowChanged: log.debug("Menu target changed")
        default: log.debug("Menu selection blocked: \(String(describing: failure), privacy: .public)")
        }
      } else if let failure = error as? AccessibilitySystem.Failure {
        log
          .error(
            """
            Accessibility \(String(describing: failure.kind), privacy: .public) in \
            \(failure.operation, privacy: .public); status \(failure.rawAXStatus ?? 0, privacy: .public)
            """
          )
      } else if let failure = error as? Spaces.Navigator.Failure {
        if steps.contains(where: { if case .moveWindowToDesktop = $0.payload { true } else { false } }) {
          let bundle = originalFrontmostApplication?.bundleIdentifier ?? "unknown"
          log
            .error(
              "Space command failed: \(String(describing: failure), privacy: .public) app=\(bundle, privacy: .public)"
            )
        } else {
          log.error("Space command failed: \(String(describing: failure), privacy: .public)")
        }
      } else {
        log
          .error(
            """
            Execution failed (\(String(reflecting: type(of: error)), privacy: .public)): \
            \(String(describing: error), privacy: .private)
            """
          )
      }
      throw direct ? .commandFailed : .workflowFailed
    }
  }

  var canRunKeyboardShell: Bool {
    workflowSession != nil && !configurationReloadFailed &&
      (runGate.canAcquireImmediately || runGate.canInterruptSearch)
  }

  func stop() {
    resetMacros()
    windowSwitcher?.dismiss()
    previousWindowFocus.stop()
    runGate.stop()
    scheduler.cancelAll()
    legacyUserModes.update(approvedModes: nil)
  }
}

struct ApprovedInlineShell: Sendable {
  let review: InlineShellApproval.Review
  let location: ConfigurationLocation
  let revision: Data

  fileprivate init(review: InlineShellApproval.Review, location: ConfigurationLocation, revision: Data) {
    self.review = review
    self.location = location
    self.revision = revision
  }

  init(
    document: ConfigurationDocument, location: ConfigurationLocation, workflowID: String, commandID: String,
  ) throws(ServiceIPC.Failure) {
    let addresses = document.configurations.flatMap { configuration in
      configuration.groups.flatMap { group in
        group.workflows.filter { $0.id == workflowID }.map {
          ConfigurationWriter.WorkflowAddress(configurationID: configuration.id, groupID: group.id, workflowID: $0.id)
        }
      }
    }
    guard addresses.count == 1, let address = addresses.first else { throw .unsupportedWorkflow }
    guard (try? FileSystem.RevisionedFile.read(at: location.url)) == document.source else { throw .staleConfiguration }
    guard let review = InlineShellApproval.review(in: document, at: location, workflow: address, commandID: commandID)
    else { throw .inlineShellApprovalRequired }

    self.review = review
    self.location = location
    revision = document.source
  }

  func approvedSource() throws(ServiceIPC.Failure) -> String {
    guard (try? FileSystem.RevisionedFile.read(at: location.url)) == revision else { throw .staleConfiguration }

    if let source = InlineShellApproval.approvedSource(for: review, at: location) { return source }
    // The approval read also checks the saved bytes, which may have changed since our first read.
    guard (try? FileSystem.RevisionedFile.read(at: location.url)) == revision else { throw .staleConfiguration }

    throw review.isKeyboardAppleScript ? .keyboardScriptApprovalRequired : .inlineShellApprovalRequired
  }
}

private enum InlineShellLaunchFailure: Error {
  case authorization(ServiceIPC.Failure), dispatch
}

private extension ScriptCommandDispatcher {
  func executeApprovedInlineShell(
    _ approval: ApprovedInlineShell,
    environment: [String: String],
    arguments: [String]? = nil
  ) throws -> String? {
    do {
      return try executeReviewedInlineShell(
        usesLegacyDirectShell: approval.review.usesLegacyDirectShell,
        executableShellArguments: arguments ?? approval.review.executableShellArguments,
        environment: environment
      ) {
        do throws(ServiceIPC.Failure) { return try approval.approvedSource() }
        catch { throw InlineShellLaunchFailure.authorization(error) }
      }
    } catch let error as InlineShellLaunchFailure {
      throw error
    } catch {
      try Task.checkCancellation()
      if error is CancellationError { throw error }
      // Process errors may include output containing the approved source.
      throw InlineShellLaunchFailure.dispatch
    }
  }
}
