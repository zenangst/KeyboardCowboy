public extension ServiceIPC {
  enum WindowField: String, Codable, CaseIterable, Sendable {
    case id, pid, app, bundleID, frame, layer, isOnScreen, spaceIDs, displayID
    case alpha, isAppHidden, isMinimized, canMove, canResize, role, subrole, title

    static func isValidSelection(_ fields: [Self]) -> Bool {
      !fields.isEmpty && Set(fields).count == fields.count
    }

    fileprivate func accepts(_ value: WindowDetails.Value, windowID: UInt32) -> Bool {
      switch (self, value) {
      case (.id, _): value.unsignedInteger == UInt64(windowID)
      case (.displayID, .null): true
      case (.displayID, _): value.unsignedInteger.flatMap(UInt32.init(exactly:)) != nil
      case let (.pid, .integer(pid)): pid > 0 && Int32(exactly: pid) != nil
      case let (.frame, .frame(frame)): frame.isValid
      case let (.alpha, .integer(alpha)): (0 ... 1).contains(alpha)
      case let (.alpha, .number(alpha)): (0 ... 1).contains(alpha)
      default: acceptsOptionalOrScalar(value)
      }
    }

    private func acceptsOptionalOrScalar(_ value: WindowDetails.Value) -> Bool {
      switch (self, value) {
      case (.layer, .integer), (.app, .string), (.isOnScreen, .bool): true
      case (.bundleID, .string), (.role, .string), (.subrole, .string), (.title, .string): true
      case (.isAppHidden, .bool), (.isMinimized, .bool), (.spaceIDs, .spaceIDs): true
      case (.canMove, .bool), (.canMove, .null), (.canResize, .bool), (.canResize, .null): true
      case (.bundleID, .null), (.spaceIDs, .null), (.alpha, .null), (.isAppHidden, .null),
           (.isMinimized, .null), (.role, .null), (.subrole, .null), (.title, .null): true
      default: false
      }
    }
  }

  struct WindowDetails: Codable, Equatable, Sendable {
    public enum Value: Codable, Equatable, Sendable {
      case null
      case bool(Bool)
      case string(String)
      case integer(Int64)
      case unsigned(UInt64)
      case number(Double)
      case frame(WindowList.Row.Frame)
      case spaceIDs([UInt64])

      public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null } else if let bool = try? value.decode(Bool.self) {
          self = .bool(bool)
        } else if let string = try? value.decode(String.self) {
          self = .string(string)
        } else if let integer = try? value.decode(Int64.self) {
          self = .integer(integer)
        } else if let unsigned = try? value.decode(UInt64.self) {
          self = .unsigned(unsigned)
        } else if let number = try? value.decode(Double.self) {
          self = .number(number)
        } else if let ids = try? value.decode([UInt64].self) {
          self = .spaceIDs(ids)
        } else {
          guard let frame = try? value.decode([String: Double].self), frame.count == 4,
                let x = frame["x"], let y = frame["y"], let width = frame["width"], let height = frame["height"]
          else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid projected window field value")
          }

          self = .frame(.init(x: x, y: y, width: width, height: height))
        }
      }

      public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .integer(value): try container.encode(value)
        case let .unsigned(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .frame(value): try container.encode(value)
        case let .spaceIDs(value): try container.encode(value)
        }
      }

      var unsignedInteger: UInt64? {
        switch self {
        case let .integer(value): UInt64(exactly: value)
        case let .unsigned(value): value
        default: nil
        }
      }
    }

    public let id: UInt32
    public let fields: [String: Value]

    public init(id: UInt32, fields: [String: Value]) {
      self.id = id
      self.fields = fields
    }

    private enum CodingKeys: String, CodingKey {
      case id, fields
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      id = try container.decode(UInt32.self, forKey: .id)
      var fields = try container.decode([String: Value].self, forKey: .fields)
      // JSON encoders can emit whole-valued Doubles without a decimal point.
      if case let .integer(alpha) = fields[WindowField.alpha.rawValue] {
        fields[WindowField.alpha.rawValue] = .number(Double(alpha))
      }
      self.fields = fields
    }

    func matches(_ windowID: UInt32, requestedFields: [WindowField]) -> Bool {
      id == windowID && fields.count == requestedFields.count && requestedFields.allSatisfy { field in
        guard let value = fields[field.rawValue] else { return false }

        return field.accepts(value, windowID: windowID)
      }
    }
  }
}
