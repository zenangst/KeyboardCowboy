import Foundation

extension ConfigurationWriter {
  /// Extracts original UTF-8 fragments during legacy import only.
  struct LegacyJSONSource {
    private enum Byte: UInt8 {
      case quote = 0x22
      case escape = 0x5C
      case arrayOpen = 0x5B
      case arrayClose = 0x5D
      case objectOpen = 0x7B
      case objectClose = 0x7D
      case comma = 0x2C
      case colon = 0x3A
      case space = 0x20
      case tab = 0x09
      case newline = 0x0A
      case carriageReturn = 0x0D
    }

    private let bytes: [UInt8]
    private var offset: Int

    init(_ data: Data) {
      bytes = Array(data)
      offset = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
    }

    mutating func root() -> Range<Int>? { valueRange() }

    mutating func array(in range: Range<Int>) -> [Range<Int>]? {
      offset = range.lowerBound
      guard consume(.arrayOpen) else { return nil }

      var values: [Range<Int>] = []
      while !consume(.arrayClose) {
        guard let value = valueRange() else { return nil }

        values.append(value)
        if !consume(.comma) {
          guard consume(.arrayClose) else { return nil }

          break
        }
      }
      return offset == range.upperBound ? values : nil
    }

    mutating func object(in range: Range<Int>) -> [String: Range<Int>]? {
      offset = range.lowerBound
      guard consume(.objectOpen) else { return nil }

      var fields: [String: Range<Int>] = [:]
      while !consume(.objectClose) {
        skipWhitespace()
        let start = offset
        guard skipString(),
              let key = try? JSONDecoder().decode(String.self, from: Data(bytes[start ..< offset])),
              fields[key] == nil, consume(.colon), let value = valueRange() else { return nil }

        fields[key] = value
        if !consume(.comma) {
          guard consume(.objectClose) else { return nil }

          break
        }
      }
      return offset == range.upperBound ? fields : nil
    }

    func fragment(_ range: Range<Int>) -> LegacyJSON? {
      String(bytes: bytes[range], encoding: .utf8).map(LegacyJSON.init)
    }

    private mutating func valueRange() -> Range<Int>? {
      skipWhitespace()
      let start = offset
      guard offset < bytes.count else { return nil }

      switch Byte(rawValue: bytes[offset]) {
      case .quote:
        guard skipString() else { return nil }

      case .arrayOpen, .objectOpen:
        guard skipContainer() else { return nil }

      default:
        // A number, boolean or null ends at whitespace or a container delimiter.
        while offset < bytes.count && !Self.endsScalar(bytes[offset]) {
          offset += 1
        }
      }
      return start < offset ? start ..< offset : nil
    }

    /// Skip a whole array or object. Brackets inside quoted strings don't count.
    private mutating func skipContainer() -> Bool {
      var depth = 0
      repeat {
        guard offset < bytes.count else { return false }

        switch Byte(rawValue: bytes[offset]) {
        case .quote:
          guard skipString() else { return false }

          continue
        case .arrayOpen, .objectOpen: depth += 1
        case .arrayClose, .objectClose: depth -= 1
        default: break
        }
        offset += 1
      } while depth > 0
      return true
    }

    private mutating func skipString() -> Bool {
      guard offset < bytes.count, bytes[offset] == Byte.quote.rawValue else { return false }

      offset += 1
      while offset < bytes.count {
        let byte = bytes[offset]
        offset += 1
        if byte == Byte.quote.rawValue { return true }
        if byte == Byte.escape.rawValue { offset += 1 }
      }
      return false
    }

    private mutating func consume(_ byte: Byte) -> Bool {
      skipWhitespace()
      guard offset < bytes.count, bytes[offset] == byte.rawValue else { return false }

      offset += 1
      return true
    }

    private mutating func skipWhitespace() {
      while offset < bytes.count && Self.isWhitespace(bytes[offset]) { offset += 1 }
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
      switch Byte(rawValue: byte) {
      case .space, .tab, .newline, .carriageReturn: true
      default: false
      }
    }

    private static func endsScalar(_ byte: UInt8) -> Bool {
      switch Byte(rawValue: byte) {
      case .comma, .arrayClose, .objectClose: true
      default: isWhitespace(byte)
      }
    }
  }
}
