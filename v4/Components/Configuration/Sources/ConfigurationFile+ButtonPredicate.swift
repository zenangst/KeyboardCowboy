import Commands
import CryptoKit
import Foundation
import Migration

private extension Command.UIElement.ButtonPredicate {
  var validValues: [String]? {
    let values: [String]
    switch self {
    case let .menuDescriptionSuffix(value): values = [value]
    case let .anyTitle(titles):
      guard titles.count > 1 else { return nil }

      values = titles
    }
    return values.allSatisfy(Command.UIElement.isValidMatchValue) ? values : nil
  }
}

public extension ConfigurationDocument.CommandRow {
  var editableButtonPredicate: Command.UIElement.ButtonPredicate? {
    guard legacyPayload == nil, kind == "uiElementCommand", !id.isEmpty,
          case let .buttonPredicate(predicate, ids, meta) = content, meta.id == id,
          meta.delay == nil, meta.notification == nil, meta.variableName == nil,
          ids.count == predicate.validValues?.count, Set(ids).count == ids.count, !ids.contains("")
    else { return nil }

    return predicate
  }

  internal var migratedButtonPredicate: Self? {
    guard kind == "uiElementCommand", case .unsupported = content, let legacyPayload,
          migrationReview == nil, inlineShellRevision == nil, keyboardScriptDigest == nil else { return nil }

    let data = Data(legacyPayload.source.utf8)
    guard ConfigurationWriter.LegacyJSONSource.hasUniqueObjectKeys(in: data),
          let saved = try? V3UIElementCommand.keyboardPredicate(data, commandID: id),
          saved.meta.isEnabled == (isEnabled ?? true) else { return nil }

    return .init(
      id: id, name: name, isEnabled: isEnabled, kind: kind,
      content: .buttonPredicate(saved.match, ids: saved.ids, metadata: saved.meta),
    )
  }

  internal var buttonPredicateDigest: Data? {
    guard editableButtonPredicate != nil else { return nil }

    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let bytes = try? encoder.encode(content) else { return nil }

    return Data(SHA256.hash(data: bytes))
  }
}

public extension ConfigurationFile {
  mutating func setButtonPredicate(
    at address: ConfigurationWriter.WorkflowAddress, commandID: String?, predicate: Command.UIElement.ButtonPredicate,
  ) throws {
    guard let values = predicate.validValues else { throw ConfigurationWriter.SaveError.invalidUIElementMatch }

    let workflow = try workflow(at: address)
    let meta: Command.Metadata
    var ids: [String]
    if let commandID {
      guard workflow.commands.count == 1, let row = workflow.commands.first, row.id == commandID,
            let previous = row.editableButtonPredicate, case let .buttonPredicate(_, saved, metadata) = row.content
      else { throw ConfigurationWriter.SaveError.unsupportedUIElementButton }

      if previous == predicate, previous.validValues?.elementsEqual(values, by: {
        $0.utf8.elementsEqual($1.utf8)
      }) == true { return }
      meta = metadata
      ids = Array(saved.prefix(values.count))
    } else {
      guard workflow.commands.isEmpty else { throw ConfigurationWriter.SaveError.unsupportedUIElementButton }

      meta = .init(name: "UI Element Match")
      ids = []
    }
    while ids.count < values.count { ids.append(UUID().uuidString) }
    try editWorkflow(at: address) {
      let old = $0.commands.first
      $0.commands = [.init(
        id: meta.id, name: old?.name ?? meta.name, isEnabled: old == nil ? true : old?.isEnabled,
        kind: "uiElementCommand",
        content: .buttonPredicate(predicate, ids: ids, metadata: meta),
      )]
      if old == nil { $0.execution = "concurrent" }
    }
    requiresActivationReview = true
  }
}
