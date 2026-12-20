import Commands
import Foundation
import WorkspacesFeature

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
    do {
      content = try fields.decode(Content.self, forKey: .content)
    } catch is DecodingError where fields.contains(.content) {
      // Preserve the original document bytes; the round-trip guard refuses a lossy save.
      content = .invalid("Unsupported or invalid command payload.")
    }
  }
}

public struct ConfigurationDocument: Sendable {
  /// The bytes read from disk, used as the optimistic save revision.
  public let source: Data
  public let configurations: [Configuration]
  /// Legacy arrays are browse-only until explicitly imported.
  public let file: ConfigurationFile?
  /// Canonical v4 bytes after a recognized upgrade; `source` stays the on-disk save revision.
  var upgradedSource: Data?

  public struct Configuration: Codable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public var groups: [Group]
    /// Opt-in priority among original imported keyboard claims, in this configuration only.
    public var preferredImportedKeyboardGroupIDs: [String]?
    public var userModes: LegacyJSON?
    public var legacyFields: [String: LegacyJSON]?
  }

  public struct Group: Codable, Identifiable, Sendable {
    public let id: String
    public internal(set) var name: String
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
    public var isEnabled: Bool
    public var commands: [CommandRow]
    public var execution: String?
    public var trigger: LegacyJSON?
    /// An explicit v4 rule, including exact frontmost rules retained by the v3 importer.
    public var applicationActivationBundleID: String?
    public var applicationCompanionActivation: ApplicationCompanionActivation?
    /// An explicit v4 chord; imported legacy shortcuts never populate this field.
    public var keyboardActivation: KeyboardActivation?
    /// Explicit migration of an audited original binding. Older services ignore it.
    public var reviewedQuoteLayerTap: ConfigurationFile.ImportedKeyboardRoute?
    public var reviewedOriginalKeyCode: UInt16?
    public internal(set) var importedKeyboardRoute: ConfigurationFile.ImportedKeyboardRoute?
    public internal(set) var reviewedLayoutConversion: ConfigurationFile.LayoutConversion?
    /// Kept separate so builds without mode support ignore it instead of installing an ordinary chord.
    public var keyboardModeActivation: KeyboardActivation?
    /// Separate from single chords so older Services cannot install the prefix alone.
    public var keyboardSequenceActivation: KeyboardSequenceActivation?
    public var keyboardShortcuts: LegacyJSON?
    public var metadata: LegacyJSON?
    public var legacyFields: [String: LegacyJSON]?

    public struct ApplicationCompanionActivation: Codable, Sendable {
      public enum Context: String, Codable, Sendable { case launched, frontMost }

      public let bundleIdentifier: String
      public let contexts: [Context]
      public let command: Command.Application

      public init(bundleIdentifier: String, contexts: [Context], command: Command.Application) {
        self.bundleIdentifier = bundleIdentifier
        self.contexts = contexts
        self.command = command
      }
    }

    public struct KeyboardActivation: Codable, Sendable {
      public enum Modifier: String, Codable, Sendable {
        case command, control, option, shift, function
      }

      public let keyCode: UInt16
      public let modifiers: [Modifier]
      /// An exact frontmost bundle ID; nil means global.
      public let bundleIdentifier: String?
      public let modeID: String?
      /// Opt in to consuming the matched key pair. Ordinary chords still pass through.
      public let consumesInput: Bool?
      /// Set when v4 authors a new ordinary shortcut under retained configuration-level v3 modes.
      public internal(set) var isImportedWorkflowShortcut: Bool?

      public init(
        keyCode: UInt16, modifiers: [Modifier], bundleIdentifier: String? = nil, modeID: String? = nil,
        consumesInput: Bool? = nil,
      ) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.bundleIdentifier = bundleIdentifier
        self.modeID = modeID
        self.consumesInput = consumesInput
      }
    }

    public struct KeyboardSequenceActivation: Codable, Sendable {
      public struct Chord: Codable, Sendable {
        public typealias Modifier = KeyboardActivation.Modifier

        public let keyCode: UInt16
        public let modifiers: [Modifier]

        public init(keyCode: UInt16, modifiers: [Modifier]) {
          self.keyCode = keyCode
          self.modifiers = modifiers
        }
      }

      public static let supportedLengths = 2 ... 32

      public let chords: [Chord]
      public let bundleIdentifier: String?
      /// An app-scoped opt-in to suppress a match and replay an unused prefix.
      public let leaderKey: Bool?
      public let heldLeader: Bool?
      public let minimumHoldMilliseconds: Int?
      public let allowRepeat: Bool?
      public var consumesInput: Bool { leaderKey == true || heldLeader == true }

      public init(chords: [Chord], bundleIdentifier: String? = nil, leaderKey: Bool? = nil, heldLeader: Bool? = nil, minimumHoldMilliseconds: Int? = nil, allowRepeat: Bool? = nil) {
        self.chords = chords
        self.bundleIdentifier = bundleIdentifier
        self.leaderKey = leaderKey
        self.heldLeader = heldLeader
        self.minimumHoldMilliseconds = minimumHoldMilliseconds
        self.allowRepeat = allowRepeat
      }

      private enum CodingKeys: String, CodingKey { case chords, first, second, bundleIdentifier, leaderKey, heldLeader, minimumHoldMilliseconds, allowRepeat }

      public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if fields.contains(.chords) {
          chords = try fields.decode([Chord].self, forKey: .chords)
        } else {
          chords = try [fields.decode(Chord.self, forKey: .first), fields.decode(Chord.self, forKey: .second)]
        }
        bundleIdentifier = try fields.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        leaderKey = try fields.decodeIfPresent(Bool.self, forKey: .leaderKey)
        heldLeader = try fields.decodeIfPresent(Bool.self, forKey: .heldLeader)
        minimumHoldMilliseconds = try fields.decodeIfPresent(Int.self, forKey: .minimumHoldMilliseconds)
        allowRepeat = try fields.decodeIfPresent(Bool.self, forKey: .allowRepeat)
      }

      public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(chords, forKey: .chords)
        try fields.encodeIfPresent(bundleIdentifier, forKey: .bundleIdentifier)
        try fields.encodeIfPresent(leaderKey, forKey: .leaderKey)
        try fields.encodeIfPresent(heldLeader, forKey: .heldLeader)
        try fields.encodeIfPresent(minimumHoldMilliseconds, forKey: .minimumHoldMilliseconds)
        try fields.encodeIfPresent(allowRepeat, forKey: .allowRepeat)
      }
    }
  }

  public struct CommandRow: Codable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let isEnabled: Bool?
    public let kind: String?
    public let content: Content
    public var legacyPayload: LegacyJSON?
    /// Migration-only review state. It never changes execution or activation eligibility.
    public var migrationReview: MigrationReview? = nil
    /// Identity of this native inline shell source revision; this is not consent.
    public internal(set) var inlineShellRevision: UUID?

    public enum DockAction: String, Codable, Sendable {
      case applicationWindows
      case missionControl
      case showDesktop
    }

    public enum LegacyUserModeAction: String, Codable, Sendable {
      case enable, disable, toggle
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
      case appFocus(Command.AppFocus)
      // Keep existing v4 files decodable even though Workspace steps no longer run.
      case workspace(Workspaces.SavedWorkspace, metadata: Command.Metadata)
      case assignWorkspace(workspaceID: String, metadata: Command.Metadata)
      case moveWorkspace(Workspaces.SavedWorkspace, metadata: Command.Metadata)
      case previousWorkspace(Command.Metadata)
      case text(Command.Text)
      case shortcut(Command.Shortcut)
      case script(Command.Script)
      case mouse(Command.Mouse)
      case menuBar(Command.MenuBar)
      case uiElement(Command.UIElement)
      case activateLastApplication(Command.Metadata)
      case legacyUserMode(LegacyUserModeAction, modeID: String, metadata: Command.Metadata)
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
