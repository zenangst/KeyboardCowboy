import Foundation

public enum ServiceIPC {
  public static let protocolVersion = 1

  public struct Status: Codable, Equatable, Sendable {
    public enum Configuration: String, Codable, Sendable {
      case loading, missing, loaded, reloadError
    }

    public let serviceVersion: String
    public let configuration: Configuration
    public let hasSnapshot: Bool

    public init(serviceVersion: String, configuration: Configuration, hasSnapshot: Bool) {
      self.serviceVersion = serviceVersion
      self.configuration = configuration
      self.hasSnapshot = hasSnapshot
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

  public enum Failure: String, Codable, LocalizedError, Sendable {
    case unavailable, accessDenied, timedOut, protocolMismatch, unsupportedMethod
    case invalidRequest, invalidResponse, transportError
    case noConfigurationSnapshot, responseTooLarge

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
      case .responseTooLarge: "The workflow list exceeds the Service response limit."
      }
    }
  }

  enum Method: String {
    case status
    case workflowList = "workflow.list"

    var responseLimit: Int {
      self == .workflowList ? 1_048_576 : Socket.defaultFrameLimit
    }
  }

  struct Request: Codable, Sendable {
    let protocolVersion: Int
    let requestID: UUID
    let method: String
  }

  public struct Response: Codable, Sendable {
    public let protocolVersion: Int
    public let requestID: UUID?
    public let status: Status?
    public let workflowList: WorkflowList?
    public let error: Failure?

    public static func failed(_ error: Failure, requestID: UUID? = nil) -> Self {
      Self(protocolVersion: ServiceIPC.protocolVersion, requestID: requestID,
           status: nil, workflowList: nil, error: error)
    }
  }
}
