import Foundation

extension ConfigurationWriter {
  /// Scans original UTF-8 JSON without collapsing object fields.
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

    static func hasUniqueObjectKeys(in data: Data) -> Bool {
      guard let utf8 = utf8Data(data) else { return false }

      var source = Self(utf8)
      guard let root = source.root() else { return false }

      return source.hasUniqueObjectKeys(in: root)
    }

    static func utf8Data(_ data: Data) -> Data? {
      // Like Foundation, recognize UTF-16 and UTF-32 by BOM or the first ASCII JSON byte.
      let prefix = Array(data.prefix(4))
      guard prefix.count == 4 else { return nil }

      let encoding: String.Encoding? = switch true {
      case prefix.starts(with: [0x00, 0x00, 0xFE, 0xFF]), prefix[0] == 0 && prefix[1] == 0: .utf32BigEndian
      case prefix.starts(with: [0xFF, 0xFE, 0x00, 0x00]), prefix[2] == 0 && prefix[3] == 0: .utf32LittleEndian
      case prefix.starts(with: [0xFE, 0xFF]), prefix[0] == 0: .utf16BigEndian
      case prefix.starts(with: [0xFF, 0xFE]), prefix[1] == 0: .utf16LittleEndian
      default: nil
      }
      guard let encoding else { return data }

      return String(data: data, encoding: encoding).map { Data($0.utf8) }
    }

    static func replacingTopLevelBoolean(_ key: String, with value: Bool, in data: Data) -> Data? {
      guard let utf8 = utf8Data(data) else { return nil }

      var source = Self(utf8)
      guard let root = source.root(), var fields = source.object(in: root),
            let range = fields.removeValue(forKey: key),
            let text = String(data: utf8, encoding: .utf8) else { return nil }

      var result = Data(text.utf8)
      result.replaceSubrange(range, with: Data((value ? "true" : "false").utf8))
      return result
    }

    private mutating func hasUniqueObjectKeys(in range: Range<Int>) -> Bool {
      switch Byte(rawValue: bytes[range.lowerBound]) {
      case .objectOpen:
        guard let fields = object(in: range) else { return false }

        return fields.values.allSatisfy { hasUniqueObjectKeys(in: $0) }
      case .arrayOpen:
        guard let elements = array(in: range) else { return false }

        return elements.allSatisfy { hasUniqueObjectKeys(in: $0) }
      default:
        return true
      }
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
        while offset < bytes.count, !Self.endsScalar(bytes[offset]) {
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
      while offset < bytes.count, Self.isWhitespace(bytes[offset]) { offset += 1 }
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
