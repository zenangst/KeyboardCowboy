import Foundation

public extension ServiceIPC {
  enum InventoryListQuery: Codable, Equatable, Sendable {
    case displays
    case displaysOnSpace(UInt64)
    case displaysOnWindow(UInt32)
    case spaces
    case spacesOnDisplay(UInt32)
    case spacesForWindow(UInt32)
    case windows(all: Bool)
    case windowsOnDisplay(UInt32)
    case windowsOnSpace(UInt64)

    public func isValid(fields: [String]) -> Bool {
      guard !fields.isEmpty, Set(fields).count == fields.count,
            fields.allSatisfy({ columns[$0] != nil }) else { return false }

      switch self {
      case .displays, .spaces, .windows: return true
      case let .displaysOnSpace(id), let .windowsOnSpace(id): return id > 0
      case let .displaysOnWindow(id), let .spacesOnDisplay(id), let .spacesForWindow(id),
           let .windowsOnDisplay(id): return id > 0
      }
    }

    fileprivate var columns: [String: InventoryColumn] {
      switch self {
      case .displays, .displaysOnSpace, .displaysOnWindow: Self.displayColumns
      case .spaces, .spacesOnDisplay, .spacesForWindow: Self.spaceColumns
      case .windows, .windowsOnDisplay, .windowsOnSpace: Self.windowColumns
      }
    }

    fileprivate var argumentKeys: Set<String> {
      switch self {
      case .displays, .spaces: []
      case .windows: ["all"]
      default: ["_0"]
      }
    }

    private static let displayColumns: [String: InventoryColumn] = [
      "id": .init(.uint32),
      "index": .init(.index, nullable: true),
      "hasFocus": .init(.bool, nullable: true),
      "uuid": .init(.string, nullable: true),
      "frame": .init(.frame),
      "spaceIDs": .init(.spaceIDs, nullable: true),
    ]

    private static let spaceColumns: [String: InventoryColumn] = [
      "id": .init(.uint64),
      "index": .init(.index, nullable: true),
      "hasFocus": .init(.bool, nullable: true),
      "uuid": .init(.string, nullable: true),
      "type": .init(.uint64, nullable: true),
      "desktopNumber": .init(.integer, nullable: true),
      "isFullscreen": .init(.bool, nullable: true),
      "isVisible": .init(.bool, nullable: true),
      "displayIdentifier": .init(.string),
      "displayID": .init(.uint32, nullable: true),
      "displayUUID": .init(.string, nullable: true),
      "currentSpaceID": .init(.uint64, nullable: true),
    ]

    private static let windowColumns: [String: InventoryColumn] = [
      "id": .init(.uint32),
      "pid": .init(.pid),
      "app": .init(.string),
      "bundleID": .init(.string, nullable: true),
      "frame": .init(.frame),
      "layer": .init(.integer),
      "isOnScreen": .init(.bool),
      "spaceIDs": .init(.spaceIDs, nullable: true),
    ]
  }

  struct InventoryProjection: Codable, Equatable, Sendable {
    public let rows: [[String: WindowDetails.Value]]

    public init(rows: [[String: WindowDetails.Value]]) {
      self.rows = rows
    }

    func matches(_ query: InventoryListQuery, fields: [String]) -> Bool {
      let columns = query.columns
      return rows.allSatisfy { row in
        row.count == fields.count && fields.allSatisfy { field in
          guard let value = row[field], let column = columns[field] else { return false }

          return column.accepts(value)
        }
      }
    }
  }

  internal struct InventoryProjectionRequest: Decodable, Sendable {
    let protocolVersion: Int
    let requestID: UUID
    let method: String
    let query: InventoryListQuery
    let fields: [String]

    static func validated(from bytes: Data) throws(Failure) -> Self {
      // Codable ignores unknown keys, including those inside a synthesized enum case.
      guard let request = try? JSONDecoder().decode(Self.self, from: bytes),
            request.query.isValid(fields: request.fields),
            let object = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
            Set(object.keys) == ["protocolVersion", "requestID", "method", "query", "fields"],
            let query = object["query"] as? [String: [String: Any]], query.count == 1,
            let arguments = query.values.first, Set(arguments.keys) == request.query.argumentKeys
      else { throw .invalidRequest }

      return request
    }
  }

  fileprivate struct InventoryColumn: Sendable {
    enum Kind: Sendable {
      case uint32, uint64, integer, index, pid, string, bool, frame, spaceIDs
    }

    let kind: Kind
    let nullable: Bool

    init(_ kind: Kind, nullable: Bool = false) {
      self.kind = kind
      self.nullable = nullable
    }

    func accepts(_ value: WindowDetails.Value) -> Bool {
      switch (kind, value) {
      case (_, .null): nullable
      case (.uint32, _): value.unsignedInteger.flatMap(UInt32.init(exactly:)) != nil
      case (.uint64, _): value.unsignedInteger != nil
      case let (.index, .integer(index)): index > 0 && UInt32(exactly: index) != nil
      case let (.pid, .integer(pid)): pid > 0 && Int32(exactly: pid) != nil
      case let (.frame, .frame(frame)): frame.isValid
      case (.integer, .integer), (.string, .string), (.bool, .bool), (.spaceIDs, .spaceIDs): true
      default: false
      }
    }
  }
}
