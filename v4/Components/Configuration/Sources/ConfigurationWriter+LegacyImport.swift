import Darwin
import Foundation
import Migration

public extension ConfigurationWriter {
  struct LegacyImport: Sendable {
    public let document: ConfigurationDocument
    let sourceURL: URL
    public var sourceName: String { sourceURL.lastPathComponent }
    /// Exact input for recovery, never the re-encoded preview or part of the saved document.
    public let originalSource: Data

    public var requiresSeparateActivationReview: Bool {
      guard let file = document.file else { return false }

      return !file.incompleteMigrationWorkflowIDs.isEmpty || file.hasImportedKeyboardRoutes ||
        file.applicationActivation() != nil || !file
        .keyboardSequenceActivations()
        .isEmpty
    }
  }

  @concurrent static func prepareLegacyImport(
    from url: URL, shortcutCatalog: @Sendable () async -> [(name: String, id: UUID)] = { [] },
  ) async throws -> LegacyImport {
    let data = try ConfigurationReader.read(from: url)
    let root = try ConfigurationReader.jsonObject(data)
    let groupOnly = ConfigurationReader.isGroupOnly(root)
    var configurations = try ConfigurationReader.parseLegacy(root, source: data, groupOnly: groupOnly).configurations
    let needsCatalog = configurations.lazy.flatMap(\.groups).flatMap(\.workflows).flatMap(\.commands).contains {
      guard let shortcut = $0.editableRunShortcut else { return false }

      return UUID(uuidString: shortcut.shortcutIdentifier) == nil
    }
    let catalog = needsCatalog ? await shortcutCatalog() : []
    var importer = LegacyImporter(source: LegacyJSONSource(data), shortcuts: .init(catalog: catalog))
    try importer.fill(&configurations, groupOnly: groupOnly)
    var file = ConfigurationFile(configurations: configurations)
    file.migrateLegacyApplicationTriggers()
    await file.migrateLegacyKeyboardTriggers()
    return try LegacyImport(
      document: ConfigurationReader.parse(file.encoded()), sourceURL: url, originalSource: data,
    )
  }

  /// Publish the completed file only if the destination still does not exist.
  @discardableResult
  static func saveImport(
    _ preview: LegacyImport, at location: ConfigurationLocation, approveAll: Bool = false,
  ) throws -> ConfigurationDocument {
    guard location.isDefault else { throw SaveError.readOnlyLocation }

    var document = preview.document
    if approveAll, !preview.requiresSeparateActivationReview {
      guard var file = document.file else { throw SaveError.importRequired }

      file.requiresActivationReview = false
      document = try ConfigurationReader.parse(file.encoded())
    }

    let staging = location.url.deletingLastPathComponent().appending(path: ".import-\(UUID().uuidString)")
    try document.source.write(to: staging, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: staging) }
    guard link(staging.path, location.url.path) == 0 else {
      if errno == EEXIST { throw SaveError.importDestinationExists }
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: location.url.path])
    }

    return document
  }
}

extension ConfigurationWriter {
  private struct LegacyImporter {
    var source: LegacyJSONSource
    let shortcuts: V3ShortcutCommand

    mutating func fill(_ configurations: inout [ConfigurationDocument.Configuration], groupOnly: Bool) throws {
      guard let root = source.root() else { throw SaveError.unsupportedSource }

      if groupOnly {
        try fillGroups(&configurations[0].groups, in: root, modeIDs: [])
        return
      }
      typealias Keys = ConfigurationDocument.Configuration.LegacyKeys
      let ranges = try elements(in: root, count: configurations.count)
      let fields = try ranges.map { try object(in: $0) }
      for index in configurations.indices {
        configurations[index].userModes = try fragment(fields[index][Keys.userModes.stringValue])
        configurations[index].legacyFields = try extras(fields[index], excluding: Keys.allCases)
      }
      let modes = ConfigurationFile(configurations: configurations).legacyUserModeIDs
      for index in configurations.indices {
        let modeIDs = modes[configurations[index].id] ?? []
        try fillGroups(&configurations[index].groups, in: fields[index][Keys.groups.stringValue], modeIDs: modeIDs)
      }
    }

    private mutating func fillGroups(
      _ groups: inout [ConfigurationDocument.Group], in range: Range<Int>?, modeIDs: Set<String>,
    ) throws {
      typealias Keys = ConfigurationDocument.Group.LegacyKeys
      let ranges = try elements(in: range, count: groups.count)
      for index in groups.indices {
        let fields = try object(in: ranges[index])
        groups[index].rule = try fragment(fields[Keys.rule.stringValue])
        groups[index].userModes = try fragment(fields[Keys.userModes.stringValue])
        groups[index].legacyFields = try extras(fields, excluding: Keys.allCases)
        try fillWorkflows(&groups[index].workflows, in: fields[Keys.workflows.stringValue], modeIDs: modeIDs)
      }
    }

    private mutating func fillWorkflows(
      _ workflows: inout [ConfigurationDocument.Workflow], in range: Range<Int>?, modeIDs: Set<String>,
    ) throws {
      typealias Keys = ConfigurationDocument.Workflow.LegacyKeys
      let ranges = try elements(in: range, count: workflows.count)
      for index in workflows.indices {
        let fields = try object(in: ranges[index])
        if let execution = try fragment(fields[Keys.execution.stringValue]) {
          workflows[index].execution = try JSONDecoder().decode(String?.self, from: Data(execution.source.utf8))
        }
        workflows[index].trigger = try fragment(fields[Keys.trigger.stringValue])
        workflows[index].keyboardShortcuts = try fragment(fields[Keys.keyboardShortcuts.stringValue])
        workflows[index].metadata = try fragment(fields[Keys.metadata.stringValue])
        workflows[index].legacyFields = try extras(fields, excluding: Keys.allCases)
        let commands = try elements(in: fields[Keys.commands.stringValue], count: workflows[index].commands.count)
        for command in commands.indices {
          var row = workflows[index].commands[command]
          var payload = try fragment(commands[command])
          if row.kind == "applicationCommand", let original = payload {
            payload = try ApplicationModifierMigration.archive(original) ?? original
          }
          row.legacyPayload = payload
          let rows = workflows[index].commands
          if let native = row.migratedNativeCommand(shortcuts: shortcuts, modeIDs: modeIDs, rows: rows) {
            workflows[index].commands[command] = native
            continue
          }
          let isMode = row.kind == "builtInCommand" && !modeIDs.isEmpty
          if let payload, let shell = ConfigurationDocument.CommandRow.retainedLiteralInlineShell(payload) {
            row = .init(
              id: row.id, name: row.name, isEnabled: row.isEnabled, kind: row.kind, content: .script(shell),
              legacyPayload: payload, inlineShellRevision: UUID(),
            )
          } else if isMode, let payload, let mode = ConfigurationReader.importedUserMode(payload, modeIDs: modeIDs),
                    mode.commandMetadata?.id == row.id {
            row = .init(
              id: row.id, name: row.name, isEnabled: row.isEnabled, kind: "userMode", content: mode,
            )
          }
          workflows[index].commands[command] = row.migratedShell() ?? row
        }
        if let buttons = workflows[index].migratedUIElements ?? workflows[index].importedMenuScriptButtons {
          workflows[index].commands = buttons
        }
        if let template = workflows[index].importingDisabledSelectionTemplate { workflows[index] = template }
        let workflow = workflows[index]
        workflows[index] = workflow.importingDisabledCommands(modeIDs: modeIDs) ?? workflow
        _ = workflows[index].migrateWithheldMatch()
        workflows[index].migrateScriptDependency()
      }
    }

    private mutating func elements(in range: Range<Int>?, count: Int) throws -> [Range<Int>] {
      if count == 0 {
        let value = try fragment(range)?.source
        if value == nil || value == "null" { return [] }
      }
      guard let range, let values = source.array(in: range), values.count == count else {
        throw SaveError.unsupportedSource
      }

      return values
    }

    private mutating func object(in range: Range<Int>) throws -> [String: Range<Int>] {
      guard let fields = source.object(in: range) else { throw SaveError.unsupportedSource }

      return fields
    }

    private func extras(
      _ fields: [String: Range<Int>], excluding keys: [some CodingKey],
    ) throws -> [String: LegacyJSON]? {
      let known = Set(keys.map(\.stringValue))
      let remaining = fields.filter { !known.contains($0.key) }
      return remaining.isEmpty ? nil : try remaining.mapValues { range in
        guard let value = source.fragment(range) else { throw SaveError.unsupportedSource }

        return value
      }
    }

    private func fragment(_ range: Range<Int>?) throws -> LegacyJSON? {
      guard let range else { return nil }
      guard let value = source.fragment(range) else { throw SaveError.unsupportedSource }

      return value
    }
  }
}
