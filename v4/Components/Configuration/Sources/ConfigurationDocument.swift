import Commands
import Foundation

public struct ConfigurationDocument: Sendable {
  /// The bytes read from disk, used as the optimistic save revision.
  public let source: Data
  public let configurations: [Configuration]
  /// Legacy arrays are browse-only until explicitly imported.
  public let file: ConfigurationFile?

  public struct Configuration: Codable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public var groups: [Group]
    public var userModes: LegacyJSON?
    public var legacyFields: [String: LegacyJSON]?
  }

  public struct Group: Codable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let symbol: String
    public let color: String
    public let isEnabled: Bool
    public var workflows: [Workflow]
    public var rule: LegacyJSON?
    public var userModes: LegacyJSON?
    public var legacyFields: [String: LegacyJSON]?
  }

  public struct Workflow: Codable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public let isEnabled: Bool
    public var commands: [CommandRow]
    public var execution: String?
    public var trigger: LegacyJSON?
    /// An explicit v4 opt-in; legacy trigger payloads never populate this field.
    public var applicationActivationBundleID: String?
    public var keyboardShortcuts: LegacyJSON?
    public var metadata: LegacyJSON?
    public var legacyFields: [String: LegacyJSON]?
  }

  public struct CommandRow: Codable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let isEnabled: Bool?
    public let kind: String?
    public let content: Content
    public var legacyPayload: LegacyJSON?

    public enum Content: Codable, Sendable {
      case windowFocus(Command.WindowFocus)
      case unsupported
      case invalid(String)
    }
  }
}
