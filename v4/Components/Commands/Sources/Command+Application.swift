import ApplicationCatalog
import Foundation

public extension Command {
  struct Application: MetaDataProviding {
    public var application: ApplicationCatalog.Application
    public var action: Action
    public var modifiers: Set<Modifier>
    public var meta: Metadata

    public init(id: String = UUID().uuidString,
                name: String = "",
                action: Action = .open,
                application: ApplicationCatalog.Application,
                modifiers: [Modifier] = [],
                notification: Command.Notification? = nil)
    {
      meta = Metadata(id: id, name: name, isEnabled: true, notification: notification)
      self.application = application
      self.modifiers = Set(modifiers)
      self.action = action
    }

    enum CodingKeys: CodingKey {
      case application
      case action
      case modifiers
      case meta
    }

    init(action: Action, application: ApplicationCatalog.Application,
         meta: Metadata, modifiers: [Modifier])
    {
      self.application = application
      self.modifiers = Set(modifiers)
      self.meta = meta
      self.action = action
    }

    public init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      application = try container.decode(ApplicationCatalog.Application.self, forKey: .application)
      action = try container.decode(Command.Application.Action.self, forKey: .action)
      let rawModifiers = try container.decodeIfPresent([String].self, forKey: .modifiers) ?? []
      modifiers = []
      for rawValue in rawModifiers {
        // Existing workflows retain normal open behavior, without the retired stage effect.
        if rawValue == "addToStage" { continue }
        guard let modifier = Modifier(rawValue: rawValue) else {
          throw DecodingError.dataCorruptedError(forKey: .modifiers, in: container,
                                                 debugDescription: "Unknown application modifier: \(rawValue)")
        }

        modifiers.insert(modifier)
      }
      meta = try container.decode(Metadata.self, forKey: .meta)
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      let sortedModifiers = modifiers.sorted(by: { $0.rawValue < $1.rawValue })

      try container.encode(application, forKey: .application)
      try container.encode(action, forKey: .action)
      if !sortedModifiers.isEmpty {
        try container.encode(sortedModifiers, forKey: .modifiers)
      }
      try container.encode(meta, forKey: .meta)
    }

    public func copy() -> Command.Application {
      Command.Application(
        action: action,
        application: application,
        meta: meta.copy(),
        modifiers: Array(modifiers),
      )
    }

    public var supportsManualExecution: Bool {
      guard Command.Open.isBundleIdentifier(application.bundleIdentifier) else { return false }

      switch action {
      case .open: return Self.supportsOpenModifiers(modifiers)
      case .close, .hide, .unhide: return modifiers.isEmpty
      case .peek: return false
      }
    }

    public static func supportsOpenModifiers(_ modifiers: Set<Modifier>) -> Bool {
      !modifiers.contains(.switchSpace) || modifiers.isDisjoint(with: [.background, .hidden])
    }
  }
}
