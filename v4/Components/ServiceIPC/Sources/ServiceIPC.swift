import Foundation

public enum ServiceIPC {
  public static let protocolVersion = 1

  public struct Status: Codable, Equatable, Sendable {
    public enum Configuration: String, Codable, Sendable {
      case loading, missing, loaded, reloadError
    }

    public struct Remapping: Codable, Equatable, Sendable {
      public enum TabInactiveReason: String, Codable, Sendable {
        case remappingOff, notOptedIn, conflictingRuntime, permissions, secureInput, prerequisiteUnavailable
        case tapUnavailable, interrupted, sessionChanged, outputFailure, draining
      }

      public let requested: Bool
      public let tapEnabled: Bool
      public let tabOptedIn: Bool
      public let tabInactiveReason: TabInactiveReason?
      public enum TabOutcome: String, Codable, Sendable {
        case noTabCallback, noInitialDown, rejectedStale, rejectedModifiers, rejectedTarget, rejectedBlocker,
             rejectedOwnership
        case claimed, cancelled, queued, dispatched, launchFailed
      }

      public let tabLastOutcome: TabOutcome?

      public init(
        requested: Bool,
        tapEnabled: Bool,
        tabOptedIn: Bool,
        tabInactiveReason: TabInactiveReason?,
        tabLastOutcome: TabOutcome? = nil
      ) {
        self.requested = requested
        self.tapEnabled = tapEnabled
        self.tabOptedIn = tabOptedIn
        self.tabInactiveReason = tabInactiveReason
        self.tabLastOutcome = tabLastOutcome
      }
    }

    public let serviceVersion: String
    public let configuration: Configuration
    public let hasSnapshot: Bool
    public let keyboardModeID: String?
    public var remapping: Remapping?

    public init(
      serviceVersion: String,
      configuration: Configuration,
      hasSnapshot: Bool,
      keyboardModeID: String? = nil
    ) {
      self.serviceVersion = serviceVersion
      self.configuration = configuration
      self.hasSnapshot = hasSnapshot
      self.keyboardModeID = keyboardModeID
    }
  }

  public struct WorkflowList: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Sendable {
      public let configurationID: String
      public let groupID: String
      public let id: String
      public let name: String
      public let isEnabled: Bool

      public init(configurationID: String, groupID: String, id: String, name: String, isEnabled: Bool) {
        self.configurationID = configurationID
        self.groupID = groupID
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
      }
    }

    public let workflows: [Row]
    public let isStale: Bool

    public init(workflows: [Row], isStale: Bool) {
      self.workflows = workflows
      self.isStale = isStale
    }
  }

  public enum CommandID: String, CaseIterable, Sendable {
    case nextWindowInStack = "window.focus.cycle-stack"
    case nextWindowInSpace = "window.focus.next-in-space"
    case previousWindowInSpace = "window.focus.previous-in-space"
    case lastFocusedWindow = "window.focus.last"
    case previousWindowInStack = "window.focus.previous-in-stack"
    case fillWindow = "window.fill"
    case centerWindow = "window.center"
    case focusLeft = "window.focus.left"
    case focusRight = "window.focus.right"
    case focusUp = "window.focus.up"
    case focusDown = "window.focus.down"
    case focusTopLeft = "window.focus.top-left"
    case focusTopRight = "window.focus.top-right"
    case focusBottomLeft = "window.focus.bottom-left"
    case focusBottomRight = "window.focus.bottom-right"
    case focusCenter = "window.focus.center"
    case nextWindowInApp = "window.focus.next-in-app"
    case previousWindowInApp = "window.focus.previous-in-app"
    case tileLeft = "window.tile.left"
    case tileRight = "window.tile.right"
    case tileTop = "window.tile.top"
    case tileBottom = "window.tile.bottom"
    case tileTopLeft = "window.tile.top-left"
    case tileTopRight = "window.tile.top-right"
    case tileBottomLeft = "window.tile.bottom-left"
    case tileBottomRight = "window.tile.bottom-right"
    case zoomWindow = "window.zoom"
    case previousWindowSize = "window.previous-size"
    case arrangeLeftRight = "window.arrange.left-right"
    case arrangeRightLeft = "window.arrange.right-left"
    case arrangeTopBottom = "window.arrange.top-bottom"
    case arrangeBottomTop = "window.arrange.bottom-top"
    case arrangeLeftQuarters = "window.arrange.left-quarters"
    case arrangeRightQuarters = "window.arrange.right-quarters"
    case arrangeTopQuarters = "window.arrange.top-quarters"
    case arrangeBottomQuarters = "window.arrange.bottom-quarters"
    case arrangeDynamicQuarters = "window.arrange.dynamic-quarters"
    case arrangeQuarters = "window.arrange.quarters"
    case moveToNextDisplay = "window.move.next-display"
    case moveToNextDisplayRelative = "window.move.next-display-relative"
    case tidyWindows = "window.tidy"
    case fillAllWindows = "window.fill-all"
    case minimizeAllWindows = "window.minimize-all"
    case openApp = "open.app"
    case openAppInSpace = "open.app.in-space"
    case openURL = "open.url"
    case openFile = "open.file"
    case insertText = "text.insert"
    case pasteText = "text.paste"
    case typeText = "text.type"
    case runShortcut = "shortcut.run"
    case closeApp = "app.close"
    case hideApp = "app.hide"
    case unhideApp = "app.unhide"
    case setKeyboardMode = "mode.set"
    case clearKeyboardMode = "mode.clear"
    case nextSpace = "space.next"
    case previousSpace = "space.previous"
    case desktopSpace = "space.desktop"
    case moveWindowToDesktop = "window.move.to-desktop"
    case dismissNotification = "system.notifications.dismiss"
    case openNotification = "system.notifications.open"
    case openNotificationDetails = "system.notifications.openDetails"
    case backSpace = "space.back"

    public var requiresArgument: Bool {
      switch self {
      case .openApp, .openAppInSpace, .openURL, .openFile, .insertText, .pasteText, .typeText, .runShortcut,
           .closeApp, .hideApp, .unhideApp: true
      case .setKeyboardMode, .desktopSpace, .moveWindowToDesktop: true
      default: false
      }
    }

    public var supportsApplicationBundleID: Bool { self == .openURL || self == .openFile }

    public func acceptsArgument(_ argument: String?) -> Bool {
      switch self {
      case .nextSpace, .previousSpace: argument == nil || argument == "--wrap"
      case .lastFocusedWindow: argument == nil || argument == "--across-spaces"
      default: requiresArgument == (argument != nil)
      }
    }
  }

  public enum RunOutcome: String, Codable, Sendable {
    case succeeded, noOp
  }

  public enum OrderedSelector: String, Codable, Equatable, Sendable {
    case first, last, prev, next

    public var requiresCurrent: Bool { self == .prev || self == .next }
  }

  public enum DisplayPosition: String, Codable, Sendable {
    case north, east, south, west, mouse
  }

  public enum DisplayOwnerSelector: Sendable, Equatable {
    case space(UInt64)
    case window(UInt32)
  }

  public enum SpaceSelector: Sendable, Equatable {
    case id(UInt64)
    case display(UInt32)
  }

  public enum WindowSelector: Sendable, Equatable {
    case id(UInt32)
    case display(UInt32)
    case space(UInt64)
  }

  public struct Run: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
      case running, cancellationRequested, succeeded, noOp, failed, cancelled
    }

    public let id: UUID
    public let state: State
    public let error: Failure?

    public init(id: UUID, state: State, error: Failure? = nil) {
      self.id = id
      self.state = state
      self.error = error
    }
  }

  public struct CommandResult: Sendable {
    public let outcome: RunOutcome
    public let output: String?

    public init(_ outcome: RunOutcome, output: String? = nil) {
      self.outcome = outcome
      self.output = output
    }
  }

  public enum Failure: String, Codable, LocalizedError, Sendable {
    case unavailable, accessDenied, timedOut, protocolMismatch, unsupportedMethod
    case invalidRequest, invalidResponse, transportError
    case noConfigurationSnapshot, responseTooLarge
    case staleConfiguration, activationReviewRequired, workflowNotFound, ambiguousWorkflowID
    case configurationMismatch, editorWorkflowRequiresExternalContext
    case workflowDisabled, workflowsPaused, unsupportedWorkflow, workflowBusy, accessibilityRequired
    case workflowFailed, workflowOutcomeUnknown, inlineShellApprovalRequired, keyboardScriptApprovalRequired
    case commandNotFound, commandBusy, commandFailed, commandOutcomeUnknown, shortcutOutputUnavailable
    case commandQueueFull, commandQueueTimedOut
    case keyboardModeNotFound, windowQueryFailed, displayQueryFailed, spaceQueryUnavailable
    /// The requested display, Space, or window is known to be absent.
    case queryTargetNotFound
    /// The requested membership could not be determined or was ambiguous.
    case queryMembershipUnavailable
    /// The current display, Space, or window is unknown or changed during the query.
    case queryCurrentUnavailable
    case queryPointerUnavailable
    /// The Service could not determine the ordering of displays or Spaces.
    case queryOrderUnavailable
    case runNotFound, runCancelled, runIDAlreadyExists, runCapacityReached, runIDCapacityReached

    public var errorDescription: String? {
      switch self {
      case .unavailable: "Keyboard Cowboy v4 Service is not running. Open it and try again."
      case .accessDenied: "Cannot access the Keyboard Cowboy v4 Service socket."
      case .timedOut: "Keyboard Cowboy v4 Service did not respond in time."
      case .protocolMismatch: "kc and the Service use incompatible protocol versions."
      case .unsupportedMethod: "The Service does not support this request."
      case .invalidRequest: "The Service received an invalid request."
      case .invalidResponse: "The Service returned an invalid response."
      case .transportError: "Could not communicate with Keyboard Cowboy v4 Service."
      case .noConfigurationSnapshot: "The Service has not loaded a workflow configuration."
      case .responseTooLarge: "The response exceeds the Service limit. A submitted command may already have run."
      case .staleConfiguration: "Fix the configuration reload error before running workflows."
      case .configurationMismatch: """
        The Service is not using the same saved configuration as the Editor. Wait for it to reload or open it with the \
        default configuration.
        """
      case .editorWorkflowRequiresExternalContext:
        "This workflow needs context the Editor can’t provide. Use kc workflow run with the intended app frontmost."
      case .activationReviewRequired: "Use a v4 configuration that has been approved for activation."
      case .workflowNotFound: "No saved workflow has that ID."
      case .ambiguousWorkflowID: "More than one saved workflow has that ID."
      case .workflowDisabled: "The workflow or its group is disabled."
      case .workflowsPaused: "Workflows are paused. Turn Workflows back on in the Keyboard Cowboy menu bar."
      case .unsupportedWorkflow: "The workflow contains an enabled command that is unsupported or invalid."
      case .inlineShellApprovalRequired:
        "Review and approve each enabled inline shell command before running this workflow."
      case .keyboardScriptApprovalRequired: "Review and approve this script’s saved keyboard shortcut."
      case .workflowBusy, .commandBusy: "The Service is already running a workflow or command."
      case .accessibilityRequired: "Grant the v4 Service Accessibility permission to control windows or post keys."
      case .workflowFailed: "The Service could not complete the workflow."
      case .workflowOutcomeUnknown:
        "The workflow outcome is unknown. It may still have run; do not retry automatically."
      case .commandNotFound: "The Service does not support that command ID."
      case .commandQueueFull: "The command queue is full. This command did not run."
      case .commandQueueTimedOut: "The command waited too long in the queue and did not run."
      case .commandFailed: "The Service could not complete the command."
      case .commandOutcomeUnknown: "The command outcome is unknown. It may still have run; do not retry automatically."
      case .shortcutOutputUnavailable: "The shortcut ran, but its stdout was not available as UTF-8 text."
      case .keyboardModeNotFound: "No eligible keyboard binding declares that mode ID."
      case .windowQueryFailed: "The Service could not read the window inventory."
      case .displayQueryFailed: "The Service could not read the display inventory."
      case .spaceQueryUnavailable: "The Service could not read the Space inventory."
      case .queryTargetNotFound: "The Service could not find the requested display, Space, or window."
      case .queryMembershipUnavailable: "The Service could not determine the requested display or Space membership."
      case .queryCurrentUnavailable: "The Service could not determine the current display, Space, or window."
      case .queryPointerUnavailable: "The Service could not verify the display, Space, or window under the pointer."
      case .queryOrderUnavailable: "The Service could not determine the order of displays or Spaces."
      case .runNotFound: "No run with that ID is retained by the Service."
      case .runCancelled: "The run was cancelled. Actions already taken were not undone."
      case .runIDAlreadyExists: "That run ID has already been used in this Service session."
      case .runCapacityReached: "The Service has reached its limit for active runs. This run did not start."
      case .runIDCapacityReached:
        "The Service has reached its session limit for reserved run IDs. This run did not start."
      }
    }
  }

  enum Method: String {
    case status
    case workflowList = "workflow.list"
    case workflowRun = "workflow.run"
    /// Older Services must reject Editor runs rather than ignoring the snapshot check.
    case editorWorkflowRun = "workflow.run-from-editor"
    // A Service that cannot guarantee tracking must reject these requests before running anything.
    case workflowRunTracked = "workflow.run-tracked"
    case workflowRunDetached = "workflow.run-detached"
    case commandList = "command.list"
    case commandRun = "command.run"
    // Use a distinct method so older Services cannot silently drop the app target.
    case commandRunInApp = "command.run-in-app"
    // Older Services must reject this request before launching a shortcut.
    case commandRunWithOutput = "command.run-with-output"
    case commandRunTracked = "command.run-tracked"
    case commandRunInAppTracked = "command.run-in-app-tracked"
    case commandRunWithOutputTracked = "command.run-with-output-tracked"
    case commandRunDetached = "command.run-detached"
    case runStatus = "run.status"
    case runCancel = "run.cancel"
    case windowList = "window.list"
    case displayList = "display.list"
    case spaceList = "space.list"
    // Older Services must reject selectors instead of returning an unfiltered list.
    case displayGet = "display.get"
    case displayListOnSpace = "display.list-on-space"
    case displayListOnWindow = "display.list-on-window"
    case spaceGet = "space.get"
    case spaceListOnDisplay = "space.list-on-display"
    case spaceListForWindow = "space.list-for-window"
    case windowGet = "window.get"
    // Older Services must reject a projection instead of returning the legacy window row.
    case windowDetails = "window.details"
    case windowListOnDisplay = "window.list-on-display"
    case windowListOnSpace = "window.list-on-space"
    // Older Services must reject list projections instead of returning a legacy list.
    case inventoryProject = "inventory.project"
    case displayCurrent = "display.current"
    case spaceCurrent = "space.current"
    case windowCurrent = "window.current"
    // Older Services must reject index lookups instead of returning an unfiltered list.
    case displayAtIndex = "display.at-index"
    case spaceAtIndex = "space.at-index"
    case displayOrdered = "display.ordered"
    case spaceOrdered = "space.ordered"
    case displayPosition = "display.position"
    case spaceMouse = "space.mouse"
    case windowMouse = "window.mouse"

    var isDetached: Bool {
      self == .workflowRunDetached || self == .commandRunDetached
    }

    var reservesRunID: Bool {
      switch self {
      case .workflowRunTracked, .workflowRunDetached, .commandRunTracked, .commandRunInAppTracked,
           .commandRunWithOutputTracked, .commandRunDetached: true
      default: false
      }
    }

    var requiresApplicationBundleID: Bool {
      self == .commandRunInApp || self == .commandRunInAppTracked
    }

    var includesCommandOutput: Bool {
      self == .commandRunWithOutput || self == .commandRunWithOutputTracked
    }

    var isRunLookup: Bool {
      self == .runStatus || self == .runCancel
    }

    var isInventoryQuery: Bool {
      switch self {
      case .windowList, .displayList, .spaceList, .inventoryProject, .displayCurrent, .spaceCurrent, .windowCurrent,
           .displayAtIndex, .spaceAtIndex, .displayOrdered, .spaceOrdered,
           .displayPosition, .spaceMouse, .windowMouse: true
      default: selectorIDField != nil
      }
    }

    var isCurrentQuery: Bool {
      self == .displayCurrent || self == .spaceCurrent || self == .windowCurrent
    }

    var isIndexQuery: Bool {
      self == .displayAtIndex || self == .spaceAtIndex
    }

    var isOrderedQuery: Bool {
      self == .displayOrdered || self == .spaceOrdered
    }

    var isPositionQuery: Bool {
      self == .displayPosition || self == .spaceMouse || self == .windowMouse
    }

    var selectorIDField: String? {
      switch self {
      case .displayGet, .spaceListOnDisplay, .windowListOnDisplay: "displayID"
      case .spaceGet, .windowListOnSpace, .displayListOnSpace: "spaceID"
      case .windowGet, .windowDetails, .displayListOnWindow, .spaceListForWindow: "windowID"
      default: nil
      }
    }

    var unknownOutcome: Failure? {
      switch self {
      case .workflowRun, .workflowRunTracked, .workflowRunDetached, .editorWorkflowRun: .workflowOutcomeUnknown
      case .commandRun, .commandRunInApp, .commandRunWithOutput, .commandRunTracked, .commandRunInAppTracked,
           .commandRunWithOutputTracked, .commandRunDetached: .commandOutcomeUnknown
      default: nil
      }
    }

    var responseLimit: Int {
      if isInventoryQuery { return 1_048_576 }
      switch self {
      case .workflowList, .commandRunWithOutput, .commandRunWithOutputTracked: return 1_048_576
      default: return Socket.defaultFrameLimit
      }
    }
  }

  struct Request: Codable, Sendable {
    let protocolVersion: Int
    let requestID: UUID
    let method: String
    var workflowID: String? = nil
    var commandID: String? = nil
    var commandArgument: String? = nil
    var applicationBundleID: String? = nil
    var windowScope: WindowScope? = nil
    var runID: UUID? = nil
    var displayID: UInt32? = nil
    var spaceID: UInt64? = nil
    var windowID: UInt32? = nil
    var index: UInt32? = nil
    var configurationDigest: Data? = nil

    private struct Envelope: Decodable {
      let protocolVersion: Int
      let requestID: UUID
      let method: String
    }

    /// Preserve correlation when strict query validation rejects unrelated fields that fail to decode.
    static func recoverEnvelope(from bytes: Data) -> Self? {
      guard let envelope = try? JSONDecoder().decode(Envelope.self, from: bytes),
            let method = Method(rawValue: envelope.method),
            method == .inventoryProject || method.isCurrentQuery || method.isIndexQuery || method.isOrderedQuery
            || method.isPositionQuery
      else { return nil }

      return Self(protocolVersion: envelope.protocolVersion, requestID: envelope.requestID, method: envelope.method)
    }
  }

  public struct Response: Codable, Sendable {
    public let protocolVersion: Int
    public let requestID: UUID?
    public let status: Status?
    public let workflowList: WorkflowList?
    public let workflowRun: RunOutcome?
    public let commandList: [String]?
    public let commandRun: RunOutcome?
    public let commandOutput: String?
    public let windowList: WindowList?
    public let windowDetails: WindowDetails?
    public let displayList: DisplayList?
    public let spaceList: SpaceList?
    public let inventoryProjection: InventoryProjection?
    public let run: Run?
    public let error: Failure?

    public static func failed(_ error: Failure, requestID: UUID? = nil) -> Self {
      Self(requestID: requestID, error: error)
    }

    init(
      requestID: UUID?, status: Status? = nil, workflowList: WorkflowList? = nil,
      workflowRun: RunOutcome? = nil, commandList: [String]? = nil, commandRun: RunOutcome? = nil,
      commandOutput: String? = nil, windowList: WindowList? = nil, windowDetails: WindowDetails? = nil,
      displayList: DisplayList? = nil, spaceList: SpaceList? = nil, inventoryProjection: InventoryProjection? = nil,
      run: Run? = nil, error: Failure? = nil,
    ) {
      protocolVersion = ServiceIPC.protocolVersion
      self.requestID = requestID
      self.status = status
      self.workflowList = workflowList
      self.workflowRun = workflowRun
      self.commandList = commandList
      self.commandRun = commandRun
      self.commandOutput = commandOutput
      self.windowList = windowList
      self.windowDetails = windowDetails
      self.displayList = displayList
      self.spaceList = spaceList
      self.inventoryProjection = inventoryProjection
      self.run = run
      self.error = error
    }
  }
}
