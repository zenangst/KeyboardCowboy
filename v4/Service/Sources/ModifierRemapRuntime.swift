import AppKit
import ApplicationServices
import Carbon
import Darwin
import FileSystem
import MachPortSystem
import ModifierRemappingFeature
import Observation
import OSLog
import ServiceIPC

@MainActor
@Observable
final class ModifierRemapRuntime {
  typealias Store = ModifierRemapping.DocumentStore
  typealias RemappingStatus = ServiceIPC.Status.Remapping
  struct Target: Equatable {
    let pid: pid_t
    enum Identity: Equatable {
      case launched(Date)
      case undated(NSRunningApplication)
    }

    let identity: Identity

    init(pid: pid_t, launchDate: Date) {
      self.pid = pid
      identity = .launched(launchDate)
    }

    init?(_ app: NSRunningApplication?) {
      guard let app, !app.isTerminated else { return nil }

      pid = app.processIdentifier
      guard pid > 0 else { return nil }

      identity = app.launchDate.map(Identity.launched) ?? .undated(app)
    }
  }

  static let v3BundleIDs = ["com.zenangst.Keyboard-Cowboy", "com.zenangst.Keyboard-Cowboy.development"]
  let log = Logger(subsystem: "com.zenangst.keyboardcowboy.v4", category: "ModifierRemapping")
  let clock = ContinuousClock()
  let epoch = ContinuousClock.now
  let keyboard: KeyboardActivation
  @MainActor
  struct Host {
    var hasAccess = { CGPreflightListenEventAccess() && CGPreflightPostEventAccess() && AXIsProcessTrusted() }
    var secureInput = { IsSecureEventInputEnabled() }
    var sessionActive = {
      guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }

      return session[kCGSessionOnConsoleKey] as? Bool == true && session[kCGSessionLoginDoneKey] as? Bool == true
        && session["CGSSessionScreenIsLocked"] as? Bool != true
    }

    var keyHeld: (UInt16) -> Bool = { CGEventSource.keyState(.hidSystemState, key: $0) }
    var physicalFlags = { CGEventSource.flagsState(.hidSystemState) }
    var canPost = { CGPreflightPostEventAccess() }
    var frontmost = { ModifierRemapRuntime.target(for: NSWorkspace.shared.frontmostApplication) }
    var runningApplication: (pid_t) -> NSRunningApplication? = NSRunningApplication.init(processIdentifier:)
    var notifications: NotificationCenter = NSWorkspace.shared.notificationCenter
    var postSystem: (CGEvent, CGEventTapProxy?) -> Void = { event, proxy in
      if let proxy { event.tapPostEvent(proxy) } else { event.post(tap: .cgSessionEventTap) }
    }

    var postToTarget: (CGEvent, pid_t) -> Void = { $0.postToPid($1) }
  }

  let host: Host
  let isV3Running: () -> Bool
  let poster = MachPortSystem.KeyboardEventPoster(
    eventSource: nil, syntheticSignature: KeyboardActivation.syntheticSignature,
  )
  var input = ModifierRemapInput()
  var multiInput = MultiModifierRemapInput()
  var delivery = ModifierRemapping.OutputDelivery()
  var functionInput = SystemFunctionInput()
  var functionTimer: Task<Void, Never>?
  var functionTarget: Target?
  var tabTarget: Target?
  var tabArmedAt: UInt64 = 0
  typealias TabOutcome = ServiceIPC.Status.Remapping.TabOutcome
  var tabOutcome: TabOutcome?
  var watch: Task<Void, Never>?
  var watchedURL: URL?
  var recovery: Task<Void, Never>?
  var needsBindingRefresh = false
  var restoreKeyboardBindings: (() -> Void)?
  var sleeping = false
  var inactive = false
  var timer: Task<Void, Never>?
  var multiTimer: Task<Void, Never>?
  struct IdleLetterPress {
    let rule: ModifierRemapping.Rule
    let target: Target
    let flags: CGEventFlags
    var allowsTap = true
  }

  var idleLetterPress: IdleLetterPress?
  var quitTimeout: Task<Void, Never>?
  var quitReply: (() -> Void)?
  var boundaries: [any NSObjectProtocol] = []
  var runningApplications: NSKeyValueObservation?
  var snapshot: Store.Snapshot?
  var escapeSuspended = false
  var reconcileAfterSecureInput = false

  var status = "Modifier remaps are off"
  var isDraining = false
  var isOptedIn: Bool { watch != nil }
  var workflowHoldStatus = "Tab hold is off"
  private(set) var isWorkflowHoldActive = false
  var isWorkflowHoldDraining = false
  typealias TabReason = ServiceIPC.Status.Remapping.TabInactiveReason
  var tabInactiveReason: TabReason = .notOptedIn

  func runtimeStatus(requested: Bool) -> RemappingStatus {
    Self.runtimeStatus(
      requested: requested,
      tapEnabled: keyboard.isRemappingTapEnabled,
      optedIn: isWorkflowHoldActive,
      draining: isWorkflowHoldDraining,
      inactiveReason: tabInactiveReason,
      tabLastOutcome: tabOutcome,
    )
  }

  static func runtimeStatus(
    requested: Bool,
    tapEnabled: Bool,
    optedIn: Bool,
    draining: Bool,
    inactiveReason: ServiceIPC.Status.Remapping.TabInactiveReason,
    tabLastOutcome: ServiceIPC.Status.Remapping.TabOutcome? = nil,
  ) -> RemappingStatus {
    let reason: TabReason? = if draining, tapEnabled {
      .draining
    } else if !requested {
      .remappingOff
    } else if !optedIn {
      inactiveReason
    } else if !tapEnabled {
      .tapUnavailable
    } else {
      nil
    }
    return .init(
      requested: requested,
      tapEnabled: tapEnabled,
      tabOptedIn: optedIn,
      tabInactiveReason: reason,
      tabLastOutcome: tabLastOutcome,
    )
  }

  var wantsTap: Bool { input.session.rule != nil || multiInput.isActive || isWorkflowHoldActive }
  var awaitsSuppressedRelease: Bool {
    input.session.awaitsSuppressedRelease || multiInput.awaitsSuppressedRelease || functionInput.awaitsRelease
  }

  init(
    keyboard: KeyboardActivation,
    host: Host = .init(),
    isV3Running: @escaping () -> Bool = { ModifierRemapRuntime.v3IsRunning },
  ) {
    self.keyboard = keyboard
    self.host = host
    self.isV3Running = isV3Running
  }

  func enable(from url: URL = ModifierRemapping.DocumentStore.defaultURL()) {
    guard !isOptedIn, !isDraining else { return }
    guard !isV3Running() else {
      status = "Quit Keyboard Cowboy v3 before enabling modifier remaps"
      log.info("\(self.status, privacy: .public)")
      return
    }

    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      escapeSuspended = false
      watch = try observe(url) { [weak self] in await self?.reload(from: url) }
      watchedURL = url
      status = "Reading the saved modifier remap…"
      observeBoundaries()
    } catch {
      status = "Could not watch the saved modifier remap"
      log.error("Could not observe modifier-remaps.json.")
    }
  }

  func disable(reason: String = "Modifier remaps are off") {
    stopObserving()
    let cleanedUp = clearEscapePressState()
    var dualRoleCleanedUp = true
    do {
      try installDualRoleRules([])
    } catch {
      dualRoleCleanedUp = false
    }
    finishOrDrain()
    status = cleanedUp && dualRoleCleanedUp ? reason : "Press and release a held modifier if it stays active"
  }

  func applyWorkflowHold(_ rule: ModifierRemapping.Document.WorkflowHold?) {
    let enabled = rule?.isEnabled == true
    if enabled == isWorkflowHoldActive, !enabled || functionInput.rule == rule { return }
    let needsBaseline = !isWorkflowHoldActive && !functionInput.awaitsRelease
    cancelTabHold("Workflow hold is off")
    guard enabled else { finishOrDrain(); return }

    if let blocked = activationBlocker {
      tabInactiveReason = blocked.reason
      workflowHoldStatus = blocked.message
      if blocked.reason == .secureInput { suspendForSecureInput() }
      return
    }
    functionInput.rule = rule
    do {
      if !keyboard.isRemappingTapEnabled { try startTap() }
      if needsBaseline { rebaseTab() }
      isWorkflowHoldActive = true
      tabOutcome = .noTabCallback
      workflowHoldStatus = "Workflow hold applies Fn to keyboard events"
      observeBoundaries()
    } catch {
      tabInactiveReason = .tapUnavailable
      workflowHoldStatus = "Could not enable Tab hold: \(error.localizedDescription)"
    }
  }

  func disableTabHold(reason: String = "Tab hold is off", code: TabReason = .notOptedIn) {
    cancelTabHold(reason, code: code)
    finishOrDrain()
  }

  func cancelTabHold(_ reason: String, code: TabReason = .notOptedIn) {
    keyboard.cancelDesktopDispatch()
    tabInactiveReason = code
    cancelFunctionHold()
    if code == .secureInput, let functionTarget { releaseFunctionPairs(from: functionTarget) }
    tabTarget = nil
    isWorkflowHoldActive = false
    tabOutcome = nil
    workflowHoldStatus = reason
  }
}
