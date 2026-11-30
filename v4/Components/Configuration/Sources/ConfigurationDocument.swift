import Commands
import Foundation

public struct ConfigurationDocument: Sendable {
  /// Retains unprojected fields and unsupported payloads exactly as read.
  public let source: Data
  public let configurations: [Configuration]

  public struct Configuration: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let groups: [Group]
  }

  public struct Group: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let symbol: String
    public let color: String
    public let isEnabled: Bool
    public let workflows: [Workflow]
  }

  public struct Workflow: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let isEnabled: Bool
    public let commands: [CommandRow]
  }

  public struct CommandRow: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let isEnabled: Bool?
    public let kind: String?
    public let content: Content

    public enum Content: Sendable {
      case windowFocus(Command.WindowFocus)
      case unsupported
      case invalid(String)
    }
  }
}
