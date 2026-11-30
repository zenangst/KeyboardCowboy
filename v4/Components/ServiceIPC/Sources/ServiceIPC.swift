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

  public enum Failure: String, Codable, LocalizedError, Sendable {
    case unavailable, accessDenied, timedOut, protocolMismatch, unsupportedMethod
    case invalidRequest, invalidResponse, transportError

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
      }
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
    public let error: Failure?

    public static func failed(_ error: Failure, requestID: UUID? = nil) -> Self {
      Self(protocolVersion: ServiceIPC.protocolVersion, requestID: requestID, status: nil, error: error)
    }
  }
}
