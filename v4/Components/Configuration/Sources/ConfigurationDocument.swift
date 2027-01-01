import ApplicationCatalog
import ApplicationTriggers
import Commands
import Foundation
import KeyboardTriggers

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
    var modeDefinitions: [UserModeDefinition]?
    public var hasUserModes: Bool { modeDefinitions != nil || userModes != nil }
    public var legacyFields: [String: LegacyJSON]?
  }

  public struct Group: Codable, Identifiable, Sendable {
    public let id: String
    public internal(set) var name: String
    public var symbol: String
    public var color: String
    public internal(set) var isEnabled: Bool
    public var workflows: [Workflow]
    var shortcutReservations: [ShortcutReservation]?
    public var rule: LegacyJSON?
    var applicationScope: ApplicationScope?
    var hasApplicationScope: Bool { applicationScope != nil || rule != nil }
    public var applicationRule: ConfigurationFile.GroupApplicationRule? {
      get {
        if let applicationScope { return applicationScope.rule }
        return ConfigurationFile.GroupApplicationRule.decode(rule)
      }
      set {
        guard let newValue else { return }

        if let applicationScope {
          self.applicationScope = .init(newValue, id: applicationScope.id)
        } else {
          rule = newValue.encoded(preserving: rule)
        }
      }
    }

    public var userModes: LegacyJSON?
    var modeMemberships: [UserModeDefinition]?
    public var hasUserModes: Bool { modeMemberships != nil || userModes != nil }
    public var legacyFields: [String: LegacyJSON]?
  }

  public struct Workflow: Codable, Identifiable, Sendable {
    public struct ApplicationBinding: Codable, Sendable {
      public let id: String
      public let application: ApplicationCatalog.Application
      public let contexts: [ApplicationTriggers.Context]
    }

    public struct SnippetBinding: Codable, Equatable, Sendable {
      public let id: String
      public let text: String
    }

    public let id: String
    public var name: String
    public var isEnabled: Bool
    public var commands: [CommandRow]
    public internal(set) var preventsReplay: Bool?
    public internal(set) var preventsManualExecution: Bool?
    public internal(set) var requiresTriggerForRun: Bool?
    var manualInvocationReviewDigest: Data?
    /// The disabled archived command still accounts for generated shortcut claims.
    var retainedWorkspaceEvidenceID: String?
    public var execution: String?
    public var trigger: LegacyJSON?
    public internal(set) var keyboardBinding: KeyboardTriggers.Binding?
    public internal(set) var snippetBinding: SnippetBinding?
    public internal(set) var applicationBindings: [ApplicationBinding]?
    public var hasTrigger: Bool {
      trigger != nil || keyboardBinding != nil || snippetBinding != nil || applicationBindings != nil
    }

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

      public init(
        chords: [Chord],
        bundleIdentifier: String? = nil,
        leaderKey: Bool? = nil,
        heldLeader: Bool? = nil,
        minimumHoldMilliseconds: Int? = nil,
        allowRepeat: Bool? = nil,
      ) {
        self.chords = chords
        self.bundleIdentifier = bundleIdentifier
        self.leaderKey = leaderKey
        self.heldLeader = heldLeader
        self.minimumHoldMilliseconds = minimumHoldMilliseconds
        self.allowRepeat = allowRepeat
      }

      private enum CodingKeys: String, CodingKey {
        case chords, first, second, bundleIdentifier, leaderKey, heldLeader, minimumHoldMilliseconds,
             allowRepeat
      }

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
}
