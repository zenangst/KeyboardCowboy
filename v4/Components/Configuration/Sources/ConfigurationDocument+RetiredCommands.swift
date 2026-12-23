import Commands
import Foundation
import Migration

public extension ConfigurationDocument.CommandRow {
  var unsupportedCommandHint: V3CommandHint? {
    guard case .unsupported = content, let legacyPayload else { return nil }

    return V3CommandHint.classify(legacyPayload.source)
  }

  var retiredCommandName: String? {
    switch content {
    case .appFocus: return "App Focus"
    case .workspace, .assignWorkspace, .moveWorkspace, .previousWorkspace: return "Workspaces"
    case .unsupported:
      guard kind == "bundledCommand", let legacyPayload,
            ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: Data(legacyPayload.source.utf8)),
            let retired = V3RetiredCommand(source: legacyPayload.source) else { return nil }

      return retired == .appFocus ? "App Focus" : "Workspaces"
    default: return nil
    }
  }
}

// Preserve the original v4 wire format without depending on retired executors.
public extension ConfigurationDocument {
  struct ArchivedAppFocus: Command.MetaDataProviding {
    let bundleIdentifier: String
    let tiling: String?
    let createNewWindow: Bool?
    let hideOtherApps: Bool?
    public var meta: Command.Metadata
  }

  struct ArchivedWorkspace: Codable, Sendable {
    struct Application: Codable, Sendable {
      let bundleIdentifier: String
      let options: [String]?
    }

    let id: String
    let applications: [Application]?
    let bundleIdentifiers: [String]?
    let tiling: String?
    let hideOtherApps: Bool
    let appToggleModifiers: [String]?
    let defaultForDynamicWorkspace: Bool?
  }
}
