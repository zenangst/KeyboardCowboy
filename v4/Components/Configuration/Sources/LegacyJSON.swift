/// An uninterpreted legacy field or command envelope, stored as a JSON string
/// so its original numbers, keys, and nested values cannot be rounded or lost.
public struct LegacyJSON: Codable, Sendable {
  public let source: String

  init(_ source: String) {
    self.source = source
  }

  public init(from decoder: any Decoder) throws {
    source = try decoder.singleValueContainer().decode(String.self)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(source)
  }
}
