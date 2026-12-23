import Commands
import Foundation

public enum V3UIElementCommand {
  private struct Archived: Codable {
    struct Predicate: Codable {
      enum Comparison: Codable { case equals, hasSuffix }
      let id: String
      let kind: Command.UIElement.Role
      let compare: Comparison
      let properties: [Command.UIElement.Property]
      let value: String
    }

    let meta: Command.Metadata
    let predicates: [Predicate]
  }

  public struct KeyboardPredicate {
    public let match: Command.UIElement.ButtonPredicate
    public let ids: [String]
    public let meta: Command.Metadata
  }

  public static func keyboardPredicate(_ data: Data, commandID: String) throws -> KeyboardPredicate? {
    guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any], envelope.count == 1,
          let fields = envelope["uiElementCommand"] as? [String: Any],
          let command = try decodeExact(Archived.self, fields: fields),
          !commandID.isEmpty, command.meta.id == commandID, command.meta.delay == nil,
          command.meta.notification == nil, command.meta.variableName == nil else { return nil }

    let predicates = command.predicates
    guard let first = predicates.first, Set(predicates.map(\.id)).count == predicates.count,
          predicates.allSatisfy({ !$0.id.isEmpty && Command.UIElement.isValidMatchValue($0.value) }) else { return nil }

    let description = first.kind == .menuButton && first.properties == [.description]
    if predicates.count == 1, description, case .hasSuffix = first.compare {
      return .init(match: .menuDescriptionSuffix(first.value), ids: [first.id], meta: command.meta)
    }
    guard predicates.count > 1, predicates.allSatisfy({ predicate in
      guard case .equals = predicate.compare else { return false }

      return predicate.kind == .wildcard && predicate.properties == [.title]
    }) else { return nil }

    return .init(match: .anyTitle(predicates.map(\.value)), ids: predicates.map(\.id), meta: command.meta)
  }

  public static func convert(_ fields: [String: Any]) throws -> Command.UIElement? {
    guard let predicates = fields["predicates"] as? [[String: Any]], predicates.count == 1,
          let predicate = predicates.first, predicate["id"] is String,
          let kind = predicate["kind"] as? String, let role = Command.UIElement.Role(rawValue: kind),
          let compare = predicate["compare"] as? [String: Any], compare.count == 1,
          let equals = compare["equals"] as? [String: Any], equals.isEmpty,
          let properties = predicate["properties"] as? [String], properties.count == 1,
          let property = Command.UIElement.Property(rawValue: properties[0]),
          let value = predicate["value"] as? String, let meta = fields["meta"] else { return nil }

    let data = try JSONSerialization.data(withJSONObject: meta, options: .fragmentsAllowed)
    let metadata = try JSONDecoder().decode(Command.Metadata.self, from: data)
    let command = Command.UIElement(role: role, property: property, value: value, meta: metadata)
    return command.isValid ? command : nil
  }

  public static func exactMatch(_ data: Data) throws -> Command.UIElement? {
    try archivedMatch(data, retained: false)
  }

  /// Schema 1 projected the match without a predicate ID, including explicit null optional metadata.
  public static func retainedMatch(_ data: Data) throws -> Command.UIElement? {
    try archivedMatch(data, retained: true)
  }

  private static func archivedMatch(_ data: Data, retained: Bool) throws -> Command.UIElement? {
    guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any], envelope.count == 1,
          let fields = envelope["uiElementCommand"] as? [String: Any], Set(fields.keys) == ["meta", "predicates"],
          var command = try convert(fields),
          let predicate = (fields["predicates"] as? [[String: Any]])?.first,
          Set(predicate.keys) == ["id", "kind", "compare", "properties", "value"],
          let id = predicate["id"] as? String, let meta = fields["meta"] as? [String: Any]
    else { return nil }

    if retained {
      guard Set(meta.keys).isSubset(of: ["id", "name", "enabled", "delay", "notification", "variableName"]),
            meta["notification"] == nil || meta["notification"] is NSNull || command.meta.notification != nil
      else { return nil }

      return command
    }
    guard !id.isEmpty, try decodeExact(Command.Metadata.self, fields: meta) != nil else { return nil }

    command.predicateID = id
    return command
  }
}
