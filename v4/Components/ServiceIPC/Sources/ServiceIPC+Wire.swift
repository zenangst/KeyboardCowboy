import Foundation

extension ServiceIPC {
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
    var workflowID: String?
    var commandID: String?
    var commandArgument: String?
    var applicationBundleID: String?
    var windowScope: WindowScope?
    var runID: UUID?
    var displayID: UInt32?
    var spaceID: UInt64?
    var windowID: UInt32?
    var index: UInt32?
    var configurationDigest: Data?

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
