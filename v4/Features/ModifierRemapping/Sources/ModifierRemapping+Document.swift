import Carbon
import FileSystem
import Foundation

public extension ModifierRemapping {
  struct Document: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public var mapping: Mapping?
    public var workflowHold: WorkflowHold?
    public var dualRoleRules: [DualRoleRule]?
    public var typingProtectionEnabled: Bool

    public init(
      mapping: Mapping? = nil,
      workflowHold: WorkflowHold? = nil,
      dualRoleRules: [DualRoleRule]? = nil,
      typingProtectionEnabled: Bool = false,
    ) {
      schemaVersion = 1
      self.mapping = mapping
      self.workflowHold = workflowHold
      self.dualRoleRules = dualRoleRules
      self.typingProtectionEnabled = typingProtectionEnabled
    }

    private enum CodingKeys: String, CodingKey {
      case schemaVersion, mapping, workflowHold, dualRoleRules, typingProtectionEnabled
    }

    public init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
      mapping = try container.decodeIfPresent(Mapping.self, forKey: .mapping)
      workflowHold = try container.decodeIfPresent(WorkflowHold.self, forKey: .workflowHold)
      dualRoleRules = try container.decodeIfPresent([DualRoleRule].self, forKey: .dualRoleRules)
      typingProtectionEnabled = try container.decodeIfPresent(Bool.self, forKey: .typingProtectionEnabled) ?? false
    }

    /// New configurable rules are opt-in. Missing or empty collections preserve
    /// legacy documents and never activate a previously unsupported mapping.
    public struct DualRoleRule: Codable, Equatable, Sendable {
      public var isEnabled: Bool
      public var sourceKeyCode: UInt16
      public var tapKeyCode: UInt16
      public var holdModifier: Modifier
      public var holdMilliseconds: Int
      public var shortcutOverrides: [ShortcutOverride]

      public init(
        isEnabled: Bool = false,
        sourceKeyCode: UInt16,
        tapKeyCode: UInt16,
        holdModifier: Modifier,
        holdMilliseconds: Int,
        shortcutOverrides: [ShortcutOverride] = [],
      ) {
        self.isEnabled = isEnabled
        self.sourceKeyCode = sourceKeyCode
        self.tapKeyCode = tapKeyCode
        self.holdModifier = holdModifier
        self.holdMilliseconds = holdMilliseconds
        self.shortcutOverrides = shortcutOverrides
      }

      private enum CodingKeys: String, CodingKey {
        case isEnabled, sourceKeyCode, tapKeyCode, holdModifier, holdMilliseconds, shortcutOverrides
      }

      public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        sourceKeyCode = try container.decode(UInt16.self, forKey: .sourceKeyCode)
        tapKeyCode = try container.decode(UInt16.self, forKey: .tapKeyCode)
        holdModifier = try container.decode(Modifier.self, forKey: .holdModifier)
        holdMilliseconds = try container.decode(Int.self, forKey: .holdMilliseconds)
        shortcutOverrides = try container.decodeIfPresent([ShortcutOverride].self, forKey: .shortcutOverrides) ?? []
      }

      public struct ShortcutOverride: Codable, Equatable, Sendable {
        public var keyCode: UInt16
        public var outputKeyCode: UInt16
        public var modifiers: [Modifier]

        public init(keyCode: UInt16, outputKeyCode: UInt16, modifiers: [Modifier]) {
          self.keyCode = keyCode
          self.outputKeyCode = outputKeyCode
          self.modifiers = modifiers
        }

        public var isValid: Bool {
          isOrdinaryKeyCode(keyCode) && isOrdinaryKeyCode(outputKeyCode)
            && Set(modifiers).count == modifiers.count
        }

        private func isOrdinaryKeyCode(_ code: UInt16) -> Bool {
          code < 128 && !Modifier.allCases.contains(where: { $0.keyCode == code })
            && code != UInt16(kVK_CapsLock) && code != UInt16(kVK_Function)
        }
      }

      public var isValid: Bool {
        sourceKeyCode < 128 && tapKeyCode < 128
          && !Modifier.allCases.contains(where: { $0.keyCode == tapKeyCode })
          && tapKeyCode != UInt16(kVK_CapsLock) && tapKeyCode != UInt16(kVK_Function)
          && (1 ... 2000).contains(holdMilliseconds)
          && shortcutOverrides.allSatisfy(\.isValid)
          && Set(shortcutOverrides.map(\.keyCode)).count == shortcutOverrides.count
      }

      public var enabledRule: Rule? {
        guard isEnabled, isValid else { return nil }

        return Rule(
          source: .keyCode(sourceKeyCode),
          tapKeyCode: tapKeyCode,
          holdModifier: holdModifier,
          holdDuration: .milliseconds(holdMilliseconds),
          shortcutOverrides: shortcutOverrides,
        )
      }
    }

    /// The single validated collection the event session should consume.
    public var enabledDualRoleRules: [Rule] {
      guard dualRoleRulesAreValid else { return [] }

      return dualRoleRules?.compactMap(\.enabledRule) ?? []
    }

    public var dualRoleRulesAreValid: Bool {
      guard let dualRoleRules else { return true }

      let dedicatedSources = Set<UInt16>([
        UInt16(kVK_Tab),
        UInt16(kVK_Escape),
        mapping.flatMap { $0.isEnabled ? $0.source?.keyCode : nil },
        workflowHold.flatMap { $0.isEnabled ? UInt16($0.sourceKeyCode) : nil },
      ].compactMap(\.self))
      let sources = dualRoleRules.map(\.sourceKeyCode)
      return dualRoleRules.allSatisfy(\.isValid)
        && Set(sources).count == sources.count
        && sources.allSatisfy { !dedicatedSources.contains($0) }
    }

    /// v3's declared thresholds are distinct. Chord decoration in its controller
    /// is immediate; heldDown.threshold is not a minimum chord duration.
    public struct WorkflowHold: Codable, Equatable, Sendable {
      public enum Hold: String, Codable, Sendable { case function }
      public var isEnabled = false
      public var sourceKeyCode = UInt16(kVK_Tab)
      public var tapKeyCode = UInt16(kVK_Tab)
      public var holdModifier = Hold.function
      public var tapMilliseconds = 125
      public var holdMilliseconds = 75
      public var sourceFlags = Document.legacyTabFlags
      public var functionTranslations = Document.legacyFunctionTranslations

      public init() {}

      public var isValid: Bool {
        sourceKeyCode == kVK_Tab && tapKeyCode <= 50
          && !sourceFlags.isEmpty && Set(sourceFlags).isSubset(of: Document.legacyTabFlags)
          && functionTranslations.allSatisfy { key, value in
            guard let code = UInt16(key), key == String(code) else { return false }

            return Document.legacyFunctionTranslations[key] == value || (code <= 50 && value <= 50)
          }
          && (1 ... 2000).contains(tapMilliseconds) && (1 ... 2000).contains(holdMilliseconds)
      }
    }

    public struct Mapping: Codable, Equatable, Sendable {
      public var isEnabled: Bool
      public private(set) var modifier: Modifier?
      public private(set) var sourceKeyCode: UInt16?
      public var tapKeyCode: UInt16
      public var holdModifier: Modifier?
      public var holdMilliseconds: Int
      public var tapMilliseconds: Int?
      public var sourceFlags: [UInt64]?

      public init(isEnabled: Bool, modifier: Modifier, tapKeyCode: UInt16, holdMilliseconds: Int) {
        self.init(
          isEnabled: isEnabled,
          source: .modifier(modifier),
          tapKeyCode: tapKeyCode,
          holdModifier: nil,
          holdMilliseconds: holdMilliseconds,
        )
      }

      public init(isEnabled: Bool, source: Source, tapKeyCode: UInt16, holdModifier: Modifier?, holdMilliseconds: Int) {
        self.isEnabled = isEnabled
        self.tapKeyCode = tapKeyCode
        self.holdModifier = holdModifier
        self.holdMilliseconds = holdMilliseconds
        self.source = source
      }

      public var source: Source? {
        get {
          if let modifier, sourceKeyCode == nil { return .modifier(modifier) }
          if modifier == nil, sourceKeyCode == Source.escape.keyCode { return .escape }
          return nil
        }
        set {
          if case let .modifier(value) = newValue {
            modifier = value
            sourceKeyCode = nil
          } else {
            modifier = nil
            sourceKeyCode = newValue?.keyCode
          }
        }
      }

      public var resolvedHoldModifier: Modifier? {
        if let holdModifier { return holdModifier }
        if case let .modifier(value) = source { return value }
        return nil
      }

      public var isValid: Bool { validatedRule != nil }
      public var enabledRule: Rule? { isEnabled ? validatedRule : nil }

      private var validatedRule: Rule? {
        guard let source, let hold = resolvedHoldModifier, tapKeyCode < 128, (1 ... 2000).contains(holdMilliseconds)
        else { return nil }

        if let tapMilliseconds, !(11 ... 2000).contains(tapMilliseconds) { return nil }
        if let sourceFlags,
           source != .escape || sourceFlags.isEmpty || !Set(sourceFlags)
             .isSubset(of: Document.legacyEscapeFlags) { return nil }
        // v3 schedules the standalone hold from the tap threshold, not heldDown.threshold.
        return Rule(
          source: source,
          tapKeyCode: tapKeyCode,
          holdModifier: hold,
          holdDuration: .milliseconds(tapMilliseconds.map { $0 - 10 } ?? holdMilliseconds),
          sourceFlags: sourceFlags,
          tapDuration: tapMilliseconds.map { .milliseconds($0) },
        )
      }
    }
  }

  enum DocumentStore {
    public struct Snapshot: Equatable, Sendable {
      public let document: Document
      private let revision: Data?

      fileprivate init(document: Document, revision: Data?) {
        self.document = document
        self.revision = revision
      }

      fileprivate func save(_ data: Data, at url: URL) throws {
        try FileSystem.RevisionedFile.save(data, replacing: revision, at: url)
      }
    }

    public enum Failure: LocalizedError {
      case unsupportedVersion, unsupportedFields, invalidMapping

      public var errorDescription: String? {
        switch self {
        case .unsupportedVersion: "Unsupported modifier remapping file version."
        case .unsupportedFields: "Unrecognized fields in the modifier remapping file."
        case .invalidMapping: """
          Choose one source, a hold modifier, a non-modifier tap key code (0–127), and a hold duration of 1–2000 ms.
          """
        }
      }
    }

    public static func defaultURL(homeDirectory: URL = .homeDirectory) -> URL {
      homeDirectory.appending(path: ".config/keyboardcowboy/v4/modifier-remaps.json")
    }

    public static func parse(_ data: Data) throws -> Document {
      // Reject unknown settings rather than silently removing them on save.
      let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
      let document = try JSONDecoder().decode(Document.self, from: data)
      guard document.schemaVersion == 1 else { throw Failure.unsupportedVersion }
      guard Set(fields.keys).isSubset(of: [
        "schemaVersion", "mapping", "workflowHold", "dualRoleRules", "typingProtectionEnabled",
      ])
      else { throw Failure.unsupportedFields }

      let common: Set = [
        "isEnabled", "sourceKeyCode", "tapKeyCode", "holdModifier", "tapMilliseconds",
        "holdMilliseconds", "sourceFlags",
      ]
      if let rule = fields["workflowHold"] as? [String: Any] {
        let allowed = common.union(["functionTranslations", "usePresetForUnmatchedChords"])
        guard Set(rule.keys).isSubset(of: allowed) else { throw Failure.unsupportedFields }
      }
      if let mapping = fields["mapping"] as? [String: Any] {
        guard Set(mapping.keys).isSubset(of: common.union(["modifier"])) else { throw Failure.unsupportedFields }
      }
      if let rules = fields["dualRoleRules"] as? [[String: Any]] {
        let allowed: Set = [
          "isEnabled", "sourceKeyCode", "tapKeyCode", "holdModifier", "holdMilliseconds", "shortcutOverrides",
        ]
        guard rules.allSatisfy({ Set($0.keys).isSubset(of: allowed) }) else {
          throw Failure.unsupportedFields
        }

        let overrideKeys: Set = ["keyCode", "outputKeyCode", "modifiers"]
        guard rules.allSatisfy({ rule in
          (rule["shortcutOverrides"] as? [[String: Any]] ?? []).allSatisfy {
            Set($0.keys).isSubset(of: overrideKeys)
          }
        }) else { throw Failure.unsupportedFields }
      }
      try validate(document)
      return document
    }

    public static func load(from url: URL) throws -> Snapshot {
      guard let data = try FileSystem.RevisionedFile.read(at: url) else {
        return Snapshot(document: Document(), revision: nil)
      }

      return try Snapshot(document: parse(data), revision: data)
    }

    public static func save(_ document: Document, replacing snapshot: Snapshot, at url: URL) throws -> Snapshot {
      try validate(document)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      let data = try encoder.encode(document)
      try snapshot.save(data, at: url)
      return Snapshot(document: document, revision: data)
    }

    private static func validate(_ document: Document) throws {
      guard document.schemaVersion == 1 else { throw Failure.unsupportedVersion }

      if let mapping = document.mapping, !mapping.isValid { throw Failure.invalidMapping }
      if document.workflowHold?.isValid == false { throw Failure.invalidMapping }
      if !document.dualRoleRulesAreValid { throw Failure.invalidMapping }
    }
  }
}
