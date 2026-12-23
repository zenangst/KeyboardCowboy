import Commands
import Foundation

/// Unsupported variants are distinct from malformed input, which throws.
public enum V3KeyboardCommand {
  case keyboardSequence(Command.KeyboardSequence)
  case inputSource(Command.InputSource)
  case unsupported

  private typealias Fields = [String: Any]

  /// Schema-one editing inspects the named command, not the stricter shortcut ownership envelope.
  public static func archivedEditingSequence(_ source: String) throws -> Command.KeyboardSequence? {
    guard let envelope = try JSONSerialization.jsonObject(with: Data(source.utf8)) as? Fields,
          let fields = envelope["keyboardCommand"] as? Fields,
          case let .keyboardSequence(sequence) = try convert(fields) else { return nil }

    return sequence
  }

  /// A notified shortcut must have requested exactly one iteration before playback normalization.
  public static func archivedPlayback(
    from archive: Data, allowDelay: Bool, allowNotification: Bool,
  ) throws -> Command.KeyboardSequence? {
    guard let (sequence, command) = try archivedSequence(
      archive, allowDelay: allowDelay, allowNotification: allowNotification,
    ), sequence.meta.notification == nil || hasSingleIteration(command) else { return nil }

    return sequence
  }

  public static func archivedReplacement(
    from archive: Data, allowDelay: Bool,
  ) throws -> (sequence: Command.KeyboardSequence, key: Command.KeyboardSequence.LayoutPlayback.Key)? {
    guard let (sequence, command) = try archivedSequence(archive, allowDelay: allowDelay, allowNotification: false),
          hasSingleIteration(command) else { return nil }

    if let playback = sequence.layoutPlayback {
      guard playback.keys.count == 1 else { return nil }

      return (sequence, playback.keys[0])
    }
    // Fixed playback stores only the physical code; the route still needs the original label.
    guard sequence.keys.count == 1, let saved = command["keyboardShortcuts"] as? [Fields],
          let label = saved.first?["key"] as? String else { return nil }

    return (sequence, .init(label: label))
  }

  private static func hasSingleIteration(_ command: Fields) -> Bool {
    guard let count = command["iterations"] as? NSNumber else { return false }

    return CFGetTypeID(count) != CFBooleanGetTypeID() && count == 1
  }

  private static func archivedSequence(
    _ archive: Data, allowDelay: Bool, allowNotification: Bool,
  ) throws -> (Command.KeyboardSequence, Fields)? {
    guard let envelope = try JSONSerialization.jsonObject(with: archive) as? Fields, envelope.count == 1,
          let fields = envelope["keyboardCommand"] as? Fields, let meta = fields["meta"] as? Fields,
          Set(meta.keys).isSubset(of: ["id", "name", "enabled"] + (allowDelay ? ["delay"] : []) +
            (allowNotification ? ["notification"] : [])),
          case let .keyboardSequence(sequence) = try convert(fields),
          sequence.isValid, sequence.meta.isEnabled,
          let kinds = fields["kind"] as? Fields, let key = kinds["key"] as? Fields,
          let command = key["command"] as? Fields else { return nil }

    return (sequence, command)
  }

  /// Normalizing missing options or zero repeats can turn a manual step into a direct key rewrite.
  public static func nativeOutput(from archive: Data) throws -> Self {
    guard let envelope = try JSONSerialization.jsonObject(with: archive) as? Fields, envelope.count == 1,
          let fields = envelope["keyboardCommand"] as? Fields, let meta = fields["meta"] as? Fields,
          !meta.values.contains(where: { $0 is NSNull }),
          let kinds = fields["kind"] as? Fields else { return .unsupported }

    if let key = kinds["key"] as? Fields, let command = key["command"] as? Fields,
       let iterations = command["iterations"], try decode(iterations, as: Int.self) < 1 { return .unsupported }

    return try convert(fields)
  }

  public static func convert(_ fields: [String: Any]) throws -> Self {
    guard Set(fields.keys) == ["kind", "meta"],
          let kinds = fields["kind"] as? Fields, kinds.count == 1,
          let meta = fields["meta"] as? Fields,
          Set(meta.keys).isSubset(of: ["id", "name", "enabled", "delay", "notification", "variableName"])
    else { return .unsupported }

    if let inputSource = kinds["inputSource"] { return try inputSourceContent(inputSource, meta: meta) }
    guard let key = kinds["key"] as? Fields, key.count == 1,
          let command = key["command"] as? Fields, command.count == 2,
          let iterations = command["iterations"],
          let shortcuts = command["keyboardShortcuts"] as? [Fields],
          Command.KeyboardSequence.supportedLengths.contains(shortcuts.count),
          shortcuts.allSatisfy({ shortcut in
            // Keep anonymous legacy null compatibility without treating an identified key's null as omission.
            Set(shortcut.keys).isSubset(of: ["id", "key", "modifiers"])
              && (shortcut["id"] == nil || (shortcut["id"] is String && !(shortcut["modifiers"] is NSNull)))
          })
    else { return .unsupported }

    struct LegacyShortcut: Decodable {
      let id: String?
      let key: String
      let modifiers: [String]?
    }
    typealias Playback = Command.KeyboardSequence.LayoutPlayback
    let count = try max(1, decode(iterations, as: Int.self))
    let decoded: [LegacyShortcut] = try decode(shortcuts)
    guard let metadata = try compatibleMetadata(meta) else { return .unsupported }

    var keys: [Playback.Key] = []
    for shortcut in decoded {
      let names = shortcut.modifiers ?? []
      let modifiers = names.compactMap(Playback.Key.Modifier.init(rawValue:))
      guard modifiers.count == names.count else { return .unsupported }

      keys.append(.init(
        label: shortcut.key, modifiers: shortcut.modifiers == nil ? nil : modifiers, shortcutID: shortcut.id,
      ))
    }
    if count == 1, keys.count == 1, let key = keys.first, key.modifiers.isEmpty, let code = key.fixedKeyCode {
      let fixed = Command.KeyboardSequence.Key(
        keyCode: code, modifiers: decoded[0].modifiers == nil ? nil : [], shortcutID: key.shortcutID,
      )
      guard fixed.isValid else { return .unsupported }

      return .keyboardSequence(.init(keys: [fixed], meta: metadata))
    }
    let sequence = Command.KeyboardSequence(layoutPlayback: .init(keys: keys, iterations: count), meta: metadata)
    return sequence.isValid ? .keyboardSequence(sequence) : .unsupported
  }

  private static func decode<T: Decodable>(_ input: Any, as type: T.Type = T.self) throws -> T {
    let data = try JSONSerialization.data(withJSONObject: input, options: [.fragmentsAllowed])
    return try JSONDecoder().decode(type, from: data)
  }

  private static func compatibleMetadata(_ meta: Fields) throws -> Command.Metadata? {
    let metadata: Command.Metadata = try decode(meta)
    if let notification = meta["notification"], !(notification is NSNull), metadata.notification == nil { return nil }
    guard metadata.variableName == nil,
          metadata.delay.map({ $0 >= 0 && $0 < Double(Int64.max) }) ?? true
    else { return nil }

    return metadata
  }

  private static func inputSourceContent(_ inputSource: Any, meta: Fields) throws -> Self {
    guard let wrapper = inputSource as? Fields, wrapper.count == 1,
          let command = wrapper["command"] as? Fields,
          Set(command.keys).isSubset(of: ["id", "name", "inputSourceId"])
    else { return .unsupported }

    struct LegacyInputSource: Decodable {
      let id: String
      let name: String?
      let inputSourceId: String
    }
    let legacy: LegacyInputSource = try decode(command)
    guard var metadata = try compatibleMetadata(meta) else { return .unsupported }

    if metadata.name.isEmpty {
      let name = legacy.name ?? legacy.inputSourceId
      metadata.name = name.isEmpty ? "Change Input Source" : name
    }
    let source = Command.InputSource(
      inputSourceID: legacy.inputSourceId, meta: metadata,
      sourceCommandID: legacy.id, sourceName: legacy.name,
    )
    return source.isValid ? .inputSource(source) : .unsupported
  }
}
