import Commands
import Foundation

public extension ConfigurationDocument {
  struct CommandRow: Codable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let isEnabled: Bool?
    public let kind: String?
    public let content: Content
    public var legacyPayload: LegacyJSON?
    /// Migration-only review state. It never changes execution or activation eligibility.
    public var migrationReview: MigrationReview?
    /// Identity of this shell or JXA source revision; this is not consent.
    public internal(set) var inlineShellRevision: UUID?
    /// Pins a saved keyboard proposal to its script. This is not an execution grant.
    var keyboardScriptDigest: Data?
    /// Review evidence for a migrated edited shell, independent of its original execution pin.
    var migratedShellClaimDigest: Data?

    public enum DockAction: String, Codable, Sendable {
      case applicationWindows
      case missionControl
      case showDesktop
    }

    public enum UserModeAction: String, CaseIterable, Codable, Sendable {
      case enable, disable, toggle
    }

    public enum KeyboardPanelAction: String, CaseIterable, Codable, Sendable {
      case recordMacro, removeMacro, windowSwitcher
    }

    public enum NavigationAction: Codable, Equatable, Sendable {
      case openAppInSpace(bundleID: String)
      case desktop(Int), moveWindowToDesktop(Int)
      case nextSpace(wrap: Bool), previousSpace(wrap: Bool), backSpace
      case lastFocusedWindow(acrossSpaces: Bool)

      public var isValid: Bool {
        switch self {
        case let .openAppInSpace(bundleID): Command.Open.isBundleIdentifier(bundleID)
        case let .desktop(number), let .moveWindowToDesktop(number): number > 0
        default: true
        }
      }
    }

    public enum Content: Codable, Sendable {
      case windowFocus(Command.WindowFocus)
      case windowTiling(Command.WindowTiling)
      case windowManagement(Command.WindowManagement)
      case windowTidy(Command.WindowTidy)
      case windowSystem(Command.WindowSystem)
      case dock(DockAction, metadata: Command.Metadata)
      case showNotificationCenter(Command.Metadata)
      case navigation(NavigationAction, metadata: Command.Metadata)
      case dismissNotification(Command.Metadata)
      case openNotification(Command.Metadata)
      case openNotificationDetails(Command.Metadata)
      case inputSource(Command.InputSource)
      case keyboardSequence(Command.KeyboardSequence)
      case open(Command.Open)
      case application(Command.Application)
      // Archive-only cases for existing v4 files. New imports retain the original payload as unsupported.
      case appFocus(ArchivedAppFocus)
      case workspace(ArchivedWorkspace, metadata: Command.Metadata)
      case assignWorkspace(workspaceID: String, metadata: Command.Metadata)
      case moveWorkspace(ArchivedWorkspace, metadata: Command.Metadata)
      case previousWorkspace(Command.Metadata)
      case text(Command.Text)
      case shortcut(Command.Shortcut)
      case script(Command.Script)
      // Draft-only dependencies. Neither source is a literal execution or approval candidate.
      case selectionProducer(Command.Script, consumerID: String)
      case outputJXA(Command.Script, producerID: String, variable: String)
      case mouse(Command.Mouse)
      case menuBar(Command.MenuBar)
      case uiElement(Command.UIElement)
      case buttonPredicate(Command.UIElement.ButtonPredicate, ids: [String], metadata: Command.Metadata)
      case activateLastApplication(Command.Metadata)
      case keyboardPanel(KeyboardPanelAction, macroID: String?, metadata: Command.Metadata)
      case userMode(UserModeAction, modeID: String, metadata: Command.Metadata)
      // Draft evidence only. A saved label and flag cannot restore a missing definition.
      case unresolvedUserMode(
        UserModeAction, modeID: String, name: String, savedEnabled: Bool, metadata: Command.Metadata,
      )
      /// Interactive v3 Command Line evidence; the archived argument is never dispatched as a shell.
      case unresolvedCommandLine(argument: String, metadata: Command.Metadata)
      case legacyUserMode(UserModeAction, modeID: String, metadata: Command.Metadata)
      case repeatLastWorkflow(Command.Metadata)
      case runWorkflow(Command.WorkflowCall)
      case unsupported
      case invalid(String)
    }

    public struct MigrationReview: Codable, Equatable, Sendable {
      public enum Status: String, Codable, Sendable {
        case unresolved
        case verified
      }

      /// SHA-256 of row identity, exact archive, kind and typed native intent.
      public let sourceDigest: Data
      public var status: Status
      public var accepted: Bool
      public var evidence: [String]

      public init(sourceDigest: Data, status: Status = .unresolved, accepted: Bool = false, evidence: [String] = []) {
        self.sourceDigest = sourceDigest
        self.status = status
        self.accepted = accepted && status == .verified
        self.evidence = evidence
      }

      private enum CodingKeys: String, CodingKey { case sourceDigest, status, accepted, evidence }

      public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sourceDigest = try values.decode(Data.self, forKey: .sourceDigest)
        status = try values.decode(Status.self, forKey: .status)
        accepted = try values.decode(Bool.self, forKey: .accepted) && status == .verified
        evidence = try values.decodeIfPresent([String].self, forKey: .evidence) ?? []
      }

      public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(sourceDigest, forKey: .sourceDigest)
        try values.encode(status, forKey: .status)
        try values.encode(accepted && status == .verified, forKey: .accepted)
        try values.encode(evidence, forKey: .evidence)
      }
    }
  }
}

public extension ConfigurationDocument.CommandRow {
  init(from decoder: any Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    id = try fields.decode(String.self, forKey: .id)
    name = try fields.decode(String.self, forKey: .name)
    isEnabled = try fields.decodeIfPresent(Bool.self, forKey: .isEnabled)
    kind = try fields.decodeIfPresent(String.self, forKey: .kind)
    legacyPayload = try fields.decodeIfPresent(LegacyJSON.self, forKey: .legacyPayload)
    migrationReview = try fields.decodeIfPresent(MigrationReview.self, forKey: .migrationReview)
    inlineShellRevision = try fields.decodeIfPresent(UUID.self, forKey: .inlineShellRevision)
    keyboardScriptDigest = try fields.decodeIfPresent(Data.self, forKey: .keyboardScriptDigest)
    migratedShellClaimDigest = try fields.decodeIfPresent(Data.self, forKey: .migratedShellClaimDigest)
    do {
      content = try fields.decode(Content.self, forKey: .content)
    } catch is DecodingError where fields.contains(.content) {
      // Preserve the original document bytes; the round-trip guard refuses a lossy save.
      content = .invalid("Unsupported or invalid command payload.")
    }
  }
}
