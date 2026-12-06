import Foundation

public extension ServiceIPC {
  struct DisplayList: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Sendable {
      public let id: UInt32
      public let uuid: UUID?
      public let frame: WindowList.Row.Frame

      public init(id: UInt32, uuid: UUID?, frame: WindowList.Row.Frame) {
        self.id = id
        self.uuid = uuid
        self.frame = frame
      }
    }

    public let displays: [Row]

    public init(displays: [Row]) {
      self.displays = displays
    }

    var isValidSingleResult: Bool {
      displays.count == 1 && displays[0].id != 0
    }
  }
}
