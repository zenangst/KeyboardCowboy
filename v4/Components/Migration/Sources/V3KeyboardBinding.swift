import Foundation
import KeyboardTriggers

public enum V3KeyboardBinding {
  /// Slot inspection accepts older arrays and standalone shortcut fields. Web review only accepts wrapped objects.
  public enum Preview { case slotTrigger, slotField, webTrigger }

  private struct Fields: Decodable { let shortcuts: [KeyboardTriggers.SavedShortcut] }
  private struct Keys: Decodable {
    let shortcuts: [KeyboardTriggers.SavedShortcut]

    init(from decoder: Decoder) throws {
      let value = try decoder.singleValueContainer()
      let list = try? value.decode([KeyboardTriggers.SavedShortcut].self)
      shortcuts = try list ?? value.decode(Fields.self).shortcuts
    }
  }

  private struct Slot: Decodable {
    enum Key: CodingKey { case keyboardShortcuts }
    let present: Bool
    let keyboardShortcuts: Keys?

    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: Key.self)
      present = fields.contains(.keyboardShortcuts)
      keyboardShortcuts = try fields.decodeIfPresent(Keys.self, forKey: .keyboardShortcuts)
    }
  }

  /// An explicit null in the trigger masks the older standalone field.
  public static func summary(trigger: Data?, field: @autoclosure () throws -> Data?) throws
    -> [KeyboardTriggers.SavedShortcut]? {
    let decoder = JSONDecoder()
    if let trigger {
      let slot = try decoder.decode(Slot.self, from: trigger)
      if slot.present { return slot.keyboardShortcuts?.shortcuts }
    }
    guard let data = try field() else { return nil }

    return try decoder.decode(Keys?.self, from: data)?.shortcuts
  }

  public static func preview(_ data: Data, as shape: Preview) throws -> [KeyboardTriggers.SavedShortcut]? {
    struct Web: Decodable {
      enum Key: CodingKey { case keyboardShortcuts }
      let keyboardShortcuts: Fields?

      init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        keyboardShortcuts = fields.contains(.keyboardShortcuts)
          ? try fields.decode(Fields.self, forKey: .keyboardShortcuts) : nil
      }
    }
    let decoder = JSONDecoder()
    switch shape {
    case .slotTrigger: return try decoder.decode(Slot.self, from: data).keyboardShortcuts?.shortcuts
    case .slotField: return try decoder.decode(Keys.self, from: data).shortcuts
    case .webTrigger: return try decoder.decode(Web.self, from: data).keyboardShortcuts?.shortcuts
    }
  }

  // Claims reserve even partially understood paths. Never treat a dropped option as an omitted default.
  public struct Claim {
    public let keyboardOnly: Bool
    public let options: KeyboardTriggers.ClaimOptions?
    public let shortcuts: [KeyboardTriggers.SavedShortcut]
    public let knownChords: Bool
    public let omitsModifiers: Bool
  }

  public static func holdDuration(_ data: Data) -> Double? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let fields = root["keyboardShortcuts"] as? [String: Any],
          let hold = fields["holdDuration"] as? NSNumber, CFGetTypeID(hold) != CFBooleanGetTypeID()
    else { return nil }

    return hold.doubleValue
  }

  public static func claim(_ data: Data) throws -> Claim? {
    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let saved = object["keyboardShortcuts"] else { return nil }

    let fields = saved as? [String: Any]
    guard let raw = fields?["shortcuts"] as? [[String: Any]] ?? saved as? [[String: Any]] else {
      throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid keyboard claim"))
    }

    let shortcuts = try JSONDecoder().decode(
      [KeyboardTriggers.SavedShortcut].self, from: JSONSerialization.data(withJSONObject: raw),
    )
    return Claim(
      keyboardOnly: object.count == 1, options: fields.map(claimOptions), shortcuts: shortcuts,
      knownChords: raw.allSatisfy { Set($0.keys).isSubset(of: ["id", "key", "modifiers"]) },
      omitsModifiers: raw.allSatisfy { $0["modifiers"] == nil },
    )
  }

  private static func claimOptions(_ fields: [String: Any]) -> KeyboardTriggers.ClaimOptions {
    func boolean(_ key: String) -> Bool {
      fields[key].map { CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() } ?? true
    }
    return .init(
      present: Set(fields.keys.filter { $0 != "shortcuts" }.map { .init(rawValue: $0) ?? .unknown }),
      allowRepeat: fields["allowRepeat"] as? Bool, holdDuration: fields["holdDuration"] as? Double,
      keepLastPartialMatch: fields["keepLastPartialMatch"] as? Bool,
      leaderKey: boolean("leaderKey") ? fields["leaderKey"] as? Bool : nil,
      passthrough: boolean("passthrough") ? fields["passthrough"] as? Bool : nil,
      validRepeat: boolean("allowRepeat"), validPartialMatch: boolean("keepLastPartialMatch"),
    )
  }

  public static func convert(_ data: Data) throws -> KeyboardTriggers.Binding? {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          root["keyboardShortcuts"] != nil else { return nil }

    struct Envelope: Codable { let keyboardShortcuts: KeyboardTriggers.Binding }
    let decoded = try JSONDecoder().decode(Envelope.self, from: data)
    let binding = decoded.keyboardShortcuts
    // Reject dropped fields, explicit nulls and lossy conversions, including inside chords.
    let roundTrip = try JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded))
    guard !binding.shortcuts.isEmpty, binding.shortcuts.allSatisfy({ !$0.key.isEmpty }),
          try JSONSerialization.data(withJSONObject: root, options: .sortedKeys) ==
          JSONSerialization.data(withJSONObject: roundTrip, options: .sortedKeys) else {
      throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid keyboard binding"))
    }

    return binding
  }
}
