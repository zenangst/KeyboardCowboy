import Commands
import CoreFoundation
import Foundation

public enum ConfigurationReader {
  public enum ReadError: LocalizedError {
    case missingFile(URL)
    case unreadableFile(URL, String)
    case invalidDocument(String)
    case watchFailed(String)

    public var errorDescription: String? {
      switch self {
      case let .missingFile(url): "Configuration file not found: \(url.lastPathComponent)"
      case let .unreadableFile(url, reason): "Could not read \(url.lastPathComponent): \(reason)"
      case let .invalidDocument(reason): "Invalid workflow configuration: \(reason)"
      case let .watchFailed(reason): "Could not watch configuration: \(reason)"
      }
    }
  }

  public static func load(from url: URL) throws -> ConfigurationDocument {
    try parse(read(from: url))
  }

  public static func read(from url: URL) throws -> Data {
    do {
      return try Data(contentsOf: url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
      throw ReadError.missingFile(url)
    } catch {
      throw ReadError.unreadableFile(url, error.localizedDescription)
    }
  }

  public static func parse(_ data: Data) throws -> ConfigurationDocument {
    let root: Any
    do {
      root = try JSONSerialization.jsonObject(with: data)
    } catch {
      throw ReadError.invalidDocument(error.localizedDescription)
    }
    guard let rows = root as? [[String: Any]] else {
      throw ReadError.invalidDocument("Expected an array of configurations.")
    }
    let configurations = try rows.enumerated().map { configurationIndex, fields in
      let row = Row(fields: fields, path: "configurations[\(configurationIndex)]")
      return try ConfigurationDocument.Configuration(
        id: row.requiredString("id"), name: row.requiredString("name"),
        groups: row.children("groups", required: true).map(parseGroup),
      )
    }
    return ConfigurationDocument(source: data, configurations: configurations)
  }

  private static func parseGroup(_ row: Row) throws -> ConfigurationDocument.Group {
    try .init(
      id: row.optional("id", as: String.self) ?? row.path,
      name: row.requiredString("name"),
      symbol: row.optional("symbol", as: String.self) ?? "folder",
      color: row.optional("color", as: String.self) ?? "#000",
      isEnabled: !(row.bool("disabled") ?? false),
      workflows: row.children("workflows").map(parseWorkflow),
    )
  }

  private static func parseWorkflow(_ row: Row) throws -> ConfigurationDocument.Workflow {
    let commands = try row.optional("commands", as: [Any].self) ?? []
    return try .init(
      id: row.optional("id", as: String.self) ?? row.path,
      name: row.requiredString("name"),
      isEnabled: row.bool("enabled") ?? !(row.bool("disabled") ?? false),
      commands: commands.enumerated().map { index, command in
        parseCommand(command, path: "\(row.path).commands[\(index)]")
      },
    )
  }

  private static func parseCommand(_ value: Any, path: String) -> ConfigurationDocument.CommandRow {
    guard let envelope = value as? [String: Any], envelope.count == 1, let (kind, payload) = envelope.first else {
      return .init(id: path, name: "Invalid command", isEnabled: nil, kind: nil,
                   content: .invalid("Expected exactly one command key."))
    }
    let metadata = (payload as? [String: Any])?["meta"] as? [String: Any] ?? [:]
    let id = metadata["id"] as? String ?? path
    let name = metadata["name"] as? String
    let enabled = boolean(metadata["enabled"])
    let content: ConfigurationDocument.CommandRow.Content
    if kind == "windowFocusCommand" {
      do {
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.fragmentsAllowed])
        content = .windowFocus(try JSONDecoder().decode(Command.WindowFocus.self, from: data))
      } catch {
        content = .invalid("Invalid Window Focus payload: \(error)")
      }
    } else {
      content = .unsupported
    }
    return .init(id: id, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? kind, isEnabled: enabled,
                 kind: kind, content: content)
  }

  private static func boolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
    return number.boolValue
  }

  private struct Row {
    let fields: [String: Any]
    let path: String

    func optional<T>(_ key: String, as _: T.Type) throws -> T? {
      guard let value = fields[key], !(value is NSNull) else { return nil }
      guard let result = value as? T else { throw invalid(key) }
      return result
    }

    func requiredString(_ key: String) throws -> String {
      guard let result = try optional(key, as: String.self) else { throw invalid(key) }
      return result
    }

    func bool(_ key: String) throws -> Bool? {
      guard let value = fields[key], !(value is NSNull) else { return nil }
      guard let result = ConfigurationReader.boolean(value) else { throw invalid(key) }
      return result
    }

    func children(_ key: String, required: Bool = false) throws -> [Row] {
      let children = try optional(key, as: [[String: Any]].self)
      if required, children == nil { throw invalid(key) }
      return (children ?? []).enumerated().map { Row(fields: $0.element, path: "\(path).\(key)[\($0.offset)]") }
    }

    private func invalid(_ key: String) -> ReadError {
      .invalidDocument("Missing or invalid value at \(path).\(key).")
    }
  }
}
