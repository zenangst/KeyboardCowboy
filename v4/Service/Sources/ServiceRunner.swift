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
  static func hasSavedApplication(_ command: Command.Application, requiresRegisteredURL: Bool = true) -> Bool {
    let target = command.application
    let url = URL(filePath: target.path).resolvingSymlinksInPath()
    guard FileManager.default.fileExists(atPath: url.path), let bundle = Bundle(url: url),
          bundle.bundleIdentifier == target.bundleIdentifier,
          !requiresRegisteredURL ||
          NSWorkspace.shared.urlForApplication(withBundleIdentifier: target.bundleIdentifier)?.resolvingSymlinksInPath().path == url.path
    else { return false }

    return NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleIdentifier)
      .allSatisfy { $0.isTerminated || $0.bundleURL?.resolvingSymlinksInPath().path == url.path }
  }

  enum Action: Sendable {
    case focus(Command.WindowFocus.Kind), tiling(Command.WindowTiling.Kind), management(Command.WindowManagement.Kind)
    case originalWindowFocus(ServiceWindowCommands.SavedFocus)
    case tidy(Command.WindowTidy), bulk(Command.WindowSystem.Kind), keyboardSequence(Command.KeyboardSequence)
    case openAndTileNewWindow(Command.KeyboardSequence, Command.WindowTiling.Kind)
    case savedSystem(SystemCommand.Action)
    case originalSystem(SystemCommand.Action)
    case originalHide(Command.Application)
    case originalApplication(URL, bundleID: String)
    case originalMenuBar(Command.MenuBar)
    case launchForMenu(Command.Application)
    case originalApplicationOpen(Command.Application, requiresRegisteredURL: Bool = false)
    case originalOpen(Command.Open)
    case originalKeyTap(ConfigurationFile.ImportedKeyboardRoute.Key)
    case open(Command.Open), openDestination(URL, applicationBundleID: String?)
    case application(Command.Application.Action, bundleID: String, modifiers: Set<Command.Application.Modifier> = [])
    case inputSource(Command.InputSource)
    case text(Command.Text.Insertion)
    case shortcut(UUID, captureOutput: Bool = false)
    case appleScript(Command.Script, approval: ApprovedInlineShell? = nil)
    case literalInlineShell(ApprovedInlineShell)
    case mouseClick(Command.Mouse)
    case menuBar(Command.MenuBar)
    case uiElement(Command.UIElement)
    case activateLastApplication
    case legacyUserMode(LegacyUserModeState.Action, LegacyUserModeState.Key)
    case space(Spaces.Navigation)
    case moveWindowToDesktop(Int)
    case dismissNotification
    case lastFocusedWindow(acrossSpaces: Bool)
    indirect case runWorkflow(String, steps: [WorkflowRuntime.Step<Action>])

    var needsAccessibility: Bool {
      switch self {
      case .open, .literalInlineShell: contextReferences.contains(where: \.usesAccessibility)
      case .openDestination, .originalOpen, .originalHide, .originalApplication, .originalApplicationOpen, .application, .inputSource, .shortcut, .appleScript,
           .activateLastApplication, .savedSystem, .legacyUserMode: false
      case let .originalSystem(action): action == .fillAllOpenWindows || action == .minimizeAllOpenWindows
      case let .runWorkflow(_, steps): steps.contains { $0.payload.needsAccessibility }
      default: true
      }
    }

    var requiresManualOrigin: Bool {
      switch self {
      case let .focus(kind): kind.isStageCycle
      case .shortcut, .appleScript, .literalInlineShell, .mouseClick, .menuBar, .uiElement, .activateLastApplication,
           .savedSystem, .legacyUserMode, .keyboardSequence: true
      case .originalMenuBar: false
      case let .runWorkflow(_, steps): steps.contains { $0.payload.requiresManualOrigin }
      default: false
      }
    }

    var changesLegacyUserModes: Bool {
      switch self {
      case .legacyUserMode: true
      case let .runWorkflow(_, steps): steps.contains { $0.payload.changesLegacyUserModes }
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
        Command.ContextVariable.referenced(in: approval.review.source)
      case let .runWorkflow(_, steps): Set(steps.flatMap(\.payload.contextReferences))
      default: []
      }
    }

    var postsInput: Bool {
      switch self {
      case .originalKeyTap, .keyboardSequence, .openAndTileNewWindow, .text, .moveWindowToDesktop, .mouseClick: true
      case let .runWorkflow(_, steps): steps.contains { $0.payload.postsInput }
      default: false
      }
    }

    var switchesSpace: Bool {
      switch self {
      case .space, .lastFocusedWindow(acrossSpaces: true): true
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

  private struct RunState: Sendable {
    struct Target: Sendable {
      let application: NSRunningApplication

      func matches(_ app: NSRunningApplication?) -> Bool {
        application == app && !application.isTerminated
      }
    }

    var changed = false
    var lastStepChanged = false
    var keyboardTarget: Target?
    var handoffIsCurrent: (@MainActor @Sendable () -> Bool)?
    var verifyTextFocus: (@MainActor @Sendable () async throws -> Void)?
    var buttonWindow: WindowFocusTarget?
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
  private let captureContext: @MainActor (Set<Command.ContextVariable>, NSRunningApplication?) async throws -> [String: String]
  private let runGate = ServiceRunGate()
  private let previousWindowFocus = PreviousWindowFocus()
  private(set) var configuration: ConfigurationDocument?
  private var configurationRevision = 0
  private var originalRoutes: (layout: KeyCodeSystem.Layout.LegacyShortcutLookup, routes: [String: ConfigurationFile.ImportedKeyboardRoute])?
  private var heldWorkflowIDs: Set<String> = []
  // A fresh token prevents a pending run from surviving pause and resume.
  private var workflowSession: UUID? = UUID()
  private var lastWorkflowID: String?
  private(set) var legacyUserModes = LegacyUserModeState()
  var configurationReloadFailed = false {
    didSet {
      if configurationReloadFailed, !oldValue { configurationRevision &+= 1 }
      guard !configurationReloadFailed, let file = configuration?.file, !file.requiresActivationReview else {
        legacyUserModes.update(approvedModes: nil)
        return
      }

      legacyUserModes.update(approvedModes: Set(file.legacyUserModeIDs.flatMap { configurationID, modeIDs in
        modeIDs.map { .init(configurationID: configurationID, modeID: $0) }
      }))
    }
  }

  func loadConfiguration(_ document: ConfigurationDocument) {
    if configuration?.source != document.source {
      originalRoutes = nil
      configurationRevision &+= 1
      lastWorkflowID = nil
      heldWorkflowIDs = Set(document.file?.keyboardSequenceActivations().filter { $0.sequence.heldLeader == true }.map(\.workflowID) ?? [])
    }
    configuration = document
    configurationReloadFailed = false
  }

  private func cachedOriginalRoute(_ id: String, in file: ConfigurationFile) -> ConfigurationFile.ImportedKeyboardRoute? {
    if originalRoutes?.layout.isCurrent != true {
      guard let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current() else { return nil }

      originalRoutes = (layout, file.approvedImportedKeyboardRoutes(layout: layout))
    }
    return originalRoutes?.routes[id]
  }

  func setWorkflowsEnabled(_ enabled: Bool) {
    guard enabled != (workflowSession != nil) else { return }

    workflowSession = enabled ? UUID() : nil
    if !enabled { lastWorkflowID = nil }
  }

  static func hideOriginal(_ command: Command.Application, running: [NSRunningApplication], frontmost: NSRunningApplication?) -> Bool {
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

  func pressPeek(_ command: Command.Application,
                 from source: NSRunningApplication) async -> KeyboardActivation.Peek.Pressed? {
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
        if KeyboardActivation.Peek.sameApplication(target, frontmost) { return .init(target: target, previous: previous) }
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
  private let hasAccessibility: () -> Bool
  private let canPost: () -> Bool
  private let keystrokeDelivery: @MainActor () -> HostInput.KeystrokeDelivery
  private let isApplicationRunning: (NSRunningApplication) -> Bool
  private let pickOriginalMenuBar: (@MainActor (Command.MenuBar, NSRunningApplication) async throws -> Bool)?

  init(
    frontmostApplication: @escaping @MainActor @Sendable () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
    hasAccessibility: @escaping () -> Bool = { AXIsProcessTrusted() },
    canPost: @escaping () -> Bool = { CGPreflightPostEventAccess() },
    keystrokeDelivery: @escaping @MainActor () -> HostInput.KeystrokeDelivery = { .systemWide },
    isApplicationRunning: @escaping (NSRunningApplication) -> Bool = { !$0.isTerminated },
    presentNotification: (@MainActor (String, SavedCommandNotification.Event) -> Bool)? = nil,
    makeScriptDispatcher: @escaping @MainActor () -> ScriptCommandDispatcher = { .init(.production) },
    captureContext: @escaping @MainActor (Set<Command.ContextVariable>, NSRunningApplication?) async throws -> [String: String] = {
      try await ServiceWorkflowContext.capture($0, in: $1)
    },
    runSavedSystemAction: (@MainActor (SystemCommand.Action) async throws -> SystemCommand.Completion)? = nil,
    runOriginalWindowFocus: (@MainActor (ServiceWindowCommands.SavedFocus, NSRunningApplication) async throws -> Bool)? = nil,
    focusedButtonWindow: (@MainActor (NSRunningApplication) async throws -> WindowFocusTarget?)? = nil,
    pressButton: @escaping @MainActor (Command.UIElement, NSRunningApplication, CGWindowID) async throws -> Bool = {
      try await HostInput.pressSavedUIElement($0, in: $1, expectedWindowID: $2)
    },
    runNewWindowTiling: (@MainActor (Command.KeyboardSequence, Command.WindowTiling.Kind, NSRunningApplication, HostInput.KeystrokeDelivery) async throws -> Bool)? = nil,
    runApplication: (@MainActor (Command.Application.Action, String, Set<Command.Application.Modifier>) async throws -> Bool)? = nil,
    pickOriginalMenuBar: (@MainActor (Command.MenuBar, NSRunningApplication) async throws -> Bool)? = nil,
    postKeyboardSequence: (@MainActor (Command.KeyboardSequence, HostInput.KeystrokeDelivery, NSRunningApplication?) async throws -> Bool)? = nil,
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
    self.keystrokeDelivery = keystrokeDelivery
    self.isApplicationRunning = isApplicationRunning
    self.pickOriginalMenuBar = pickOriginalMenuBar
    self.captureContext = captureContext
    let windows = ServiceWindowCommands()
    let runOriginalWindowFocus = runOriginalWindowFocus ?? windows.runOriginalWindowFocus
    let runSavedSystemAction = runSavedSystemAction ?? windows.runSystem
    let runApplication = runApplication ?? { action, bundle, modifiers in
      try await HostOpen.runApplication(action, bundleID: bundle, modifiers: modifiers, openEditor: openEditor)
    }
    let layouts = HostInput.KeyboardLayoutSession()
    let shortcuts = Shortcuts.Executor()
    let spaces = Spaces.Navigator(syntheticSignature: KeyboardActivation.syntheticSignature)
    let accessibility = AccessibilitySystem.Client()
    let originalOpen = HostOpen(hostBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.zenangst.Keyboard-Cowboy",
                                hostBundleURL: Bundle.main.bundleURL, openHost: { try? await openEditor() })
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

      return try await WindowTilingNewWindow.openAndTile(sequence, action, in: app, delivery: delivery, accessibility: accessibility, poster: poster)
    }
    let presentNotification = presentNotification ?? SavedCommandNotification().present
    let openSavedApplication = openSavedApplication ?? { command in
      try await HostOpen.runApplication(
        .open, bundleID: command.application.bundleIdentifier, modifiers: command.modifiers,
        savedURL: URL(filePath: command.application.path), openEditor: openEditor,
      )
    }
    scheduler = WorkflowRuntime.Scheduler(
      executor: .init(
        failurePolicy: { _, _, _ in .abort },
        dispatchingNested: Self.notifying(using: presentNotification) { step, request, context, runChild in
          var state = context.snapshot
          if case let .literalInlineShell(approval) = request.steps.first?.payload,
             let handoff = approval.review.copyHandoff
          {
            try Task.checkCancellation()
            guard state.handoffIsCurrent?() == true, handoff.layout.isCurrent else { throw RunFailure.staleConfiguration }
            guard canPost(), step.metadata.id == handoff.start.meta.id || state.lastStepChanged else { throw RunFailure.keyboardTargetChanged }

            // The helper launches recheck consent in the dispatcher. Check it before Copy too.
            if step.metadata.id == handoff.copy.meta.id { _ = try approval.approvedSource() }
          }
          if let isCurrent = state.handoffIsCurrent, case .keyboardSequence = request.steps.last?.payload {
            if request.steps.count > 1, step.metadata.id == request.steps.last?.metadata.id {
              guard state.lastStepChanged else { return .init(context: context, output: "") }

              try await state.verifyTextFocus?()
            }
            try Task.checkCancellation()
            guard isCurrent() else { throw RunFailure.staleConfiguration }
          }
          let frontmost = frontmostApplication()
          switch request.origin {
          case let .applicationTrigger(bundleID, eventContext) where eventContext != "launched" && frontmost?.bundleIdentifier != bundleID:
            return .init(context: context, output: "")
          default: break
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
            let result = try await runChild(child, .shared(context))
            return .init(context: result.context, output: "")
          case let .focus(kind):
            changed = try await windows.runFocus(kind, in: kind.isStageCycle ? state.originalFrontmostApplication : frontmost)
          case let .originalWindowFocus(kind):
            guard let app = state.originalFrontmostApplication else { throw RunFailure.keyboardTargetChanged }

            changed = try await runOriginalWindowFocus(kind, app)
          case let .tiling(kind): changed = try await windows.runTiling(kind, in: frontmost)
          case let .management(kind): changed = try await windows.runManagement(kind, in: frontmost)
          case let .tidy(command): changed = try await windows.runTidy(command, in: frontmost)
          case let .bulk(kind): changed = try await windows.runBulk(kind)
          case let .savedSystem(action), let .originalSystem(action):
            changed = try await runSavedSystemAction(action) == .invoked
            output = step.metadata.name
          case let .legacyUserMode(action, key):
            guard request.origin == .manual, let apply = state.applyLegacyUserMode else {
              throw ServiceIPC.Failure.unsupportedWorkflow
            }

            let result = try apply(action, key)
            changed = result.changed
            output = ServiceWorkflowValues.legacyUserModeOutput(action, name: step.metadata.name, isEnabled: result.isEnabled)
          case .dismissNotification: changed = try await SystemCommand.dismissNotification()
          case let .space(navigation): changed = try await spaces.move(navigation)
          case let .moveWindowToDesktop(number):
            if let target = try await WindowFocusTarget.focused(in: frontmost, using: accessibility),
               try await spaces.moveWindow(target.id, toDesktop: number, dragPoint: { frame, gesture in
                 try await target.dragPoint(in: frame, gesture: gesture, using: accessibility)
               })
            {
              guard try await target.focus(using: accessibility) else { throw RunFailure.movedWindowNotFocused }

              changed = true
            } else {
              changed = false
            }
          case let .lastFocusedWindow(acrossSpaces): changed = try await previousWindowFocus.run(using: spaces, acrossSpaces: acrossSpaces)
          case let .inputSource(command):
            changed = try await layouts.selectInputSource(command)
          case let .keyboardSequence(sequence):
            if let postKeyboardSequence {
              changed = try await postKeyboardSequence(sequence, state.keystrokeDelivery, state.originalFrontmostApplication)
            } else {
              changed = try await HostInput.postKeyboardSequence(
                sequence, delivery: state.keystrokeDelivery, to: state.originalFrontmostApplication,
                using: poster, requireOriginalFocus: state.handoffIsCurrent != nil,
              )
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
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: command.application.bundleIdentifier)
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
          case let .launchForMenu(command):
            let id = command.application.bundleIdentifier
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
            guard let frontmost, state.keyboardTarget != nil, running.count <= 1,
                  Self.hasSavedApplication(command, requiresRegisteredURL: false) else { throw RunFailure.keyboardTargetChanged }

            let opened: NSRunningApplication
            if let launchForMenu {
              opened = try await launchForMenu(command)
            } else if command.modifiers.contains(.switchSpace), let existing = running.first,
                      let focused = try await ApplicationSpaceOpen.focusExistingWindow(
                        bundleID: id, from: frontmost, using: spaces, history: previousWindowFocus, accessibility: accessibility,
                      )
            {
              guard focused else { throw RunFailure.keyboardTargetChanged }

              opened = existing
            } else {
              opened = try await HostOpen.launchApplication(bundleID: id, modifiers: command.modifiers,
                                                            savedURL: URL(filePath: command.application.path))
            }
            guard opened.bundleIdentifier == id, opened.launchDate != nil,
                  running.first.map({ KeyboardActivation.Peek.sameApplication($0, opened) }) ?? true else { throw RunFailure.keyboardTargetChanged }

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
            guard matches.count == 1, opened.isFinishedLaunching, KeyboardActivation.Peek.sameApplication(opened, matches.first),
                  KeyboardActivation.Peek.sameApplication(opened, frontmostApplication()),
                  Self.hasSavedApplication(command, requiresRegisteredURL: false) else { throw RunFailure.keyboardTargetChanged }

            state.keyboardTarget = .init(application: opened)
            changed = false
          case let .originalApplicationOpen(command, requiresRegisteredURL):
            guard Self.hasSavedApplication(command, requiresRegisteredURL: requiresRegisteredURL) else { throw ServiceIPC.Failure.unsupportedWorkflow }

            let target = command.application
            let url = URL(filePath: target.path)
            if command.modifiers.contains(.switchSpace), command.modifiers.isDisjoint(with: [.background, .hidden, .onlyIfNotRunning]),
               let focused = try await ApplicationSpaceOpen.focusExistingWindow(
                 bundleID: target.bundleIdentifier, from: frontmost, using: spaces, history: previousWindowFocus, accessibility: accessibility,
               ) {
              changed = focused
            } else if command.modifiers == [.switchSpace] {
              changed = try await openOriginalApplication(url, target.bundleIdentifier)
            } else {
              changed = try await openSavedApplication(command)
            }
          case let .application(action, bundleID, modifiers):
            if action == .open, modifiers.contains(.switchSpace), !modifiers.contains(.onlyIfNotRunning),
               modifiers.isDisjoint(with: [.background, .hidden]),
               let focused = try await ApplicationSpaceOpen.focusExistingWindow(
                 bundleID: bundleID, from: frontmost, using: spaces, history: previousWindowFocus, accessibility: accessibility,
               ) {
              changed = focused
            } else {
              changed = try await runApplication(action, bundleID, modifiers)
            }
          case let .text(insertion):
            let variables = ServiceWorkflowValues.inputVariables(context.variables, snapshot: state.contextVariables)
            let resolved = try ServiceWorkflowValues.resolve(insertion, variables: variables)
            let keyboard = if case .keyboardTrigger = request.origin { true } else { false }
            changed = try await HostInput.insertText(resolved, to: frontmost, using: poster, layouts: layouts, requireTextFocus: keyboard) {
              state.verifyTextFocus = $0
            }
          case let .shortcut(id, captureOutput):
            if captureOutput {
              state.commandOutput = try await shortcuts.runCapturingStdout(id.uuidString, cancellation: .checkBeforeLaunch)
            } else {
              let stdout = try await shortcuts.run(id.uuidString, cancellation: .checkBeforeLaunch)
              output = ServiceWorkflowValues.shortcutOutput(name: step.metadata.name, stdout: stdout)
            }
            changed = true
          case let .appleScript(command, approval):
            // A fresh dispatcher avoids reusing compiled source when saved steps share an ID or the file changes.
            if let approval {
              if let snapshot = approval.review.compiledAppleScript {
                guard request.origin == .manual else { throw ServiceIPC.Failure.unsupportedWorkflow }

                _ = try approval.approvedSource()
                let result = try makeScriptDispatcher().executeReviewedAppleScriptFile(snapshot)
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

            let result: String?
            if let handoff = approval.review.copyHandoff, let name = handoff.start.meta.variableName {
              var arguments = handoff.arguments
              let first = step.metadata.id == handoff.start.meta.id
              if !first {
                guard step.metadata.id == handoff.finish.meta.id, let count = context.variables[name] else { throw ServiceIPC.Failure.workflowFailed }

                arguments[arguments.count - 1] = count
              }
              result = try await makeScriptDispatcher().executeApprovedInlineShell(approval, environment: [:], arguments: arguments)
              if first, result?.wholeMatch(of: /[0-9]{1,20}/) == nil { throw ServiceIPC.Failure.workflowFailed }
            } else {
              result = try await makeScriptDispatcher().executeApprovedInlineShell(
                approval,
                environment: ServiceWorkflowContext.shellEnvironment(state.contextVariables, source: approval.review.source),
              )
            }
            output = step.metadata.notification == nil ? result ?? "" : ServiceWorkflowValues.scriptOutput(step.metadata, output: result)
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
            if let isCurrent = state.handoffIsCurrent {
              try Task.checkCancellation()
              guard isCurrent() else { throw RunFailure.staleConfiguration }
            }
            guard let target = state.keyboardTarget, target.matches(frontmostApplication()) else {
              changed = false
              output = command.name
              break
            }

            if let pickOriginalMenuBar {
              changed = try await pickOriginalMenuBar(command, target.application)
            } else {
              changed = try await MenuBar.pickOriginal(command.tokens, in: target.application, using: accessibility)
            }
            output = command.name
          case let .uiElement(command):
            if request.steps.count == 1, state.matchedWindowID == nil {
              changed = try await HostInput.pressSavedUIElement(command, in: state.originalFrontmostApplication)
            } else {
              guard let app = state.originalFrontmostApplication, app == frontmost, command.role != .staticText else {
                throw RunFailure.buttonUnavailable
              }

              if state.buttonWindow == nil {
                if let focusedButtonWindow {
                  state.buttonWindow = try await focusedButtonWindow(app)
                } else {
                  state.buttonWindow = try await WindowFocusTarget.focused(in: app, using: accessibility)
                }
              }
              try Task.checkCancellation()
              if let expected = state.matchedWindowID {
                guard state.handoffIsCurrent?() == true else { throw RunFailure.staleConfiguration }
                guard state.buttonWindow?.id == expected else { throw RunFailure.buttonUnavailable }
              }
              guard let window = state.buttonWindow, window.launchDate != nil, window.matches(app), app == frontmostApplication(),
                    try await pressButton(command, app, window.id) else { throw RunFailure.buttonUnavailable }

              changed = true
            }
            output = command.name
          case .activateLastApplication:
            changed = try await previousWindowFocus.activateLastApplication(from: frontmost)
            output = step.metadata.name
          }
          state.lastStepChanged = changed
          state.changed = state.changed || changed
          return .init(snapshot: state, output: output)
        },
      ),
    )
  }

  private typealias DispatchStep = WorkflowRuntime.Executor<Action, RunState>.NestedDispatch

  private static func notifying(
    using present: @escaping @MainActor (String, SavedCommandNotification.Event) -> Bool,
    dispatch: @escaping DispatchStep,
  ) -> DispatchStep {
    { step, request, context, runChild in
      let metadata = step.metadata
      guard metadata.notification != nil else { return try await dispatch(step, request, context, runChild) }

      var showedRunning = false
      let pending = Task { @MainActor in
        try await Task.sleep(for: .milliseconds(500))
        showedRunning = present(metadata.id, .running)
      }
      defer { pending.cancel() }
      do {
        let result = try await dispatch(step, request, context, runChild)
        try Task.checkCancellation()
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
        if Task.isCancelled || error is CancellationError {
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
    editorSnapshot: (ConfigurationLocation, Data)? = nil,
    cliLocation: ConfigurationLocation? = nil,
    keyboardShell: (ConfigurationLocation, InlineShellApproval.Review)? = nil,
    matchedApplication: NSRunningApplication? = nil,
    matchedWindowID: CGWindowID? = nil,
  ) async throws(ServiceIPC.Failure) -> ServiceIPC.RunOutcome {
    if origin == .manual, Task.isCancelled { throw .runCancelled }
    guard let workflowSession else { throw .workflowsPaused }
    guard let configuration else { throw .noConfigurationSnapshot }
    guard !configurationReloadFailed else { throw .staleConfiguration }

    if let (location, digest) = editorSnapshot {
      guard location.isDefault, location.snapshotDigest(for: configuration.source) == digest,
            (try? ConfigurationReader.read(from: location.url)) == configuration.source else { throw .configurationMismatch }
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
      guard let lastWorkflowID else { return .noOp }

      workflow = try savedWorkflow(lastWorkflowID)
      support = file.executionSupport(for: workflow)
      guard workflow.hasOnlyRepeatableCommands, origin == .manual || support.supportsKeyboardActivation else {
        throw .unsupportedWorkflow
      }

      isReplay = true
    } else {
      isReplay = false
    }
    if let (location, review) = keyboardShell, let handoff = review.copyHandoff {
      guard case let .keyboardTrigger(pid) = origin, !fromOriginalBinding, !fromEditor, !isReplay,
            review.authorizesKeyboardCommand(handoff.start.meta.id, workflow: id, in: configuration),
            let app = frontmostApplication(), app.processIdentifier == pid,
            let bundle = app.bundleIdentifier, review.binding?.matchesScope(bundle) == true else { throw .unsupportedWorkflow }

      let approval = ApprovedInlineShell(review: review, location: location, revision: configuration.source)
      return try await execute(
        [.init(metadata: handoff.start.meta, payload: .literalInlineShell(approval)),
         .init(metadata: handoff.copy.meta, payload: .keyboardSequence(handoff.copy)),
         .init(metadata: handoff.finish.meta, payload: .literalInlineShell(approval))],
        id: id, lane: .serial, origin: origin,
        savedRun: (workflowSession, configurationRevision, true, false),
        inlineShellApprovals: [approval], matchedApplication: app,
      ).outcome
    }
    guard case let .steps(supported) = support else { throw .unsupportedWorkflow }
    let reviewedButton: Command.UIElement?
    if case .keyboardTrigger = origin,
       let route = workflow.importedKeyboardRoute, let button = route.reviewedButton
    {
      guard let matchedApplication, let matchedWindowID, matchedWindowID != 0,
            !fromEditor, !isReplay, supported.count == 1,
            case let .uiElement(savedButton) = supported[0], savedButton == button,
            cachedOriginalRoute(id, in: file) == route,
            let bundle = matchedApplication.bundleIdentifier, route.matchesScope(bundle),
            let launchDate = matchedApplication.launchDate,
            frontmostApplication() == matchedApplication,
            frontmostApplication()?.launchDate == launchDate,
            isApplicationRunning(matchedApplication)
      else { throw .unsupportedWorkflow }

      reviewedButton = button
    } else {
      reviewedButton = nil
    }

    let keyboardPair = fromOriginalBinding && !isReplay && workflow.importedKeyboardRoute?.keyboardPairDigest != nil
    let guardedPlayback = fromOriginalBinding && !isReplay &&
      (workflow.importedKeyboardRoute?.isStandalonePlayback == true || workflow.importedKeyboardRoute?.guardedSharedPlayback == true)
    if fromOriginalBinding, let route = workflow.importedKeyboardRoute,
       keyboardPair || route.keyTap != nil || route.generatedKeyboardSequence != nil || route.application != nil || route.switchSpaceBundleIdentifier != nil ||
       route.systemAction != nil || route.applicationMenu != nil || route.textDigest != nil || workflow.originalOpenDestination != nil || workflow.originalMenuBar != nil
    {
      let routeMatches = if keyboardPair || route.generatedKeyboardSequence != nil || route.textDigest != nil {
        cachedOriginalRoute(id, in: file) == route
      } else {
        (try? KeyCodeSystem.Layout.LegacyShortcutLookup.current())
          .map { file.approvedImportedKeyboardRoutes(layout: $0)[id] == route } ?? false
      }
      let currentBundle = (matchedApplication ?? frontmostApplication())?.bundleIdentifier
      let bundleMatches = currentBundle.map { route.allowedBundles.isEmpty || route.allowedBundles.contains($0) } ?? false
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
            let bundle = app.bundleIdentifier, review.binding?.matchesScope(bundle) == true else { throw .unsupportedWorkflow }

      let approval = ApprovedInlineShell(review: review, location: location, revision: configuration.source)
      switch supported[0] {
      case let .literalInlineShell(command, owner, commandID) where owner == id && commandID == row && !review.isKeyboardAppleScript:
        steps = [.init(metadata: command.meta, payload: .literalInlineShell(approval))]
      case let .appleScript(command) where review.isKeyboardAppleScript && command.id == row:
        steps = [.init(metadata: command.meta, payload: .appleScript(command, approval: approval))]
      default: throw .unsupportedWorkflow
      }
    } else if let button = reviewedButton {
      steps = [.init(metadata: button.meta, payload: .uiElement(button))]
    } else if fromOriginalBinding, let key = workflow.importedKeyboardRoute?.keyTap {
      let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current()
      guard let layout, workflow.originalKeyTap(layout: layout) == key,
            supported.count == 1, case let .keyboardSequence(sequence) = supported[0] else { throw .unsupportedWorkflow }

      // v3's single enabled keyboard-command path bypasses the command scheduler and its delay.
      var meta = sequence.meta
      meta.delay = nil
      steps = [.init(metadata: meta, payload: .originalKeyTap(key))]
    } else if fromOriginalBinding, let command = workflow.importedKeyboardRoute?.application {
      guard !isReplay, command == workflow.originalHideApplication else { throw .unsupportedWorkflow }

      steps = [.init(metadata: command.meta, payload: .originalHide(command))]
    } else if fromOriginalBinding, let target = workflow.importedKeyboardRoute?.switchSpaceBundleIdentifier {
      guard let command = workflow.originalSwitchSpaceApplication, command.application.bundleIdentifier == target else { throw .unsupportedWorkflow }

      if workflow.importedKeyboardRoute?.claimsSharedPrefix == true {
        guard Self.hasSavedApplication(command) else { throw .unsupportedWorkflow }

        steps = [.init(metadata: command.meta, payload: .originalApplicationOpen(command, requiresRegisteredURL: true))]
      } else {
        steps = [.init(metadata: command.meta, payload: .application(.open, bundleID: target, modifiers: [.switchSpace]))]
      }
    } else if fromOriginalBinding, let route = workflow.importedKeyboardRoute, let action = route.systemAction {
      guard !isReplay, let original = workflow.originalSystemAction, action == original.kind, let effect = SystemCommand.Action(rawValue: action) else { throw .unsupportedWorkflow }

      steps = [.init(metadata: original.meta, payload: .originalSystem(effect))]
    } else if fromOriginalBinding, !isReplay, workflow.importedKeyboardRoute != nil, let focus = workflow.importedOriginalWindowFocus {
      guard let route = cachedOriginalRoute(id, in: file),
            let bundle = frontmostApplication()?.bundleIdentifier,
            route.allowedBundles.isEmpty || route.allowedBundles.contains(bundle),
            route.excludedBundleIdentifiers?.contains(bundle) != true,
            let selection = ServiceWindowCommands.SavedFocus(focus.kind) else { throw .unsupportedWorkflow }

      steps = [.init(metadata: focus.meta, payload: .originalWindowFocus(selection))]
    } else if fromOriginalBinding, !isReplay, let pair = workflow.importedKeyboardRoute?.applicationMenu {
      guard workflow.importedKeyboardRoute?.claimsSharedPrefix == true else { throw .unsupportedWorkflow }

      steps = [.init(metadata: pair.open.meta, payload: .launchForMenu(pair.open)),
               .init(metadata: pair.menu.meta, payload: .originalMenuBar(pair.menu))]
    } else if keyboardPair {
      guard matchedApplication != nil, supported.count == 2, case let .keyboardSequence(output) = supported[1] else { throw .unsupportedWorkflow }

      let first: WorkflowRuntime.Step<Action>
      switch supported[0] {
      case let .menuBar(menu): first = .init(metadata: menu.meta, payload: .originalMenuBar(menu))
      case let .text(text): first = .init(metadata: text.meta, payload: .text(text))
      case let .keyboardSequence(keys): first = .init(metadata: keys.meta, payload: .keyboardSequence(keys))
      default: throw .unsupportedWorkflow
      }
      steps = [first, .init(metadata: output.meta, payload: .keyboardSequence(output))]
    } else if fromOriginalBinding, !isReplay, workflow.importedKeyboardRoute?.textDigest != nil {
      guard matchedApplication != nil, supported.count == 1, case let .text(text) = supported[0] else { throw .unsupportedWorkflow }

      steps = [.init(metadata: text.meta, payload: .text(text))]
    } else if fromOriginalBinding, !isReplay, workflow.importedKeyboardRoute != nil, let menu = workflow.originalMenuBar {
      steps = [.init(metadata: menu.meta, payload: .originalMenuBar(menu))]
    } else if fromOriginalBinding, !isReplay, workflow.importedKeyboardRoute != nil, let command = workflow.originalOpenDestination {
      steps = [.init(metadata: command.meta, payload: .originalOpen(command))]
    } else if fromOriginalBinding, !isReplay, let sequence = workflow.importedKeyboardRoute?.generatedKeyboardSequence {
      // Repeating playback belongs to the physical press and release, never a queued tap.
      guard !guardedPlayback || (matchedApplication != nil && workflow.importedKeyboardRoute?.usesPlaybackEdges == false) else { throw .unsupportedWorkflow }

      let action = workflow.importedKeyboardRoute?.newWindowTiling.map { Action.openAndTileNewWindow(sequence, $0) } ?? .keyboardSequence(sequence)
      steps = [.init(metadata: sequence.meta, payload: action)]
    } else if fromOriginalBinding, !isReplay, let route = workflow.importedKeyboardRoute, route.keys.count > 1,
              let command = workflow.originalApplicationSequenceOpen, route.claimsSharedPrefix == true || !command.modifiers.isEmpty {
      guard let layout = try? KeyCodeSystem.Layout.LegacyShortcutLookup.current(),
            file.approvedImportedKeyboardRoutes(layout: layout)[id] == route,
            let bundle = frontmostApplication()?.bundleIdentifier, route.matchesScope(bundle),
            Self.hasSavedApplication(command, requiresRegisteredURL: false) else { throw .unsupportedWorkflow }

      steps = [.init(metadata: command.meta, payload: .originalApplicationOpen(command))]
    } else if fromOriginalBinding, isReplay || workflow.importedKeyboardRoute == nil || !workflow.hasNativeImportedKeyboardAction {
      guard supported.count == 1, let original = workflow.reviewedOriginalOpen else { throw .unsupportedWorkflow }

      steps = [.init(metadata: original.command.meta, payload: .originalApplication(original.url, bundleID: original.command.application.bundleIdentifier))]
    } else {
      steps = try Self.makeSteps(supported, workflowID: workflow.id) { workflowID, commandID throws(ServiceIPC.Failure) in
        guard origin == .manual, !fromEditor, !isReplay, let cliLocation,
              cliLocation.isDefault, cliLocation.url.isFileURL else { throw .unsupportedWorkflow }

        return try ApprovedInlineShell(
          document: configuration, location: cliLocation, workflowID: workflowID, commandID: commandID,
        )
      }
    }
    let approvedKeyboardPlayback = if case .keyboardTrigger = origin, !isReplay,
                                      heldWorkflowIDs.contains(id) || (fromOriginalBinding && workflow.importedKeyboardRoute?.generatedKeyboardSequence != nil),
                                      steps.count == 1, case .keyboardSequence = steps[0].payload {
      true
    } else { false }
    guard origin == .manual || reviewedButton != nil || approvedKeyboardPlayback || keyboardPair || keyboardShell != nil || !steps.contains(where: \.payload.requiresManualOrigin) else {
      throw .unsupportedWorkflow
    }

    let approvals = steps.flatMap(\.payload.inlineShellApprovals)
    let changesLegacyUserModes = steps.contains { $0.payload.changesLegacyUserModes }
    let shouldRecord: Bool = switch origin {
    case .manual, .keyboardTrigger: reviewedButton == nil && !keyboardPair && !guardedPlayback && !isReplay && approvals.isEmpty && workflow.hasOnlyRepeatableCommands
    case .applicationTrigger: false
    }
    return try await execute(
      steps, id: workflow.id, lane: workflow.execution == "concurrent" ? .concurrent : .serial, origin: origin,
      savedRun: (
        session: workflowSession,
        revision: configurationRevision,
        requiresCurrentRevision: approvedKeyboardPlayback || fromOriginalBinding || companion != nil || isReplay || fromEditor || !approvals.isEmpty || changesLegacyUserModes,
        shouldRecord: shouldRecord,
      ),
      inlineShellApprovals: approvals,
      matchedApplication: matchedApplication, matchedWindowID: reviewedButton == nil ? nil : matchedWindowID,
      guardedPlayback: keyboardPair || guardedPlayback,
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
      case let .dismissNotification(metadata): return .init(metadata: metadata, payload: .dismissNotification)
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
        return .init(metadata: metadata, payload: .legacyUserMode(operation, .init(configurationID: configurationID, modeID: modeID)))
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
        action = id == .openAppInSpace ? Self.navigationAction(.openAppInSpace(bundleID: argument)) : .application(operation, bundleID: argument)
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
    case .dismissNotification: .dismissNotification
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

  private func execute(
    _ steps: [WorkflowRuntime.Step<Action>],
    id: String,
    lane: WorkflowRuntime.Lane,
    origin: WorkflowRuntime.Origin = .manual,
    direct: Bool = false,
    savedRun: (session: UUID, revision: Int, requiresCurrentRevision: Bool, shouldRecord: Bool)? = nil,
    inlineShellApprovals: [ApprovedInlineShell] = [],
    matchedApplication: NSRunningApplication? = nil,
    matchedWindowID: CGWindowID? = nil,
    guardedPlayback: Bool = false,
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
    guard try await runGate.acquire(policy) else { return .init(.noOp) }

    defer { runGate.release() }
    if let savedRun, savedRun.session != workflowSession { throw .workflowsPaused }
    guard !runGate.isStopped else { throw .unavailable }
    guard !Task.isCancelled else { throw origin == .manual ? .runCancelled : .unavailable }

    if let savedRun, savedRun.requiresCurrentRevision, savedRun.revision != configurationRevision { throw .staleConfiguration }
    guard !steps.isEmpty else { return .init(.noOp) }

    for approval in inlineShellApprovals { _ = try approval.approvedSource() }

    if steps.contains(where: \.payload.needsAccessibility) {
      guard hasAccessibility() else { throw .accessibilityRequired }
    }
    if steps.contains(where: \.payload.switchesSpace) {
      guard canPost() else { throw .accessibilityRequired }
    }

    let originalFrontmostApplication = frontmostApplication()
    var state = RunState(originalFrontmostApplication: originalFrontmostApplication, keystrokeDelivery: keystrokeDelivery())
    if let savedRun {
      let launchesForMenu = if case .launchForMenu = steps.first?.payload { true } else { false }
      if launchesForMenu || matchedWindowID != nil || guardedPlayback || inlineShellApprovals.first?.review.copyHandoff != nil {
        state.handoffIsCurrent = { [weak self, revision = savedRun.revision, session = savedRun.session] in
          guard let self else { return false }

          return workflowSession == session && configurationRevision == revision && !configurationReloadFailed && !runGate.isStopped &&
            (!guardedPlayback || originalRoutes?.layout.isCurrent == true)
        }
      }
      state.applyLegacyUserMode = { [weak self, revision = savedRun.revision] action, key in
        try Task.checkCancellation()
        guard let self, !runGate.isStopped else { throw RunFailure.serviceStopped }
        guard configurationRevision == revision, !configurationReloadFailed else { throw RunFailure.staleConfiguration }

        let changed = try legacyUserModes.apply(action, to: key)
        return (changed, legacyUserModes.enabledModes.contains(key))
      }
    }
    if case let .keyboardTrigger(pid) = origin {
      let app = matchedApplication ?? originalFrontmostApplication
      guard let current = originalFrontmostApplication, current == app, let app,
            app.processIdentifier == pid, isApplicationRunning(app) else { return .init(.noOp) }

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

        state.contextVariables = try await captureContext(references, app)
        for step in steps {
          guard case .literalInlineShell = step.payload else { continue }
          guard step.payload.contextReferences.allSatisfy({ state.contextVariables[$0.rawValue]?.isEmpty == false }) else { return .init(.noOp) }
        }
      }
      if let savedRun, savedRun.session != workflowSession { throw ServiceIPC.Failure.workflowsPaused }
      if origin == .manual { try Task.checkCancellation() }
      if case .keyboardTrigger = origin, Task.isCancelled { return .init(.noOp) }
      if !references.isEmpty {
        for approval in inlineShellApprovals { _ = try approval.approvedSource() }
      }

      // Context capture can suspend across a reload; commit history only at scheduling.
      if let savedRun, savedRun.requiresCurrentRevision || savedRun.shouldRecord {
        guard !runGate.isStopped else { throw RunFailure.serviceStopped }

        if savedRun.requiresCurrentRevision, savedRun.revision != configurationRevision {
          throw RunFailure.staleConfiguration
        }
        guard state.keyboardTarget?.matches(frontmostApplication()) ?? true else { return .init(.noOp) }

        if savedRun.shouldRecord, savedRun.revision == configurationRevision { lastWorkflowID = id }
      }
      let run = scheduler.start(request, from: .init(snapshot: state), lane: lane)
      let result = try await withTaskCancellationHandler {
        try await run.value
      } onCancel: {
        run.cancel()
      }
      let snapshot = result.context.snapshot
      return .init(snapshot.changed ? .succeeded : .noOp, output: snapshot.commandOutput)
    } catch is CancellationError where origin == .manual {
      throw .runCancelled
    } catch ServiceIPC.Failure.workflowsPaused {
      throw .workflowsPaused
    } catch RunFailure.staleConfiguration {
      throw .staleConfiguration
    } catch RunFailure.serviceStopped {
      throw .unavailable
    } catch let InlineShellLaunchFailure.authorization(failure) {
      throw failure
    } catch InlineShellLaunchFailure.dispatch {
      throw .workflowFailed
    } catch {
      if let failure = error as? AccessibilitySystem.Failure {
        log.error("Accessibility \(String(describing: failure.kind), privacy: .public) in \(failure.operation, privacy: .public); status \(failure.rawAXStatus ?? 0, privacy: .public)")
      } else if let failure = error as? Spaces.Navigator.Failure {
        if steps.contains(where: { if case .moveWindowToDesktop = $0.payload { true } else { false } }) {
          let bundle = originalFrontmostApplication?.bundleIdentifier ?? "unknown"
          log.error("Space command failed: \(String(describing: failure), privacy: .public) app=\(bundle, privacy: .public)")
        } else {
          log.error("Space command failed: \(String(describing: failure), privacy: .public)")
        }
      } else {
        log.error("Execution failed (\(String(reflecting: type(of: error)), privacy: .public)): \(String(describing: error), privacy: .private)")
      }
      throw direct ? .commandFailed : .workflowFailed
    }
  }

  var canRunKeyboardShell: Bool {
    workflowSession != nil && !configurationReloadFailed && runGate.canAcquireImmediately
  }

  func stop() {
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
  func executeApprovedInlineShell(_ approval: ApprovedInlineShell, environment: [String: String], arguments: [String]? = nil) throws -> String? {
    do {
      return try executeReviewedInlineShell(usesLegacyDirectShell: approval.review.usesLegacyDirectShell, executableShellArguments: arguments ?? approval.review.executableShellArguments, environment: environment) {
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
