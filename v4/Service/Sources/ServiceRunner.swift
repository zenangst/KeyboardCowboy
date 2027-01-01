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
  let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "WorkflowRun")
  let scheduler: WorkflowRuntime.Scheduler<Action, RunState>
  let captureContext: @MainActor (Set<Command.ContextVariable>, NSRunningApplication?) async throws
    -> [String: String]
  let runGate = ServiceRunGate()
  let appleScriptAllowed: @MainActor () -> Bool
  let modeHost: ModeLaunchHost
  let previousWindowFocus: PreviousWindowFocus
  var windowSwitcher: WindowSwitcherPicker?
  typealias PresentMacros = @MainActor (
    NavigationMacros,
    Bool,
    NSRunningApplication,
    CGWindowID,
    @escaping () -> Bool,
  ) async throws -> NavigationMacroPanel?
  let presentMacros: PresentMacros
  var macros = NavigationMacros()
  var macroPanel: NavigationMacroPanel?
  var openingMacros = false

  let presentSwitcher: @MainActor (NSRunningApplication, @escaping () -> Bool) -> WindowSwitcherPicker?
  var configuration: ConfigurationDocument?
  var configurationURL: URL?
  var configurationRevision = 0 {
    didSet {
      runGate.cancelPending(with: .staleConfiguration)
      runGate.interruptSearch()
    }
  }

  var originalRoutes: OriginalRoutes?
  var heldWorkflowIDs: Set<String> = []
  // A fresh token prevents a pending run from surviving pause and resume.
  var workflowSession: UUID? = UUID()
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

  var repeatHistory = RepeatHistory()
  let sessionModeMenu = SessionModeMenu()
  var legacyUserModes = LegacyUserModeState() {
    didSet { sessionModeMenu.items = sessionModeItems() }
  }

  let frontmostApplication: @MainActor @Sendable () -> NSRunningApplication?
  let focusedWindow: @MainActor (NSRunningApplication) async throws -> WindowFocusTarget?
  let hasAccessibility: () -> Bool
  let canPost: () -> Bool
  let secureInput: @MainActor () -> Bool
  let keystrokeDelivery: @MainActor () -> HostInput.KeystrokeDelivery
  let isApplicationRunning: (NSRunningApplication) -> Bool
  let pickOriginalMenuBar: (@MainActor (Command.MenuBar, NSRunningApplication) async throws -> Bool)?
  let presentNotification: @MainActor (String, SavedCommandNotification.Event) -> Bool
  var reportApplicationFailure: (@MainActor (String, ApplicationOpenFailure) -> Void)?

  init(
    windows: ServiceWindowCommands? = nil,
    frontmostApplication: @escaping @MainActor @Sendable ()
      -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
    hasAccessibility: @escaping () -> Bool = { AXIsProcessTrusted() },
    canPost: @escaping () -> Bool = { CGPreflightPostEventAccess() },
    keystrokeDelivery: @escaping @MainActor () -> HostInput.KeystrokeDelivery = { .systemWide },
    isApplicationRunning: @escaping (NSRunningApplication) -> Bool = { !$0.isTerminated },
    presentNotification: (@MainActor (String, SavedCommandNotification.Event) -> Bool)? = nil,
    appleScriptClient: AppleScript.XPC? = nil,
    appleScriptConsent: (@MainActor () -> Bool)? = nil,
    makeScriptDispatcher: (@MainActor () -> ScriptCommandDispatcher)? = nil,
    captureContext: @escaping @MainActor (Set<Command.ContextVariable>, NSRunningApplication?) async throws
      -> [String: String] = {
        try await ServiceWorkflowContext.capture($0, in: $1)
      },
    runSavedSystemAction: Dispatcher.SystemEffect? = nil,
    runOriginalWindowFocus: (
      @MainActor (ServiceWindowCommands.SavedFocus, NSRunningApplication) async throws -> Bool
    )? =
      nil,
    focusedButtonWindow: (@MainActor (NSRunningApplication) async throws -> WindowFocusTarget?)? = nil,
    pinnedClick: @escaping @MainActor (Command.Mouse, NSRunningApplication, CGWindowID) async throws -> Bool = {
      try await HostInput.postSavedMouseClick($0, to: $1, expectedWindowID: $2)
    },
    sheetFree: (@MainActor (pid_t, CGWindowID) async throws -> Bool)? = nil,
    captureTab: (@MainActor (NSRunningApplication, CGWindowID, String) async throws -> TabPress?)? = nil,
    pressPredicate: @escaping @MainActor (
      Command.UIElement.ButtonPredicate,
      NSRunningApplication,
      CGWindowID,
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
      ServiceRunGate.Search?,
    ) async throws -> Bool = { command, app, window, search in
      try await HostInput.pressSavedUIElement(
        command,
        in: app,
        expectedWindowID: window,
        claimEffect: { search?.claim() ?? true },
      )
    },
    runNewWindowTiling: (@MainActor (
      Command.KeyboardSequence,
      Command.WindowTiling.Kind,
      NSRunningApplication,
      HostInput.KeystrokeDelivery,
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
      NSRunningApplication?,
    ) async throws -> Bool)? = nil,
    openSavedDestination: (@MainActor (URL, String?) async throws -> Bool)? = nil,
    openOriginalDestination: (@MainActor (Command.Open) async throws -> Void)? = nil,
    openSavedApplication: (@MainActor (Command.Application) async throws -> Bool)? = nil,
    launchForMenu: (@MainActor (Command.Application) async throws -> NSRunningApplication)? = nil,
    previousWindowFocus: PreviousWindowFocus? = nil,
    spaces: Spaces.Navigator = .init(syntheticSignature: KeyboardActivation.syntheticSignature),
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
    self.previousWindowFocus = previousWindowFocus ?? .init(frontmostApplication: frontmostApplication)
    appleScriptAllowed = { [injected = makeScriptDispatcher != nil] in
      (injected || appleScriptClient != nil) && (appleScriptConsent?() ?? injected)
    }
    let makeDispatcher = makeScriptDispatcher ?? { ScriptCommandDispatcher(.production, isolated: appleScriptClient) }
    let windows = windows ?? ServiceWindowCommands(makeDispatcher: makeDispatcher, consent: appleScriptAllowed)
    let native = Native(openEditor: openEditor, previousWindowFocus: self.previousWindowFocus)
    self.previousWindowFocus.observedFocus = windows.observeStageFocus
    let checks = AccessibilityChecks(accessibility: native.accessibility)
    focusedWindow = focusedButtonWindow ?? native.focusedButtonWindow
    self.presentNotification = presentNotification ?? SavedCommandNotification().present
    let dispatcher = Dispatcher(
      windows: windows, frontmostApplication: frontmostApplication,
      hasAccessibility: hasAccessibility, canPost: canPost,
      makeScriptDispatcher: makeDispatcher, appleScriptAllowed: appleScriptAllowed,
      runSavedSystemAction: runSavedSystemAction ?? windows.runSystem,
      runOriginalWindowFocus: runOriginalWindowFocus ?? windows.runOriginalWindowFocus,
      focusedButtonWindow: focusedWindow, pinnedClick: pinnedClick,
      sheetFree: sheetFree ?? checks.sheetFree, captureTab: captureTab ?? checks.captureTab,
      pressPredicate: pressPredicate,
      resizeChain: resizeChain ?? windows.resizeChain,
      pressSheetButton: pressSheetButton, pressButton: pressButton,
      runNewWindowTiling: runNewWindowTiling ?? native.runNewWindowTiling,
      runApplication: runApplication ?? native.runApplication,
      pickOriginalMenuBar: pickOriginalMenuBar,
      toolbarVisible: toolbarVisible ?? checks.toolbarVisible,
      captureSelectionSearch: captureSelectionSearch ?? checks.captureSelectionSearch,
      secureInput: secureInput, modeHost: modeHost,
      runKeyboardShortcut: runKeyboardShortcut,
      postKeyboardSequence: postKeyboardSequence,
      openDestination: openSavedDestination ?? native.openDestination,
      openOriginalDestination: openOriginalDestination ?? native.openOriginalDestination,
      openSavedApplication: openSavedApplication ?? native.openSavedApplication, launchForMenu: launchForMenu,
      recordAction: recordAction, openOriginalApplication: openOriginalApplication,
      previousWindowFocus: self.previousWindowFocus,
      poster: native.poster, accessibility: native.accessibility,
      runLog: log, spaces: spaces,
    )
    scheduler = Self.makeScheduler(dispatcher, present: self.presentNotification, runLog: log)
  }
}
